import Foundation
import CryptoKit

public struct TerrainDig: Codable, Equatable, Sendable {
    public let x, z, depthCM: Int
    public init(x: Int, z: Int, depthCM: Int) {
        self.x = x
        self.z = z
        self.depthCM = depthCM
    }

    static func parse(_ text: String) throws -> Self {
        let parts = text.split(separator:",",omittingEmptySubsequences:false)
        guard parts.count == 3, let x = Int(parts[0]), let z = Int(parts[1]), let d = Int(parts[2]) else {
            throw StudioError("Use --dig x,z,centimetres with whole numbers.")
        }
        return Self(x:x,z:z,depthCM:d)
    }
}

public extension Project {
    /// Height columns or distance bricks. Both bake on the terrain's own grid.
    var isTerrain: Bool { terrain != nil || volume != nil }
    var terrainCellSizes: [Int] { TerrainColumns.cellSizes.filter { terrainWidth*(100/$0) <= 1024 } }
    var terrainWidth: Int { terrain?.width ?? volume?.width ?? 0 }
    var terrainManifestHash: String? { (terrain?.digest ?? volume?.digest)?.map { String(format:"%02x",$0) }.joined() }
    /// Apply saved cuts at the tick represented by the original snapshot.
    var terrainSnapshotTick: Int {
        guard terrain != nil, let input else { return 0 }
        return TerrainSource.snapshotTick(input)
    }
    func canDig(_ dig: TerrainDig) -> Bool {
        guard let terrain, (terrainDigs?.count ?? 0) < TerrainDigLedger.limit,
              (try? terrain.digIndex(dig)) != nil else { return false }
        return (terrainHeightCM(x: dig.x, z: dig.z) ?? 0) > 0
    }
}

/// The manifest is Project.input. Preserve the original four ground arrays
/// and protection mask in the project so a saved document needs no bookmarks.
struct TerrainSource: Codable, Equatable, Sendable {
    let width: Int
    let minor: Int
    let digest: Data
    let height, bedrock, soil, sediment, protected: Data

    // Old documents contain neither region placement nor transient water.
    var region: TerrainRegion?
    var mapWidth: Int?
    var water: Data?
    var waterChecksum: UInt32?

