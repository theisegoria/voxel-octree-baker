import Foundation

/// What a command may replace. A bake or an image can be made again from its project. A project can't be.
enum OutputFile {
    enum Kind {
        case octree, image
        fileprivate var magic: Data { Data((self == .octree ? "SVOB" : "P6").utf8) }
        fileprivate var name: String { self == .octree ? "an octree" : "a PPM image" }
    }

    /// Throws before any work if something at `url` must stay. `kind` nil means that only a new path will do. The
    /// contents decide, because a wrong name in a command is just what this is for. An empty file has nothing to lose.
    static func check(_ url: URL, replacing kind: Kind?) throws {
        var link = stat(), file = stat()
        guard lstat(url.path,&link) == 0 else { return }
        guard let kind else { throw StudioError("Choose a new destination. Existing files are preserved.") }
        // A link to nothing.
        guard stat(url.path,&file) == 0 else { return }
        if file.st_mode & S_IFMT == S_IFREG {
            if file.st_size == 0 { return }
            if let handle = try? FileHandle(forReadingFrom:url) {
                defer { try? handle.close() }
                if (try? handle.read(upToCount:kind.magic.count)) == kind.magic { return }
            }
        }
        throw StudioError("Choose a new destination. The existing file is not \(kind.name), so it is preserved.")
    }
}
