import Foundation
import Testing
@testable import StudioKit

private var portableExamples: URL {
    URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Examples")
}

private func portableFixture() throws -> (URL,URL,URL) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("portable-"+UUID().uuidString)
    let scene = root.appendingPathComponent("Scenes/Cube.obj")
    try fm.createDirectory(at:scene.deletingLastPathComponent(),withIntermediateDirectories:true)
    try fm.copyItem(at:portableExamples.appendingPathComponent("Cube.obj"),to:scene)
    return (root,scene,root.appendingPathComponent("Cube.svobake"))
}

private func inspectPortable(_ url: URL) throws -> [String:Any] {
    let result = try Engine.run(["inspect",url.path,"--json"])
    return try #require(JSONSerialization.jsonObject(with:Data(result.utf8)) as? [String:Any])
}

@Test func portableRecipeMatchesDirectBakeAfterMovingAndEmbedding() throws {
    let (root,scene,recipe) = try portableFixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at:root) }
    let flags = ["--cell-cm","10","--scale","1.25","--solid","--fit",
                 "--edit","cut,0.5,0.5,0.99,0.24","--edit","add-box,0.5,0.5,0.96,0.08,slate",
                 "--edit","paint,0.5,0.5,0.99,0.06,chalk"]
    _ = try Engine.run(["pack",scene.path,"--out",recipe.path]+flags)
    let direct = root.appendingPathComponent("direct.svo")
    _ = try Engine.run(["bake",scene.path,"--out",direct.path]+flags)
    let expected = try Data(contentsOf:direct)
    let bytes = try Data(contentsOf:recipe)
    let parsed = try PortableRecipe.load(recipe)
    #expect(try parsed.encoded() == bytes)
    #expect(parsed.suite.references.count == 1)
    #expect(parsed.suite.references[0].path == "Scenes/Cube.obj")
    #expect(parsed.suite.references[0].role == "scene")
    #expect(parsed.options.sourceScale == 1.25 && parsed.options.fit)
    #expect(parsed.options.edits.map(\.material) == [nil,.slate,.chalk])
    let text = String(decoding:bytes,as:UTF8.self)
    #expect(!text.contains(root.lastPathComponent) && !text.contains("history") && !text.contains("\"input\""))
    let moved = root.appendingPathComponent("Moved",isDirectory:true)
    try fm.createDirectory(at:moved,withIntermediateDirectories:false)
    try fm.moveItem(at:scene.deletingLastPathComponent(),to:moved.appendingPathComponent("Scenes"))
    let movedRecipe = moved.appendingPathComponent("Cube.svobake")
    try fm.moveItem(at:recipe,to:movedRecipe)
    let embedded = moved.appendingPathComponent("Cube.svoproject")
    _ = try Engine.run(["resolve",movedRecipe.path,"--out",embedded.path])
    let project = try Project.read(Data(contentsOf:embedded))
    #expect(project.inputName == "Cube.obj")
    #expect(try Engine.baked(project).bytes == expected)
    #expect(try inspectPortable(movedRecipe)["status"] as? String == "current")
    let snapshot = root.appendingPathComponent("replayed.svo")
    _ = try Engine.run(["bake",movedRecipe.path,"--out",snapshot.path])
    #expect(try Data(contentsOf:snapshot) == expected)
    let converted = moved.appendingPathComponent("converted.svobake")
    _ = try Engine.run(["pack",embedded.path,"--scene",moved.appendingPathComponent("Scenes/Cube.obj").path,
                        "--out",converted.path])
    #expect(try PortableRecipe.load(converted).options == parsed.options)
    #expect(try PortableRecipe.load(converted).suite.projectId != parsed.suite.projectId)
}

@Test func portableRecipeDetectsStaleMissingUnsafeAndRelinksExplicitly() throws {
    let (root,scene,recipe) = try portableFixture()
    let fm = FileManager.default
    defer { try? fm.removeItem(at:root) }
    _ = try Engine.run(["recipe",scene.path,"--solid","--cell-cm","10","--out",recipe.path])
    let prior = try Data(contentsOf:recipe), original = try PortableRecipe.load(recipe)
    let embedded = root.appendingPathComponent("base.svoproject")
    _ = try Engine.run(["resolve",recipe.path,"--out",embedded.path])
    let changed = try Data(contentsOf:scene)+Data("# revised\n".utf8)
    try changed.write(to:scene,options:.atomic)
    #expect(try inspectPortable(recipe)["status"] as? String == "changed")
    let output = root.appendingPathComponent("result.svo")
    #expect(throws:StudioError.self) { try Engine.run(["bake",recipe.path,"--out",output.path]) }
    #expect(!fm.fileExists(atPath:output.path))
    let renewed = root.appendingPathComponent("updated.svobake")
    #expect(throws:StudioError.self) { try Engine.run(["pack",embedded.path,"--scene",scene.path,"--out",renewed.path]) }
    #expect(!fm.fileExists(atPath:renewed.path))
    let moved = root.appendingPathComponent("Replacement.obj")
    try fm.moveItem(at:scene,to:moved)
    #expect(try inspectPortable(recipe)["status"] as? String == "missing")
    try fm.createSymbolicLink(at:scene,withDestinationURL:moved)
    #expect(try inspectPortable(recipe)["status"] as? String == "unsafe")
    #expect(throws:(any Error).self) { try Engine.run(["relink",recipe.path,"--scene",scene.path,"--out",renewed.path]) }
    _ = try Engine.run(["relink",recipe.path,"--scene",moved.path,"--out",renewed.path])
    let updated = try PortableRecipe.load(renewed)
    #expect(updated.suite.projectId == original.suite.projectId && updated.options == original.options)
    #expect(updated.suite.references[0].sha256 != original.suite.references[0].sha256)
    #expect(try updated.resolve(at:renewed).input == changed)
    #expect(try inspectPortable(renewed)["status"] as? String == "current")
    #expect(try Data(contentsOf:recipe) == prior)
    #expect(throws:StudioError.self) { try Engine.run(["relink",recipe.path,"--scene",moved.path,"--out",recipe.path]) }
    #expect(throws:StudioError.self) { try Engine.run(["bake",renewed.path,"--out",moved.path]) }
    #expect(try Data(contentsOf:moved) == changed)
}

