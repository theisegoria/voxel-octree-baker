import AppKit
import StudioKit
import SwiftUI
import UniformTypeIdentifiers

struct SurfaceCoverageSheet: View {
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var source = Source()
    @State private var loaded: CoverageReview?
    @State private var issue: String?
    @State private var fileError: String?

    private struct Source: Equatable {
        var file: URL?
        // An external tool may replace an octree in place between imports.
        let id = UUID()
    }

    private struct Request: Equatable {
        let project: Project
        let source: Source
    }

    var body: some View {
        let request = Request(project:project,source:source)
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:4) {
                    Text("Surface Coverage").font(.title2.bold())
                    Text(verbatim:source.file?.lastPathComponent ?? project.name)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if source.file != nil {
                    Button("Current Bake",systemImage:"arrow.counterclockwise") { source = Source() }
                }
                Button("Check Octree…",systemImage:"folder") { importing = true }
                    .help("Choose a saved .svo with the same origin, cell size and depth.")
            }
            Divider()
            Group {
                if let loaded {
                    CoverageInspector(review:loaded).id(source.id)
                } else if let issue {
                    ContentUnavailableView("Coverage unavailable",systemImage:"exclamationmark.triangle",
                                           description:Text(verbatim:issue))
                } else { ProgressView("Checking surface cells…") }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            Divider()
            HStack {
                Button("Save JSON…",systemImage:"square.and.arrow.down") {
                    if let loaded { save(loaded.coverage) }
                }.disabled(loaded == nil)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth:790,idealWidth:890,minHeight:580,idealHeight:650)
        .task(id:request) {
            loaded = nil
            issue = nil
            do {
                let result = try await CoverageReview.load(request.project,file:request.source.file)
                try Task.checkCancellation()
                loaded = result
            } catch {
                if !Task.isCancelled {
                    let message = (error as? StudioError)?.message ?? error.localizedDescription
                    issue = Bundle.main.localizedString(forKey:message,value:message,table:nil)
                }
            }
        }
        .fileImporter(isPresented:$importing,allowedContentTypes:[UTType(filenameExtension:"svo") ?? .data]) { result in
            do { source = Source(file:try result.get()) }
            catch { if (error as? CocoaError)?.code != .userCancelled { fileError = error.localizedDescription } }
        }
        .alert("Surface Coverage",isPresented:Binding(get:{ fileError != nil },set:{ if !$0 { fileError = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:fileError ?? "") }
    }

    private func save(_ coverage: SurfaceCoverage) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = (source.file?.deletingPathExtension().lastPathComponent ?? project.name) + "-coverage.json"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do { try coverage.encoded().write(to:destination,options:.atomic) }
        catch { fileError = error.localizedDescription }
    }
}

private typealias Axis = SurfaceCoverage.Axis

private enum CoverageMark: UInt8, CaseIterable {
    case empty, matched, boundary, outside, missing

    var label: LocalizedStringResource {
        switch self {
        case .empty: "Empty column"
        case .matched: "Matched"
        case .boundary: "Boundary extra"
        case .outside: "Outside tolerance"
        case .missing: "Missing cells"
        }
    }
    var detail: LocalizedStringKey {
        switch self {
        case .empty: "No surface cell along this axis."
        case .matched: "The triangle and the bake both cover this cell."
        case .boundary: "An extra cell within the boundary tolerance. This passes."
        case .outside: "The bake contains an extra cell beyond the allowed tolerance."
        case .missing: "A triangle crosses a cell that the bake left empty."
        }
    }
    var symbol: String {
        switch self {
        case .empty: "square.dashed"
        case .matched: "checkmark.circle.fill"
        case .boundary: "plus.diamond.fill"
        case .outside: "exclamationmark.triangle.fill"
        case .missing: "xmark.octagon.fill"
        }
    }
    var pixel: SIMD4<UInt8> {
        switch self {
        case .empty: [19,27,39,255]
        case .matched: [47,185,183,255]
        case .boundary: [245,205,86,255]
        case .outside: [255,119,44,255]
        case .missing: [247,63,155,255]
        }
    }
    var color: Color {
        let p = pixel
        return Color(.sRGB,red:Double(p.x)/255,green:Double(p.y)/255,blue:Double(p.z)/255)
    }
}

/// Reduction keeps the worst visible mark in each tile. A one-cell hole
/// should still show up when an entire 1024² projection fits in the sheet.
private struct CoveragePlane: Sendable {
    let side: Int
    let codes: [UInt8]
    let levels: [CGImage]
    let occupied: CGRect
    let occupiedCount: Int
    let first: Int
    let defects: [UInt32]

