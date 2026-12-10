import AppKit
import AVFoundation

@MainActor
@Observable
final class DictationCoordinator {
    private enum Phase { case idle, starting, listening, transcribing, stopping }

    /// How often captured audio is handed to the stream while the user speaks.
    private static let streamInterval = Duration.milliseconds(100)
    /// Under a tenth of a second is a slip of the key, not speech.
    private static let minimumSamples = 1_600

    private let settings: AppSettings
    private let hotKeys: HotKeyManager
    let transcriber: DictationTranscriber
    private let capture = DictationCapture()
    private let audioDucker: DictationAudioDucker
    private let cues = DictationCueRunner()
    private let panel = DictationPanelController()
    private let injector: TextInjector
    private let showMessage: (String, DialogTone) -> Void
    private let confirmEnable: () async -> Bool
    @ObservationIgnored private var phase: Phase = .idle
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private var enableTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var transcriptionTask: Task<Void, Never>?
    @ObservationIgnored private var feedTask: Task<Void, Never>?
    @ObservationIgnored private var stream: DictationStream?
    @ObservationIgnored private var streamedSamples = 0
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    @ObservationIgnored private var cueTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStartCue: UUID?
    @ObservationIgnored private var finishWhenStarted = false
    /// A double-tapped hold key runs hands-free until the key is tapped again.
    @ObservationIgnored private var latched = false
    @ObservationIgnored private var target: InjectionTarget?
    /// A plain field of Tinycast's own, like Quick AI's, which takes the text in process too.
    @ObservationIgnored private weak var ownField: NSTextView?
    /// Kept in memory only, for pasting the last transcript again or sending its audio again.
    @ObservationIgnored private var lastRecording: [Float] = []
    @ObservationIgnored private var lastTranscript = ""
    /// The field a mic button is dictating into; nil for a shortcut's session.
    private(set) var field: DictationField?

    init(
        settings: AppSettings, hotKeys: HotKeyManager, transcriber: DictationTranscriber,
        injector: TextInjector, audioDucker: DictationAudioDucker,
        confirmEnable: @escaping () async -> Bool,
        showMessage: @escaping (String, DialogTone) -> Void
    ) {
        self.settings = settings
        self.hotKeys = hotKeys
        self.transcriber = transcriber
        self.injector = injector
        self.audioDucker = audioDucker
        self.confirmEnable = confirmEnable
        self.showMessage = showMessage
        panel.onAccept = { [weak self] in self?.accept() }
        panel.onCancel = { [weak self] in self?.cancel() }
        capture.onLevels = { [weak self] in
            guard let self else { return }
            panel.state.levels = $0
            if pendingStartCue == token { playStartCue() }
        }
        capture.onLimit = { [weak self] in self?.accept() }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != settings.dictationEnabled else { return }
        guard enabled else {
            settings.dictationEnabled = false
            enableTask?.cancel()
            cancel()
            return
        }
        guard enableTask == nil else { return }
        NSApp.activate()
        enableTask = Task { [weak self] in
            guard let self else { return }
            defer { enableTask = nil }
            guard await confirmEnable(), !Task.isCancelled else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard granted else {
                showMessage(
                    String(localized: "Allow Tinycast to use the microphone in System Settings"), .danger)
                return
            }
            settings.dictationEnabled = true
            if settings.dictationDestination.pastes { Permissions.ensureAccessibility() }
        }
    }

    var holdShortcutIssue: String? {
        guard let binding = hotKeys.binding(for: .dictation) else { return nil }
        guard binding.shortcut != nil || binding.holdKey != nil else {
            return String(localized: "Record a single modifier or a key combination for hold to talk.")
        }
        if let owner = hotKeys.conflictOwner(of: binding, excluding: .dictation) {
            return String(localized: "This shortcut is also used by \(owner). Record another shortcut.")
        }
        return nil
    }

    func pressed() {
        guard settings.dictationEnabled else { return }
        if phase == .stopping { return }
        if settings.dictationMode == .pushToTalk,
            hotKeys.binding(for: .dictation)?.shortcut == nil,
            hotKeys.binding(for: .dictation)?.holdKey == nil
        {
            showMessage(
                String(localized: "Hold to talk needs a key combination or a single modifier"), .danger)
            return
        }
        if phase != .idle {
            if settings.dictationMode == .toggle || latched { finish() }
            return
        }
        begin(target: InjectionTarget.current())
    }

