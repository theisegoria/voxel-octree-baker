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
    public struct Row: Sendable, Identifiable {
        public let id: String
        public let matched, missed, extra: Int
        public let meanMetres, p95Metres, maximumMetres: Double?

        init(_ row: [String:Any], precise: Bool) throws {
            let prefix = precise ? "refined_" : ""
            guard let view = row["view"] as? String,
                  let matched = row[prefix + "matched_hits"] as? Int,
                  let missed = row[prefix + "missed_triangle_hits"] as? Int,
                  let extra = row[precise ? "refined_extra_hits" : "extra_voxel_hits"] as? Int else {
                throw StudioError("The comparison did not report all hit counts.")
            }
            id = view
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
        let result = try DepthComparison.run(project,width:width,refine:precise,views:ComparisonView.axes,camera:camera)
        try Task.checkCancellation()
        guard let views = result["views"] as? [[String:Any]], let rays = result["rays"] as? Int else {
            throw StudioError("The comparison has no view data.")
        }
        return try Self(rows:views.map { try Row($0,precise:precise) },rays:rays,
                        json:JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]))
    }
}
