import Foundation

/// Launch arguments the UI tests pass. Nothing here changes what a normal launch does.
enum AppLaunch {
    static let arguments = ProcessInfo.processInfo.arguments

    /// Each reset launch gets its own temporary library and test preferences.
    /// Neither opening a test nor recreating a view should erase user data.
    static var resetsState: Bool { arguments.contains("--reset-state") }

    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static let documents = storageRoot(reset: resetsState)

    static func storageRoot(reset: Bool) -> URL {
        guard reset else { return .documentsDirectory }
        return FileManager.default.temporaryDirectory.appendingPathComponent("Voxel-\(UUID().uuidString)", isDirectory: true)
    }

    static func preference(_ name: String, reset: Bool = resetsState) -> String {
        reset ? "ui-test." + name : name
    }

    /// A file of the bundled `Fixtures` folder.
    static func fixture(_ name: String) -> URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Fixtures").appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
