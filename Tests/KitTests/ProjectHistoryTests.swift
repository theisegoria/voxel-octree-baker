import Foundation
import Testing
@testable import StudioKit

// Keep this test self-contained when vendored into the standalone studio.
private struct ReplayEdits {
    var state: UInt64

    mutating func pick(_ count: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int(state >> 32) % count
    }

    mutating func change(_ old: Double, _ ticks: ClosedRange<Int>, scale: Double = 1) -> Double {
        let index = pick(ticks.count)
        let next = Double(ticks.lowerBound + index) / scale
        guard next == old else { return next }
        return Double(ticks.lowerBound + (index + 1) % ticks.count) / scale
    }

    mutating func apply(_ kind: Int, step: Int, to p: inout Project) throws -> String {
        switch kind {
        case 0...4:
            let operations: [VolumeEdit.Operation] = [.cut,.add,.paint,.cutBox,.addBox]
            let operation = operations[kind]
            let x = pick(2) == 0 ? 0.38 : -0.38
            let center = SIMD3<Double>(x,Double(10+pick(38))/100,0.16)
            let radius = Double(4+pick(5))/100
            let material = VolumeEdit.Material.allCases[pick(VolumeEdit.Material.allCases.count)]
            let cut = operation == .cut || operation == .cutBox
            let edit = VolumeEdit(operation:operation,center:center,radius:radius,material:cut ? nil : material)
            p.solid = true
            p.edits = (p.edits ?? []) + [edit]
            return operation.rawValue
        case 5:
            p["cell"] = change(p["cell"],2...10,scale:2)
            return "Cell size"
        case 6:
            p["clip"] = change(p["clip"],10...100,scale:100)
            return "Cutaway"
        default:
            p["gap"] = change(p["gap"],0...40,scale:100)
            return "Cell separation"
        }
    }
}

@Test func projectHistoryReplayVoxel() throws {
    let count = ProcessInfo.processInfo.environment["STUDIO_HISTORY_LONG"] == "1" ? 1_000 : 3
    let initial = Project()
    let start = try initial.encoded()
    for trial in 0..<count {
        let seed = UInt64(761 + trial)
        var edits = ReplayEdits(state:seed)
        var project = initial
        var history = try HistoryTimeline(data:start,tool:Studio.cli)
        history.enable()
        var states = [start]
        var kinds = Set<String>()
        var bag = Array(0..<8)
        for step in 0..<50 {
            // A shuffled bag guarantees coverage, even in the short suite.
            if step.isMultiple(of:bag.count) {
                for i in stride(from:bag.count-1,through:1,by:-1) {
                    bag.swapAt(i,edits.pick(i+1))
                }
            }
            let op = try edits.apply(bag[step % bag.count],step:step,to:&project)
            let data = try project.encoded()
            guard data != states[step], try Project.read(data) == project else {
                throw StudioError("Seed \(seed), step \(step). \(op) was unchanged or failed project validation.")
            }
            try history.record(data,op:op,params:["seed":String(seed),"step":String(step)])
            guard history.current == data else { throw StudioError("Seed \(seed), step \(step). Inexact save.") }
            kinds.insert(op)
            states.append(data)
        }
        // Old readers ignore the envelope. Exercise durable undo after reopening.
        let saved = try history.encoded()
        history = try HistoryTimeline(data:saved,tool:Studio.cli)
        guard kinds.count == 8, history.enrolled, history.steps.count == 50,
              history.cursor == 50, history.current == states[50],
              try Project.read(saved).encoded() == states[50] else {
            throw StudioError("Seed \(seed). Lost edits after reopening.")
        }
        for i in (0..<50).reversed() {
            try history.undo()
            guard history.cursor == i, history.current == states[i] else {
                throw StudioError("Seed \(seed). Undo did not restore step \(i) byte for byte.")
            }
        }
        let undone = try history.encoded()
        history = try HistoryTimeline(data:undone,tool:Studio.cli)
        guard history.cursor == 0, history.steps.count == 50, history.current == start,
              try Project.read(undone).encoded() == start else {
            throw StudioError("Seed \(seed). Reopening lost the start or the redo chain.")
        }
        for i in 1...50 {
            try history.redo()
            guard history.cursor == i, history.current == states[i] else {
                throw StudioError("Seed \(seed). Redo did not restore step \(i) byte for byte.")
            }
        }
    }
}
