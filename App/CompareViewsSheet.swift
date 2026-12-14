import StudioKit
import SwiftUI
import UniformTypeIdentifiers

struct CompareViewsSheet: View {
    let project: Project
    let camera: ViewerComparisonCamera
    @Environment(\.dismiss) private var dismiss
    @State private var width = 64
    @State private var includeCamera = true
    @State private var precise = false
    @State private var report: ViewerComparison?
    @State private var issue: String?

    private struct Request: Equatable {
        let project: Project
        let width: Int
        let camera: ViewerComparisonCamera?
        let precise: Bool
    }
    private var supportsPrecision: Bool { project.metal != true && project.solid != true }

    var body: some View {
        let request = Request(project:project,width:width,camera:includeCamera ? camera : nil,
                              precise:precise && supportsPrecision)
        VStack(alignment:.leading,spacing:16) {
            Text("Compare Views").font(.title2.bold())
            HStack(spacing:18) {
                Picker("Rays per side",selection:$width) {
                    ForEach([32,64,128,256,512],id:\.self) { count in Text(count,format:.number).tag(count) }
                }.fixedSize()
                Toggle("Include camera",isOn:$includeCamera)
                Toggle("Precise hits",isOn:$precise).disabled(!supportsPrecision)
            }
            if !supportsPrecision {
                Text("Precise hits require a CPU surface bake. Turn off Metal and Solid interiors.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Group {
                if let report {
                    ComparisonTable(report:report)
                } else if let issue {
                    ContentUnavailableView("Comparison unavailable",systemImage:"exclamationmark.triangle",
                                           description:Text(issue))
                } else {
                    ProgressView("Comparing rays with triangles…")
                }
            }
            .frame(maxWidth:.infinity,minHeight:255)
            if includeCamera {
                switch camera {
                case .orbit:
                    Text("Camera uses the current direction and fits the full grid.")
                        .font(.callout).foregroundStyle(.secondary)
                case .flight:
                    Text("Camera uses a square sample from the current flight position, direction and zoom.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Text("Extra hits can occur at voxel boundaries. Depth errors use matched rays only. A dash means no match.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("Save JSON…",systemImage:"square.and.arrow.down") {
                    if let report { save(report.json) }
                }.disabled(report == nil)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(minWidth:740,idealWidth:820,minHeight:490)
        .task(id:request) {
            issue = nil
            report = nil
            do {
                let result = try await ViewerComparison.run(request.project,width:request.width,
                                                            precise:request.precise,camera:request.camera)
                try Task.checkCancellation()
                report = result
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func save(_ data:Data) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = project.name + "-views.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to:url,options:.atomic) }
        catch { NSAlert(error:error).runModal() }
    }
}

private struct ComparisonTable: View {
    let report: ViewerComparison
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:22) {
                LabeledContent("Rays") { Text(report.rays,format:.number) }.fixedSize()
                LabeledContent("Missed") { Text(report.rows.reduce(0) { $0 + $1.missed },format:.number) }.fixedSize()
                LabeledContent("Extra") { Text(report.rows.reduce(0) { $0 + $1.extra },format:.number) }.fixedSize()
            }.font(.callout).monospacedDigit()
            Table(report.rows) {
                TableColumn("View") { row in
                    if row.id.contains(":") {
                        Text("Camera").help(row.id)
                    } else { Text(verbatim:row.id) }
                }.width(min:70,ideal:85)
                TableColumn("Matched") { row in Text(row.matched,format:.number) }
                TableColumn("Missed") { row in
                    if row.missed > 0 {
                        Label(row.missed.formatted(),systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                    } else { Text(row.missed,format:.number) }
                }
                TableColumn("Extra") { row in Text(row.extra,format:.number) }
                TableColumn("Mean (mm)") { row in depth(row.meanMetres) }
                TableColumn("P95 (mm)") { row in depth(row.p95Metres) }
                TableColumn("Max (mm)") { row in depth(row.maximumMetres) }
            }.monospacedDigit()
        }
    }

    @ViewBuilder private func depth(_ metres: Double?) -> some View {
        if let metres {
            Text(metres * 1000,format:.number.precision(.fractionLength(0...3)))
        } else {
            Text(verbatim:"—").foregroundStyle(.secondary).accessibilityLabel("No matches")
        }
    }
}
