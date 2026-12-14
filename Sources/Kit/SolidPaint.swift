import Foundation

/// A full-resolution authoring snapshot bound to its source recipe. Only an
/// appended sequence of colour/roughness edits can reuse the existing links.
/// Undo, geometry changes and topology edits go through the ordinary bake.
struct SolidPaint: Sendable {
    struct Work: Sendable {
        var candidates = 0
        var leafWrites = 0
        var prefixes = Set<Int>()
    }

    let recipe: Project
    let tree: Octree
    let stats: SolidStats
    var work: Work?

    func extending(to next: Project) throws -> Self? {
        let old = recipe.edits ?? [], all = next.edits ?? []
        guard all.count > old.count, all.starts(with:old) else { return nil }
        var prefix = next
        prefix.edits = recipe.edits
        let added = all.dropFirst(old.count)
        guard prefix == recipe, added.allSatisfy({ $0.operation.isPaint }) else { return nil }
        try VolumeEdit.validate(all)
        var totals = stats, changed = Work()
        // Resolve leaf addresses through the original topology. The immutable
        // Data copy detaches once. No brush can modify nodes or the directory.
        let updated = try tree.copyingAttributes { buffer in
            for edit in added {
                var impact = CellImpact()
                let shape = EditShape(edit,origin:tree.origin,cell:tree.cell,side:1 << tree.depth)
                changed.candidates += shape.candidates
                let rgb = edit.effectiveMaterial.map { Surface(color:$0.color,normal:V3(0,1,0)).bytes }
                var budget = totals.remainingBudget
                try shape.visit(budget:&budget) { coordinate,key,_ in
                    guard let index = tree.attribute(key) else { return }
                    totals.painted += 1
                    let offset = index-tree.attributeStart
                    if let value = edit.roughness {
                        guard buffer[offset+3] != value else {
                            impact.include(coordinate,changed:false)
                            return
                        }
                        buffer[offset+3] = value
                    } else if let rgb {
                        guard buffer[offset] != rgb[0] || buffer[offset+1] != rgb[1] || buffer[offset+2] != rgb[2] else {
                            impact.include(coordinate,changed:false)
                            return
                        }
                        for k in 0...2 { buffer[offset+k] = rgb[k] }
                    }
                    impact.include(coordinate)
                    changed.leafWrites += 1
                    changed.prefixes.insert(tree.depth > 6 ? key >> (3*(tree.depth-5)) : 0)
                }
                totals.impacts.append(impact)
                totals.remainingBudget = budget
            }
        }
        return Self(recipe:next,tree:updated,stats:totals,work:changed)
    }
}

extension Engine {
    static func repaint(_ source: Project, edits: [VolumeEdit], to url: URL) throws -> [String:Any] {
        guard source.solid == true, !source.isOctree, !source.isTerrain,
              !edits.isEmpty, edits.allSatisfy({ $0.operation.isPaint }), url.pathExtension.lowercased() == "svo" else {
            throw StudioError("Repaint needs a solid source recipe, only colour or roughness edits, and a new .svo file.")
        }
        var recipe = source
        recipe.edits = (source.edits ?? []) + edits
        try VolumeEdit.validate(recipe.edits ?? [])
        let t0 = DispatchTime.now().uptimeNanoseconds
        let base = try Engine.preview(source,mode:4,time:0)
        let t1 = DispatchTime.now().uptimeNanoseconds
        guard let next = try base.solidPaint?.extending(to:recipe), let work = next.work else {
            throw StudioError("Unable to reuse solid source geometry.")
        }
        let t2 = DispatchTime.now().uptimeNanoseconds
        try EditLog.publish(next.tree.bytes,to:url)
        return ["occupied_cells":next.tree.leaves,"total_chunks":next.tree.chunks,
                "written_chunks":work.prefixes.count,"leaf_writes":work.leafWrites,
                "candidate_cells":work.candidates,"snapshot_bytes":next.tree.bytes.count,
                "base_bake_ms":Double(t1-t0)/1e6,"paint_ms":Double(t2-t1)/1e6]
    }
}
