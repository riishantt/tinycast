import Foundation

nonisolated enum HelperExecutable {
    static let clipboard = directory.appending(path: "ClipboardTextHelper")
    static let fileIndex = directory.appending(path: "FileIndexHelper")

    #if SWIFT_PACKAGE
        private final class BundleToken {}

        // SwiftPM puts the executables next to the test bundle, even when a separate tool runs it.
        private static let directory: URL = {
            let location = Bundle(for: BundleToken.self).bundleURL
            return location.pathExtension == "xctest" ? location.deletingLastPathComponent() : location
        }()
    #else
        private static let directory = Bundle.main.bundleURL.appending(path: "Contents/Helpers")
    #endif
}
