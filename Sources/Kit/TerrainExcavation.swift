import Foundation

/// One brush stamp, specified in original terrain samples (1 metre apart).
/// Projects store the expanded, ordinary TerrainDig sequence.
public struct TerrainExcavation: Equatable, Sendable {
    public enum Profile: String, Sendable { case flat, bowl }
    public let x, z, radius, depthCM: Int
    public let profile: Profile

    public init(x: Int, z: Int, radius: Int, depthCM: Int, profile: Profile) {
        self.x = x
        self.z = z
        self.radius = radius
        self.depthCM = depthCM
        self.profile = profile
    }

    static func parse(_ text: String) throws -> Self {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 5, let x = Int(parts[0]), let z = Int(parts[1]),
              let r = Int(parts[2]), let cm = Int(parts[3]), let profile = Profile(rawValue: String(parts[4]))
        else { throw StudioError("Use --excavate x,z,radius,centimetres,flat|bowl.") }
        return Self(x: x, z: z, radius: r, depthCM: cm, profile: profile)
    }

    /// A paraboloid with a nonzero rim. Integer rounding keeps repeated
    /// previews and command-line bakes identical at half centimetres.
    fileprivate func depth(distanceSquared: Int) -> Int {
        if profile == .flat { return depthCM }
        let denominator = radius * radius + 1
        return max(1, (depthCM * (denominator - distanceSquared) + denominator / 2) / denominator)
    }
}

/// Volumes on the one-metre grid, before any water has flowed after a cut.
/// Absent water is unknown, not dry.
public struct TerrainDigTotals: Sendable, Equatable {
    public private(set) var sedimentL = 0
    public private(set) var soilL = 0
    public private(set) var bedrockL = 0
    public private(set) var drainedL: Int?
    public private(set) var removedVoxels = 0
    public var groundL: Int { sedimentL + soilL + bedrockL }

    fileprivate init(hasWater: Bool) { drainedL = hasWater ? 0 : nil }

    fileprivate mutating func record(_ effect: TerrainDigLedger.Effect) {
        sedimentL += 10 * effect.sediment
        soilL += 10 * effect.soil
        bedrockL += 10 * effect.bedrock
        if let drained = effect.drained { drainedL? += drained }
        removedVoxels += effect.removedVoxels
    }

    var report: [String: Any] {
        var result: [String: Any] = [
            "removed_ground_litres": groundL, "removed_sediment_litres": sedimentL,
            "removed_soil_litres": soilL, "removed_bedrock_litres": bedrockL,
            "removed_cells": removedVoxels
        ]
        if let drainedL { result["drained_water_litres"] = drainedL }
        return result
    }
}

/// Sparse state for at most 512 cuts. The source members never change.
/// Each centimetre removed from a 1 m² column is ten litres. Water is
/// drained on the first positive cut only, just like hydro_water_dig.
struct TerrainDigLedger: Sendable {
    struct Effect: Sendable {
        let dig: TerrainDig
        let before, after, sediment, soil, bedrock, removedVoxels: Int
        let drained: Int?
    }

    static let limit = 512
    let source: TerrainSource
    let edge: Int
    private(set) var lowered = [Int: Int]()
    private(set) var effects = [Effect]()
    private(set) var totals: TerrainDigTotals

    init(source: TerrainSource, edge: Int, digs: [TerrainDig]) throws {
        guard TerrainColumns.cellSizes.contains(edge) else {
            throw StudioError("Terrain cell size must be 100, 50, 25, 20, 10, 5, 4, 2 or 1 cm.")
        }
        self.source = source
        self.edge = edge
        totals = TerrainDigTotals(hasWater: source.water != nil)
        for dig in digs { try record(dig) }
    }

    private func effect(_ dig: TerrainDig, at index: Int) -> Effect {
        let before = source.value(source.height, index) - (lowered[index] ?? 0)
        let after = max(0, before - dig.depthCM)
        let rock = source.value(source.bedrock, index)
        let soilTop = rock + source.value(source.soil, index)
        let sediment = max(0, before - max(after, soilTop))
        let bedrock = max(0, min(before, rock) - after)
        let layers = TerrainColumns.quantise(before, edge: edge) - TerrainColumns.quantise(after, edge: edge)
        let sub = 100 / edge
        let drained = source.water.map { water in
            before > after && lowered[index] == nil ? source.value(water, index) : 0
        }
        return Effect(dig: dig, before: before, after: after, sediment: sediment,
                      soil: before - after - sediment - bedrock, bedrock: bedrock,
                      removedVoxels: layers * sub * sub, drained: drained)
    }

    @discardableResult mutating func record(_ dig: TerrainDig) throws -> Effect {
        guard effects.count < Self.limit else { throw StudioError("Use up to 512 terrain digs.") }
        let i = try source.digIndex(dig)
        let change = effect(dig, at: i)
        if change.before > change.after { lowered[i, default: 0] += change.before - change.after }
        totals.record(change)
        effects.append(change)
        return change
    }

