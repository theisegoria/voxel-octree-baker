import Darwin
import Foundation
import SVOReader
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
    static let meshExtensions = ["obj", "gltf", "glb"]
    public static let inputExtensions = meshExtensions + ["svo", "terrain"]
    public static let outputExtension = "svo"
    public static let help = """
      svo-bake demo [--solid] --out new.svo
      Demo outputs require a new path. Export can replace a separate baked file.
      glTF and GLB use the base mesh by default. Use --pose-seconds N [--pose-clip I]
      to sample a morph animation (zero-based clip, default 0). --base-mesh clears a saved pose.
      svo-bake import-scan <room.voxelscan> [--cell-cm N] [--partitioned] [--solid] --out <new.svoproject>
      Keep the capture inside the project folder. Only closed scans can request solid fill.
      svo-bake scan-gltf <room.voxelscan> --out <new.gltf>
      Export a portable mesh with the original triangle colours as standard COLOR_0.
      svo-bake bake <folder.terrain> [--cell-cm 100] [--dig x,z,cm] --out ground.svo
      svo-bake recipe <folder.terrain> [--dig x,z,cm] --out ground.svoproject
      svo-bake compare <folder.terrain|ground.svoproject> [--dig x,z,cm] [--json]
      svo-bake digs <folder.terrain|ground.svoproject> [--tick N] [--json]
      Print Terrain Studio --dig arguments at tick 0–120 (default: snapshot tick or 0), or --json for the cut ledger.
      svo-bake route <folder.terrain|ground.svoproject> [--from x,z --to x,z] [--json] [--out new-folder]
      Compare source, excavated and voxel routes. Defaults: --max-grade-pct 35 --max-depth-mm 450.
      For bake, recipe, compare, stream, route and digs, repeat --excavate x,z,radius,cm,flat|bowl
      to lower a disc of radius 1–12 m. Protected, empty and out-of-region samples are skipped.
      Add --region x,z,width to select a square of 1–1024
      columns from a .terrain height map. Digs and placement use the original sample coordinates.
      Terrain 1.0–1.2 uses height columns and repeatable digs. Terrain 1.3 uses its combined cave mesh.
      svo-bake bake <caves.terrain> --sdf [--cell-cm N] --out caves.svo
      Add --sdf-below-zero to bake, stream or compare with --sdf to include signed Y brick rows.
      With --sdf, bake, recipe, compare and stream read the Terrain 1.3 distance bricks directly
      as a solid volume. The cell size is the volume cell divided by 1, 2, 4 or 8, up to 100 cm.
      Repeat --edit cut,x,y,z,r or --edit cut-box,x,y,z,halfExtent in world metres.
      For a tunnel use --edit cut-capsule,x,y,z,endX,endY,endZ,r.
      Surface path for bake, demo, compare, pack and recipe: --gpu or --cpu (default CPU).
      Large bakes: add --partitioned to bake, demo, pack, recipe, refine, compare or stream. It bakes one
      depth-five block at a time, streams the file and matches the single-pass bytes.
      It works with --solid, --edit and --brick, with edit-log, append and replay, and with
      terrain columns, --dig and --sdf distance bricks. On a mesh, --gpu lets Metal test the
      surface coverage of each block. Refinement requires CPU surface coverage.
      svo-bake profile-surface [--source] [--samples 9] [--json]
      Mesh scale: --scale 0.001...4 (default 1).
      svo-bake pack <scene.obj|scene.gltf|scene.glb> [--cell-cm 5] [--partitioned] [--solid] [--edit op,x,y,z,r] --out <new.svobake>
      svo-bake pack <source.svoproject> --scene <matching.obj|matching.gltf|matching.glb> --out <new.svobake>
      svo-bake inspect <recipe.svobake> [--json]
      svo-bake resolve <recipe.svobake> --out <new.svoproject>
      svo-bake relink <recipe.svobake> --scene <replacement.obj|replacement.gltf|replacement.glb> --out <new.svobake>
      svo-bake bake <recipe.svobake> --out <new.svo>
      Portable recipes also work with compare, edit-log, append and replay.
      svo-bake recipe <scene.obj|scene.gltf|scene.glb|source.svoproject> --solid [--edit cut,x,y,z,r] --out edited.svoproject
      Solid options for bake, demo, compare and recipe: --solid, repeatable --edit op,x,y,z,r in metres.
      --shell-parity leaves nested cavities open and cancels overlaps. --shell-union restores the default.
      Either option enables solid fill. Exporting a parity recipe requires a reader that supports project v2.
      Operations: cut, add, paint or roughness. Append -box for a cube with half-extent r.
      For -capsule use op,x,y,z,endX,endY,endZ,r. Coordinates are in scaled world metres.
      Append ,amber (default), ,slate or ,chalk for additions or colour paint. Roughness requires ,0 to ,255.
      Brick brushes: --edit add-brick,x,y,z,halfExtent[,material] or cut-brick,x,y,z,halfExtent with
      --brick <brush.i16>, 512 signed 16-bit distance samples. One brush file serves every brick edit of a command.
      svo-bake brick <caves.terrain> [--at bx,by,bz --out <new.i16>] [--json]   List or extract Terrain 1.3 dense bricks.
      svo-bake removed-cells <mesh|recipe> --step N --out <new.ply> [--solid] [--edit ...] [--partitioned] [--cpu|--gpu] [--json]
      svo-bake edit-impact <mesh|recipe> [--solid] [--edit ...] [--partitioned] [--cpu|--gpu] [--json]
      svo-bake repaint <solid.svoproject|solid.svobake> --edit paint,x,y,z,r,slate [--json] --out <new.svo>
      svo-bake edit-log <solid.svoproject> [--edit op,x,y,z,r] --out <new.svoedits>
      svo-bake append <solid.svoproject> <log.svoedits> --edit op,x,y,z,r [--expect-count N]
      svo-bake replay <solid.svoproject> <log.svoedits> [--expect-count N] --out <new.svo|new.svoproject>
      svo-bake inspect <log.svoedits> [--json]
      svo-bake bake <scene.gltf|scene.glb|scene.obj|source.svoproject> [--cell-cm 2] [--fit] --out file.svo
      svo-bake inspect <file.svo> [--json]
      svo-bake coverage <scene.obj|scene.gltf|scene.glb|source.svoproject> [--cell-cm 2] [--scale N] [--fit]
                        [--against file.svo | --partitioned --cpu|--gpu] [--json] [--require-pass]
      svo-bake irradiance <file.svo|source.svoproject> --field <file.nlight> [--gains 1,0.5,...] [--reference samples.f32] --out <new-folder> [--json]
      svo-bake compare [scene.obj|scene.gltf|scene.glb|sample.svoproject] [--cell-cm 2] [--fit] [--width 128] [--refine] [--json]
      Compare views: repeat --view +x, -x, +y, -y, +z, -z, axes (all six), ortho:dx,dy,dz or
      persp:eyeX,eyeY,eyeZ,targetX,targetY,targetZ,fovDegrees in scaled world metres. Without --view,
      the original +Z comparison and its output are unchanged.
      svo-bake refine <scene.obj|scene.gltf|scene.glb|source.svoproject|folder.terrain> [--cell-cm 2] [--fit] [--partitioned] --out <new-folder>
      svo-bake cast <refined-folder> --ray x,y,z,dx,dy,dz [--json]
      Refinement uses CPU triangle surfaces only. Ray origins and distances are in scaled world metres.
      svo-bake render <file.svo> [--width 256] --out view.ppm
      svo-bake stream <any bake input|file.svo> [bake options] [--previous old.svo] [--incremental | --full-rebuild] [--json] --out next.svo
      You can replace --previous. Keep the primary input separate and save outside the source terrain bundle.
      svo-bake occluders <solid-v2.svo> [--source original.svoproject] [--cap 256] --out scene.svoocc [--json]
      Without --source, occlusion is safe only for the voxel solid. A matching source checks mesh interiors.
      svo-bake density <solid-v2.svo> [--factor 4] [--occupancy | --source original.svoproject] --out scene.svodensity [--json]
      svo-bake farfield <snapshot.svo> [--level 5] [--merge] --out scene.svofar [--json]
      svo-bake flatten <stream.svo> --out version1.svo
      Stream writes the optional SVOB version 2 layout with per-chunk versions. With --previous,
      unchanged chunks keep their bytes and version. Ordinary octree exports keep SVOB version 1.
    """

    static func grid(_ project: Project, preview: Bool, library: MetalVoxelizer.Library = .automatic,
                     collecting: RemovalCollector? = nil) throws -> Grid {
        try Grid(Triangle.scene(project), size: Float(project["cell"]) / 100,
                 limit: preview ? 40 : 1024, scale: Float(project["scale"]), fit: preview || project["fit"] > 0.5,
                 solid: project.solid == true, shellParity: project.shellParity == true,
                 edits: project.edits ?? [], metal: project.metal == true,library:library, collecting:collecting)
    }

    /// Fail unless the recipe bakes to an occupied tree. A partitioned recipe
    /// runs its own baker and keeps nothing, so its size is not limited here.
    static func checkBake(_ project: Project) throws {
        if project.partitioned == true, !project.isOctree, !project.isTerrain { try PartitionedBake.validate(project) }
        else { _ = try grid(project,preview:false) }
    }

    /// Decode the candidate before replacing the active document. A mesh may
    /// still need a coarser export resolution after a successful import.
    public static func importing(_ data: Data, named name: String, into project: Project) throws -> Project {
        var next = project
        next.setMorphPose(nil)
        next.terrain = nil
        next.volume = nil
        next.terrainDigs = nil
        next.solid = nil
        next.edits = nil
        next.input = data
        next.inputName = name
        next.name = URL(fileURLWithPath:name).deletingPathExtension().lastPathComponent
        if next.isOctree { _ = try Octree.reading(data) }
        else { _ = try grid(next,preview:true) }
        return next
    }

    public static func preview(_ project: Project, mode: Int, time: Double, previous: Preview? = nil) throws -> Preview {
        if mode == 4 || project.isOctree || project.isTerrain {
            var publication: SolidPublication?
            if let prior = previous?.publication, prior.stream.depth > 6 {
                var prefix = project
                prefix.edits = prior.state.recipe.edits
                let old = prefix.edits ?? [], all = project.edits ?? []
                if prefix == prior.state.recipe, all.starts(with:old), all.count > old.count {
                    publication = try prior.appending(Array(all.dropFirst(old.count)))
                }
            }
            let painted = try publication?.state ?? previous?.solidPaint?.extending(to:project)
            let (tree, stats): (Octree,SolidStats?)
            if let painted { (tree,stats) = (painted.tree,painted.stats) }
            else { (tree,stats) = try bakeWithStats(project) }
            var metrics: [(String,String)] = [
                ("Occupied cells", String(tree.leaves)),
                ("Cell size", String(format:"%.2f cm",tree.cell * 100)),
                ("Tree depth", String(tree.depth)),
                ("Chunks", String(tree.chunks)),
                ("Nodes",String(tree.nodes)), ("Bytes",String(tree.bytes.count))
            ]
            if project.isVolume {
                metrics.append(("Source width", String(project.terrainWidth)))
                metrics.append(("Volume cell", String(format:"%g m",project.volumeCellM)))
                metrics.append(("Distance bricks", String(tree.terrainMetadata["brick_count"] as? Int ?? 0)))
                if let removed = tree.terrainMetadata["removed_cells"] as? Int {
                    metrics.append(("Removed cells", String(removed)))
                }
            } else if project.isTerrain {
                metrics.append(("Source width", String(project.terrainWidth)))
                metrics.append(("Removed ground", "\((tree.terrainMetadata["removed_ground_cm"] as? Int ?? 0)*10) L"))
                metrics.append(("Removed cells", String(tree.terrainMetadata["removed_cells"] as? Int ?? 0)))
            } else if !project.isOctree {
                metrics.append(("Surface path", surfacePath(project)))
            }
            if let stats {
                metrics.append(("Interior cells", String(stats.filled)))
                metrics.append(("Removed cells", String(stats.removed)))
                metrics.append(("Added cells", String(stats.added)))
                metrics.append(("Painted cells", String(stats.painted)))
            }
            if let work = painted?.work {
                metrics.append(("Painted chunks", String(work.prefixes.count)))
                metrics.append(("Leaf writes", String(work.leafWrites)))
            }
            var view = Preview(mesh: Mesh(), metrics: metrics)
            if let stats { view.solidPaint = painted ?? SolidPaint(recipe:project,tree:tree,stats:stats) }
            if publication == nil, let state = view.solidPaint, tree.depth > 6,
               tree.leaves <= PartitionedBake.residentLeafLimit {
                let materials = try Solid.interiorMaterials(Triangle.scene(project))
                if materials.count <= StreamedOctree.materialLimit {
                    let data = try StreamedOctree.encode(tree,solid:true,materials:materials)
                    let stream = try StreamedOctree(data:data)
                    let shared = SolidPaint(recipe:state.recipe,tree:stream.tree,stats:state.stats,work:state.work)
                    publication = SolidPublication(state:shared,stream:stream)
                    view.solidPaint = shared
                }
            }
            view.publication = publication
            let snapshot = publication?.stream.tree ?? tree
            view.engineSnapshot = EngineExportSnapshot(project:project,tree:snapshot,stats:stats)
            view.octree = snapshot.bytes
            return view
        }
        let scene = try grid(project, preview: true)
        let positions = scene.cells.keys.sorted().map { ($0, Grid.position($0)) }
        // A forced origin gap is empty space, not part of the model. Frame
        // the occupied range in that case only. Keep the actual Morton keys.
        var first = SIMD3<Int>(repeating: scene.fittedOriginGap ? (1 << scene.depth) - 1 : 0)
        var extent = SIMD3<Int>(repeating: 0)
        var layers = [Float](repeating: 0, count: 1 << scene.depth)
        for (_, p) in positions {
            for k in 0..<3 {
                first[k] = min(first[k],p[k])
                extent[k] = max(extent[k],p[k])
            }
            layers[p.z] += 1
        }
        let center = (V3(first) + V3(extent)) * 0.5
        let span = Float(max(extent.x-first.x,extent.y-first.y,extent.z-first.z) + 1)
        let unit = 2.1 / span, separation = Float(project["gap"])
        let last = first.z + Int(Double(extent.z-first.z) * project["clip"])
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
                let d = Float(p.z-first.z) / Float(max(1,extent.z-first.z))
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
            ("Surface path", surfacePath(project)),
            ("Source faces", "\(scene.triangles)"),
            ("Preview cells", "\(scene.cells.count)"),
            ("Preview step", String(format:"%.2f cm",scene.voxelSize * 100)),
            ("Tree depth", "\(scene.depth)")
        ], curves: [Array(layers[first.z...extent.z])], labels: ["Occupied cells by Z slice"])
    }

    private static func surfacePath(_ project: Project) -> String {
        project.partitioned == true ? (project.metal == true ? "Metal, partitioned" : "CPU, partitioned")
            : (project.metal == true ? "Metal" : "CPU")
    }

    static func baked(_ project: Project) throws -> Octree {
        try bakeWithStats(project).0
    }

    static func bakeWithStats(_ project: Project) throws -> (Octree, SolidStats?) {
        if project.partitioned == true, !project.isOctree {
            // Read from a temporary file: the ray preview and edit-log checksums have no in-memory leaf limit.
            let (tree,report) = try MappedBake.project(project)
            return (tree, report.solid)
        }
        if project.isVolume { return (try Octree(data:VolumeField(project).encode()),nil) }
        if project.isTerrain { return (try Octree(data:TerrainColumns(project).encode()),nil) }
        if project.isOctree, let data = project.input {
            guard project.solid != true && (project.edits ?? []).isEmpty else {
                throw StudioError("Baked files are read-only. Use the original mesh for solid edits.")
            }
            return (try Octree.reading(data), nil)
        }
        let scene = try grid(project, preview:false)
        return (try Octree(data:Octree.encode(scene)), scene.solidStats)
    }

    /// Only an immutable preview of this exact recipe may bypass the bake.
    /// Without one, partitioned meshes and terrain stream directly to disk.
    public static func export(_ project: Project, to url: URL, snapshot: EngineExportSnapshot? = nil) throws {
        try Task.checkCancellation()
        if let snapshot, snapshot.matches(project) {
            try snapshot.snapshotBytes.write(to: url, options: .atomic)
        } else if project.partitioned == true, !project.isOctree {
            try PartitionedBake.write(project, to: url)
        } else if project.isOctree, let data = project.input {
            // An imported snapshot of either version is copied as validated.
            _ = try Octree.reading(data)
            try Task.checkCancellation()
            try data.write(to: url, options: .atomic)
        } else {
            let tree = try baked(project)
            try Task.checkCancellation()
            try tree.bytes.write(to: url, options: .atomic)
        }
    }

    /// SVOB version 2 bytes for `project`. Pass the previous stream of the same
    /// grid to keep the versions of unchanged chunks.
    static func streamed(_ project: Project, previous: Data? = nil, restartOnNewGrid: Bool = false) throws -> StreamedOctree {
        try streamed(project,over:previous.map { try StreamedOctree(data:$0) },restartOnNewGrid:restartOnNewGrid)
    }

    private static func streamed(_ project: Project, over previous: StreamedOctree?, restartOnNewGrid: Bool,
                                 snapshot: EngineExportSnapshot? = nil) throws -> StreamedOctree {
        var before = previous
        let tree: Octree
        if let snapshot, snapshot.matches(project) { tree = snapshot.tree }
        else { tree = try baked(project) }
        // Version 2 streams are still encoded in memory.
        guard project.partitioned != true || tree.leaves <= PartitionedBake.residentLeafLimit else {
            throw StudioError("This partitioned scene is too large to hold in memory. Export it from the Mesh view or with svo-bake bake.")
        }
        if restartOnNewGrid, before?.sharesGrid(with:tree) == false { before = nil }
        var solid = false, materials = [[UInt8]]()
        if project.isOctree, let info = tree.reader?.stream {
            (solid,materials) = (info.solid,info.materialBytes)
        } else if project.solid == true, !project.isOctree, !project.isTerrain {
            solid = true
            materials = try Solid.interiorMaterials(Triangle.scene(project))
        }
        return try StreamedOctree(data:StreamedOctree.encode(tree,solid:solid,materials:materials,previous:before))
    }

    /// Publish a version 2 stream. A valid stream of the same grid already at
    /// `url` becomes the previous generation. Returns the published generation.
    @discardableResult
    public static func exportStream(_ project: Project, to url: URL, publication: SolidPublication? = nil,
                                    snapshot: EngineExportSnapshot? = nil) throws -> Int {
        try Task.checkCancellation()
        let previous = try? StreamedOctree(data:Data(contentsOf:url))
        let next: StreamedOctree
        if let publication, publication.state.recipe == project {
            let compatible = previous?.sharesGrid(with:publication.state.tree) == true
            next = try publication.stream.republished(over:compatible ? previous : nil)
        } else {
            next = try streamed(project,over:previous,restartOnNewGrid:true,snapshot:snapshot)
        }
        try Task.checkCancellation()
        try next.bytes.write(to:url,options:.atomic)
        return next.generation
    }

    static func streamSummary(_ stream: StreamedOctree) -> [String:Any] {
        let live = stream.entries.filter { !$0.isEmpty }
        return ["version":2,"generation":stream.generation,"solid":stream.solid,"interior_materials":stream.materials.count,
                "chunks":live.count,"empty_entries":stream.entries.count-live.count,
                "chunks_at_generation":live.filter { $0.version == stream.generation }.count,
                "emptied_at_generation":stream.entries.filter { $0.isEmpty && $0.version == stream.generation }.count,
                "bytes":stream.bytes.count]
    }

    public static func run(_ arguments: [String]) throws -> String {
        if arguments.contains("--help") { return help }
        if arguments.first == "irradiance" { return try VoxelIrradiance.command(arguments) }
        guard let command = arguments.first, arguments.count >= 2 || command == "compare" || command == "profile-surface" else { throw StudioError(help) }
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
        func validateFlags(after start:Int, values:Set<String>, switches:Set<String>) throws {
            var values = values, switches = switches
            if ["pack","bake","recipe","stream","coverage","compare","refine","edit-impact","removed-cells"].contains(command) {
                values.formUnion(["--pose-seconds","--pose-clip"])
                switches.insert("--base-mesh")
            }
            var seen = Set<String>(), i = start
            while i < arguments.count {
                let key = arguments[i]
                guard key == "--edit" || key == "--dig" || key == "--excavate" || key == "--view" || seen.insert(key).inserted else { throw StudioError("Duplicate option " + key) }
                if values.contains(key) {
                    guard i + 1 < arguments.count, !arguments[i+1].hasPrefix("--") else { throw StudioError(help) }
                    i += 2
                } else if switches.contains(key) { i += 1 }
                else { throw StudioError("Unexpected option " + key + "\n" + help) }
            }
        }
        // One brush file per command. Every brick edit on the line stamps it.
        func parsedEdits() throws -> [VolumeEdit] {
            let brick = arguments.contains("--brick") ? try BrickBrush.read(URL(fileURLWithPath:value("--brick"))) : nil
            let list = try arguments.indices.filter { arguments[$0] == "--edit" }.map { index in
                guard index + 1 < arguments.count else { throw StudioError(help) }
                return try VolumeEdit.parse(arguments[index+1],brick:brick)
            }
            guard brick == nil || list.contains(where:{ $0.operation.isBrick }) else {
                throw StudioError("--brick needs an add-brick or cut-brick edit.")
            }
            return list
        }
        let belowZero = arguments.contains("--sdf-below-zero")
        func applyGridOptions(_ project: inout Project) throws {
            if arguments.contains("--pose-seconds") || arguments.contains("--pose-clip") || arguments.contains("--base-mesh") {
                let mesh = Engine.recipeMeshExtension(project)
                let kind = mesh ?? (arguments[1] as NSString).pathExtension.lowercased()
                guard ["glb","gltf"].contains(kind), mesh != nil || command == "pack" || command == "recipe" else {
                    throw StudioError("Choose a glTF or GLB mesh with a morph animation.")
                }
                if arguments.contains("--base-mesh") {
                    guard !arguments.contains("--pose-seconds"), !arguments.contains("--pose-clip") else {
                        throw StudioError("Choose a morph pose or the base mesh.")
                    }
                    project.setMorphPose(nil)
                } else {
                    let clip = arguments.contains("--pose-clip") ? Int(try value("--pose-clip")) : 0
                    guard let clip, clip >= 0, arguments.contains("--pose-seconds"),
                          let seconds = Double(try value("--pose-seconds")), seconds >= 0, Float(seconds).isFinite else {
                        throw StudioError("Use a nonnegative clip index and time in seconds.")
                    }
                    project.setMorphPose(MorphPose(clip:clip,seconds:seconds))
                }
            }
            if belowZero {
                guard arguments.contains("--sdf"), project.isVolume, ["bake","stream","compare"].contains(command) else {
                    throw StudioError("Use --sdf-below-zero with --sdf on bake, compare or stream. Recipes keep the zero-plane crop.")
                }
            }
            let parity = arguments.contains("--shell-parity"), union = arguments.contains("--shell-union")
            if parity || union {
                guard parity != union else { throw StudioError("Choose one solid fill rule.") }
                guard !project.isTerrain && !project.isOctree else {
                    throw StudioError("Shell fill rules require a triangle mesh.")
                }
                project.solid = true
                project.setShellParity(parity)
            }
            guard !arguments.contains("--region") || project.terrain != nil else {
                throw StudioError("Choose a .terrain height map to import a region.")
            }
            let gpu = arguments.contains("--gpu"), cpu = arguments.contains("--cpu")
            guard !(gpu && cpu) else { throw StudioError("Choose either --gpu or --cpu.") }
            let hasDigs = arguments.contains("--dig") || arguments.contains("--excavate")
            if project.isTerrain {
                guard !gpu, !arguments.contains("--fit"), !arguments.contains("--brick"),
                      project.isVolume || !arguments.contains("--edit"),
                      !arguments.contains("--solid"), !arguments.contains("--width"), !arguments.contains("--scale") else {
                    throw StudioError("Terrain columns use the CPU. Choose --cell-cm or --dig instead of mesh controls.")
                }
                guard !project.isVolume || !hasDigs else {
                    throw StudioError("Digs apply to height columns. Use --edit cut, cut-box or cut-capsule on distance bricks.")
                }
            } else if hasDigs {
                throw StudioError("Digs require a terrain bundle or an imported terrain project.")
            }
            if gpu || cpu {
                guard !project.isOctree else { throw StudioError("A baked octree has no triangle surface to process.") }
                project.metal = gpu ? true : nil
            }
            if arguments.contains("--partitioned") {
                guard !project.isOctree else {
                    throw StudioError("Partitioned bakes need a mesh or terrain source, not a baked file.")
                }
                project.partitioned = true
            }
            if arguments.contains("--scale") {
                guard !project.isOctree, let scale = Double(try value("--scale")), (0.001...4).contains(scale) else {
                    throw StudioError("Use --scale between 0.001 and 4 on a source mesh.")
                }
                project["scale"] = scale
            }
            if arguments.contains("--cell-cm") {
                guard let cm = Double(try value("--cell-cm")), (0.5...100).contains(cm) else { throw StudioError(help) }
                project["cell"] = cm
            }
            if hasDigs, let terrain = project.terrain {
                guard let edge = Int(exactly: project["cell"]) else { throw StudioError("Use a whole-centimetre voxel edge for terrain columns.") }
                var ledger = try TerrainDigLedger(source: terrain, edge: edge, digs: project.terrainDigs ?? [])
                for index in arguments.indices where arguments[index] == "--dig" || arguments[index] == "--excavate" {
                    guard index + 1 < arguments.count else { throw StudioError(help) }
                    let text = arguments[index+1]
                    if arguments[index] == "--dig" { try ledger.record(TerrainDig.parse(text)) }
                    else { try ledger.record(TerrainExcavation.parse(text)) }
                }
                project.terrainDigs = ledger.effects.map(\.dig)
            }
            if arguments.contains("--fit") { project["fit"] = 1 }
            let edits = try parsedEdits()
            if project.isVolume {
                if !edits.isEmpty { project.edits = (project.edits ?? []) + edits }
                try VolumeSource.validateCuts(project.edits ?? [])
                return
            }
            if arguments.contains("--solid") || !edits.isEmpty {
                guard !project.isOctree else { throw StudioError("Use the original mesh to edit a read-only octree.") }
                project.solid = true
                if !edits.isEmpty {
                    project.edits = (project.edits ?? []) + edits
                    try VolumeEdit.validate(project.edits ?? [])
                }
            }
        }
        func destination() throws -> String {
            let out = try value("--out")
            guard command != "demo" else { return out }
            let input = URL(fileURLWithPath:arguments[1]).resolvingSymlinksInPath()
            let destination = URL(fileURLWithPath:out)
            let output = destination.resolvingSymlinksInPath()
            if input.pathExtension.lowercased() == "terrain" {
                // A new file has no identity yet. Check the directory it would
                // be created in, even through an alias or a case variant.
                let folder = destination.deletingLastPathComponent().resolvingSymlinksInPath()
                var relationship = FileManager.URLRelationship.other
                try FileManager.default.getRelationship(&relationship, ofDirectoryAt:input, toItemAt:folder)
                guard relationship == .other, !output.path.hasPrefix(input.path + "/") else {
                    throw StudioError("Choose an output outside the source terrain bundle.")
                }
            }
            // The primary input is read-only. A separate --previous may still
            // be updated in place, as intended for live streams.
            var source = stat(), target = stat()
            let sameFile = fstatat(AT_FDCWD, arguments[1], &source, 0) == 0 &&
                fstatat(AT_FDCWD, out, &target, 0) == 0 &&
                source.st_dev == target.st_dev && source.st_ino == target.st_ino
            guard input != output, !sameFile else {
                throw StudioError("Choose a separate output path to preserve the source file.")
            }
            try OutputFile.check(destination,replacing:command == "recipe" ? nil : command == "render" ? .image : .octree)
            return out
        }
        func load(_ input: URL) throws -> Project {
            if arguments.contains("--region") {
                guard input.pathExtension.lowercased() == "terrain", !arguments.contains("--sdf") else {
                    throw StudioError("Use --region with an original .terrain height map.")
                }
                let region = try TerrainRegion.parse(value("--region"))
                return try TerrainSource.importing(input,into:Project(),region:region)
            }
            if input.pathExtension.lowercased() == "svobake" {
                let url = PortableRecipe.location(input.path)
                return try PortableRecipe.load(url).resolve(at:url)
            }
            let direct = arguments.contains("--sdf")
            if input.pathExtension.lowercased() == "terrain" {
                return try TerrainSource.importing(input,into:Project(),distanceBricks:direct)
            }
            let bytes = try Data(contentsOf:input)
            if input.pathExtension.lowercased() == Studio.projectExtension {
                let project = try Project.read(bytes)
                guard !direct || project.isVolume else {
                    throw StudioError("Use --sdf with a Terrain 1.3 .terrain bundle or a project saved from one.")
                }
                return project
            }
            guard !direct else { throw StudioError("Use --sdf with a Terrain 1.3 .terrain bundle or a project saved from one.") }
            var project = Project()
            project.name = input.deletingPathExtension().lastPathComponent
            project.inputName = input.lastPathComponent
            project.input = bytes
            return project
        }
        if command == "scan-gltf" {
            try validateFlags(after:2,values:["--out"],switches:[])
            let out = try value("--out")
            try exportScanGLTF(URL(fileURLWithPath:arguments[1]).absoluteURL,to:URL(fileURLWithPath:out).absoluteURL)
            return out
        }
        if command == "import-scan" {
            try validateFlags(after:2,values:["--out","--cell-cm"],switches:["--solid","--partitioned","--shell-parity"])
            let out = try value("--out")
            var cell: Double?
            if arguments.contains("--cell-cm") {
                guard let number = Double(try value("--cell-cm")) else {
                    throw StudioError("Choose a cell size in centimetres.")
                }
                cell = number
            }
            try importScan(URL(fileURLWithPath:arguments[1]).absoluteURL,to:URL(fileURLWithPath:out).absoluteURL,cellCM:cell,
                           solid:arguments.contains("--solid"),partitioned:arguments.contains("--partitioned"),
                           shellParity:arguments.contains("--shell-parity"))
            return out
        }
        let portableOutput = command == "recipe" && arguments.firstIndex(of:"--out").map {
            $0+1 < arguments.count && arguments[$0+1].lowercased().hasSuffix(".svobake")
        } == true
        if command == "pack" || portableOutput {
            let input = PortableRecipe.location(arguments[1])
            let embedded = input.pathExtension.lowercased() == Studio.projectExtension
            var values: Set<String> = ["--out","--cell-cm","--scale","--edit","--brick"]
            if embedded { values.insert("--scene") }
            try validateFlags(after:2,values:values,switches:["--solid","--shell-parity","--shell-union","--fit","--cpu","--gpu","--partitioned"])
            let scene = try embedded ? PortableRecipe.location(value("--scene")) : input
            var settings = try embedded ? load(input) : Project()
            try applyGridOptions(&settings)
            let out = try value("--out")
            if embedded {
                try exportRecipe(settings,matching:scene,to:PortableRecipe.location(out))
            } else {
                try PortableRecipe.pack(scene:scene,settings:settings,matchingEmbedded:false,to:PortableRecipe.location(out))
            }
            return out
        }
        switch command {
        case "export" where arguments.count == 4 && arguments[2] == "--out":
            let out = try destination()
            let data = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
            try export(Project.read(data), to: URL(fileURLWithPath: out))
            return out
        case "removed-cells":
            try validateFlags(after:2,values:["--cell-cm","--scale","--edit","--brick","--step","--out"],
                              switches:["--solid","--shell-parity","--shell-union","--fit","--gpu","--cpu","--partitioned","--json"])
            guard let step = Int(try value("--step")), step > 0 else { throw StudioError("Use --step with a positive cut number.") }
            let destination = URL(fileURLWithPath:try value("--out"))
            var project = try load(URL(fileURLWithPath:arguments[1]))
            try applyGridOptions(&project)
            let points = try removedCells(project,step:step)
            try points.save(to:destination)
            return try format(["sequence":points.sequence,"removed_cells":points.count,"cell_m":points.cellM,
                               "volume_m3":points.volumeM3,"bytes":points.ply.count])
        case "edit-impact":
            try validateFlags(after:2,values:["--cell-cm","--scale","--edit","--brick"],
                              switches:["--solid","--shell-parity","--shell-union","--fit","--gpu","--cpu","--partitioned","--json"])
            var project = try load(URL(fileURLWithPath:arguments[1]))
            try applyGridOptions(&project)
            let report = try editImpact(project)
            if arguments.contains("--json") { return String(decoding:try report.encoded(),as:UTF8.self) }
            var lines = ["Step\tOperation\tChanged\tBefore\tAfter\tVolume change (m³)"]
            for row in report.steps {
                lines.append("\(row.sequence)\t\(row.operation.rawValue)\t\(row.changed)\t\(row.before)\t\(row.after)\t\(row.volumeDeltaM3)")
            }
            lines.append("Occupied cells\t\(report.initial) → \(report.final)")
            return lines.joined(separator:"\n")
        case "repaint":
            try validateFlags(after:2,values:["--edit","--out"],switches:["--json"])
            let source = URL(fileURLWithPath:arguments[1])
            guard [Studio.projectExtension,"svobake"].contains(source.pathExtension.lowercased()) else {
                throw StudioError("Choose a solid .svoproject or .svobake. A baked .svo is read-only.")
            }
            let changes = try arguments.indices.filter { arguments[$0] == "--edit" }.map {
                try VolumeEdit.parse(arguments[$0+1])
            }
            return try format(repaint(load(source),edits:changes,to:URL(fileURLWithPath:value("--out"))))
        case "relink","resolve":
            try validateFlags(after:2,values:command == "relink" ? ["--out","--scene"] : ["--out"],switches:[])
            let input = PortableRecipe.location(arguments[1]), out = try value("--out")
            let output = PortableRecipe.location(out)
            if command == "relink" {
                try PortableRecipe.load(input).relink(scene:PortableRecipe.location(value("--scene")),to:output)
            } else {
                try importRecipe(input,to:output)
            }
            return out
        case "edit-log", "append", "replay":
            let input = URL(fileURLWithPath:arguments[1])
            guard [Studio.projectExtension,"svobake"].contains(input.pathExtension.lowercased()) else {
                throw StudioError("Use a solid .svoproject or .svobake recipe. Baked .svo files are read-only.")
            }
            let creating = command == "edit-log"
            guard creating || (arguments.count >= 4 && !arguments[2].hasPrefix("--")) else { throw StudioError(help) }
            let allowed: Set<String> = creating ? ["--edit","--brick","--out"] :
                (command == "append" ? ["--edit","--brick","--expect-count"] : ["--expect-count","--out"])
            try validateFlags(after:creating ? 2 : 3,values:allowed,switches:[])
            let source = try load(input)
            guard source.solid == true, !source.isOctree, !source.isTerrain else {
                throw StudioError("Enable Solid interiors on a source mesh before using edit logs.")
            }
            let additions = try parsedEdits()
            if creating {
                let out = try value("--out")
                var candidate = source
                candidate.edits = (source.edits ?? []) + additions
                try exportEditLog(candidate,to:URL(fileURLWithPath:out))
                return out
            }
            let path = URL(fileURLWithPath:arguments[2])
            var expected: Int?
            if arguments.contains("--expect-count") {
                guard let n = Int(try value("--expect-count")), (1...EditLog.limit).contains(n) else {
                    throw StudioError("Use an expected count between 1 and 128.")
                }
                expected = n
            }
            if command == "append" {
                let count = try EditLog.append(additions,to:path,source:source,expected:expected)
                return "\(count) edits · \(path.lastPathComponent)"
            }
            let out = try value("--out"), destination = URL(fileURLWithPath:out)
            guard ["svo",Studio.projectExtension].contains(destination.pathExtension.lowercased()) else {
                throw StudioError("Replay to a new .svo or .svoproject file.")
            }
            let replay = try EditLog.read(path).checkedProject(source,expected:expected)
            let snapshot = try baked(replay).bytes
            let result = try destination.pathExtension.lowercased() == "svo" ? snapshot : replay.encoded()
            try Task.checkCancellation()
            try EditLog.publish(result,to:destination)
            return out
        case "brick":
            try validateFlags(after:2,values:["--at","--out"],switches:["--json"])
            let bricks = try BrickBrush.bundle(URL(fileURLWithPath:arguments[1]))
            guard arguments.contains("--at") || arguments.contains("--out") else {
                // Bricks with no solid sample cannot be brushes and are left out.
                let rows: [[String:Any]] = try bricks.compactMap { brick in
                    guard let codes = try? BrickBrush.codes(brick.samples) else { return nil }
                    try Task.checkCancellation()
                    return ["index":[brick.index.x,brick.index.y,brick.index.z],
                            "solid_samples":codes.filter { $0 <= 0 }.count]
                }
                return try format(["dense_bricks":bricks.count,"brushes":rows])
            }
            let parts = try value("--at").split(separator:",",omittingEmptySubsequences:false).map { Int($0) }
            guard parts.count == 3, let x = parts[0], let y = parts[1], let z = parts[2],
                  let brick = bricks.first(where:{ $0.index == SIMD3(x,y,z) }) else {
                throw StudioError("Use --at bx,by,bz with the index of a dense brick. Run the command without --at to list them.")
            }
            _ = try BrickBrush.codes(brick.samples)
            let out = try destination()
            guard URL(fileURLWithPath:out).pathExtension.lowercased() == "i16" else { throw StudioError("Save the brick to a new .i16 file.") }
            try EditLog.publish(brick.samples,to:URL(fileURLWithPath:out))
            return out
        case "profile-surface":
            try validateFlags(after:1,values:["--samples"],switches:["--json","--source"])
            let count = arguments.contains("--samples") ? Int(try value("--samples")) : 9
            guard let count, (1...101).contains(count) else { throw StudioError("Use 1–101 warm samples.") }
            return try format(MetalVoxelizer.profile(arguments.contains("--source") ? .source:.automatic,
                                                     samples:count))
        case "coverage":
            try validateFlags(after:2,values:["--against","--cell-cm","--scale"],
                              switches:["--fit","--cpu","--gpu","--partitioned","--json","--require-pass"])
            var project = try load(URL(fileURLWithPath:arguments[1]))
            try applyGridOptions(&project)
            var snapshot: URL?
            if arguments.contains("--against") {
                guard !arguments.contains("--cpu"), !arguments.contains("--gpu"), !arguments.contains("--partitioned") else {
                    throw StudioError("Choose a saved snapshot or a bake backend for the coverage check.")
                }
                snapshot = URL(fileURLWithPath:try value("--against"))
            }
            let inspection = try SurfaceCoverage.inspect(project,against:snapshot)
            let report = inspection.report
            let json = arguments.contains("--json") ? String(decoding:try inspection.encoded(),as:UTF8.self) : nil
            if arguments.contains("--require-pass"), !report.passed {
                throw StudioError("Surface coverage failed. Missing cells: \(report.missingCells). Outside tolerance: \(report.outsideCells).",
                                  report:json)
            }
            if let json { return json }
            return [
                "Surface coverage\t\(report.passed ? "PASS" : "FAIL")",
                "Source triangles\t\(report.triangles)",
                "Degenerate triangles\t\(report.degenerateTriangles)",
                "Baked cells\t\(report.bakedCells)",
                "Matched cells\t\(report.matchedCells)",
                "Boundary extras\t\(report.boundaryCells)",
                "Missing cells\t\(report.missingCells)",
                "Outside tolerance\t\(report.outsideCells)"
            ].joined(separator:"\n")
        case "refine":
            try validateFlags(after:2,values:["--out","--cell-cm","--scale"],switches:["--fit","--cpu","--partitioned"])
            var project = try load(URL(fileURLWithPath:arguments[1]))
            try applyGridOptions(&project)
            let out = try destination()
            let scene = try RefinedScene.export(project,to:URL(fileURLWithPath:out))
            return "Wrote Scene.svo and Scene.svorefine with \(scene.referenceCount) triangle references."
        case "cast":
            try validateFlags(after:2,values:["--ray"],switches:["--json"])
            let tokens = try value("--ray").split(separator:",",omittingEmptySubsequences:false)
            let v = tokens.compactMap { Double($0) }
            guard tokens.count == 6, v.count == 6, v.allSatisfy(\.isFinite),
                  let direction = RefinedScene.unit([v[3],v[4],v[5]]) else {
                throw StudioError("Use six finite ray coordinates with a nonzero direction.")
            }
            let scene = try RefinedScene(directory:URL(fileURLWithPath:arguments[1]))
            let origin = SIMD3<Double>(v[0],v[1],v[2])
            guard let hit = scene.cast(from:origin,direction:direction) else { return try format(["hit":false]) }
            return try format(["hit":true,"distance_m":hit.distanceMeters,"triangle":hit.triangle,
                               "barycentric":[hit.barycentric.x,hit.barycentric.y,hit.barycentric.z],
                               "attribute":hit.attribute])
        case "route":
            guard arguments.count >= 2 else { throw StudioError(help) }
            try validateFlags(after: 2, values: ["--from", "--to", "--max-grade-pct", "--max-depth-mm", "--out",
                                                "--dig", "--excavate", "--region", "--cell-cm"], switches: ["--json"])
            var project = try load(URL(fileURLWithPath: arguments[1]))
            try applyGridOptions(&project)
            let grade = arguments.contains("--max-grade-pct") ? Int(try value("--max-grade-pct")) : 35
            let depth = arguments.contains("--max-depth-mm") ? Int(try value("--max-depth-mm")) : 450
            guard let grade, let depth, arguments.contains("--from") == arguments.contains("--to") else {
                throw StudioError("Choose both --from x,z and --to x,z, with whole grade and depth limits.")
            }
            let from = arguments.contains("--from") ? try TerrainRoutePlan.Point.parse(value("--from")) : nil
            let to = arguments.contains("--to") ? try TerrainRoutePlan.Point.parse(value("--to")) : nil
            let review = try TerrainRoutePlan(project).review(from: from, to: to, maxGradePercent: grade, maxDepthMM: depth)
            if arguments.contains("--out") { try review.export(to: URL(fileURLWithPath: destination())) }
            if arguments.contains("--json") { return String(decoding: try review.summary.json(), as: UTF8.self) }
            return review.summary.description
        case "digs":
            try validateFlags(after: 2, values: ["--tick","--dig","--excavate","--region","--cell-cm"], switches: ["--json"])
            var project = try load(URL(fileURLWithPath: arguments[1]))
            try applyGridOptions(&project)
            let tick = arguments.contains("--tick") ? Int(try value("--tick")) : project.terrainSnapshotTick
            guard let tick, (0...120).contains(tick), project.terrain != nil else {
                throw StudioError("Choose a terrain height map and a tick from 0 to 120.")
            }
            let columns = try TerrainColumns(project, leafLimit: .max)
            if arguments.contains("--json") { return try format(columns.ledger.report(tick: tick)) }
            return try project.terrainDigArguments(tick: tick).joined(separator: "\n")
        case "compare":
            var project = Project()
            if arguments.count > 1 && !arguments[1].hasPrefix("--") {
                let url = URL(fileURLWithPath:arguments[1])
                project = try load(url)
            }
            try validateFlags(after:arguments.count > 1 && !arguments[1].hasPrefix("--") ? 2 : 1,
                              values:["--cell-cm","--width","--edit","--brick","--dig","--excavate","--region","--scale","--view"],switches:["--fit","--json","--solid","--shell-parity","--shell-union","--gpu","--cpu","--refine","--partitioned","--sdf","--sdf-below-zero"])
            try applyGridOptions(&project)
            let refine = arguments.contains("--refine")
            if refine && project.isTerrain { throw StudioError("Use a triangle mesh for refinement, not terrain columns.") }
            let views = try arguments.indices.filter { arguments[$0] == "--view" }.flatMap { try ComparisonView.parse(arguments[$0+1]) }
            if !views.isEmpty && project.isTerrain { throw StudioError("Views apply to triangle meshes. Terrain comparison walks the whole tree.") }
            let split = project.partitioned == true
            if project.isVolume { return try format(VolumeField(project,partitioned:split,belowZero:belowZero).comparison(partitioned:split)) }
            if project.isTerrain {
                return try format(TerrainColumns(project,leafLimit:split ? .max : 8_000_000).comparison(partitioned:split))
            }
            let width = arguments.contains("--width") ? Int(try value("--width")) : 128
            guard let width, (8...512).contains(width) else { throw StudioError("Choose a comparison width of 8–512 pixels.") }
            return try format(DepthComparison.run(project,width:width,refine:refine,views:views))
        case "bake","demo","recipe":
            var project = Project()
            if command != "demo" {
                let input = URL(fileURLWithPath: arguments[1])
                project = try load(input)
            }
            try validateFlags(after:command == "demo" ? 1 : 2,values:["--out","--cell-cm","--edit","--brick","--dig","--excavate","--region","--scale"],switches:["--fit","--solid","--shell-parity","--shell-union","--gpu","--cpu","--partitioned","--sdf","--sdf-below-zero"])
            try applyGridOptions(&project)
            let out = try destination()
            let url = URL(fileURLWithPath: out)
            if command == "demo" {
                if arguments.count == 3 && !out.lowercased().hasSuffix(".svo") {
                    try EditLog.publish(project.encoded(), to: url)
                } else if project.partitioned == true {
                    try PartitionedBake.write(project, to: url, exclusive: true)
                } else {
                    try EditLog.publish(baked(project).bytes, to: url)
                }
            } else if belowZero {
                if project.partitioned == true {
                    try PartitionedBake.write(project,to:url,belowZero:true)
                } else {
                    let tree = try Octree(data:VolumeField(project,belowZero:true).encode())
                    try tree.bytes.write(to:url,options:.atomic)
                }
            } else if arguments[1].lowercased().hasSuffix(".svobake") {
                let expected = command == "recipe" ? Studio.projectExtension : "svo"
                guard url.pathExtension.lowercased() == expected else {
                    throw StudioError("Use a new .\(expected) destination.")
                }
                if command == "bake", project.partitioned == true {
                    try PartitionedBake.write(project,to:url,exclusive:true)
                    return out
                }
                let snapshot = try baked(project).bytes
                try EditLog.publish(command == "recipe" ? project.encoded() : snapshot,to:url)
            } else if command == "recipe" {
                guard url.pathExtension == Studio.projectExtension, !project.isOctree else {
                    throw StudioError("Save an editable mesh recipe to a .svoproject path.")
                }
                let split = project.partitioned == true
                if project.isVolume { _ = try VolumeField(project,partitioned:split) }
                else if project.isTerrain { _ = try TerrainColumns(project,leafLimit:split ? .max : 8_000_000) }
                else if project.shellParity == true { try checkBake(project) }
                else if project.partitioned == true { _ = try GridFrame(Triangle.scene(project),size:Float(project["cell"])/100,limit:1024,scale:Float(project["scale"]),fit:project["fit"] > 0.5) }
                else { _ = try grid(project, preview:false) }
                try EditLog.publish(project.encoded(),to:url)
            } else {
                try export(project,to:url)
            }
            return out
        case "stream":
            try validateFlags(after:2,values:["--out","--previous","--cell-cm","--edit","--brick","--dig","--excavate","--region","--scale"],
                              switches:["--fit","--solid","--shell-parity","--shell-union","--gpu","--cpu","--partitioned","--json","--sdf","--sdf-below-zero","--incremental","--full-rebuild"])
            var project = try load(URL(fileURLWithPath:arguments[1]))
            try applyGridOptions(&project)
            let out = try destination()
            guard URL(fileURLWithPath:out).pathExtension.lowercased() == "svo" else {
                throw StudioError("Stream to a .svo path other than the input.")
            }
            let previous = arguments.contains("--previous") ? try Data(contentsOf:URL(fileURLWithPath:value("--previous"))) : nil
            let stream: StreamedOctree
            if belowZero {
                guard !arguments.contains("--incremental") else { throw StudioError("Terrain volumes need a full stream rebuild.") }
                let split = project.partitioned == true
                let field = try VolumeField(project,partitioned:split,belowZero:true)
                let tree: Octree
                if split {
                    tree = try MappedBake.emitted {
                        try field.partitioned(spools:$0,leafLimit:PartitionedBake.residentLeafLimit,dry:false,emit:$1)
                    }.0
                } else { tree = try Octree(data:field.encode()) }
                let before = try previous.map { try StreamedOctree(data:$0) }
                stream = try StreamedOctree(data:StreamedOctree.encode(tree,solid:false,materials:[],previous:before))
            } else if arguments.contains("--incremental") {
                let changes = try parsedEdits()
                guard let previous, !changes.isEmpty, !arguments.contains("--full-rebuild") else {
                    throw StudioError("Use --incremental with --previous and new --edit operations, or choose --full-rebuild.")
                }
                var base = project
                base.edits = Array((project.edits ?? []).dropLast(changes.count))
                stream = try SolidPublication(base,previous:previous).appending(changes).stream
            } else {
                stream = try streamed(project,previous:previous)
            }
            try Task.checkCancellation()
            try stream.bytes.write(to:URL(fileURLWithPath:out),options:.atomic)
            return try format(streamSummary(stream))
        case "occluders":
            try validateFlags(after:2,values:["--out","--source","--cap"],switches:["--json"])
            let cap = arguments.contains("--cap") ? Int(try value("--cap")) : 256
            guard let cap else { throw StudioError("Use a box cap between 1 and 2,000,000.") }
            let reference = arguments.contains("--source") ? try load(URL(fileURLWithPath:value("--source"))) : nil
            let source = try EngineExports.Source(contentsOf:URL(fileURLWithPath:arguments[1]),reference:reference)
            return try format(EngineOutput.occluders(cap:cap).write(source,to:URL(fileURLWithPath:value("--out"))))
        case "density":
            try validateFlags(after:2,values:["--out","--factor","--source"],switches:["--json","--occupancy"])
            let url = URL(fileURLWithPath:try value("--out"))
            let reference = arguments.contains("--source") ? try load(URL(fileURLWithPath:value("--source"))) : nil
            let source = try EngineExports.Source(contentsOf:URL(fileURLWithPath:arguments[1]),reference:reference)
            let factor = arguments.contains("--factor") ? Int(try value("--factor")) : min(4,source.side)
            guard let factor else { throw StudioError("Use a power-of-two sample factor.") }
            let bits = arguments.contains("--occupancy")
            return try format(EngineOutput.density(factor:factor,occupancy:bits).write(source,to:url))
        case "farfield":
            try validateFlags(after:2,values:["--out","--level"],switches:["--json","--merge"])
            let url = URL(fileURLWithPath:try value("--out"))
            let source = try EngineExports.Source(contentsOf:URL(fileURLWithPath:arguments[1]),requireSolid:false)
            let level = arguments.contains("--level") ? Int(try value("--level")) : min(5,source.tree.depth)
            guard let level else { throw StudioError("Use a whole-number octree level.") }
            return try format(EngineOutput.farfield(level:level,merged:arguments.contains("--merge")).write(source,to:url))
        case "flatten":
            try validateFlags(after:2,values:["--out"],switches:[])
            let data = try Data(contentsOf:URL(fileURLWithPath:arguments[1]))
            guard StreamedOctree.isStreamed(data) else { throw StudioError("Choose an SVOB version 2 stream to flatten.") }
            let out = try value("--out")
            try EditLog.publish(StreamedOctree(data:data).flattened,to:URL(fileURLWithPath:out))
            return out
        case "inspect", "render":
            try validateFlags(after:2,values:command == "render" ? ["--out","--width"] : [],
                              switches:command == "inspect" ? ["--json"] : [])
            let input = URL(fileURLWithPath:arguments[1])
            if command == "inspect", input.pathExtension.lowercased() == "svobake" {
                let url = PortableRecipe.location(arguments[1])
                return try format(PortableRecipe.load(url).inspection(at:url))
            }
            if command == "inspect", input.pathExtension.lowercased() == "svoedits" {
                let log = try EditLog.read(input)
                let records: [[String:Any]] = log.edits.enumerated().map { i, edit in
                    var row: [String:Any] = ["sequence":i+1,"operation":edit.operation.rawValue,
                        "material":edit.effectiveMaterial?.rawValue ?? "none",
                        "center_m":[edit.center.x,edit.center.y,edit.center.z],"radius_m":edit.radius]
                    if let end = edit.end { row["end_m"] = [end.x,end.y,end.z] }
                    if let value = edit.roughness { row["roughness"] = Int(value) }
                    if let brick = edit.brick { row["brick_crc32"] = EditLog.checksum(brick) }
                    return row
                }
                return try format(["format":"SVOE","version":log.version,"target_crc32":log.targetCRC,"target_bytes":log.targetBytes,
                                   "edit_count":log.edits.count,"records":records])
            }
            let raw = try Data(contentsOf:input)
            let tree = try Octree.reading(raw)
            if command == "inspect" {
                var object: [String:Any] = ["version":1, "depth":tree.depth, "nodes":tree.nodes, "nodes_per_level":tree.levelCounts,
                                            "voxels":tree.leaves, "chunks":tree.chunks, "voxel_size_m":tree.cell,
                                            "bytes_per_voxel":Double(tree.bytes.count) / Double(tree.leaves),
                                            "origin_m":[tree.origin.x,tree.origin.y,tree.origin.z]]
                if StreamedOctree.isStreamed(raw) {
                    object.merge(streamSummary(try StreamedOctree(data:raw))) { _,new in new }
                    object["bytes_per_voxel"] = Double(raw.count) / Double(tree.leaves)
                }
                return try format(object.merging(tree.terrainMetadata) { old,_ in old })
            }
            let out = try destination()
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
