import Darwin
import Foundation
import zlib

/// A log is anchored to the exact unedited SVOB snapshot of a solid recipe.
/// No mutable flags, counts or offsets are stored in the header.
struct EditLog: Sendable {
    static let headerSize = 24, recordSize = 56, limit = 128
    static let maxBytes = headerSize + limit * 2 * recordSize
    /// Version 2 adds brick brushes. Each takes one operation record and 32
    /// sample records. A log without a brush is always written as version 1.
    static let brickRecords = BrickBrush.byteCount / 32
    static let maxBrickBytes = headerSize + limit * (1 + brickRecords) * recordSize

    let version: Int
    let targetCRC: UInt32
    let targetBytes: UInt64
    let edits: [VolumeEdit]
    let bytes: Data

    static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(zlib.crc32_z(0,$0.bindMemory(to:UInt8.self).baseAddress,$0.count)) }
    }

    private static func operationID(_ op: VolumeEdit.Operation) -> UInt16 {
        switch op {
        case .cut: 1
        case .add: 2
        case .paint: 3
        case .cutBox: 4
        case .addBox: 5
        case .paintBox: 6
        case .cutCapsule: 7
        case .addCapsule: 8
        case .paintCapsule: 9
        case .roughness: 10
        case .roughnessBox: 11
        case .roughnessCapsule: 12
        case .cutBrick: 14
        case .addBrick: 15
        }
    }
    private static func materialID(_ material: VolumeEdit.Material?) -> UInt16 {
        switch material {
        case nil: 0
        case .amber: 1
        case .slate: 2
        case .chalk: 3
        }
    }

    private static func unedited(_ source: Project) throws -> Project {
        guard source.solid == true, !source.isOctree, !source.isTerrain else {
            throw StudioError("Use a solid mesh .svoproject. Baked .svo files are read-only and terrain uses digs.")
        }
        var base = source
        base.edits = nil
        return base
    }

    /// Encoding is canonical. An absent material and the legacy amber default
    /// produce identical records. Positive and negative zero keep their bits.
    init(project: Project) throws {
        let base = try Self.unedited(project)
        let edits = project.edits ?? []
        try VolumeEdit.validate(edits)
        guard !edits.isEmpty else { throw StudioError("Apply an edit before saving an edit log.") }
        let snapshot = try Engine.baked(base).bytes
        try self.init(project:project,targetCRC:Self.checksum(snapshot),targetBytes:UInt64(snapshot.count))
    }

    /// Reuse an already verified immutable base when appending.
    private init(project: Project, targetCRC: UInt32, targetBytes: UInt64) throws {
        let edits = project.edits ?? []
        try Task.checkCancellation()
        // Never publish operations that cannot produce a valid occupied tree.
        _ = try Engine.grid(project,preview:false)
        var data = Data("SVOE".utf8)
        data.putLE(UInt32(edits.contains(where:{ $0.operation.isBrick }) ? 2 : 1))
        data.putLE(targetCRC)
        data.putLE(targetBytes)
        var previous = Self.checksum(data)
        data.putLE(previous)
        func appendRecord(_ operation: UInt16, _ payload: UInt16, _ words: [UInt64]) {
            var record = Data()
            record.putLE(UInt64((data.count-Self.headerSize)/Self.recordSize+1))
            record.putLE(operation)
            record.putLE(payload)
            record.putLE(targetCRC)
            for word in words { record.putLE(word) }
            record.putLE(previous)
            previous = Self.checksum(record)
            record.putLE(previous)
            data.append(record)
        }
        for edit in edits {
            let payload = edit.roughness.map { UInt16($0) } ?? Self.materialID(edit.effectiveMaterial)
            func words(_ point: SIMD3<Double>) -> [UInt64] { [point.x,point.y,point.z,edit.radius].map(\.bitPattern) }
            appendRecord(Self.operationID(edit.operation),payload,words(edit.center))
            if let end = edit.end { appendRecord(13,0,words(end)) }
            if let brick = edit.brick.map({ Data($0) }) {
                for part in 0..<Self.brickRecords {
                    appendRecord(16,UInt16(part),(0..<4).map { brick.getLE(part*32+$0*8,UInt64.self) })
                }
            }
        }
        try self.init(data)
    }

    init(_ raw: Data) throws {
        let size = raw.count-Self.headerSize
        let tooLong = StudioError("An SVOE log must contain 1–128 complete records.")
        guard size >= Self.recordSize, raw.count <= Self.maxBrickBytes, size.isMultiple(of:Self.recordSize) else { throw tooLong }
        // Normalise sliced Data so all offsets below are relative to zero.
        let data = Data(raw)
        let version = Int(data.getLE(4,UInt32.self))
        guard data.starts(with:"SVOE".utf8), version == 1 || version == 2,
              data.getLE(20,UInt32.self) == Self.checksum(data.prefix(20)) else {
            throw StudioError("Invalid SVOE header, version or checksum.")
        }
        guard version == 2 || raw.count <= Self.maxBytes else { throw tooLong }
        let crc = data.getLE(8,UInt32.self)
        let length = data.getLE(12,UInt64.self)
        guard (168...UInt64(UInt32.max)).contains(length), length.isMultiple(of:8) else {
            throw StudioError("Invalid SVOE base size.")
        }
        var previous = data.getLE(20,UInt32.self), edits = [VolumeEdit]()
        var pending: (VolumeEdit.Operation,SIMD3<Double>,Double,UInt16)?
        var stamp: (VolumeEdit.Operation,SIMD3<Double>,Double,UInt16,Data)?
        for index in 0..<(size/Self.recordSize) {
            let pos = Self.headerSize + index*Self.recordSize
            guard data.getLE(pos,UInt64.self) == UInt64(index+1) else {
                throw StudioError("Missing or reordered SVOE record at sequence \(index+1).")
            }
            guard data.getLE(pos+12,UInt32.self) == crc, data.getLE(pos+48,UInt32.self) == previous,
                  data.getLE(pos+52,UInt32.self) == Self.checksum(data[pos..<(pos+52)]) else {
                throw StudioError("Wrong target or invalid SVOE checksum at sequence \(index+1).")
            }
            let opID = data.getLE(pos+8,UInt16.self), materialID = data.getLE(pos+10,UInt16.self)
            previous = data.getLE(pos+52,UInt32.self)
            func number(_ at: Int) -> Double { Double(bitPattern:data.getLE(pos+at,UInt64.self)) }
            let position = SIMD3(number(16),number(24),number(32))
            var radius = number(40)
            let op: VolumeEdit.Operation, center: SIMD3<Double>, end: SIMD3<Double>?, payload: UInt16
            var brick: Data?
            if let (first,middle,extent,firstPayload,samples) = stamp {
                // Sample records count up from zero in the payload field.
                guard opID == 16, Int(materialID) == samples.count/32 else {
                    throw StudioError("Missing or reordered SVOE brick samples.")
                }
                let filled = samples+data[(pos+16)..<(pos+48)]
                if filled.count < BrickBrush.byteCount {
                    stamp = (first,middle,extent,firstPayload,filled)
                    continue
                }
                (op,center,end,payload,brick,radius) = (first,middle,nil,firstPayload,filled,extent)
                stamp = nil
            } else if let (first,start,expectedRadius,firstPayload) = pending {
                guard opID == 13, materialID == 0, expectedRadius.bitPattern == radius.bitPattern else {
                    throw StudioError("Missing or inconsistent SVOE capsule endpoint.")
                }
                (op,center,end,payload) = (first,start,position,firstPayload)
                pending = nil
            } else {
                guard let kind = VolumeEdit.Operation.allCases.first(where:{ Self.operationID($0) == opID }),
                      version == 2 || !kind.isBrick else {
                    throw StudioError("Unknown SVOE edit operation or unexpected capsule endpoint.")
                }
                if kind.isBrick {
                    stamp = (kind,position,radius,materialID,Data())
                    continue
                }
                if kind.isCapsule {
                    pending = (kind,position,radius,materialID)
                    continue
                }
                (op,center,end,payload) = (kind,position,nil,materialID)
            }
            let material = VolumeEdit.Material.allCases.first { Self.materialID($0) == payload }
            let edit = VolumeEdit(operation:op,center:center,radius:radius,
                                  material:op.isRoughness || material == .amber ? nil : material,
                                  end:end,roughness:op.isRoughness ? UInt8(exactly:payload) : nil,brick:brick)
            guard op.isRoughness ? edit.roughness != nil : payload == Self.materialID(edit.effectiveMaterial) else {
                throw StudioError("Invalid SVOE attribute for \(op.rawValue).")
            }
            edits.append(edit)
        }
        guard pending == nil else { throw StudioError("Incomplete SVOE capsule. Restore its endpoint before replay.") }
        guard stamp == nil else { throw StudioError("Incomplete SVOE brick. Restore its 32 sample records before replay.") }
        // One encoding per log: version 2 exists only to carry a brush.
        guard version == 1 || edits.contains(where:{ $0.operation.isBrick }) else {
            throw StudioError("An SVOE version 2 log must contain a brick brush.")
        }
        try VolumeEdit.validate(edits)
        self.version = version
        self.edits = edits
        targetCRC = crc
        targetBytes = length
        bytes = data
    }

    func checkedProject(_ source: Project, expected: Int? = nil) throws -> Project {
        if let expected, expected != edits.count { throw StudioError("Expected \(expected) edits, found \(edits.count).") }
        var project = try Self.unedited(source)
        let existing = source.edits ?? []
        guard existing.count <= edits.count, zip(existing,edits).allSatisfy({ a,b in
            a.operation == b.operation && a.center == b.center && a.radius == b.radius &&
            a.effectiveMaterial == b.effectiveMaterial && a.end == b.end && a.roughness == b.roughness &&
            a.brick == b.brick
        }) else {
            throw StudioError("The source contains conflicting edits. Use the original solid recipe.")
        }
        try checkBase(Engine.baked(project).bytes)
        project.edits = edits
        return project
    }

    func checkBase(_ snapshot: Data) throws {
        guard UInt64(snapshot.count) == targetBytes, Self.checksum(snapshot) == targetCRC else {
            throw StudioError("Wrong SVOE base. Use the original mesh, scale and solid bake settings.")
        }
    }

    /// Publish complete new artifacts only. RENAME_EXCL never replaces an
    /// existing path, even if another writer raced us during the bake.
    static func publish(_ data: Data, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".svoe-"+UUID().uuidString)
        try data.write(to:temporary,options:.withoutOverwriting)
        defer { try? FileManager.default.removeItem(at:temporary) }
        try Task.checkCancellation()
        guard renamex_np(temporary.path,url.path,UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw StudioError("Choose a new destination. Existing files are preserved.") }
            throw StudioError("Cannot publish the new file. Choose a writable local folder.")
        }
    }

    private static func locked<T>(_ url: URL, append: Bool, body: (Int32, EditLog) throws -> T) throws -> T {
        guard url.pathExtension.lowercased() == "svoedits" else { throw StudioError("Choose a .svoedits file.") }
        let flags = append ? O_RDWR|O_APPEND : O_RDONLY
        let fd = open(url.path,flags|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd >= 0 else { throw StudioError("Cannot open the edit log. Select a regular file.") }
        defer { close(fd) }
        var info = stat()
        guard flock(fd,append ? LOCK_EX : LOCK_SH) == 0,
              fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
              !append || info.st_nlink == 1, info.st_size >= 0, info.st_size <= maxBrickBytes else {
            throw StudioError("Invalid or oversized edit log. Append requires a regular file without additional hard links.")
        }
        var bytes = Data(count:Int(info.st_size))
        try bytes.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = pread(fd,raw.baseAddress!.advanced(by:offset),raw.count-offset,off_t(offset))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw StudioError("Cannot read the complete edit log.") }
                offset += n
            }
        }
        return try body(fd,Self(bytes))
    }

    static func read(_ url: URL) throws -> Self {
        try locked(url,append:false) { _,log in log }
    }

    static func append(_ additions: [VolumeEdit], to url: URL, source: Project, expected: Int?) throws -> Int {
        guard !additions.isEmpty else { throw StudioError("Specify at least one --edit to append.") }
        return try locked(url,append:true) { fd,log in
            // The version is part of the checksummed header, so a version 1
            // log can never become version 2 in place.
            guard log.version == 2 || !additions.contains(where:{ $0.operation.isBrick }) else {
                throw StudioError("A version 1 edit log cannot take brick brushes. Save a new log with edit-log.")
            }
            var project = try log.checkedProject(source,expected:expected)
            project.edits = log.edits + additions
            try VolumeEdit.validate(project.edits ?? [])
            let updated = try Self(project:project,targetCRC:log.targetCRC,targetBytes:log.targetBytes)
            guard updated.bytes.starts(with:log.bytes) else { throw StudioError("The edit log prefix changed.") }
            try Task.checkCancellation()
            // O_APPEND and the exclusive file lock preserve the exact existing
            // bytes. A torn tail cannot pass the record-length and CRC checks.
            try updated.bytes.withUnsafeBytes { raw in
                var offset = log.bytes.count
                while offset < raw.count {
                    let n = Darwin.write(fd,raw.baseAddress!.advanced(by:offset),raw.count-offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw StudioError("Could not finish appending the edit log. Verify it before reuse.") }
                    offset += n
                }
            }
            guard fsync(fd) == 0 else { throw StudioError("Cannot sync the edit log. Check its count before retrying.") }
            return updated.edits.count
        }
    }
}

