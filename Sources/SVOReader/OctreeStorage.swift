import Foundation

/// Immutable bytes with a stable address, either a private allocation or a read-only file mapping.
final class OctreeStorage: @unchecked Sendable {
    let buffer: UnsafeRawBufferPointer
    private let mapped: Bool

    init(copying data: Data) {
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: max(data.count, 1), alignment: 16)
        data.copyBytes(to: memory.bindMemory(to: UInt8.self), count: data.count)
        buffer = UnsafeRawBufferPointer(start: memory.baseAddress, count: data.count)
        mapped = false
    }

    /// Takes ownership of `memory`, which must come from `UnsafeMutableRawBufferPointer.allocate`.
    init(adopting memory: UnsafeMutableRawBufferPointer, count: Int) {
        buffer = UnsafeRawBufferPointer(start: memory.baseAddress, count: count)
        mapped = false
    }

    init(mapping url: URL) throws {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw OctreeError.unreadable(String(cString: strerror(errno))) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw OctreeError.unreadable(String(cString: strerror(errno))) }
        guard status.st_mode & S_IFMT == S_IFREG else { throw OctreeError.unreadable("It is not a regular file.") }
        let count = Int(status.st_size)
        guard count >= 128 else { throw OctreeError.tooSmall(bytes: count) }
        guard let address = mmap(nil, count, PROT_READ, MAP_PRIVATE, descriptor, 0), address != MAP_FAILED else {
            throw OctreeError.unreadable(String(cString: strerror(errno)))
        }
        buffer = UnsafeRawBufferPointer(start: address, count: count)
        mapped = true
    }

    deinit {
        guard let address = buffer.baseAddress else { return }
        if mapped {
            munmap(UnsafeMutableRawPointer(mutating: address), buffer.count)
        } else {
            UnsafeMutableRawPointer(mutating: address).deallocate()
        }
    }

    var count: Int { buffer.count }
    @inline(__always) func byte(_ offset: Int) -> UInt8 { buffer[offset] }
    @inline(__always) func word(_ offset: Int) -> Int {
        Int(UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }
    func scalar(_ offset: Int) -> Float { Float(bitPattern: UInt32(word(offset))) }
}

/// CRC-32/ISO-HDLC as in zlib, the checksum of SVOB version 2.
enum OctreeChecksum {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value >> 1) ^ (0xedb8_8320 & (0 &- (value & 1))) }
        return value
    }

    static func crc32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        var value: UInt32 = 0xffff_ffff
        for byte in bytes { value = table[Int((value ^ UInt32(byte)) & 0xff)] ^ (value >> 8) }
        return ~value
    }
}
