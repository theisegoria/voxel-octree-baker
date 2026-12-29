import CryptoKit
import Darwin
import Foundation

extension Engine {
    public static let recipeType = PortableRecipe.fileType

    /// Return an extension only when the editor holds an original mesh that
    /// can be checked against a user-selected external file.
    public static func recipeMeshExtension(_ project: Project) -> String? {
        guard !project.isTerrain, !project.isOctree, project.input != nil,
              let name = project.inputName else { return nil }
        let kind = (name as NSString).pathExtension.lowercased()
        return meshExtensions.contains(kind) ? kind : nil
    }

    public static func exportRecipe(_ project: Project, matching scene: URL, to output: URL) throws {
        guard scene.isFileURL, output.isFileURL, recipeMeshExtension(project) != nil else {
            throw StudioError("Choose the original OBJ or glTF mesh for this project.")
        }
        try PortableRecipe.pack(scene:PortableRecipe.location(scene.path),settings:project,
                                matchingEmbedded:true,to:PortableRecipe.location(output.path))
    }

    public static func importRecipe(_ input: URL, to output: URL) throws {
        guard input.isFileURL, output.isFileURL, input.pathExtension.lowercased() == "svobake",
              output.pathExtension.lowercased() == Studio.projectExtension else {
            throw StudioError("Resolve a .svobake recipe to a new .svoproject file.")
        }
        let file = PortableRecipe.location(input.path)
        let project = try PortableRecipe.load(file).resolve(at:file)
        try checkBake(project)
        try EditLog.publish(project.encoded(),to:PortableRecipe.location(output.path))
    }
}

/// An external mesh recipe with a studio.project envelope and no undo journal.
/// All actual baking goes through the same Project and Grid as the editor.
struct PortableRecipe: Codable, Equatable, Sendable {
    struct Envelope: Codable, Equatable, Sendable {
        let format: String
        let schemaVersion: Int
        let projectId: UUID
        let tool: String
        let toolFormatVersion: Int
        let createdWith: String
        let references: [HistoryReference]
    }

    struct Options: Codable, Equatable, Sendable {
        enum Surface: String, Codable, Sendable { case cpu, metal }
        let cellCM, sourceScale: Double
        let fit, solid: Bool
        let shellParity: Bool?
        let morphPose: MorphPose?
        let surface: Surface
        let partitioned: Bool?
        let edits: [VolumeEdit]

        init(_ project: Project) {
            cellCM = project["cell"]
            sourceScale = project["scale"]
            fit = project["fit"] > 0.5
            solid = project.solid == true
            shellParity = project.shellParity
            morphPose = project.morphPose
            surface = project.metal == true ? .metal : .cpu
            partitioned = project.partitioned == true ? true : nil
            edits = project.edits ?? []
        }

        func project() throws -> Project {
            guard (0.5...100).contains(cellCM), (0.001...4).contains(sourceScale) else {
                throw StudioError("Portable recipe cell size or source scale is out of range.")
            }
            try VolumeEdit.validate(edits)
            var p = Project()
            p["cell"] = cellCM
            p["scale"] = sourceScale
            p["fit"] = fit ? 1 : 0
            p.solid = solid ? true : nil
            if shellParity == true { p.setShellParity(true) }
            p.setMorphPose(morphPose)
            p.metal = surface == .metal ? true : nil
            p.partitioned = partitioned
            p.edits = edits.isEmpty ? nil : edits
            return p
        }
    }

    let format: String
    let version: Int
    let suite: Envelope
    let options: Options
    static let fileType = Studio.identifier + ".recipe"

    static func location(_ path: String) -> URL {
        // Keep symlinks visible for validation. Only normalize the two macOS
        // temporary-directory aliases accepted by HistoryReference.
        let url = URL(fileURLWithPath:path,isDirectory:false).absoluteURL
        if url.path.hasPrefix("/tmp/") || url.path.hasPrefix("/var/") {
            return URL(fileURLWithPath:"/private"+url.path,isDirectory:false)
        }
        return url
    }