    private struct Manifest: Decodable {
        let format, layout, byteOrder: String
        let version, width, height: Int
        let versionMinor: Int?
        let spacingMeters, verticalMetersPerUnit: Double
        let water_unit_m, water_step_s: Double?
        let water_bytes: Int?
        let water_crc32: UInt32?
        let water_ticks: Int?
        let scatter: [Layer]?
        struct Layer: Decodable {
            let id: String
            let count: Int
        }
    }
    private static func readManifest(_ data: Data) throws -> Manifest {
        guard data.count <= 1_048_576, let m = try? JSONDecoder().decode(Manifest.self,from:data),
              m.format == "terrain", m.version == 1, (0...2).contains(m.versionMinor ?? 0),
              (2...4097).contains(m.width), m.height == m.width, m.layout == "row-major-zx",
              m.byteOrder == "little", m.spacingMeters == 1, m.verticalMetersPerUnit == 0.01 else {
            throw StudioError("Expected a square terrain 1.0–1.2 bundle, 2–4097 samples per side, with 1 m spacing and little-endian centimetres.")
        }
        let version = m.versionMinor ?? 0
        if version == 1 || m.water_unit_m != nil || m.water_step_s != nil || m.water_bytes != nil || m.water_crc32 != nil || m.water_ticks != nil {
            guard version > 0, m.water_unit_m == 0.001, m.water_step_s == 0.05, m.water_bytes == 2*m.width*m.width,
                  m.water_crc32 != nil, let t = m.water_ticks, (0...120).contains(t) else {
                throw StudioError("Inconsistent terrain water metadata.")
            }
        }
        if version == 2 || m.scatter != nil {
            guard version == 2, let scatter = m.scatter, (1...8).contains(scatter.count),
                  Set(scatter.map(\.id)).count == scatter.count,
                  scatter.allSatisfy({ !$0.id.isEmpty && (0...1_000_000).contains($0.count) }) else {
                throw StudioError("Inconsistent terrain scatter metadata.")
            }
        }
        if let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],
           ["volume","bricks","materialIndex","material_index"].contains(where:{object[$0] != nil}) {
            throw StudioError("Volume bricks and custom terrain material indices are unsupported.")
        }
        return m
    }

    static func snapshotTick(_ manifest: Data) -> Int {
        (try? readManifest(manifest).water_ticks) ?? 0
    }

    private static func checkFolder(_ folder: URL) throws {
        let attrs = try folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard attrs.isDirectory == true, attrs.isSymbolicLink != true, folder.pathExtension.lowercased() == "terrain" else {
            throw StudioError("Choose a .terrain folder containing manifest.json.")
        }
    }

    private static func read(_ folder: URL, _ name: String, size: Int? = nil) throws -> Data {
        let file = folder.appendingPathComponent(name)
        guard let info = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, let count = info.fileSize,
              size.map({ $0 == count }) ?? (count <= 1_048_576) else {
            throw StudioError("Missing, linked or incorrectly sized terrain member: "+name)
        }
        let bytes = try Data(contentsOf:file)
        guard bytes.count == count else { throw StudioError("Terrain changed during import.") }
        return bytes
    }

    /// With `distanceBricks`, a Terrain 1.3 bundle bakes from its signed
    /// samples. Otherwise it keeps the combined mesh import.
    static func importing(_ folder: URL, into project: Project, distanceBricks: Bool = false, region: TerrainRegion? = nil) throws -> Project {
        try checkFolder(folder)
        let fm = FileManager.default
        let hasVolume = fm.fileExists(atPath:folder.appendingPathComponent("volume").path)
        if !hasVolume && !distanceBricks {
            return try TerrainColumnMap(contentsOf: folder).importing(into: project, region: region)
        }
        guard region == nil else { throw StudioError("Choose a height-column terrain for region import. Caves require their complete volume.") }
        let bytes = try read(folder,"manifest.json")
        if distanceBricks {
            guard hasVolume else {
                throw StudioError("This bundle has no distance bricks. Import it without the direct option to use height columns.")
            }
            do { return try VolumeSource.importing(folder,manifest:bytes,into:project) }
            catch { throw StudioError("Cannot read the terrain distance bricks. "+error.localizedDescription) }
        }
        // A height column cannot represent a cave. Import the combined
        // mesh only after validating the accompanying volume and ground.
        do {
            let volume = try StudioLink.VolumeAssets(folder:folder,manifest:bytes)
            guard let scene = volume.files["scene.gltf"] else { throw StudioError("Missing volume mesh.") }
            var next = project
            next["cell"] = min(100,volume.summary.cellM * 100)
            next["scale"] = 1
            next["fit"] = 0
            next.metal = nil
            let base = folder.deletingPathExtension().lastPathComponent
            return try Engine.importing(scene,named:base+".gltf",into:next)
        } catch {
            throw StudioError("Cannot import the combined terrain mesh. "+error.localizedDescription)
        }
    }

    static func loadColumns(_ folder: URL) throws -> (TerrainSource,Data) {
        try checkFolder(folder)
        let fm = FileManager.default
        guard !fm.fileExists(atPath:folder.appendingPathComponent("volume").path) else {
            throw StudioError("Use the combined mesh or distance bricks for a terrain with caves.")
        }
        let bytes = try read(folder,"manifest.json")
        for name in ["material.u8","material.u16","material_index.u16"] {
            if fm.fileExists(atPath:folder.appendingPathComponent(name).path) {
                throw StudioError("Custom terrain material indices are unsupported.")
            }
        }
        let m = try readManifest(bytes)
        let size = m.width*m.width*2
        var water: Data?
        if let expected = m.water_crc32, fm.fileExists(atPath:folder.appendingPathComponent("water_depth.u16").path) {
            let data = try read(folder,"water_depth.u16",size:size)
            guard EditLog.checksum(data) == expected else { throw StudioError("Terrain water checksum mismatch.") }
            water = data
        }
        try Task.checkCancellation()
        let source = try TerrainSource(width:m.width,minor:m.versionMinor ?? 0,digest:Data(SHA256.hash(data:bytes)),
            height:read(folder,"height.u16",size:size),bedrock:read(folder,"bedrock.u16",size:size),
            soil:read(folder,"soil.u16",size:size),sediment:read(folder,"sediment.u16",size:size),
            protected:read(folder,"protected.u8",size:size/2),water:water,waterChecksum:water == nil ? nil : m.water_crc32)
        return (source,bytes)
    }

    func value(_ data: Data, _ index: Int) -> Int {
        Int(data[2*index]) | Int(data[2*index+1]) << 8
    }

    func validate(_ project: Project) throws {
        guard let input = project.input, let name = project.inputName, name.lowercased().hasSuffix(".terrain"),
              project.solid != true, project.metal != true, (project.edits ?? []).isEmpty,
              project["scale"] == 1, project["fit"] == 0 else {
            throw StudioError("Terrain uses its own grid. Use --dig instead of solid or mesh options.")
        }
        let m = try Self.readManifest(input)
        let validPlacement: Bool
        if let region {
            validPlacement = region.fits(in: m.width) && region.width == width && width < m.width && mapWidth == m.width
        } else {
            validPlacement = width == m.width && width <= 1024 && mapWidth == nil
        }
        guard validPlacement, minor == (m.versionMinor ?? 0), digest == Data(SHA256.hash(data:input)),
              [height,bedrock,soil,sediment].allSatisfy({ $0.count == width*width*2 }),
              protected.count == width*width else {
            throw StudioError("Terrain dimensions, manifest hash or array sizes are inconsistent.")
        }
        if let water {
            guard let checksum = waterChecksum, m.water_crc32 != nil, water.count == width*width*2,
                  EditLog.checksum(water) == checksum, region != nil || checksum == m.water_crc32 else {
                throw StudioError("The embedded terrain water snapshot is inconsistent.")
            }
        } else if waterChecksum != nil {
            throw StudioError("The terrain water snapshot is missing.")
        }
        for i in 0..<(width*width) {
            if i%8192 == 0 { try Task.checkCancellation() }
            guard value(height,i) == value(bedrock,i)+value(soil,i)+value(sediment,i),
                  protected[i] == 0 || protected[i] == 255 else {
                throw StudioError("Invalid terrain strata or protection at sample \(i).")
            }
        }
        try validateDigs(project.terrainDigs ?? [])
    }

    func validateDigs(_ digs: [TerrainDig]) throws {
        guard digs.count <= TerrainDigLedger.limit else { throw StudioError("Use up to 512 terrain digs.") }
        for dig in digs { _ = try digIndex(dig) }
    }

    func digIndex(_ dig: TerrainDig) throws -> Int {
        guard let index = bounds.index(x: dig.x,z: dig.z),
              (1...65535).contains(dig.depthCM) else {
            throw StudioError("Dig coordinates must be inside the terrain and depth must be 1–65535 cm.")
        }
        guard protected[index] == 0 else { throw StudioError("Cannot dig a protected terrain sample.") }
        return index
    }
}

public extension Engine {
    /// True for a bundle folder that carries Terrain 1.3 volume members.
    static func offersDistanceBricks(_ url: URL) -> Bool {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        return url.pathExtension.lowercased() == "terrain" &&
            FileManager.default.fileExists(atPath:url.appendingPathComponent("volume/bricks.json").path)
    }

    static func importing(_ url: URL, into project: Project, distanceBricks: Bool = false, region: TerrainRegion? = nil) throws -> Project {
        if url.pathExtension.lowercased() == "terrain" {
            return try TerrainSource.importing(url,into:project,distanceBricks:distanceBricks,region:region)
        }
        guard region == nil else { throw StudioError("Region import requires a .terrain bundle.") }
        guard !distanceBricks else { throw StudioError("Distance bricks come from a Terrain 1.3 .terrain bundle.") }
        if try url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true {
            throw StudioError("Select a .terrain bundle, OBJ, glTF or SVO file.")
        }
        return try importing(Data(contentsOf:url),named:url.lastPathComponent,into:project)
    }
}