    init(_ coverage: SurfaceCoverage,_ axis: Axis) throws {
        let n = coverage.report.side, values = coverage.projection(axis)
        var images = [CGImage](), marked = [UInt32]()
        var width = n, pixels = values, best = 0
        var x0 = n, x1 = -1, y0 = n, y1 = -1, count = 0
        for i in values.indices where values[i] > 0 {
            count += 1
            x0 = min(x0,i%n); x1 = max(x1,i%n)
            y0 = min(y0,i/n); y1 = max(y1,i/n)
            if values[i] > values[best] { best = i }
            if values[i] >= CoverageMark.outside.rawValue { marked.append(UInt32(i)) }
        }
        occupiedCount = count
        occupied = count > 0 ? CGRect(x:x0,y:y0,width:x1-x0+1,height:y1-y0+1) : CGRect(x:0,y:0,width:n,height:n)
        let palette = CoverageMark.allCases.map(\.pixel)
        while true {
            try Task.checkCancellation()
            let data = pixels.map { palette[Int($0)] }.withUnsafeBytes { Data($0) }
            guard let provider = CGDataProvider(data:data as CFData),
                  let image = CGImage(width:width,height:width,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
                    space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else {
                throw StudioError("Could not draw the coverage projection.")
            }
            images.append(image)
            if width <= 256 { break }
            let half = width/2
            for y in 0..<half {
                for x in 0..<half {
                    let i = 2*(y*width+x)
                    pixels[y*half+x] = max(pixels[i],pixels[i+1],pixels[i+width],pixels[i+width+1])
                }
            }
            pixels.removeLast(pixels.count-half*half)
            width = half
        }
        side = n
        codes = values
        levels = images
        first = best
        defects = marked
    }

    func adjacent(to index:Int, backwards:Bool) -> Int {
        guard !defects.isEmpty else { return index }
        var lo = 0, hi = defects.count
        let key = backwards ? index : index+1
        while lo < hi {
            let mid = (lo+hi)/2
            if defects[mid] < key { lo = mid+1 } else { hi = mid }
        }
        return Int(defects[(lo + (backwards ? defects.count-1 : 0)) % defects.count])
    }
}

private struct CoverageReview: Sendable {
    let coverage: SurfaceCoverage
    let planes: [Axis:CoveragePlane]

    @concurrent static func load(_ project:Project,file:URL?) async throws -> Self {
        let scope = file?.startAccessingSecurityScopedResource() == true
        defer { if scope { file?.stopAccessingSecurityScopedResource() } }
        let audit = try SurfaceCoverage.inspect(project,against:file)
        var planes = [Axis:CoveragePlane]()
        for axis in Axis.allCases {
            try Task.checkCancellation()
            planes[axis] = try CoveragePlane(audit,axis)
        }
        return Self(coverage:audit,planes:planes)
    }
}

private struct CoverageInspector: View {
    let review: CoverageReview
    @State private var axis = Axis.z
    @State private var selected: Int?
    @State private var hovered: Int?
    @State private var zoom = 1
    @State private var fitSurface = true
    @FocusState private var mapFocus: Bool

    init(review:CoverageReview) {
        self.review = review
        // Start with the broadest projection, including every defect.
        let best = Axis.allCases.max { (review.planes[$0]?.occupiedCount ?? 0) < (review.planes[$1]?.occupiedCount ?? 0) }
        _axis = State(initialValue:best ?? .z)
    }

