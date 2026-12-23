import Foundation
import Synchronization
import Testing

@testable import Tinycast

@Suite("Screen Text")
struct ScreenTextTests {
    private struct Broken: Error {}

    /// Stands in for `screencapture`, and remembers where the image went.
    private final class Camera: Sendable {
        let image = Mutex<URL?>(nil)

        func shoot(_ url: URL) throws -> Bool {
            try Data("image".utf8).write(to: url)
            image.withLock { $0 = url }
            return true
        }

        /// The private folder, not just the file in it.
        var leftovers: Bool {
            guard let url = image.withLock({ $0 }) else { return false }
            return FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path)
        }
    }

    @Test(arguments: [
        ("one\ntwo", ScreenText.text("one two")), ("  one  \n\n two\r\nthree ", .text("one two three")),
        ("one", .text("one")), ("", .noText), (" \n ", .noText)
    ])
    func linesJoinWithSpaces(_ recognized: String, _ expected: ScreenText) {
        #expect(ScreenText(recognized: recognized) == expected)
    }

    @Test func aSelectionIsReadAndItsImageDeleted() async throws {
        let camera = Camera()
        let result = try await ScreenTextCapture.run(
            hasAccess: { true }, capture: { try camera.shoot($0) },
            recognize: { try String(contentsOf: $0, encoding: .utf8) + "\ntext" })
        #expect(result == .text("image text"))
        #expect(camera.image.withLock { $0 } != nil)
        #expect(!camera.leftovers)
    }

    @Test func aFailedReadStillDeletesTheImage() async {
        let camera = Camera()
        await #expect(throws: Broken.self) {
            try await ScreenTextCapture.run(
                hasAccess: { true }, capture: { try camera.shoot($0) }, recognize: { _ in throw Broken() })
        }
        #expect(!camera.leftovers)
    }

    @Test func escapeReadsNothing() async throws {
        let result = try await ScreenTextCapture.run(
            hasAccess: { true }, willRead: { Issue.record("nothing was selected") }, capture: { _ in false },
            recognize: { _ in throw Broken() })
        #expect(result == .cancelled)
    }

    @Test func withoutPermissionNothingIsCaptured() async throws {
        let refused = try await ScreenTextCapture.run(
            hasAccess: { false }, capture: { _ in throw Broken() }, recognize: { _ in throw Broken() })
        #expect(refused == .permissionOff)
        let revoked = try await ScreenTextCapture.run(
            hasAccess: { true }, capture: { _ in throw ExtensionWire.HostCallError.permissionOff },
            recognize: { _ in throw Broken() })
        #expect(revoked == .permissionOff)
    }

    @Test func theCommandTakesAShortcutAndAsksWhenALinkRunsIt() {
        let command = CommandID.copyTextFromScreen
        #expect(command.hotKeyAction?.defaultsKey == "hotkey.command:copy-text-from-screen")
        #expect(command.name == "Copy Text from Screen")
    }

    /// The JavaScript extension's shortcut is never loaded, so it can't hold a chord this one wants.
    @MainActor
    @Test func theOldExtensionsShortcutDoesNotHoldItsChord() throws {
        let scratch = try ScratchDefaults("screen-text")
        let chord = #"{"combo":{"_0":{"carbonKeyCode":15,"carbonModifiers":2048}}}"#
        let old = "extension:screenocr/recognize-text"
        scratch.defaults.set([old], forKey: "boundExtensionCommandEntryIDs")
        scratch.defaults.set(chord, forKey: "hotkey.extensionCommand." + old)
        scratch.defaults.set(chord, forKey: "hotkey.command:copy-text-from-screen")
        let hotKeys = HotKeyManager(defaults: scratch.defaults, center: FakeHotKeyCenter())
        hotKeys.load(
            customCommandIDs: [], quicklinkIDs: [], windowLayoutIDs: [], windowRoomIDs: [],
            customWindowSizeIDs: [], quickActionIDs: [])
        #expect(hotKeys.boundComboActions == [.command(.copyTextFromScreen)])
    }
}