@Test func portableRecipeRejectsInvalidEnvelopesAndEscapes() throws {
    let (root,scene,recipe) = try portableFixture()
    defer { try? FileManager.default.removeItem(at:root) }
    let other = root.appendingPathComponent("Other",isDirectory:true)
    try FileManager.default.createDirectory(at:other,withIntermediateDirectories:false)
    let escaped = other.appendingPathComponent("outside.svobake")
    #expect(throws:(any Error).self) { try Engine.run(["pack",scene.path,"--out",escaped.path]) }
    #expect(throws:StudioError.self) { try Engine.run(["pack",scene.path,"--scale","nan","--out",recipe.path]) }
    _ = try Engine.run(["pack",scene.path,"--cell-cm","10","--out",recipe.path])
    let data = try Data(contentsOf:recipe)
    let input = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
    let suite = try #require(input["suite"] as? [String:Any])
    let references = try #require(suite["references"] as? [[String:Any]])
    let options = try #require(input["options"] as? [String:Any])
    let testFile = root.appendingPathComponent("bad.svobake")
    for (area,key,value) in [("root","version",2 as Any),("root","format","wrong"),
                             ("suite","history",["head":1]),("suite","tool","unrelated"),
                             ("suite","projectId","bad-uuid"),("suite","references",[]),
                             ("scene","path","../Cube.obj"),("scene","path","/outside/Cube.obj"),
                             ("scene","path",".hidden/secret.obj"),("scene","role","unexpected"),
                             ("scene","kind","gltf"),("scene","sha256","1234"),
                             ("options","surface","unknown"),("options","sourceScale",0),
                             ("options","cellCM",900),("options","unknown",true),
                             ("options","partitioned",NSNull()),("options","partitioned","yes")] {
        var mutated = input, meta = suite, refs = references, settings = options
        switch area {
        case "root": mutated[key] = value
        case "options": settings[key] = value; mutated["options"] = settings
        case "suite": meta[key] = value; mutated["suite"] = meta
        default: refs[0][key] = value; meta["references"] = refs; mutated["suite"] = meta
        }
        try JSONSerialization.data(withJSONObject:mutated).write(to:testFile)
        #expect(throws:(any Error).self) { try PortableRecipe.load(testFile) }
    }
}

@Suite struct PortableEditorTests {
    @Test func editorAndCLIKeepTheSameSettingsAndRejectChangedOriginals() throws {
        let (root,scene,recipe) = try portableFixture()
        defer { try? FileManager.default.removeItem(at:root) }
        let source = try Data(contentsOf:scene)
        var project = try Engine.importing(source,named:"Cube.obj",into:Project())
        #expect(Engine.recipeMeshExtension(Project()) == nil)
        #expect(Engine.recipeMeshExtension(project) == "obj")
        project.partitioned = true
        project["cell"] = 5
        try Engine.exportRecipe(project,matching:scene,to:recipe)
        let editorFile = root.appendingPathComponent("Editor.svoproject")
        try Engine.importRecipe(recipe,to:editorFile)
        let cliFile = root.appendingPathComponent("CLI.svoproject")
        _ = try Engine.run(["resolve",recipe.path,"--out",cliFile.path])
        let editorBytes = try Data(contentsOf:editorFile)
        #expect(try Data(contentsOf:cliFile) == editorBytes)
        #expect(try Project.read(editorBytes) == project)
        #expect(throws:StudioError.self) { try Engine.importRecipe(recipe,to:editorFile) }
        try (source + Data("\n# different mesh file".utf8)).write(to:scene)
        let mismatch = root.appendingPathComponent("Mismatch.svobake")
        let stale = root.appendingPathComponent("Stale.svoproject")
        #expect(throws:StudioError.self) { try Engine.exportRecipe(project,matching:scene,to:mismatch) }
        #expect(throws:StudioError.self) { try Engine.importRecipe(recipe,to:stale) }
        #expect(!FileManager.default.fileExists(atPath:mismatch.path) && !FileManager.default.fileExists(atPath:stale.path))
        #expect(try Data(contentsOf:editorFile) == editorBytes)
    }

