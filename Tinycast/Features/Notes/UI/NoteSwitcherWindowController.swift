import AppKit
import SwiftUI

/// A child window of the note panel, so it tracks its host's every move and can still outgrow it.
@MainActor
final class NoteSwitcherWindowController: NSObject, NSWindowDelegate {
    private enum DefaultsKey {
        static let size = "NoteSwitcherSize"
        static let offset = "NoteSwitcherOffset"
    }

    private unowned let coordinator: NotesCoordinator
    private var panel: NotesPanel?
    private var height = Theme.Size.noteSwitcher.height
    /// Set once the user resizes it; from then on the list no longer fits its height to the rows.
    private var userSize: CGSize?
    /// How far the user dragged it from its anchor under the host's title bar.
    private var userOffset: CGVector?
    private var anchoring = false

    init(coordinator: NotesCoordinator) {
        self.coordinator = coordinator
        let defaults = UserDefaults.standard
        if let size = defaults.string(forKey: DefaultsKey.size) {
            userSize = NSSizeFromString(size)
        }
        if let offset = defaults.string(forKey: DefaultsKey.offset) {
            let point = NSPointFromString(offset)
            userOffset = CGVector(dx: point.x, dy: point.y)
        }
    }

    func show(under host: NSWindow) {
        let panel = ensurePanel()
        anchor(panel, under: host)
        if panel.parent !== host {
            panel.parent?.removeChildWindow(panel)
            host.addChildWindow(panel, ordered: .above)
        }
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
    }

    func hide() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    /// Closes like a popover; focus stays where the click landed.
    func windowDidResignKey(_ notification: Notification) {
        guard coordinator.isSwitcherPresented else { return }
        coordinator.closeSwitcher(focusEditor: false)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let panel else { return }
        userSize = panel.frame.size
        UserDefaults.standard.set(NSStringFromSize(panel.frame.size), forKey: DefaultsKey.size)
        recordOffset()
    }

    // MARK: - Private

    private func ensurePanel() -> NotesPanel {
        if let panel { return panel }
        let root = NoteSwitcherView(
            onContentHeight: { [weak self] in self?.resize(toContentHeight: $0) },
            onDragEnded: { [weak self] in self?.recordOffset() }
        )
        .environment(coordinator)
        .motionScope()
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        let panel = NotesPanel(
            content: hosting,
            size: Theme.Size.noteSwitcher,
            styleMask: [.borderless, .resizable],
            acceptsMain: false)
        panel.minSize = Theme.Size.noteSwitcherMin
        panel.delegate = self
        let dismiss: () -> Void = { [weak coordinator] in coordinator?.closeSwitcher() }
        panel.onEscape = dismiss
        panel.onDeleteChord = { [weak coordinator] in coordinator?.handleDeleteShortcut() ?? false }
        // The note window is not key while this is up, so its dismissal chords have to work here.
        var chords: [String: () -> Void] = [
            "n": { [weak coordinator] in coordinator?.createNote() },
            "w": dismiss,
            "p": dismiss
        ]
        for (index, digit) in FavoriteSlots.digits.enumerated() {
            chords[String(digit)] = { [weak coordinator] in
                guard let coordinator, coordinator.visibleNotes.indices.contains(index) else { return }
                coordinator.activateSwitcherNote(coordinator.visibleNotes[index].id)
            }
        }
        panel.commandChords = chords
        self.panel = panel
        return panel
    }

    private func anchoredOrigin(for size: CGSize, under host: NSRect) -> CGPoint {
        CGPoint(
            x: host.midX - size.width / 2,
            y: host.maxY - Theme.Size.noteTitlebar - Theme.Size.noteSwitcherDrop - size.height)
    }

    private func anchor(_ panel: NotesPanel, under host: NSWindow) {
        let size = userSize ?? CGSize(width: Theme.Size.noteSwitcher.width, height: height)
        var origin = anchoredOrigin(for: size, under: host.frame)
        if let userOffset {
            origin.x += userOffset.dx
            origin.y += userOffset.dy
        }
        anchoring = true
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        anchoring = false
    }

    private func recordOffset() {
        guard !anchoring, let panel, let host = panel.parent else { return }
        let anchored = anchoredOrigin(for: panel.frame.size, under: host.frame)
        let offset = CGVector(
            dx: panel.frame.minX - anchored.x, dy: panel.frame.minY - anchored.y)
        userOffset = offset
        UserDefaults.standard.set(
            NSStringFromPoint(CGPoint(x: offset.dx, y: offset.dy)), forKey: DefaultsKey.offset)
    }

    private func resize(toContentHeight content: CGFloat) {
        guard userSize == nil else { return }
        let fitted = min(Theme.Size.noteSwitcher.height, Theme.Size.noteSearchHeight + content)
        guard abs(fitted - height) > 0.5 else { return }
        height = fitted
        guard let panel, let host = panel.parent else { return }
        anchor(panel, under: host)
        panel.invalidateShadow()
    }
}
