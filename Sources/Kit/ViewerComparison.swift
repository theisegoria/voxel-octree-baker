import Foundation
import simd

/// A snapshot of the Mac viewport. The flight eye uses fractions of the cube
/// side, as in rayViewport. Orbit comparisons fit the entire projected cube.
public enum ViewerComparisonCamera: Equatable, Sendable {
    case orbit(forward: SIMD3<Float>)
    case flight(eye: SIMD3<Float>, forward: SIMD3<Float>, zoom: Double)

    func view(in tree: Octree) throws -> ComparisonView {
        switch self {
        case .orbit(let forward):
            return .orthographic(SIMD3<Double>(forward))
        case .flight(let eye,let forward,let zoom):
            guard (0.35...3).contains(zoom) else { throw StudioError("Choose a zoom between 35% and 300%.") }
            let length = Double(1 << tree.depth) * Double(tree.cell)
            let origin = SIMD3<Double>(tree.origin) + SIMD3<Double>(eye) * length
            // The Metal viewport measures both axes in units of the shorter side.
            let fov = 2 * atan(0.525 / zoom) * 180 / .pi
            return .perspective(eye:origin,target:origin + SIMD3<Double>(forward) * length,fieldOfView:fov)
        }
    }
}

/// Sendable view data and the original CLI JSON for the exact same run.
public struct ViewerComparison: Sendable {
    public enum Match: UInt8, Sendable {
        case empty, withinOneCell, withinTwoCells, overTwoCells, missed, extra
    }

    /// Compact display values. Classify and subtract in Double before rounding
    /// so close hits at large depths still show the signed error and correct band.
    public struct Sample: Sendable {
        private let face: Int32
        private let reference, voxelDepth, preciseDepth, voxelValue, preciseValue: Float
        public let voxelMatch, preciseMatch: Match

        public var triangleIndex: Int? { face >= 0 ? Int(face) : nil }
        public var sourceMetres: Float? { reference.isFinite ? reference : nil }

        public func signedError(precise: Bool) -> Float? {
            let value = precise ? preciseValue : voxelValue
            return reference.isFinite && value.isFinite ? value : nil
        }

        public func distance(precise: Bool) -> Float? {
            let value = precise ? preciseDepth : voxelDepth
            return value.isFinite ? value : nil
        }

        init(triangle: Int, depth: Double, voxel: Float?, refined: Double?, cell: Double) {
            face = Int32(triangle)
            reference = Float(depth * cell)
            voxelDepth = voxel.map { Float(Double($0) * cell) } ?? .nan
            preciseDepth = refined.map(Float.init) ?? .nan
            func classify(_ distance: Double?, unit: Double) -> (Float, Match) {
                guard let distance else { return (.nan, depth.isFinite ? .missed : .empty) }
                guard depth.isFinite else { return (.nan, .extra) }
                let delta = distance - depth * unit
                let cells = abs(delta) / unit
                return (Float(delta * (cell / unit)), cells > 2 ? .overTwoCells : cells > 1 ? .withinTwoCells : .withinOneCell)
            }
            (voxelValue, voxelMatch) = classify(voxel.map(Double.init), unit:1)
            (preciseValue, preciseMatch) = classify(refined, unit:cell)
        }
    }

    public struct DepthMap: Sendable {
        public let width: Int
        public let samples: [Sample]
        public let precise: Bool
        public let worst: Int?

        // CLI rows start at the bottom left. For the Mac camera only,
        // CLI +X is screen left. Keep the exported ray coordinates unchanged.
        private let camera: Bool

        public func displayColumn(_ x: Int) -> Int { camera ? width - 1 - x : x }

        public func rasterIndex(column: Int, row: Int) -> Int {
            (width - 1 - row) * width + displayColumn(column)
        }

        public struct Crop: Sendable, Equatable {
            public let left, top, size: Int
        }

        public func crop(around index: Int, magnified: Bool) -> Crop {
            let size = magnified ? min(width, 59) : width
            func start(_ i: Int) -> Int { min(width - size, max(0, i - size / 2)) }
            return Crop(left: start(displayColumn(index % width)), top: start(width - 1 - index / width), size: size)
        }

        public func index(u: Double, v: Double, crop: Crop? = nil) -> Int? {
            guard (0...1).contains(u), (0...1).contains(v) else { return nil }
            let region = crop ?? Crop(left: 0, top: 0, size: width)
            guard region.size <= width, region.left + region.size <= width,
                  region.top + region.size <= width else { return nil }
            func offset(_ value: Double) -> Int { min(region.size - 1, Int(value * Double(region.size))) }
            return rasterIndex(column: region.left + offset(u), row: region.top + offset(v))
        }

        public let initialIndex: Int

        init(width: Int, samples: [Sample], precise: Bool, camera: Bool, worst: Int?) {
            self.width = width
            self.samples = samples
            self.precise = precise
            self.camera = camera
            self.worst = worst
            initialIndex = worst ?? samples.firstIndex { $0.voxelMatch != .empty || (precise && $0.preciseMatch != .empty) }
                ?? (width / 2) * width + width / 2
        }
    }

    public struct Row: Sendable, Identifiable {
        public let id: String
        public let matched, missed, extra: Int
        public let meanMetres, p95Metres, maximumMetres: Double?

        public let map: DepthMap
        public let voxelOutliers: Int

        init(_ row: [String:Any], precise: Bool, map: DepthMap) throws {
            self.map = map
            let prefix = precise ? "refined_" : ""
            guard let view = row["view"] as? String,
                  let outliers = row["depth_errors_over_two_cells"] as? Int,
                  let matched = row[prefix + "matched_hits"] as? Int,
                  let missed = row[prefix + "missed_triangle_hits"] as? Int,
                  let extra = row[precise ? "refined_extra_hits" : "extra_voxel_hits"] as? Int else {
                throw StudioError("The comparison did not report all hit counts.")
            }
            id = view
            voxelOutliers = outliers
            self.matched = matched
            self.missed = missed
            self.extra = extra
            meanMetres = row[prefix + "mean_absolute_depth_m"] as? Double
            p95Metres = row[prefix + "p95_absolute_depth_m"] as? Double
            maximumMetres = row[prefix + "max_absolute_depth_m"] as? Double
        }
    }

    public let rows: [Row]
    public let rays: Int
    public let json: Data

    /// Runs six orthographic axes and the selected camera. The same depth
    /// comparison powers the command line, including partitioned meshes.
    @concurrent public static func run(_ project: Project, width: Int, precise: Bool,
                                       camera: ViewerComparisonCamera?) async throws -> Self {
        try Task.checkCancellation()
        var maps = [DepthMap]()
        let result = try DepthComparison.run(project,width:width,refine:precise,views:ComparisonView.axes,camera:camera) {
            maps.append($0)
        }
        try Task.checkCancellation()
        guard let views = result["views"] as? [[String:Any]], views.count == maps.count,
              let rays = result["rays"] as? Int else {
            throw StudioError("The comparison has no view data.")
        }
        return try Self(rows:zip(views,maps).map { try Row($0,precise:precise,map:$1) },rays:rays,
                        json:JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]))
    }
}