    private var report: SurfaceCoverage.Report { review.coverage.report }
    private var plane: CoveragePlane { review.planes[axis]! }
    private var pin: Int { selected ?? plane.first }
    private var index: Int { hovered ?? pin }
    private var mark: CoverageMark { CoverageMark(rawValue:plane.codes[index]) ?? .empty }
    private var maxZoom: Int {
        let extent = fitSurface ? Int(max(plane.occupied.width,plane.occupied.height)) : report.side
        return max(1,min(64,extent/8))
    }

    var body: some View {
        HStack(alignment:.top,spacing:20) {
            VStack(spacing:9) {
                mapControls
                CoverageMap(plane:plane,pin:pin,zoom:zoom,fitSurface:fitSurface,hovered:$hovered,select:select)
                    .focusable().focused($mapFocus)
                    .onMoveCommand(perform:move)
                    .accessibilityLabel("Surface coverage map")
                    .accessibilityValue(Text(verbatim:accessibilityPosition))
                    .accessibilityHint("Use the arrow keys to inspect adjacent columns.")
                    .help(mark.detail)
                HStack {
                    Text(verbatim:orientation).monospacedDigit()
                    Spacer()
                    Text("Click to pin · Arrow keys to move")
                }.font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Label {
                        if report.passed { Text("Coverage passed") }
                        else { Text("Coverage defects") }
                    } icon: {
                        Image(systemName:report.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(report.passed ? Color.green : .orange)
                    }
                    Spacer()
                    Text(verbatim:report.backend.uppercased()).font(.caption.monospaced())
                        .foregroundStyle(.secondary).help("Bake backend")
                }
                .font(.headline)
                VStack(spacing:7) {
                    row(.matched,report.matchedCells)
                    row(.boundary,report.boundaryCells)
                    row(.outside,report.outsideCells)
                    row(.missing,report.missingCells)
                }
                Text("Counts include hidden cells. Each column shows its worst result.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Divider()
                VStack(spacing:5) {
                    statistic("Baked cells",report.bakedCells.formatted())
                    statistic("Reference cells",report.exactCells.formatted())
                    statistic("Source triangles",report.triangles.formatted())
                    if report.degenerateTriangles > 0 {
                        statistic("Degenerate triangles",report.degenerateTriangles.formatted())
                    }
                    statistic("Grid / depth","\(report.side)³  /  \(report.depth)")
                    statistic("Cell size",report.cellM.formatted(.number.precision(.significantDigits(1...6))) + " m")
                    statistic("Tolerance in cells",report.toleranceCells.formatted(.number.precision(.fractionLength(0...8))))
                }.font(.callout).monospacedDigit()
                Divider()
                cellInfo
                Spacer(minLength:0)
                HStack {
                    Button("Previous defect",systemImage:"chevron.left") { jump(backwards:true) }
                        .keyboardShortcut("[",modifiers:.command)
                    Button("Next defect",systemImage:"chevron.right") { jump(backwards:false) }
                        .keyboardShortcut("]",modifiers:.command)
                }.controlSize(.small).disabled(plane.defects.isEmpty)
                    .help("Cycle through projected columns with missing cells or extras outside tolerance.")
            }.frame(width:275,alignment:.leading)
        }
        .onAppear { mapFocus = true }
    }

    private var orientation: String {
        switch axis {
        case .x: "→ +Z    ↑ +Y"
        case .y: "→ +X    ↓ +Z"
        case .z: "→ +X    ↑ +Y"
        }
    }

    private var mapControls: some View {
        HStack(spacing:10) {
            Picker("Projection",selection:Binding(get:{ axis },set:switchAxis)) {
                ForEach(Axis.allCases,id:\.self) { value in
                    Text(verbatim:value.rawValue.uppercased()).tag(value)
                }
            }.pickerStyle(.segmented).frame(maxWidth:210)
            Spacer()
            Button("Zoom out",systemImage:"minus.magnifyingglass") { changeZoom(zoom/2) }
                .labelStyle(.iconOnly).disabled(zoom <= 1).keyboardShortcut("-",modifiers:.command)
            Text(verbatim:"\(zoom)×").monospacedDigit().frame(minWidth:30)
            Button("Zoom in",systemImage:"plus.magnifyingglass") { changeZoom(zoom*2) }
                .labelStyle(.iconOnly).disabled(zoom >= maxZoom).keyboardShortcut("=",modifiers:.command)
            if fitSurface && zoom == 1 {
                Button("Full Grid") { fitSurface = false; changeZoom(1) }
            } else {
                Button("Fit Surface") { fitSurface = true; select(plane.first); changeZoom(1) }
            }
        }
    }

    private func statistic(_ label:LocalizedStringKey,_ value:String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim:value)
        }
    }

