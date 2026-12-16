import StudioKit
import SwiftUI

private func cutIssue(_ error: any Error) -> String {
    guard let issue = error as? StudioError else { return error.localizedDescription }
    return Bundle.main.localizedString(forKey:issue.message,value:issue.message,table:nil)
}

/// The source remains immutable until the user commits an exact preview.
struct VolumeCutSheet: View {
    let source: Project
    let replacing: Int?
    let apply: (VolumeEdit) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var plan: VolumeCutPlan?
    @State private var issue: String?

    var body: some View {
        Group {
            if let plan {
                CutEditor(plan:plan,replacing:replacing != nil,apply:apply)
            } else {
                VStack(spacing:14) {
                    if let issue {
                        Label(issue,systemImage:"exclamationmark.triangle")
                            .fixedSize(horizontal:false,vertical:true)
                    } else { ProgressView("Reading terrain…") }
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }.frame(width:380).padding(24)
            }
        }
        .task {
            do { plan = try await Self.prepare(source,replacing:replacing) }
            catch { if !Task.isCancelled { issue = cutIssue(error) } }
        }
    }

    @concurrent private static func prepare(_ project: Project, replacing: Int?) async throws -> VolumeCutPlan {
        try VolumeCutPlan(project:project,replacing:replacing)
    }
}

private struct CutEditor: View {
    let plan: VolumeCutPlan
    let replacing: Bool
    let apply: (VolumeEdit) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var shape: VolumeEdit.Operation
    @State private var point: SIMD3<Double>
    @State private var endpoint: SIMD3<Double>
    @State private var radius: Double
    @State private var moveEnd = false
    @State private var sample: Sample?
    @State private var issue: String?

    init(plan: VolumeCutPlan, replacing: Bool, apply: @escaping (VolumeEdit) throws -> Void) {
        self.plan = plan
        self.replacing = replacing
        self.apply = apply
        // A new sheet starts with a snapshot of the selected cut.
        let start = plan.initial
        _point = State(initialValue:start.center)
        _endpoint = State(initialValue:start.end ?? start.center + SIMD3(4*start.radius,0,0))
        _shape = State(initialValue:start.operation)
        _radius = State(initialValue:start.radius)
    }

    private struct Request: Sendable, Equatable {
        let edit: VolumeEdit
        let throughEnd: Bool
    }

    private struct Sample: Sendable {
        let request: Request
        let slice: VolumeCutPlan.Slice
        let image: CGImage
    }

    private var request: Request {
        Request(edit:VolumeEdit(operation:shape,center:point,radius:radius,end:shape.isCapsule ? endpoint:nil),
                throughEnd:shape.isCapsule && moveEnd)
    }
    private var current: Sample? { sample?.request == request ? sample:nil }

