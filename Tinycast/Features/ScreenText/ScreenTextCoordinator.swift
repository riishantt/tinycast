import AppKit

/// Copy Text from Screen: select an area, and the text in it lands on the clipboard.
@MainActor
final class ScreenTextCoordinator {
    private unowned let core: AppCore
    /// One selection at a time, so a repeated shortcut can't stack a second one over the first.
    private var capture: Task<Void, Never>?

    init(core: AppCore) {
        self.core = core
    }

    func copyText() {
        guard capture == nil else { return }
        capture = Task {
            defer { capture = nil }
            do {
                // The first read by a new build waits up to a minute while macOS prepares Vision's model.
                let result = try await ScreenTextCapture.run(willRead: { [weak self] in
                    await self?.showReading()
                })
                await report(result)
            } catch is CancellationError {
                core.hideProgress()
            } catch {
                core.showMessage(String(localized: "Couldn't read the text"), tone: .danger)
            }
        }
    }

    private func showReading() {
        core.showProgress(String(localized: "Reading text…")) { [weak self] in self?.capture?.cancel() }
    }

    private func report(_ result: ScreenText) async {
        switch result {
        case .text(let text):
            Paster.copyPlainText(text)
            core.showMessage(String(localized: "Text copied"))
        case .noText:
            core.showMessage(String(localized: "No text found"), tone: .neutral)
        case .cancelled:
            break
        case .permissionOff:
            let opens = await core.reportFailure(
                title: String(localized: "Screen Recording Is Off"),
                message: String(
                    localized: """
                        Allow Tinycast under Screen & System Audio Recording in Privacy & Security, \
                        then reopen Tinycast.
                        """),
                symbol: CommandID.copyTextFromScreen.sfSymbol,
                recovery: String(localized: "Open System Settings…"))
            if opens { Permissions.openScreenRecordingSettings() }
        }
    }
}
