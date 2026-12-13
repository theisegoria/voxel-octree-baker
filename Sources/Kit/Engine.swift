import Foundation
import simd

public enum Engine {
    public static let controls: [Control] = [
        Control("cell", "Cell size (cm)", 0.5...100, 2, 0.5),
        Control("scale", "Source scale", 0.001...4, 1, 0.001),
        Control("fit", "Fit large scenes", 0...1, 0, 1),
        Control("clip", "Cutaway depth", 0.05...1, 1, 0.01),
        Control("gap", "Cell separation", 0...0.4, 0, 0.01)
    ]
    public static let modes = ["Shaded", "Normals", "Morton", "Depth", "Raycast"]
    public static let inputExtensions = ["obj", "gltf", "svo"]
    public static let outputExtension = "svo"
    public static let help = """
      svo-bake demo --out demo.svo
      svo-bake bake <scene.gltf|scene.obj> [--cell-cm 2] [--fit] --out file.svo
      svo-bake inspect <file.svo> [--json]
      svo-bake compare [scene.obj|scene.gltf|sample.svoproject] [--width 128] [--json]
      svo-bake render <file.svo> [--width 256] --out view.ppm
    """

    static func grid(_ project: Project, preview: Bool) throws -> Grid {
        try Grid(Triangle.scene(project), size: Float(project["cell"]) / 100,
                 limit: preview ? 40 : 1024, scale: Float(project["scale"]), fit: preview || project["fit"] > 0.5)
    }

    public static func preview(_ project: Project, mode: Int, time: Double) throws -> Preview {
        if mode == 4 || project.isOctree {
            let tree = try baked(project)
            var view = Preview(mesh: Mesh(), metrics: [
                ("Occupied cells", String(tree.leaves)),
                ("Cell size", String(format:"%.2f cm",tree.cell * 100)),
                ("Tree depth", String(tree.depth)),
                ("Chunks", String(tree.chunks)),
                ("Nodes",String(tree.nodes)), ("Bytes",String(tree.bytes.count))
            ])
            view.octree = tree.bytes
            return view
        }
        let scene = try grid(project, preview: true)
        let positions = scene.cells.keys.sorted().map { ($0, Grid.position($0)) }
        var extent = SIMD3<Int>(repeating: 0)
        var layers = [Float](repeating: 0, count: 1 << scene.depth)
        for (_, p) in positions {
            for k in 0..<3 { extent[k] = max(extent[k],p[k]) }
            layers[p.z] += 1
        }
        let center = V3(extent) * 0.5
        let span = Float(max(extent.x,extent.y,extent.z) + 1)
        let unit = 2.1 / span, separation = Float(project["gap"])
        let last = Int(Double(extent.z) * project["clip"])
        var mesh = Mesh()
        for (key,p) in positions where p.z <= last {
            guard let surface = scene.cells[key] else { continue }
            let point = (V3(p) - center) * unit
            let color: V3
            switch mode {
            case 1: color = (surface.normal + V3(repeating: 1)) * 0.5
            case 2:
                let prefix = UInt32(key >> (3 * max(1,scene.depth - 3))) &* 2654435761
                color = V3(Float(prefix & 255),Float((prefix >> 8) & 255),Float((prefix >> 16) & 255)) / 330 + V3(repeating: 0.19)
            case 3:
                let d = Float(p.z) / Float(max(1,extent.z))
                color = V3(0.16,0.22,0.40) + V3(0.66,0.61,0.29) * d
            default: color = surface.color
            }
            for k in 0..<3 {
                for sign in [-1,1] {
                    var neighbor = p
                    neighbor[k] += sign
                    if separation == 0, neighbor[k] >= 0, neighbor[k] <= extent[k], neighbor.z <= last,
                       scene.cells[Grid.morton(neighbor.x,neighbor.y,neighbor.z)] != nil { continue }
                    let half = unit * 0.5 * (1 - separation)
                    var mid = point, a = V3.zero, b = V3.zero
                    mid[k] += half * Float(sign)
                    a[(k + 1) % 3] = half
                    b[(k + 2) % 3] = half * Float(sign)
                    mesh.triangle(mid-a-b, mid+a-b, mid+a+b, color)
                    mesh.triangle(mid+a+b, mid-a+b, mid-a-b, color)
                }
            }
        }
        return Preview(mesh: mesh, metrics: [
            ("Source faces", "\(scene.triangles)"),
            ("Preview cells", "\(scene.cells.count)"),
            ("Preview step", String(format:"%.2f cm",scene.voxelSize * 100)),
            ("Tree depth", "\(scene.depth)")
        ], curves: [Array(layers.prefix(extent.z + 1))], labels: ["Occupied cells by Z slice"])
    }

