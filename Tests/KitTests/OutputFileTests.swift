import Foundation
import Testing
@testable import StudioKit

private let cube = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Examples/Cube.obj").path

private func inFolder(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("output-"+UUID().uuidString,isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    try body(folder)
}

@Test func recipeNeverReplacesAProject() throws {
    try inFolder { folder in
        let saved = folder.appendingPathComponent("Work.svoproject")
        _ = try Engine.run(["recipe",cube,"--cell-cm","10","--out",saved.path])
        let bytes = try Data(contentsOf:saved)
        for flags in [["--cell-cm","20"],["--cell-cm","20","--partitioned"],["--cell-cm","20","--solid"]] {
            #expect(throws:StudioError.self) { try Engine.run(["recipe",cube]+flags+["--out",saved.path]) }
        }
        #expect(try Data(contentsOf:saved) == bytes)
        // Nor what a link leads to, nor the link itself.
        let link = folder.appendingPathComponent("Link.svoproject")
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:saved)
        #expect(throws:StudioError.self) { try Engine.run(["recipe",cube,"--cell-cm","20","--out",link.path]) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath:link.path) == saved.path)
        #expect(try Data(contentsOf:saved) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).sorted() == ["Link.svoproject","Work.svoproject"])
    }
}

@Test func commandsReplaceOnlyTheirOwnKindOfFile() throws {
    try inFolder { folder in
        func item(_ name: String) -> URL { folder.appendingPathComponent(name) }
        let project = item("Other.svoproject"), mesh = item("Mesh.svo"), notes = item("Notes.svo")
        _ = try Engine.run(["recipe",cube,"--cell-cm","10","--out",project.path])
        // Names that promise an octree don't make one.
        try FileManager.default.copyItem(at:URL(fileURLWithPath:cube),to:mesh)
        try Data("notes".utf8).write(to:notes)
        let octree = item("Scene.svo"), image = item("Scene.ppm")
        _ = try Engine.run(["bake",cube,"--cell-cm","20","--out",octree.path])
        _ = try Engine.run(["render",octree.path,"--width","8","--out",image.path])
        let first = try Data(contentsOf:octree), small = try Data(contentsOf:image)

        for target in [project,mesh,notes,image,folder] {
            let before = try? Data(contentsOf:target)
            #expect(throws:StudioError.self) { try Engine.run(["bake",cube,"--cell-cm","20","--out",target.path]) }
            #expect(throws:StudioError.self) { try Engine.run(["bake",cube,"--cell-cm","20","--partitioned","--out",target.path]) }
            #expect(throws:StudioError.self) { try Engine.run(["stream",cube,"--solid","--cell-cm","20","--out",target.path]) }
            #expect((try? Data(contentsOf:target)) == before)
        }
        for target in [project,mesh,notes,item("Scene.svo")] {
            let before = try Data(contentsOf:target)
            #expect(throws:StudioError.self) { try Engine.run(["render",octree.path,"--width","8","--out",target.path]) }
            #expect(try Data(contentsOf:target) == before)
        }

        // Output that can be made again is still replaced, and so is an empty file from mktemp.
        _ = try Engine.run(["bake",cube,"--cell-cm","10","--out",octree.path])
        #expect(try Data(contentsOf:octree) != first)
        _ = try Engine.run(["render",octree.path,"--width","16","--out",image.path])
        #expect(try Data(contentsOf:image) != small)
        let empty = item("Empty.svo")
        try Data().write(to:empty)
        _ = try Engine.run(["bake",cube,"--cell-cm","20","--out",empty.path])
        #expect(try Data(contentsOf:empty) == first)
    }
}

@Test func aStreamStillReplacesThePreviousOne() throws {
    try inFolder { folder in
        let live = folder.appendingPathComponent("Live.svo")
        let command = ["stream",cube,"--solid","--cell-cm","10"]
        _ = try Engine.run(command+["--out",live.path])
        let first = try Data(contentsOf:live)
        _ = try Engine.run(command+["--edit","cut-box,0.5,0.5,0.5,0.2","--previous",live.path,"--out",live.path])
        #expect(try Data(contentsOf:live) != first)
    }
}