    /// The hold key tapped rather than held: twice starts hands-free, once more finishes it.
    func tapped(double: Bool) {
        guard settings.dictationEnabled, settings.dictationMode == .pushToTalk else { return }
        if double, phase == .idle {
            begin(target: InjectionTarget.current())
            latched = true
        } else if !double, latched, phase == .starting || phase == .listening {
            finish()
        }
    }

    var isEnabled: Bool { settings.dictationEnabled }
    var isConfigured: Bool { FileManager.default.fileExists(atPath: AntigravityAuth.configURL.path) }

    /// A field's own mic: click to start and click to finish, whatever the shortcut's mode or focus.
    func toggle(into editor: any InjectableTextView) {
        guard settings.dictationEnabled, phase != .stopping else { return }
        guard phase == .idle else {
            if field?.editor == ObjectIdentifier(editor) { finish() }
            return
        }
        field = DictationField(editor: ObjectIdentifier(editor))
        begin(target: .ownEditor(editor))
    }

    private func finish() {
        if phase == .starting {
            finishWhenStarted = true
        } else {
            accept()
        }
    }

    private func begin(target: InjectionTarget?) {
        token = UUID()
        let current = token
        phase = .starting
        finishWhenStarted = false
        latched = false
        streamedSamples = 0
        self.target = target
        ownField = target == nil ? NSApp.keyWindow?.firstResponder as? NSTextView : nil
        // Opened at the press, so the sign-in and the handshake overlap the first words.
        stream = transcriber.open()
        pendingStartCue = settings.dictationPlaysSounds ? current : nil
        if pendingStartCue == nil { audioDucker.begin() }
        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await capture.start(microphoneID: settings.dictationMicrophone)
                guard token == current, settings.dictationEnabled else {
                    _ = await capture.stop()
                    return
                }
                phase = .listening
                panel.show()
                startFeeding(token: current)
                if finishWhenStarted { accept() }
            } catch {
                guard token == current else { return }
                reset()
                showMessage(error.localizedDescription, .danger)
            }
        }
    }

    /// Audio goes out as it is spoken, so release waits only for the last words.
    private func startFeeding(token current: UUID) {
        feedTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.streamInterval)
                guard let self, !Task.isCancelled, token == current, phase == .listening else { return }
                streamNewSamples(capture.snapshot())
            }
        }
    }

    private func streamNewSamples(_ samples: [Float]) {
        guard samples.count > streamedSamples else { return }
        stream?.send(samples[streamedSamples...])
        streamedSamples = samples.count
    }

    /// A Bluetooth headset's output resumes up to a quarter second after the first samples.
    private static let bluetoothSettle = Duration.milliseconds(500)

    private func playStartCue() {
        pendingStartCue = nil
        let current = token
        cueTask = Task { [weak self] in
            guard let self else { return }
            if capture.isBluetooth { try? await Task.sleep(for: Self.bluetoothSettle) }
            guard token == current, phase == .starting || phase == .listening else { return }
            cues.play(.start)
            audioDucker.begin()
        }
    }

    func released() {
        guard settings.dictationMode == .pushToTalk, !latched else { return }
        if phase == .starting { finishWhenStarted = true }
        if phase == .listening { accept() }
    }

    func accept() {
        guard phase == .listening else { return }
        phase = .transcribing
        panel.state.phase = .transcribing
        field?.isTranscribing = true
        if settings.dictationPlaysSounds {
            audioDucker.restoreImmediately()
            cues.play(.stop)
        } else {
            audioDucker.end()
        }
        feedTask?.cancel()
        feedTask = nil
        let current = token
        let stream = stream
        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            let samples = await capture.stop()
            guard token == current, let stream else { return }
            streamNewSamples(samples)
            guard samples.count >= Self.minimumSamples else {
                stream.cancel()
                reset(cancelTranscription: false)
                showMessage(String(localized: "No speech was recorded"), .danger)
                return
            }
            lastRecording = samples
            do {
                let transcript = try await stream.finish()
                guard token == current else { return }
                deliver(transcript, token: current)
            } catch {
                guard token == current else { return }
                reset(cancelTranscription: false)
                showMessage(error.localizedDescription, .danger)
            }
        }
    }

    /// Formats against the text around the caret, then pastes or copies as the destination says.
    private func deliver(_ transcript: String, token current: UUID) {
        if let ownField, ownField.window != nil, ownField.isEditable {
            return deliver(transcript, into: ownField)
        }
        let destination = field == nil ? settings.dictationDestination : .paste
        let context = destination.pastes ? DictationInsertionContext.read(in: target) : nil
        let text = DictationTextFormatter.format(
            transcript, context: context, adaptCapitalization: settings.dictationAdaptsCapitalization)
        guard !text.isEmpty else {
            reset(cancelTranscription: false)
            showMessage(String(localized: "No speech was recognized"), .danger)
            return
        }
        lastTranscript = text
        panel.close()
        guard destination.pastes else {
            Paster.copyPlainText(text)
            reset(cancelTranscription: false)
            return
        }
        injector.deliver(
            InjectedText(text), target: target, expectedKeyword: nil,
            keywordLength: 0, automaticGeneration: nil,
            isValid: { [weak self] in self?.token == current },
            onDelivered: { [weak self] in
                guard let self, token == current else { return }
                if destination.copies { Paster.copyPlainText(text) }
                reset(cancelTranscription: false)
            },
            onFailed: { [weak self] in
                guard let self, token == current else { return }
                reset(cancelTranscription: false)
                if destination.copies { Paster.copyPlainText(text) }
                showMessage(String(localized: "Couldn't paste dictation into this app"), .danger)
            })
    }

    /// Straight into the field at its caret, as a typed word would go, never through the clipboard.
    private func deliver(_ transcript: String, into textView: NSTextView) {
        let context = DictationInsertionContext.read(in: textView)
        let text = DictationTextFormatter.format(
            transcript, context: context, adaptCapitalization: settings.dictationAdaptsCapitalization)
        reset(cancelTranscription: false)
        guard !text.isEmpty else {
            showMessage(String(localized: "No speech was recognized"), .danger)
            return
        }
        lastTranscript = text
        if let window = textView.window, window.firstResponder !== textView {
            window.makeFirstResponder(textView)
        }
        textView.insertText(text, replacementRange: textView.selectedRange())
    }

    /// ⌃⌘V in wisprlite: the last transcript again, wherever the caret is now.
    func pasteLastTranscript() {
        guard settings.dictationEnabled, phase == .idle else { return }
        guard !lastTranscript.isEmpty else {
            showMessage(String(localized: "Nothing has been dictated yet"), .danger)
            return
        }
        injector.deliver(
            InjectedText(lastTranscript), target: InjectionTarget.current(), expectedKeyword: nil,
            keywordLength: 0, automaticGeneration: nil, isValid: { true }, onDelivered: {},
            onFailed: { [weak self] in
                self?.showMessage(String(localized: "Couldn't paste dictation into this app"), .danger)
            })
    }

    /// ⌃⌘R in wisprlite: the last recording sent again, for when the network ate the first try.
    func retryLastRecording() {
        guard settings.dictationEnabled, phase == .idle else { return }
        guard !lastRecording.isEmpty else {
            showMessage(String(localized: "Nothing has been dictated yet"), .danger)
            return
        }
        token = UUID()
        let current = token
        phase = .transcribing
        target = InjectionTarget.current()
        panel.show()
        panel.state.phase = .transcribing
        let recording = lastRecording
        transcriptionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let transcript = try await transcriber.transcribe(recording)
                guard token == current else { return }
                deliver(transcript, token: current)
            } catch {
                guard token == current else { return }
                reset(cancelTranscription: false)
                showMessage(error.localizedDescription, .danger)
            }
        }
    }

    func cancel(in editor: any InjectableTextView) {
        guard let target = target?.ownEditor, target === editor else { return }
        cancel()
    }

    func cancel() {
        guard phase != .stopping, phase != .idle || !settings.dictationEnabled else { return }
        let pendingStart = startTask
        let pendingTranscription = transcriptionTask
        reset()
        phase = .stopping
        let current = token
        stopTask = Task { [weak self] in
            guard let self else { return }
            await pendingStart?.value
            _ = await capture.stop()
            await pendingTranscription?.value
            if token == current { phase = .idle; stopTask = nil }
        }
    }

    func prepareForTermination() {
        enableTask?.cancel()
        cancel()
        cueTask?.cancel()
        audioDucker.restoreImmediately()
    }

    private func reset(cancelTranscription: Bool = true) {
        token = UUID()
        if cancelTranscription { transcriptionTask?.cancel() }
        feedTask?.cancel()
        feedTask = nil
        if cancelTranscription { stream?.cancel() }
        stream = nil
        streamedSamples = 0
        latched = false
        startTask = nil
        transcriptionTask = nil
        phase = .idle
        target = nil
        ownField = nil
        field = nil
        panel.close()
        audioDucker.end()
    }
}

/// Which editor a mic session belongs to, so only that field's button shows it running.
struct DictationField: Equatable {
    let editor: ObjectIdentifier
    var isTranscribing = false
}
