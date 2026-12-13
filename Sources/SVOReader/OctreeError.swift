import Foundation

/// Why an `.svo` file was refused. Each case names the first problem the validator met.
public enum OctreeError: Error, Equatable, Sendable {
    /// The file could not be read at all.
    case unreadable(String)
    /// Fewer bytes than the fixed header.
    case tooSmall(bytes: Int)
    /// The first four bytes are not ASCII `SVOB`.
    case notAnOctree
    /// A version other than 1 or 2.
    case unsupportedVersion(Int)
    /// A header field holds a value the format does not allow.
    case header(String)
    /// The header describes a different byte count than the file holds.
    case sizeMismatch(expected: UInt64, actual: UInt64)
    /// The chunk directory is inconsistent.
    case directory(String)
    /// A CRC-32 of a version 2 stream does not match.
    case checksum(String)
    /// The node tree is inconsistent.
    case structure(String)
    /// The portable reader in `Runtime/svo.hpp` refused bytes that passed the checks above.
    case runtimeReader(String)
}

extension OctreeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .unreadable(let reason): "The file could not be read. \(reason)"
        case .tooSmall(let bytes): "The file is too small to be an octree (\(bytes) bytes)."
        case .notAnOctree: "This is not a baked octree. The file does not start with SVOB."
        case .unsupportedVersion(let version): "SVOB version \(version) is not supported. This viewer reads versions 1 and 2."
        case .header(let detail): "The octree header is damaged: \(detail)."
        case .sizeMismatch(let expected, let actual):
            "The file is incomplete or has extra bytes. Its header describes \(expected) bytes and the file holds \(actual)."
        case .directory(let detail): "The octree chunk directory is damaged: \(detail)."
        case .checksum(let detail): "The octree failed a checksum: \(detail)."
        case .structure(let detail): "The octree nodes are damaged: \(detail)."
        case .runtimeReader(let detail): "The runtime reader refused the octree: \(detail)."
        }
    }
}