    private static func readFile(_ url: URL, limit: Int) throws -> Data {
        guard url.isFileURL, (url.host ?? "").isEmpty else { throw StudioError("Choose a local file.") }
        let file = location(url.path)
        let fd = open(file.path,O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw StudioError("Cannot open the recipe or source. Check for links or missing files.") }
        defer { close(fd) }
        var meta = stat(), volume = statfs()
        guard fstat(fd,&meta) == 0, meta.st_mode & S_IFMT == S_IFREG,
              meta.st_flags & UInt32(SF_DATALESS) == 0, meta.st_nlink == 1,
              meta.st_size > 0, meta.st_size <= limit, fstatfs(fd,&volume) == 0,
              volume.f_flags & UInt32(MNT_LOCAL) != 0 else {
            throw StudioError("Expected a local regular file within the portable recipe size limit.")
        }
        var data = Data(count:Int(meta.st_size))
        try data.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < raw.count {
                try Task.checkCancellation()
                let n = Darwin.read(fd,raw.baseAddress!.advanced(by:offset),min(1<<20,raw.count-offset))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw StudioError("The source changed during reading.") }
                offset += n
            }
        }
        var after = stat()
        guard fstat(fd,&after) == 0, after.st_size == meta.st_size, after.st_nlink == 1,
              after.st_ctimespec.tv_sec == meta.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == meta.st_ctimespec.tv_nsec else {
            throw StudioError("The file changed during reading. Try again.")
        }
        return data
    }

    static func load(_ url: URL) throws -> Self {
        guard url.pathExtension.lowercased() == "svobake" else { throw StudioError("Choose a .svobake file.") }
        let data = try readFile(url,limit:512*1024)
        // Refuse a history-bearing envelope or unknown options instead of
        // discarding them when a user explicitly relinks this recipe.
        guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              Set(object.keys) == ["format","version","suite","options"],
              let envelope = object["suite"] as? [String:Any],
              Set(envelope.keys) == ["format","schemaVersion","projectId","tool","toolFormatVersion","createdWith","references"],
              let refs = envelope["references"] as? [[String:Any]], refs.count == 1,
              Set(refs[0].keys) == ["kind","role","path","sha256"],
              let options = object["options"] as? [String:Any],
              Set(options.keys).subtracting(["partitioned","shellParity","morphPose"]) == ["cellCM","sourceScale","fit","solid","surface","edits"],
              options["morphPose"] == nil || Set((options["morphPose"] as? [String:Any] ?? [:]).keys) == ["clip","seconds"],
              !(options["partitioned"] is NSNull), !(options["shellParity"] is NSNull),
              let edits = options["edits"] as? [[String:Any]], edits.count <= 128,
              edits.allSatisfy({ Set($0.keys).isSubset(of:["operation","center","radius","material","end","roughness","brick"]) }) else {
            throw StudioError("Unsupported portable recipe layout. Expected one scene and no journal.")
        }
        let recipe = try JSONDecoder().decode(Self.self,from:data)
        try recipe.validate()
        return recipe
    }

    private func validate() throws {
        let union = version == 1 && options.shellParity == nil
        let parity = version == 2 && options.shellParity == true && options.solid
        let posed = version == 3 && options.morphPose?.valid == true &&
            (options.shellParity == nil || (options.shellParity == true && options.solid)) &&
            ["glb","gltf"].contains(suite.references.first?.kind ?? "")
        guard format == Self.fileType, posed || (options.morphPose == nil && (union || parity)), suite.format == "studio.project",
              suite.schemaVersion == 1, suite.tool == Studio.cli, suite.toolFormatVersion == version,
              (1...32).contains(suite.createdWith.utf8.count),
              suite.createdWith.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
              suite.references.count == 1, let ref = suite.references.first, ref.role == "scene",
              Engine.meshExtensions.contains(ref.kind), (ref.path as NSString).pathExtension.lowercased() == ref.kind else {
            throw StudioError("Wrong recipe version, tool, mesh kind or scene reference.")
        }
        try ref.validate()
        _ = try options.project()
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    func resolve(at url: URL) throws -> Project {
        try validate()
        let reference = suite.references[0]
        let status = reference.status(relativeTo:url)
        guard status == "current" else {
            throw StudioError("Recipe scene is \(status). Check the source and use relink to accept a replacement.")
        }
        let scene = url.deletingLastPathComponent().appendingPathComponent(reference.path,isDirectory:false)
        let snapshot = try Self.readFile(scene,limit:256<<20)
        // Bind the bytes we will actually voxelise, even if another process
        // replaced the scene between the pin check and the read.
        let digest = SHA256.hash(data:snapshot).map { String(format:"%02x",$0) }.joined()
        guard digest == reference.sha256 else { throw StudioError("Scene changed while resolving the recipe.") }
        var project = try options.project()
        project.name = scene.deletingPathExtension().lastPathComponent
        project.inputName = scene.lastPathComponent
        project.input = snapshot
        return project
    }

    private func publish(to output: URL, matching source: Project?) throws {
        guard output.pathExtension.lowercased() == "svobake" else { throw StudioError("Use a new .svobake destination.") }
        let project = try resolve(at:output)
        if let source {
            guard let expected = source.input, expected == project.input,
                  let name = source.inputName, (name as NSString).pathExtension.lowercased() == suite.references[0].kind else {
                throw StudioError("The external scene must exactly match the mesh embedded in the source project.")
            }
        }
        try Engine.checkBake(project)
        try EditLog.publish(encoded(),to:output)
    }

    static func pack(scene: URL, settings: Project, matchingEmbedded: Bool, to output: URL) throws {
        let kind = scene.pathExtension.lowercased()
        guard Engine.meshExtensions.contains(kind), !settings.isOctree, !settings.isTerrain else {
            throw StudioError("Portable recipes require an OBJ or embedded glTF scene.")
        }
        let sceneRef = try HistoryReference.make(file:scene,relativeTo:output,kind:kind,role:"scene")
        let envelope = Envelope(format:"studio.project",schemaVersion:1,projectId:UUID(),tool:Studio.cli,
                                toolFormatVersion:settings.version,createdWith:Studio.version,references:[sceneRef])
        let recipe = Self(format:fileType,version:settings.version,suite:envelope,options:Options(settings))
        try recipe.publish(to:output,matching:matchingEmbedded ? settings : nil)
    }

    func relink(scene: URL, to output: URL) throws {
        try validate()
        let reference = try suite.references[0].relink(file:scene,relativeTo:output)
        let envelope = Envelope(format:suite.format,schemaVersion:suite.schemaVersion,projectId:suite.projectId,
                                tool:suite.tool,toolFormatVersion:suite.toolFormatVersion,createdWith:suite.createdWith,
                                references:[reference])
        let replacement = Self(format:format,version:version,suite:envelope,options:options)
        try replacement.publish(to:output,matching:nil)
    }

    func inspection(at url: URL) throws -> [String:Any] {
        try validate()
        let reference = suite.references[0]
        var summary: [String:Any] = ["format":format,"version":version,"project_id":suite.projectId.uuidString,
                "scene":reference.path,"kind":reference.kind,"sha256":reference.sha256,
                "status":reference.status(relativeTo:url),"cell_cm":options.cellCM,
                "source_scale":options.sourceScale,"fit":options.fit,"solid":options.solid,
                "surface":options.surface.rawValue,"edit_count":options.edits.count]
        if let partitioned = options.partitioned { summary["partitioned"] = partitioned }
        if let pose = options.morphPose {
            summary["pose_clip"] = pose.clip
            summary["pose_seconds"] = pose.seconds
        }
        if options.shellParity == true { summary["shell_parity"] = true }
        return summary
    }
}
