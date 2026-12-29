import Foundation

/// A square of one-metre columns, in the source bundle's coordinates.
public struct TerrainRegion: Sendable, Equatable, Codable {
    public let x, z, width: Int

    public init(x: Int, z: Int, width: Int) {
        self.x = x
        self.z = z
        self.width = width
    }

    static func parse(_ text: String) throws -> Self {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 3, let x = Int(parts[0]), let z = Int(parts[1]), let width = Int(parts[2])
        else { throw StudioError("Use --region x,z,width with integer sample coordinates.") }
        return Self(x: x, z: z, width: width)
    }

    public func fits(in side: Int) -> Bool {
        (1...1024).contains(width) && width <= side && x >= 0 && z >= 0 &&
            x <= side - width && z <= side - width
    }

    public var cellSizesCM: [Int] {
        guard (1...1024).contains(width) else { return [] }
        return TerrainColumns.cellSizes.filter { width * (100/$0) <= 1024 }
    }

    func index(x: Int, z: Int) -> Int? {
        guard x >= self.x, z >= self.z, x < self.x + width, z < self.z + width else { return nil }
        return (z - self.z) * width + (x - self.x)
    }
}

public extension Project {
    var terrainRegion: TerrainRegion? { terrain?.region }
    var terrainMapWidth: Int { terrain?.mapWidth ?? terrainWidth }

    /// The original snapshot. Use terrainRemainingWaterMM for post-dig water.
    func terrainWaterMM(x: Int, z: Int) -> Int? {
        guard let source = terrain, let water = source.water,
              let i = source.bounds.index(x: x, z: z) else { return nil }
        return source.value(water, i)
    }

    func terrainHeightCM(x: Int, z: Int) -> Int? {
        guard let source = terrain, let i = source.bounds.index(x: x, z: z) else { return nil }
        let original = source.value(source.height, i)
        let removed = (terrainDigs ?? []).reduce(0) { $0 + ($1.x == x && $1.z == z ? $1.depthCM : 0) }
        return max(0, original - removed)
    }
}

/// Keeps the exact arrays selected in the picker. A subsequent re-export in
/// Terrain Studio cannot silently change the map between preview and import.
public struct TerrainColumnMap: Sendable {
    let source: TerrainSource
    let manifest: Data
    public let name: String
    public var width: Int { source.width }
    public var hasWater: Bool { source.water != nil }

    public init(contentsOf folder: URL) throws {
        let snapshot = try TerrainSource.loadColumns(folder)
        source = snapshot.0
        manifest = snapshot.1
        name = folder.lastPathComponent
    }

    public func importing(into project: Project, region requested: TerrainRegion? = nil) throws -> Project {
        let region = requested ?? source.bounds
        guard region.fits(in: width) else {
            throw StudioError("Choose a square of 1–1024 samples inside the source map with --region x,z,width.")
        }
        let selection = try source.selecting(region)
        var result = project
        result.setMorphPose(nil)
        result.solid = nil
        result.metal = nil
        result.edits = nil
        result.terrainDigs = nil
        result.volume = nil
        result["cell"] = 100
        result["scale"] = 1
        result["fit"] = 0
        result.inputName = name
        result.input = manifest
        result.name = (name as NSString).deletingPathExtension
        result.terrain = selection
        try selection.validate(result)
        return result
    }

    public struct Estimate: Sendable {
        public let region: TerrainRegion
        public let cellCM, minimumCM, maximumCM, protectedColumns, occupiedCells: Int
        public let initialWaterLitres: Int?

        public var needsPartitioning: Bool { occupiedCells > TerrainColumns.singlePassLimit }
        public var exceedsHeightLimit: Bool { TerrainColumns.quantise(maximumCM,edge:cellCM) > 1024 }
        // Every eight leaves require at least one additional eight-byte node.
        public var exceedsFileLimit: Bool { occupiedCells * 9 >= Int(UInt32.max) }
        public var canImport: Bool { occupiedCells > 0 && !exceedsFileLimit && !exceedsHeightLimit }
    }

