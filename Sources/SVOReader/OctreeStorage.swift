import Foundation

/// Immutable bytes with a stable address for the lifetime of the portable reader.
final class OctreeStorage: @unchecked Sendable {
    // Every caller receives a copy of this same Data value. Swift can then detect
    // sharing before mutation. Constructing independent Data wrappers around the
    // same address would allow one of them to edit the reader's bytes in place.
    let sharedData: Data
    private let owner: NSData
    let buffer: UnsafeRawBufferPointer

    init(sharing data: Data) {
        sharedData = data.startIndex == 0 ? data : Data(data)
        // The immutable bridge guarantees a stable address outside withUnsafeBytes.
        owner = sharedData as NSData
        buffer = UnsafeRawBufferPointer(start: owner.bytes, count: owner.length)
    }

    convenience init(copying data: Data) {
        self.init(sharing: data.withUnsafeBytes { Data($0) })
    }

    /// Takes ownership of a completed buffer from UnsafeMutableRawBufferPointer.allocate.
    convenience init(adopting memory: UnsafeMutableRawBufferPointer) {
        self.init(sharing: Data(bytesNoCopy: memory.baseAddress!, count: memory.count,
                                deallocator: .custom { address, _ in address.deallocate() }))
    }

    convenience init(mapping url: URL) throws {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw OctreeError.unreadable(String(cString: strerror(errno))) }
        defer { close(descriptor) }
        var status = stat()
        guard fstat(descriptor, &status) == 0 else { throw OctreeError.unreadable(String(cString: strerror(errno))) }
        guard status.st_mode & S_IFMT == S_IFREG else { throw OctreeError.unreadable("It is not a regular file.") }
        let count = Int(status.st_size)
        guard count >= 128 else { throw OctreeError.tooSmall(bytes: count) }
        // When the reader goes away the last Data value may become uniquely
        // writable. Private pages detach on write, never modifying the source file.
        guard let address = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_PRIVATE, descriptor, 0), address != MAP_FAILED else {
            throw OctreeError.unreadable(String(cString: strerror(errno)))
        }
        self.init(sharing: Data(bytesNoCopy: address, count: count,
                                deallocator: .custom { pointer, length in munmap(pointer, length) }))
    }

    var count: Int { buffer.count }
    @inline(__always) func byte(_ offset: Int) -> UInt8 { buffer[offset] }
    @inline(__always) func word(_ offset: Int) -> Int {
        Int(UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }
    func scalar(_ offset: Int) -> Float { Float(bitPattern: UInt32(word(offset))) }
}