    static func baked(_ project: Project) throws -> Octree {
        if project.isOctree, let data = project.input { return try Octree(data: data) }
        return try Octree(data:Octree.encode(grid(project, preview:false)))
    }

    public static func export(_ project: Project, to url: URL) throws {
        try baked(project).bytes.write(to: url, options: .atomic)
    }

    public static func run(_ arguments: [String]) throws -> String {
        if arguments.contains("--help") { return help }
        guard let command = arguments.first, arguments.count >= 2 || command == "compare" else { throw StudioError(help) }
        func format(_ data: [String:Any]) throws -> String {
            if arguments.contains("--json") {
                let result = try JSONSerialization.data(withJSONObject:data,options:[.prettyPrinted,.sortedKeys])
                return String(decoding:result,as:UTF8.self)
            }
            return data.keys.sorted().map { key in
                key.replacingOccurrences(of:"_",with:" ").capitalized + "\t" + String(describing:data[key]!)
            }.joined(separator:"\n")
        }
        func value(_ flag: String) throws -> String {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { throw StudioError(help) }
            return arguments[i + 1]
        }
        switch command {
        case "compare":
            var project = Project()
            if arguments.count > 1 && !arguments[1].hasPrefix("--") {
                let url = URL(fileURLWithPath:arguments[1])
                let bytes = try Data(contentsOf:url)
                if url.pathExtension == Studio.projectExtension { project = try Project.read(bytes) }
                else { project.inputName = url.lastPathComponent; project.input = bytes }
            }
            let width = arguments.contains("--width") ? Int(try value("--width")) : 128
            guard let width, (8...512).contains(width) else { throw StudioError("Choose a comparison width of 8–512 pixels.") }
            return try format(DepthComparison.run(project,width:width))
        case "bake","demo":
            var project = Project()
            if command == "bake" {
                let input = URL(fileURLWithPath: arguments[1])
                project.inputName = input.lastPathComponent
                project.input = try Data(contentsOf: input)
            }
            if arguments.contains("--cell-cm") {
                guard let cm = Double(try value("--cell-cm")), (0.5...100).contains(cm) else { throw StudioError(help) }
                project["cell"] = cm
            }
            if arguments.contains("--fit") { project["fit"] = 1 }
            let out = try value("--out")
            try export(project,to: URL(fileURLWithPath: out))
            return out
        case "inspect", "render":
            let tree = try Octree(data: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
            if command == "inspect" {
                let object: [String:Any] = ["version":1, "depth":tree.depth, "nodes":tree.nodes, "nodes_per_level":tree.levelCounts,
                                            "voxels":tree.leaves, "chunks":tree.chunks, "voxel_size_m":tree.cell,
                                            "bytes_per_voxel":Double(tree.bytes.count) / Double(tree.leaves),
                                            "origin_m":[tree.origin.x,tree.origin.y,tree.origin.z]]
                return try format(object)
            }
            let out = try value("--out")
            let width = arguments.contains("--width") ? Int(try value("--width")) : 256
            guard let width, (8...2048).contains(width) else { throw StudioError("Choose a width of 8–2048 pixels.") }
            try tree.render(width:width).write(to:URL(fileURLWithPath:out),options:.atomic)
            return out
        default: throw StudioError(help)
        }
    }
}

public extension Project {
    var isOctree: Bool { input != nil && inputName?.lowercased().hasSuffix(".svo") == true }
}