    private func row(_ code: CoverageMark,_ count: Int) -> some View {
        HStack(spacing:8) {
            badge(code)
            Text(code.label)
            Spacer()
            Text(count,format:.number).monospacedDigit()
        }.help(code.detail)
    }

    private func badge(_ code: CoverageMark) -> some View {
        Image(systemName:code.symbol).foregroundStyle(code == .empty ? .white : code.color)
            .frame(width:22,height:20).background(CoverageMark.empty.color,in:RoundedRectangle(cornerRadius:5))
            .accessibilityHidden(true)
    }

    private func cell(_ id: Int) -> SIMD3<Int>? {
        review.coverage.cell(axis,column:id % report.side,row:id / report.side)
    }

    private var accessibilityPosition: String {
        guard let c = cell(index) else { return String(localized:"Empty column") }
        return String(localized:mark.label) + "  X \(c.x), Y \(c.y), Z \(c.z)"
    }

    @ViewBuilder private var cellInfo: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                badge(mark)
                Text(mark.label).fontWeight(.medium)
                Spacer()
                Image(systemName:hovered == nil ? "pin.fill" : "cursorarrow").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            let point = cell(index)
            Grid(alignment:.trailing,horizontalSpacing:17,verticalSpacing:3) {
                GridRow {
                    Text("Axis")
                    Text("Index").frame(maxWidth:.infinity,alignment:.trailing)
                    Text("Centre (m)").frame(maxWidth:.infinity,alignment:.trailing)
                }.foregroundStyle(.secondary)
                ForEach(0..<3,id:\.self) { i in
                    GridRow {
                        Text(verbatim:["X","Y","Z"][i])
                        if let point {
                            Text(verbatim:String(point[i]))
                            let metres = report.originM[i]+(Double(point[i])+0.5)*report.cellM
                            Text(metres,format:.number.precision(.fractionLength(2...5)))
                        } else { Text("—"); Text("—") }
                    }
                }
            }.font(.callout.monospacedDigit()).textSelection(.enabled)
        }
    }

    private func select(_ id:Int) {
        selected = id
        hovered = nil
        mapFocus = true
    }

    private func switchAxis(_ value:Axis) {
        let point = cell(pin)
        axis = value
        zoom = min(zoom,maxZoom)
        guard let point else { select(plane.first); return }
        let n = report.side
        switch value {
        case .x: select((n-1-point.y)*n+point.z)
        case .y: select(point.z*n+point.x)
        case .z: select((n-1-point.y)*n+point.x)
        }
    }

    private func move(_ command:MoveCommandDirection) {
        let n = report.side
        var x = pin % n, y = pin / n
        switch command {
        case .left: x = max(0,x-1)
        case .right: x = min(n-1,x+1)
        case .up: y = max(0,y-1)
        case .down: y = min(n-1,y+1)
        @unknown default: return
        }
        select(y*n+x)
    }

    private func changeZoom(_ value:Int) {
        zoom = max(1,min(maxZoom,value))
        select(pin)
    }

    private func jump(backwards:Bool) { select(plane.adjacent(to:pin,backwards:backwards)) }
}

/// One transformation for drawing, cursor readout and click selection.
private struct CoverageWindow {
    let side, step: Int
    let origin: CGPoint
    let scale: Double
    let image: CGImage
    let frame: CGRect