    @Test func cliRecipePreservesPartitionedMeshAtPackAndResolve() throws {
        let (root,scene,recipe) = try portableFixture()
        defer { try? FileManager.default.removeItem(at:root) }
        _ = try Engine.run(["recipe",scene.path,"--partitioned","--out",recipe.path])
        let stored = try PortableRecipe.load(recipe)
        #expect(stored.options.partitioned == true)
        let resolved = try stored.resolve(at:recipe)
        #expect(resolved.inputName == "Cube.obj" && resolved.partitioned == true)
    }
}

@Test func portablePartitionedRecipesRetainTheirSurfacePathAcrossConversions() throws {
    let (root,scene,recipe) = try portableFixture()
    defer { try? FileManager.default.removeItem(at:root) }
    let embedded = root.appendingPathComponent("Embedded.svoproject")
    let relinked = root.appendingPathComponent("Relinked.svobake")
    let roundTrip = root.appendingPathComponent("Converted.svobake")
    _ = try Engine.run(["pack",scene.path,"--partitioned","--solid","--cell-cm","5","--out",recipe.path])
    let original = try PortableRecipe.load(recipe)
    #expect(original.options.partitioned == true)
    #expect(try inspectPortable(recipe)["partitioned"] as? Bool == true)
    _ = try Engine.run(["resolve",recipe.path,"--out",embedded.path])
    let project = try Project.read(Data(contentsOf:embedded))
    #expect(project.partitioned == true && project.solid == true)
    _ = try Engine.run(["pack",embedded.path,"--scene",scene.path,"--out",roundTrip.path])
    _ = try Engine.run(["relink",roundTrip.path,"--scene",scene.path,"--out",relinked.path])
    let result = try PortableRecipe.load(relinked)
    #expect(result.options == original.options)
    #expect(try Engine.baked(result.resolve(at:relinked)).bytes == Engine.baked(project).bytes)
    // Exercise a persisted Metal request without requiring a GPU to inspect it.
    var gpu = project
    gpu.metal = true
    let restored = try PortableRecipe.Options(gpu).project()
    #expect(restored.partitioned == true && restored.metal == true)
    let fixture = try PortableRecipe.load(portableExamples.appendingPathComponent("Cube.svobake"))
    #expect(fixture.options.partitioned == nil)
    #expect(try fixture.encoded() == Data(contentsOf:portableExamples.appendingPathComponent("Cube.svobake")))
}

@Test func portableRecipeWorksWithEditLogAndCheckedInCube() throws {
    let (root,_,recipe) = try portableFixture()
    defer { try? FileManager.default.removeItem(at:root) }
    let scene = root.appendingPathComponent("Cube.obj")
    try FileManager.default.copyItem(at:portableExamples.appendingPathComponent("Cube.obj"),to:scene)
    try FileManager.default.copyItem(at:portableExamples.appendingPathComponent("Cube.svobake"),to:recipe)
    let fixture = try PortableRecipe.load(recipe)
    #expect(try inspectPortable(recipe)["status"] as? String == "current")
    let sceneProject = try fixture.resolve(at:recipe)
    #expect(sceneProject.solid == true && sceneProject.edits?.count == 3)
    let expected = try Engine.baked(sceneProject)
    #expect(expected.leaves == 8475)
    let log = root.appendingPathComponent("changes.svoedits")
    let base = root.appendingPathComponent("base.svobake")
    let result = root.appendingPathComponent("replay.svo")
    _ = try Engine.run(["pack",scene.path,"--cell-cm","5","--solid","--out",base.path])
    _ = try Engine.run(["edit-log",recipe.path,"--out",log.path])
    _ = try Engine.run(["replay",base.path,log.path,"--expect-count","3","--out",result.path])
    #expect(try Data(contentsOf:result) == expected.bytes)
    #expect(try Engine.run(["compare",recipe.path,"--width","16","--json"]).contains("8475"))
}

@Test func portableEmbeddedGLTFResolvesWithoutExternalResources() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:root) }
    let scene = root.appendingPathComponent("Triangle.gltf")
    let recipe = root.appendingPathComponent("Triangle.svobake")
    let verts: [Float] = [0,0,0,1,0,0,0,1,0]
    let encoded = verts.withUnsafeBytes { Data($0).base64EncodedString() }
    let gltf = """
    {"asset":{"version":"2.0"},"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],
    "meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],
    "buffers":[{"uri":"data:application/octet-stream;base64,\(encoded)","byteLength":36}],
    "bufferViews":[{"buffer":0,"byteLength":36}],
    "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"}]}
    """
    try Data(gltf.utf8).write(to:scene)
    _ = try Engine.run(["pack",scene.path,"--cell-cm","10","--out",recipe.path])
    let project = try PortableRecipe.load(recipe).resolve(at:recipe)
    #expect(project.inputName == scene.lastPathComponent)
    let direct = try Grid(GLTF.read(Data(gltf.utf8)),size:0.1,limit:1024)
    #expect(try Engine.baked(project).bytes == Octree.encode(direct))
}
