import CoreGraphics
import Foundation

/// macOS's own area selection, read by the clipboard's text helper so Vision stays out of the app.
nonisolated enum ScreenTextCapture {
    /// The image lives in a private folder that goes with this call, however it ends.
    @concurrent static func run(
        hasAccess: @Sendable () -> Bool = {
            CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
        },
        willRead: @Sendable () async -> Void = {},
        capture: @Sendable (URL) async throws -> Bool = ExtensionImageOperations.captureSelection,
        recognize: @Sendable (URL) async throws -> String = {
            try await ClipboardTextWorker.extract(
                at: $0, isPDF: false, executable: HelperExecutable.clipboard, timeout: .seconds(180),
                quality: .userInitiated)
        }
    ) async throws -> ScreenText {
        guard hasAccess() else { return .permissionOff }
        let folder = try ExtensionImageOperations.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appending(path: "selection.png")
        do {
            guard try await capture(image) else { return .cancelled }
        } catch ExtensionWire.HostCallError.permissionOff {
            return .permissionOff
        }
        await willRead()
        return ScreenText(recognized: try await recognize(image))
    }
}