private extension Data {
    mutating func putLE<T: FixedWidthInteger>(_ number: T) {
        Swift.withUnsafeBytes(of:number.littleEndian) { append(contentsOf:$0) }
    }
    func getLE<T: FixedWidthInteger>(_ offset: Int, _ type: T.Type) -> T {
        withUnsafeBytes { T(littleEndian:$0.loadUnaligned(fromByteOffset:offset,as:T.self)) }
    }
}

extension Engine {
    /// Structural validation alone cannot bind a log to a particular scene.
    public static func validateEditLog(_ data: Data) throws -> Int {
        try EditLog(data).edits.count
    }

    /// A host can match the exact original snapshot without loading a recipe.
    /// The immutable SVOB v1 bytes are never used as an editable source.
    public static func validateEditLog(_ data: Data, against snapshot: Data, expectedCount: Int? = nil) throws -> Int {
        let log = try EditLog(data)
        if let expectedCount, log.edits.count != expectedCount {
            throw StudioError("Unexpected SVOE record count.")
        }
        try log.checkBase(snapshot)
        _ = try Octree(data:Data(snapshot))
        return log.edits.count
    }

    public static func exportEditLog(_ project: Project, to url: URL) throws {
        guard url.pathExtension.lowercased() == "svoedits" else { throw StudioError("Save to a .svoedits file.") }
        let log = try EditLog(project:project)
        try Task.checkCancellation()
        try EditLog.publish(log.bytes,to:url)
    }

    /// Read and check a 1,024-byte brick brush for an add-brick or cut-brick edit.
    public static func brickBrush(contentsOf url: URL) throws -> Data {
        try BrickBrush.read(url)
    }

    public static func replayEditLog(_ url: URL, onto source: Project, expected: Int? = nil) throws -> Project {
        let project = try EditLog.read(url).checkedProject(source,expected:expected)
        _ = try grid(project,preview:false)
        return project
    }
}
