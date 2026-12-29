import Foundation

/// The app creates its default library before hosted tests can supply their own.
/// Decide where to read and write once, before either scene is constructed.
enum AppLaunch {
    static let arguments = ProcessInfo.processInfo.arguments
    static let session = Session(arguments: arguments, environment: ProcessInfo.processInfo.environment)

    struct Session: Sendable {
        let documents: URL
        let isolated: Bool
        private let preferencePrefix: String

        init(arguments: [String], environment: [String: String]) {
            let hosted = environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
            let names = arguments.indices.filter {
                arguments[$0] == "--replay-session" || arguments[$0].hasPrefix("--replay-session=")
            }
            let reset = arguments.contains("--reset-state")
            let replay = arguments.contains { $0 == "--replay" || $0 == "--replay-speed" || $0.hasPrefix("--replay-speed=") }
            isolated = hosted || reset || replay || !names.isEmpty
            guard isolated else {
                documents = .documentsDirectory
                preferencePrefix = ""
                return
            }

            // A UUID can resume a disposable library across two test launches.
            // A reset or malformed session always gets a fresh one. Never use
            // argument text as a path or let a bad ID select live storage.
            var id = UUID()
            if !reset, names.count == 1, let index = names.first, arguments[index] == "--replay-session",
               arguments.indices.contains(index + 1), let requested = UUID(uuidString: arguments[index + 1]) {
                id = requested
            }
            documents = FileManager.default.temporaryDirectory.appendingPathComponent("Voxel-\(id.uuidString)", isDirectory: true)
            preferencePrefix = "ui-test.\(id.uuidString)."
        }

        func preference(_ name: String) -> String { preferencePrefix + name }
    }

    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    static let documents = session.documents
    static func preference(_ name: String) -> String { session.preference(name) }

    /// A file of the bundled `Fixtures` folder.
    static func fixture(_ name: String) -> URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Fixtures").appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