    /// Exact initial leaf count at the chosen resolution. The estimate is separate from
    /// full encoding, so moving the selector never allocates the octree.
    public func estimate(_ region: TerrainRegion, cellCM: Int = 100) throws -> Estimate {
        guard region.fits(in: width) else { throw StudioError("Select a square inside the source map.") }
        guard region.cellSizesCM.contains(cellCM) else { throw StudioError("Choose a cell size that fits this region.") }
        let sub = 100/cellCM
        var lo = 65535, hi = 0, protectedCount = 0, cells = 0, litres = 0
        for z in region.z..<(region.z + region.width) {
            try Task.checkCancellation()
            for x in region.x..<(region.x + region.width) {
                let index = z * width + x
                let h = source.value(source.height,index)
                lo = min(lo,h)
                hi = max(hi,h)
                if source.protected[index] != 0 { protectedCount += 1 }
                cells += TerrainColumns.quantise(h,edge:cellCM)*sub*sub
                if let water = source.water { litres += source.value(water,index) }
            }
        }
        return Estimate(region:region, cellCM:cellCM, minimumCM:lo, maximumCM:hi, protectedColumns:protectedCount,
                        occupiedCells:cells, initialWaterLitres:hasWater ? litres : nil)
    }

    /// Relief with X to the right and Z down. Use translucent blue for
    /// shallow water so that a film of rain still shows the ground below.
    /// Sampling is for the picker only. A bake copies the exact raster bytes.
    public func overviewRGBA(side: Int) throws -> Data {
        try source.overviewRGBA(side: side)
    }
}

extension TerrainSource {
    func overviewRGBA(side: Int, lowered: [Int: Int] = [:], markProtected: Bool = false) throws -> Data {
        guard (1...1024).contains(side) else { throw StudioError("Choose a preview size up to 1024 pixels.") }
        let n = width
        func elevation(_ i: Int) -> Int {
            value(height, i) - (lowered.isEmpty ? 0 : lowered[i] ?? 0)
        }
        var low = 65535, high = 0
        for z in 0..<n {
            if z.isMultiple(of: 64) { try Task.checkCancellation() }
            for x in 0..<n {
                let h = elevation(z*n+x)
                low = min(low,h)
                high = max(high,h)
            }
        }
        var pixels = Data(capacity: side*side*4)
        let span = max(1,high-low)
        for v in 0..<side {
            try Task.checkCancellation()
            let z = min(n-1,(2*v+1)*n/(2*side))
            for u in 0..<side {
                let x = min(n-1,(2*u+1)*n/(2*side))
                let i = z*n+x, h = elevation(i)
                if markProtected && protected[i] != 0 {
                    pixels.append(contentsOf:[155,99,173,255])
                    continue
                }
                let depth = water.map { lowered[i] == nil ? value($0,i) : 0 } ?? 0
                // Use the source gradient even on a downsampled map. A
                // north-west light makes ridges readable in the shaded margin.
                let west = elevation(i-(x > 0 ? 1:0))
                let east = elevation(i+(x+1 < n ? 1:0))
                let north = elevation(i-(z > 0 ? n:0))
                let south = elevation(i+(z+1 < n ? n:0))
                let dx = Double(east-west)/100, dz = Double(south-north)/100
                let light = (0.71 + dx*0.5 + dz*0.5) / sqrt(1+dx*dx+dz*dz)
                let shade = Int(80 * (light - 0.54))
                let t = (h-low)*200/span
                let stone = max(0,t-128)
                let mix = min(225,depth*2)
                func colour(_ land: Int, _ water: Int) -> UInt8 {
                    UInt8(clamping: ((land+shade)*(255-mix) + water*mix)/255)
                }
                pixels.append(colour(33+t,19))
                pixels.append(colour(83+3*t/5+stone/3,146))
                pixels.append(colour(67+t/3+stone,222))
                pixels.append(255)
            }
        }
        return pixels
    }
}

extension TerrainSource {
    var bounds: TerrainRegion { region ?? TerrainRegion(x: 0, z: 0, width: width) }

    func selecting(_ selection: TerrainRegion) throws -> Self {
        guard selection != bounds else { return self }
        func crop(_ bytes: Data, stride: Int = 2) throws -> Data {
            var output = Data(capacity: selection.width * selection.width * stride)
            for row in 0..<selection.width {
                if row.isMultiple(of: 64) { try Task.checkCancellation() }
                let start = ((selection.z + row) * width + selection.x) * stride
                output.append(bytes[start..<(start + selection.width * stride)])
            }
            return output
        }
        let waterTile = try water.map { try crop($0) }
        return try Self(width: selection.width, minor: minor, digest: digest,
                        height: crop(height), bedrock: crop(bedrock), soil: crop(soil),
                        sediment: crop(sediment), protected: crop(protected,stride:1),
                        region: selection, mapWidth: width, water: waterTile,
                        waterChecksum: waterTile.map(EditLog.checksum))
    }
}