    init(plane:CoveragePlane,pin:Int,zoom:Int,fitSurface:Bool,size:CGSize) {
        let n = plane.side
        let area = fitSurface ? plane.occupied : CGRect(x:0,y:0,width:n,height:n)
        let scale = max(1e-6,min((size.width-32)/area.width,(size.height-32)/area.height)) * Double(zoom)
        let x = Double(pin%n)+0.5, y = Double(pin/n)+0.5
        let horizontal = max(0,size.width/2-12)/scale, vertical = max(0,size.height/2-12)/scale
        let cx = zoom > 1 ? x : min(x+horizontal,max(x-horizontal,area.midX))
        let cy = zoom > 1 ? y : min(y+vertical,max(y-vertical,area.midY))
        let base = CGPoint(x:size.width/2-cx*scale,y:size.height/2-cy*scale)
        let level = plane.levels.first { scale * Double(n/$0.width) >= 1 } ?? plane.levels.last!
        let reduction = n/level.width
        let pitch = scale*Double(reduction)
        let visible = CGRect(x:-base.x/pitch,y:-base.y/pitch,width:size.width/pitch,height:size.height/pitch)
        let full = CGRect(x:0,y:0,width:level.width,height:level.height)
        let crop = visible.integral.intersection(full)
        let tile = level.cropping(to:crop)
        let region = tile == nil ? full : crop
        side = n
        step = reduction
        origin = base
        self.scale = scale
        image = tile ?? level
        frame = CGRect(x:base.x+region.minX*pitch,y:base.y+region.minY*pitch,
                       width:region.width*pitch,height:region.height*pitch)
    }

    func centre(_ id:Int) -> CGPoint {
        CGPoint(x:origin.x+(Double(id%side)+0.5)*scale,y:origin.y+(Double(id/side)+0.5)*scale)
    }

    /// A reduced pixel represents the worst cell in the block. Resolve
    /// that same category when a user points at it in an overview.
    func hit(_ point:CGPoint,codes:[UInt8]) -> Int? {
        let u = (point.x-origin.x)/scale, v = (point.y-origin.y)/scale
        guard u >= 0, v >= 0, u < Double(side), v < Double(side) else { return nil }
        let column = Int(u), row = Int(v)
        var best = row*side+column
        for y in row/step*step..<(row/step+1)*step {
            for x in column/step*step..<(column/step+1)*step where codes[y*side+x] > codes[best] {
                best = y*side+x
            }
        }
        return best
    }
}

private struct CoverageMap: View {
    let plane: CoveragePlane
    let pin: Int
    let zoom: Int
    let fitSurface: Bool
    @Binding var hovered: Int?
    let select: (Int) -> Void

    var body: some View {
        GeometryReader { bounds in
            if bounds.size.width > 32, bounds.size.height > 32 {
                let window = CoverageWindow(plane:plane,pin:pin,zoom:zoom,fitSurface:fitSurface,size:bounds.size)
                Canvas { context,_ in
                    context.draw(Image(decorative:window.image,scale:1).interpolation(.none),in:window.frame)
                    if window.scale >= 12 {
                        var grid = Path()
                        let rect = window.frame
                        for x in stride(from:rect.minX,through:rect.maxX,by:window.scale) {
                            grid.move(to:CGPoint(x:x,y:rect.minY))
                            grid.addLine(to:CGPoint(x:x,y:rect.maxY))
                        }
                        for y in stride(from:rect.minY,through:rect.maxY,by:window.scale) {
                            grid.move(to:CGPoint(x:rect.minX,y:y))
                            grid.addLine(to:CGPoint(x:rect.maxX,y:y))
                        }
                        context.stroke(grid,with:.color(.black.opacity(0.35)),lineWidth:1)
                    }
                    let centre = window.centre(hovered ?? pin)
                    let radius = min(24,max(6,window.scale*0.56))
                    let ring = Path(ellipseIn:CGRect(x:centre.x-radius,y:centre.y-radius,width:radius*2,height:radius*2))
                    context.stroke(ring,with:.color(.black),lineWidth:4)
                    context.stroke(ring,with:.color(.white),lineWidth:2)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let point) = phase { hovered = window.hit(point,codes:plane.codes) }
                    else { hovered = nil }
                }
                .onTapGesture(coordinateSpace:.local) { point in
                    if let id = window.hit(point,codes:plane.codes) { select(id) }
                }
            }
        }
        .background(CoverageMark.empty.color,in:RoundedRectangle(cornerRadius:8))
        .clipShape(RoundedRectangle(cornerRadius:8))
    }
}
