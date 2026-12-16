import Foundation

/// Grid movement on one-metre columns. This is a snapshot diagnostic, with
/// no character radius, collision body, swimming or ongoing water simulation.
public struct TerrainRoutePlan: Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var x, z: Int
        public init(x: Int, z: Int) { self.x = x; self.z = z }

        static func parse(_ text: String) throws -> Self {
            let fields = text.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 2, let x = Int(fields[0]), let z = Int(fields[1]) else {
                throw StudioError("Use two whole sample coordinates, x,z.")
            }
            return Self(x: x, z: z)
        }
    }

    public enum Stage: String, Encodable, CaseIterable, Sendable {
        case source, excavated, voxel
    }

    public struct Sample: Encodable, Equatable, Sendable {
        public enum Barrier: String, Encodable, Sendable { case grade, water, gradeAndWater, noSupport }

        public let point: Point
        public let heightCM, gradePercent: Int
        public let depthMM: Int?
        public let barrier: Barrier?
    }

    /// Maxima along a specific ordered path. A different path may need
    /// lower limits. Empty voxel columns cannot be fixed by raising limits.
    public struct Requirements: Encodable, Equatable, Sendable {
        public let gradePercent, unsupportedCells: Int
        public let depthMM: Int?
        public var canTest: Bool { unsupportedCells == 0 && gradePercent <= 1000 }
    }

    public struct Route: Encodable, Equatable, Sendable {
        public enum Status: String, Encodable, Sendable {
            case connected, startBlocked, endBlocked, bothBlocked, disconnected
        }

        public let stage: Stage
        public let status: Status
        public let passableCount: Int
        public let maskCRC32: UInt32
        public let start, finish: Sample
        /// One ASCII letter per metre. N is -Z, E is +X, S is +Z, W is -X.
        public let steps: String?
        public let distanceM, ascentCM, descentCM: Int?
        public let requirements: Requirements?
    }

    public struct Difference: Encodable, Equatable, Sendable {
        public enum Outcome: String, Encodable, Sendable { case opened, closed, rerouted, unchanged }
        public let outcome: Outcome
        public let gainedCells, lostCells: Int
        /// The first point that prevents reuse of a previous route, or the
        /// first point on the new route that used to be blocked.
        public let before, after: Sample?
        public let previousPathRequirements: Requirements?
    }

    public struct Summary: Encodable, Equatable, Sendable {
        public let version = 1
        public let spacingMeters = 1
        public let neighbours = 4
        public let layout = "row-major-zx"
        public let trueValue = 255
        public let manifestSHA256: String
        public let sourceWidth: Int
        public let region: TerrainRegion
        public let cellCM, digCount: Int
        public let waterSnapshot: Bool
        public let waterTick: Int?
        public let maxGradePercent, maxDepthMM: Int
        public let source, excavated, voxel: Route
        public let excavationChange, voxelChange: Difference

        public func route(_ stage: Stage) -> Route {
            switch stage {
            case .source: source
            case .excavated: excavated
            case .voxel: voxel
            }
        }

        public func json() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            return try encoder.encode(self)
        }

        var description: String {
            let a = source.start.point, b = source.finish.point
            var lines = ["Grid route (\(a.x),\(a.z)) → (\(b.x),\(b.z)) • \(maxGradePercent)% maximum grade",
                         waterSnapshot ? "Water limit \(maxDepthMM) mm" : "No water snapshot. Grade only."]
            for stage in Stage.allCases {
                let result = route(stage)
                let distance = result.distanceM.map { "\($0) m" } ?? result.status.rawValue
                lines.append("\(stage.rawValue)  \(distance)  \(result.passableCount) passable cells")
            }
            for (label, change) in [("Excavation", excavationChange), ("Voxel rounding", voxelChange)] {
                var line = "\(label)  \(change.outcome.rawValue)"
                if let sample = change.after?.barrier != nil ? change.after : change.before, let barrier = sample.barrier {
                    line += "  \(barrier.rawValue) at (\(sample.point.x),\(sample.point.z))"
                }
                lines.append(line)
                if let previous = change.previousPathRequirements {
                    if previous.unsupportedCells > 0 {
                        lines.append("Prior path crosses \(previous.unsupportedCells) unsupported cells.")
                    } else {
                        var needs = "Prior path requires \(previous.gradePercent)% grade"
                        if let mm = previous.depthMM { needs += " and \(mm) mm water depth allowance" }
                        lines.append(needs)
                    }
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    public struct Review: Sendable {
        public let summary: Summary
        fileprivate let masks: [Stage: Data]
        fileprivate let surfaces: [Stage: Surface]

        public func mask(_ stage: Stage) -> Data { masks[stage]! }

        public func sample(_ point: Point, stage: Stage) -> Sample? {
            guard let i = summary.region.index(x: point.x, z: point.z) else { return nil }
            let surface = surfaces[stage]!
            return Sample(point: point, heightCM: Int(surface.heights[i]), gradePercent: Int(surface.grades[i]),
                          depthMM: surface.water.map { Int($0[i]) },
                          barrier: surface.barrier(i, grade: summary.maxGradePercent, depth: summary.maxDepthMM))
        }

        /// Shaded grades, passable ground, water above the limit and missing
        /// voxel support. Keep these separate from the binary game masks.
        public func overviewRGBA(_ stage: Stage) throws -> Data {
            let surface = surfaces[stage]!, mask = masks[stage]!, width = summary.region.width
            var pixels = Data(capacity: 4 * mask.count)
            for i in mask.indices {
                if i & 8191 == 0 { try Task.checkCancellation() }
                let h = surface.heights[i]
                let dx = i % width > 0 ? h - surface.heights[i - 1] : 0
                let dz = i >= width ? h - surface.heights[i - width] : 0
                let light = min(35, max(-35, Int(dx + dz) / 3))
                let rgb: (Int, Int, Int)
                if mask[i] == 255 { rgb = (55, 154, 130) }
                else if stage == .voxel && h == 0 { rgb = (158, 94, 58) }
                else if let water = surface.water, water[i] > summary.maxDepthMM { rgb = (49, 100, 181) }
                else { rgb = (66, 70, 82) }
                pixels.append(UInt8(clamping: rgb.0 + light))
                pixels.append(UInt8(clamping: rgb.1 + light))
                pixels.append(UInt8(clamping: rgb.2 + light))
                pixels.append(255)
            }
            return pixels
        }

        /// Only publish a new, complete folder. All masks use Terrain Studio's
        /// row-major 0/255 representation in the selected map region.
        public func export(to folder: URL) throws {
            let files = FileManager.default
            guard folder.isFileURL, !files.fileExists(atPath: folder.path) else {
                throw StudioError("Choose a new folder for the route maps.")
            }
            let temp = folder.deletingLastPathComponent().appendingPathComponent(".routes-" + UUID().uuidString)
            try files.createDirectory(at: temp, withIntermediateDirectories: false)
            defer { try? files.removeItem(at: temp) }
            for stage in Stage.allCases {
                try mask(stage).write(to: temp.appendingPathComponent(stage.rawValue + ".u8"))
            }
            try summary.json().write(to: temp.appendingPathComponent("route.json"))
            try Task.checkCancellation()
            try files.moveItem(at: temp, to: folder)
        }
    }

    fileprivate struct Surface: Sendable {
        let heights: [Int32]
        let grades: [Int32]
        let water: [UInt16]?
        let needsSupport: Bool

        init(heights: [Int32], water: [UInt16]?, width: Int, needsSupport: Bool = false) throws {
            self.heights = heights
            self.water = water
            self.needsSupport = needsSupport
            // Each centimetre in a one-metre step is one percent. Check
            // every available neighbour, including the far side of a ridge.
            var grades = [Int32](repeating: 0, count: heights.count)
            for i in heights.indices {
                if i & 8191 == 0 { try Task.checkCancellation() }
                if i % width != 0 {
                    let step = abs(heights[i] - heights[i - 1])
                    grades[i] = max(grades[i], step)
                    grades[i - 1] = max(grades[i - 1], step)
                }
                if i >= width {
                    let step = abs(heights[i] - heights[i - width])
                    grades[i] = max(grades[i], step)
                    grades[i - width] = max(grades[i - width], step)
                }
            }
            self.grades = grades
        }

        func barrier(_ i: Int, grade: Int, depth: Int) -> Sample.Barrier? {
            if needsSupport && heights[i] == 0 { return .noSupport }
            let steep = grades[i] > grade
            if let water, water[i] > depth { return steep ? .gradeAndWater : .water }
            return steep ? .grade : nil
        }
    }

    public let region: TerrainRegion
    public let cellCM: Int
    public let waterTick: Int?
    private let digest: String
    private let sourceWidth, digs: Int
    private let surfaces: [Stage: Surface]

    public init(_ project: Project) throws {
        let columns = try TerrainColumns(project, leafLimit: .max)
        let terrain = columns.source
        region = terrain.bounds
        sourceWidth = terrain.mapWidth ?? terrain.width
        cellCM = columns.ledger.edge
        digs = columns.digs
        digest = project.terrainManifestHash ?? ""
        waterTick = terrain.water == nil ? nil : project.terrainSnapshotTick
        var base = [Int32](), cut = [Int32](), voxel = [Int32]()
        var initial: [UInt16]? = terrain.water == nil ? nil : []
        var remaining: [UInt16]? = terrain.water == nil ? nil : []
        for i in columns.columns.indices {
            if i & 8191 == 0 { try Task.checkCancellation() }
            let ground = terrain.value(terrain.height, i)
            let lowered = columns.ledger.lowered[i] ?? 0
            base.append(Int32(ground))
            cut.append(Int32(ground - lowered))
            voxel.append(Int32(columns.columns[i].top * cellCM))
            if let water = terrain.water {
                let depth = UInt16(terrain.value(water, i))
                initial?.append(depth)
                remaining?.append(lowered > 0 ? 0 : depth)
            }
        }
        let source = try Surface(heights: base, water: initial, width: terrain.width)
        let excavated = try digs == 0 ? source : Surface(heights: cut, water: remaining, width: terrain.width)
        surfaces = [.source: source, .excavated: excavated,
                    .voxel: try Surface(heights: voxel, water: remaining, width: terrain.width, needsSupport: true)]
    }

    private func point(_ i: Int) -> Point {
        Point(x: region.x + i % region.width, z: region.z + i / region.width)
    }

    /// Omit both endpoints for a useful initial span of the largest source
    /// component. Subsequent limit changes should retain those same endpoints.
    public func review(from: Point? = nil, to: Point? = nil, maxGradePercent: Int = 35,
                       maxDepthMM: Int = 450) throws -> Review {
        guard (0...1000).contains(maxGradePercent), (0...65535).contains(maxDepthMM) else {
            throw StudioError("Choose a grade of 0–1,000% and water depth of 0–65,535 mm.")
        }
        let width = region.width
        var masks: [Stage: Data] = [:]
        for stage in Stage.allCases {
            if stage == .excavated && digs == 0 { masks[stage] = masks[.source]; continue }
            let surface = surfaces[stage]!
            var mask = Data(count: width * width)
            for i in mask.indices {
                if i & 8191 == 0 { try Task.checkCancellation() }
                if surface.barrier(i, grade: maxGradePercent, depth: maxDepthMM) == nil { mask[i] = 255 }
            }
            masks[stage] = mask
        }
        let start: Int, finish: Int
        if from == nil && to == nil {
            (start, finish) = try Self.suggestedPair(masks[.source]!, width: width)
        } else {
            guard let from, let to, let a = region.index(x: from.x, z: from.z), let b = region.index(x: to.x, z: to.z) else {
                throw StudioError("Choose both route endpoints inside the selected terrain.")
            }
            start = a
            finish = b
        }

        func sample(_ stage: Stage, _ i: Int) -> Sample {
            let surface = surfaces[stage]!
            return Sample(point: point(i), heightCM: Int(surface.heights[i]), gradePercent: Int(surface.grades[i]),
                          depthMM: surface.water.map { Int($0[i]) },
                          barrier: surface.barrier(i, grade: maxGradePercent, depth: maxDepthMM))
        }

        func requirements(_ path: [Int32], on stage: Stage) -> Requirements? {
            guard !path.isEmpty else { return nil }
            let surface = surfaces[stage]!
            var grade = 0, depth = 0, gaps = 0
            for item in path {
                let index = Int(item)
                grade = max(grade, Int(surface.grades[index]))
                if let water = surface.water { depth = max(depth, Int(water[index])) }
                if surface.needsSupport && surface.heights[index] == 0 { gaps += 1 }
            }
            return Requirements(gradePercent: grade, unsupportedCells: gaps, depthMM: surface.water == nil ? nil : depth)
        }

        func solve(_ stage: Stage) throws -> (Route, [Int32]) {
            let mask = masks[stage]!
            let status: Route.Status
            var path: [Int32] = []
            switch (mask[start] != 0, mask[finish] != 0) {
            case (false, false): status = .bothBlocked
            case (false, true): status = .startBlocked
            case (true, false): status = .endBlocked
            case (true, true):
                var parent = [Int32](repeating: -1, count: mask.count)
                _ = try Self.flood(mask, width: width, from: start, until: finish, parent: &parent)
                if parent[finish] == -1 { status = .disconnected }
                else {
                    status = .connected
                    var cursor = Int32(finish)
                    while cursor != start {
                        path.append(cursor)
                        cursor = parent[Int(cursor)]
                    }
                    path.append(Int32(start))
                    path.reverse()
                }
            }
            let heights = surfaces[stage]!.heights
            var steps: [UInt8] = []
            var up = 0, down = 0
            for (a, b) in zip(path, path.dropFirst()) {
                let delta = Int(b - a)
                steps.append(delta == -width ? 78 : delta == 1 ? 69 : delta == width ? 83 : 87)
                let climb = Int(heights[Int(b)] - heights[Int(a)])
                up += max(0, climb)
                down += max(0, -climb)
            }
            let reached = status == .connected
            let route = Route(stage: stage, status: status, passableCount: mask.count { $0 == 255 },
                              maskCRC32: EditLog.checksum(mask), start: sample(stage, start), finish: sample(stage, finish),
                              steps: reached ? String(decoding: steps, as: UTF8.self) : nil,
                              distanceM: reached ? steps.count : nil, ascentCM: reached ? up : nil,
                              descentCM: reached ? down : nil, requirements: requirements(path, on: stage))
            return (route, path)
        }

        func difference(_ a: Stage, _ b: Stage, _ before: [Int32], _ after: [Int32]) -> Difference {
            let first = masks[a]!, second = masks[b]!
            var gained = 0, lost = 0
            for i in first.indices where first[i] != second[i] {
                if first[i] == 0 { gained += 1 } else { lost += 1 }
            }
            let effect: Difference.Outcome
            if before == after { effect = .unchanged }
            else if before.isEmpty { effect = .opened }
            else if after.isEmpty { effect = .closed }
            else { effect = .rerouted }
            let changed = before.first { second[Int($0)] == 0 } ?? after.first { first[Int($0)] == 0 }
            return Difference(outcome: effect, gainedCells: gained, lostCells: lost,
                              before: changed.map { sample(a, Int($0)) }, after: changed.map { sample(b, Int($0)) },
                              previousPathRequirements: effect == .unchanged ? nil : requirements(before, on: b))
        }

        let (original, a) = try solve(.source)
        let (edited, b) = try solve(.excavated)
        let (baked, c) = try solve(.voxel)
        let summary = Summary(manifestSHA256: digest, sourceWidth: sourceWidth, region: region, cellCM: cellCM,
                              digCount: digs, waterSnapshot: waterTick != nil, waterTick: waterTick,
                              maxGradePercent: maxGradePercent, maxDepthMM: maxDepthMM,
                              source: original, excavated: edited, voxel: baked,
                              excavationChange: difference(.source, .excavated, a, b),
                              voxelChange: difference(.excavated, .voxel, b, c))
        return Review(summary: summary, masks: masks, surfaces: surfaces)
    }

    /// North, east, south, west. No row wrapping or corner cutting.
    private static func flood(_ mask: Data, width: Int, from: Int, until: Int?,
                              parent: inout [Int32]) throws -> (last: Int, count: Int) {
        var queue = [Int32(from)]
        parent[from] = Int32(from)
        var cursor = 0
        while cursor < queue.count {
            if cursor & 8191 == 0 { try Task.checkCancellation() }
            let current = queue[cursor], i = Int(current)
            cursor += 1
            if i == until { break }
            func enqueue(_ j: Int) {
                if parent[j] < 0 && mask[j] == 255 {
                    parent[j] = current
                    queue.append(Int32(j))
                }
            }
            if i >= width { enqueue(i - width) }
            if i % width < width - 1 { enqueue(i + 1) }
            if i + width < mask.count { enqueue(i + width) }
            if i % width > 0 { enqueue(i - 1) }
        }
        return (Int(queue.last!), queue.count)
    }

    private static func suggestedPair(_ mask: Data, width: Int) throws -> (Int, Int) {
        var parents = [Int32](repeating: -1, count: mask.count)
        var large = 0, start = 0
        for i in mask.indices where mask[i] == 255 && parents[i] == -1 {
            let component = try flood(mask, width: width, from: i, until: nil, parent: &parents)
            if component.count > large {
                (large, start) = (component.count, component.last)
            }
        }
        guard large > 0 else { return (0, mask.count - 1) }
        parents = [Int32](repeating: -1, count: mask.count)
        let finish = try flood(mask, width: width, from: start, until: nil, parent: &parents).last
        return (start, finish)
    }
}