    /// Each brush touches a column at most once. A draft can count all of
    /// its changes even when they would exceed the remaining operation budget.
    func preview(_ brush: TerrainExcavation) throws -> TerrainExcavationPlan.Preview {
        guard source.bounds.index(x: brush.x, z: brush.z) != nil, (1...12).contains(brush.radius),
              (1...65535).contains(brush.depthCM) else {
            throw StudioError("Place the centre inside the region. Use a radius of 1–12 m and depth of 1–65535 cm.")
        }
        var summary = TerrainDigTotals(hasWater: source.water != nil)
        var skipped = 0, outside = 0, empty = 0, changes = [TerrainExcavationPlan.Change]()
        let r = brush.radius
        for dz in -r...r {
            for dx in -r...r {
                let d2 = dx * dx + dz * dz
                if d2 > r * r { continue }
                let x = brush.x + dx, z = brush.z + dz
                guard let index = source.bounds.index(x: x, z: z) else { outside += 1; continue }
                guard source.protected[index] == 0 else { skipped += 1; continue }
                let dig = TerrainDig(x: x, z: z, depthCM: brush.depth(distanceSquared: d2))
                let cut = effect(dig, at: index)
                guard cut.before > cut.after else { empty += 1; continue }
                changes.append(.init(dig: dig, removedCM: cut.before - cut.after))
                summary.record(cut)
            }
        }
        return TerrainExcavationPlan.Preview(changes: changes, totals: summary, protected: skipped, outside: outside, empty: empty)
    }

    mutating func record(_ brush: TerrainExcavation) throws {
        let result = try preview(brush)
        guard !result.changes.isEmpty else { throw StudioError("No unprotected ground under this brush.") }
        guard effects.count + result.changes.count <= Self.limit else {
            throw StudioError("This area would exceed 512 digs. Reduce the radius or undo previous cuts.")
        }
        for dig in result.digs { try record(dig) }
    }

    func report(tick: Int) -> [String: Any] {
        var result = totals.report
        result["manifest_sha256"] = source.digest.map { String(format: "%02x", $0) }.joined()
        result["source_width"] = source.mapWidth ?? source.width
        result["region_x"] = source.bounds.x
        result["region_z"] = source.bounds.z
        result["terrain_width"] = source.width
        result["cell_cm"] = edge
        result["dig_count"] = effects.count
        result["changed_columns"] = lowered.count
        result["terrain_tick"] = tick
        result["digs"] = effects.map { step -> [String: Any] in
            var row: [String: Any] = [
                "x": step.dig.x, "z": step.dig.z, "requested_cm": step.dig.depthCM,
                "before_cm": step.before, "after_cm": step.after,
                "sediment_cm": step.sediment, "soil_cm": step.soil, "bedrock_cm": step.bedrock,
                "removed_cells": step.removedVoxels
            ]
            if let drained = step.drained { row["drained_water_litres"] = drained }
            return row
        }
        return result
    }
}

/// A frozen terrain and current excavation history. The expensive part
/// runs once when the editor opens. Dragging inspects at most 441 columns.
public struct TerrainExcavationPlan: Sendable {
    public struct Change: Sendable {
        public let dig: TerrainDig
        public let removedCM: Int
    }

    public struct Preview: Sendable {
        public let changes: [Change]
        public var digs: [TerrainDig] { changes.map(\.dig) }
        public let totals: TerrainDigTotals
        public let protected, outside, empty: Int
    }

    private let previous: TerrainDigLedger
    public let occupied: Int
    public var bounds: TerrainRegion { previous.source.bounds }
    public var remaining: Int { TerrainDigLedger.limit - previous.effects.count }
    public var cellCM: Int { previous.edge }

    public init(_ project: Project) throws {
        let columns = try TerrainColumns(project, leafLimit: .max)
        previous = columns.ledger
        occupied = columns.leafCount
    }

    public func preview(_ brush: TerrainExcavation) throws -> Preview {
        try previous.preview(brush)
    }

    public func overviewRGBA() throws -> Data {
        try previous.source.overviewRGBA(side: bounds.width, lowered: previous.lowered, markProtected: true)
    }
}

public extension Project {
    /// Arguments for Terrain Studio's simulate command at an absolute tick.
    /// The caller must provide the source project at the same initial state.
    func terrainDigArguments(tick: Int) throws -> [String] {
        guard let terrain, (0...120).contains(tick) else {
            throw StudioError("Choose a terrain height map and a tick from 0 to 120.")
        }
        let digs = terrainDigs ?? []
        try terrain.validateDigs(digs)
        return digs.map { "--dig \(tick),\($0.x),\($0.z),\($0.depthCM)" }
    }

    /// Water remaining immediately after successful digs, before a new tick.
    func terrainRemainingWaterMM(x: Int, z: Int) -> Int? {
        guard let depth = terrainWaterMM(x: x, z: z) else { return nil }
        if terrainDigs?.contains(where: { $0.x == x && $0.z == z }) == true,
           let source = terrain, let index = source.bounds.index(x: x, z: z),
           source.value(source.height, index) > 0 { return 0 }
        return depth
    }
}