    @concurrent private static func render(_ plan: VolumeCutPlan, _ request: Request) async throws -> Sample {
        try await Task.sleep(for:.milliseconds(60))
        let slice = try plan.preview(request.edit,throughEnd:request.throughEnd)
        guard let provider = CGDataProvider(data:slice.rgba as CFData),
              let image = CGImage(width:plan.width,height:plan.width,bitsPerComponent:8,bitsPerPixel:32,
                                  bytesPerRow:plan.width*4,space:CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)
        else { throw StudioError(String(localized:"Could not display the terrain overview.")) }
        return Sample(request:request,slice:slice,image:image)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Carve terrain").font(.title2.bold())
            HStack(alignment:.top,spacing:22) {
                section
                controls.frame(width:286,alignment:.leading)
            }
            if let issue {
                Label(issue,systemImage:"exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if current == nil && issue == nil { ProgressView().controlSize(.small) }
                Button(replacing ? "Update Cut" : "Apply Cut") {
                    guard let current, current.slice.canApply else { return }
                    do { try apply(current.request.edit); dismiss() }
                    catch { issue = cutIssue(error) }
                }.keyboardShortcut(.defaultAction).disabled(current?.slice.canApply != true)
            }
        }.padding(22)
        .task(id:request) {
            issue = nil
            do {
                let result = try await Self.render(plan,request)
                try Task.checkCancellation()
                sample = result
            } catch {
                if !Task.isCancelled { issue = cutIssue(error) }
            }
        }
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:9) {
            Picker("Shape",selection:$shape) {
                Text("Sphere").tag(VolumeEdit.Operation.cut)
                Text("Box").tag(VolumeEdit.Operation.cutBox)
                Text("Tunnel").tag(VolumeEdit.Operation.cutCapsule)
            }.pickerStyle(.segmented)
            Text("World coordinates (m)").font(.headline)
            if shape.isCapsule {
                Picker("Move",selection:$moveEnd) {
                    Text("Start point").tag(false)
                    Text("End point").tag(true)
                }.pickerStyle(.segmented)
            }
            let active = request.throughEnd ? $endpoint : $point
            coordinates(active)
            LabeledContent {
                TextField("Size",value:$radius,format:.number).labelsHidden()
                    .frame(width:94).textFieldStyle(.roundedBorder)
            } label: {
                if shape.isBox { Text("Half-extent") } else { Text("Radius") }
            }
            let bottom = plan.lower + plan.edge/2
            let top = bottom + Double(plan.levels-1)*plan.edge
            Text("Slice height (Y)").font(.caption)
            Slider(value:Binding(get:{ min(top,max(bottom,active.wrappedValue.y)) },set:{ active.wrappedValue.y = $0 }),
                   in:bottom...top,step:plan.edge) { Text("Slice height (Y)") }
                .labelsHidden()
            Divider()
            if let slice = current?.slice {
                LabeledContent("Removed cells",value:slice.removed.formatted())
                LabeledContent("Removed on slice",value:slice.highlighted.formatted())
                if slice.emptiesScene {
                    Text("Keep some solid terrain.").foregroundStyle(.orange)
                } else if slice.removed == 0 {
                    Text("This cut only touches air.").foregroundStyle(.secondary)
                }
            }
        }.monospacedDigit().font(.callout)
    }

    private func coordinates(_ p: Binding<SIMD3<Double>>) -> some View {
        HStack(spacing:6) {
            coordinate("X",p.x)
            coordinate("Y",p.y)
            coordinate("Z",p.z)
        }
    }

    private func coordinate(_ label: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Text(label).font(.caption)
            TextField(label,value:value,format:.number).labelsHidden().textFieldStyle(.roundedBorder)
        }
    }

    private var section: some View {
        let side: CGFloat = 368
        let metres = Double(plan.width)*plan.edge
        func location(_ p: SIMD3<Double>) -> CGPoint {
            CGPoint(x:side*(p.x-plan.lower)/metres,y:side*(p.z-plan.lower)/metres)
        }
        return VStack(alignment:.leading,spacing:7) {
            ZStack {
                Color.black.opacity(0.9)
                if let sample {
                    Image(decorative:sample.image,scale:1).resizable().interpolation(.none)
                }
                if shape.isCapsule {
                    Path { line in line.move(to:location(point)); line.addLine(to:location(endpoint)) }
                        .stroke(.white,style:StrokeStyle(lineWidth:1.5,dash:[5,4]))
                    target(moveEnd).position(location(endpoint))
                }
                target(!shape.isCapsule || !moveEnd).position(location(point))
            }
            .frame(width:side,height:side)
            .clipShape(RoundedRectangle(cornerRadius:10))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                func world(_ p: CGFloat) -> Double {
                    let index = min(plan.width-1,max(0,Int(p/side*CGFloat(plan.width))))
                    return plan.lower + (Double(index)+0.5)*plan.edge
                }
                let x = world(gesture.location.x), z = world(gesture.location.y)
                if shape.isCapsule && moveEnd { endpoint.x = x; endpoint.z = z }
                else { point.x = x; point.z = z }
            })
            .accessibilityElement(children:.ignore).accessibilityLabel("Terrain slice")
            Text("Click or drag to place the cut. Orange cells will be removed. Dark areas are air.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                .frame(width:side,alignment:.leading)
        }
    }

    private func target(_ active: Bool) -> some View {
        Image(systemName:"scope").font(.title2.bold()).foregroundStyle(active ? .white:.yellow)
            .shadow(color:.black,radius:2)
    }
}
