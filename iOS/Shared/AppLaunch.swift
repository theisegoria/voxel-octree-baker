import Foundation

/// Launch arguments the UI tests pass. Nothing here changes what a normal launch does.
enum AppLaunch {
    static let arguments = ProcessInfo.processInfo.arguments

    /// Start with no stored files and the first-run note unseen.
    static var resetsState: Bool { arguments.contains("--reset-state") }

    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// The app's Documents folder, or a folder in the temporary directory when Documents cannot be found.
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    /// A file of the bundled `Fixtures` folder.
    static func fixture(_ name: String) -> URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Fixtures").appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
