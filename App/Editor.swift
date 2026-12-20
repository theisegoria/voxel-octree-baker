import SwiftUI
import MetalKit
import StudioKit
import UniformTypeIdentifiers

private struct Request: Equatable {
    var project: Project
    var mode: Int
    var time: Double
}

struct Editor: View {
    let document: StudioDocument
    @Environment(\.undoManager) private var undo
    @State private var mode = 0
    @State private var mesh = false
    @State private var flight = false
    @State private var eye = SIMD3<Float>(0.5,0.5,1.9)
    @FocusState private var focused: Bool
    private let displays = ["Shaded","Level","Normal","Chunks","Roughness","Relief"]
    private var meshMode: Bool { mesh && !document.project.isOctree && !document.project.isTerrain }
    @State private var preview: StudioKit.Preview?
    @State private var revision = 0
    @State private var time = 0.25
    @State private var playing = false
    @State private var camera = Camera()
    @State private var dragStart: Camera?
    @State private var measure = SurfaceInstrument()
    @Environment(\.displayScale) private var displayScale
    @AppStorage("viewerQuality") private var quality = ViewerQuality.automatic
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @SceneStorage("showInspector") private var inspector = false
    @State private var importing = false
    @State private var readingTerrain = false
    @State private var terrainImport: TerrainImport?
    @State private var comparing = false
    @State private var failure: String?
    @State private var rendererFailure: String?
    @State private var output: URL?
    @State private var exporting = false
    @State private var busy = false
    @AppStorage("metrics") private var showMetrics = true
    @AppStorage("hints") private var hints = true

    private var request: Request { Request(project: document.project, mode: meshMode ? 0 : 4, time: time) }
    private var lens: ViewerLens {
        ViewerLens(yaw: camera.yaw, pitch: camera.pitch, zoom: camera.zoom, eye: flight ? eye : nil)
    }
    private var measuredRevision: Int { measure.enabled && !meshMode && preview?.octree != nil ? revision : -1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing:10) {
                if !document.project.isOctree && !document.project.isTerrain {
                    Toggle("Mesh",isOn:$mesh).toggleStyle(.button)
                        .help("Switch to the editable cutaway mesh")
                        .keyboardShortcut("m",modifiers:[.option,.command])
                }
                if meshMode {
                    Text("Cutaway preview").font(.headline)
                } else {
                    ViewThatFits(in: .horizontal) {
                        displayPicker.pickerStyle(.segmented).fixedSize()
                        displayPicker.pickerStyle(.menu).fixedSize()
                    }
                }
                Spacer(minLength:0)
                if !meshMode {
                    ViewportQualityMenu(quality: $quality, lowPower: lowPower)
                    Toggle("Measure", systemImage: "ruler", isOn: $measure.enabled)
                        .toggleStyle(.button).labelStyle(.iconOnly)
                        .keyboardShortcut("m", modifiers: [.command, .shift])
                        .help("Measure two baked surfaces")
                        .disabled(preview?.octree == nil || rendererFailure != nil)
                    Toggle("Fly",systemImage:"airplane",isOn:$flight)
                        .toggleStyle(.button).keyboardShortcut("f",modifiers:[.command,.option])
                }
            }.padding(.horizontal,12).padding(.top,8).controlSize(.small)
            stage.clipShape(RoundedRectangle(cornerRadius:Theme.Radius.viewportPanel))
                .padding(Theme.Spacing.content)
                .focusable().focused($focused).focusEffectDisabled()
                .onKeyPress(phases:[.down,.repeat]) { press in navigate(press) }
                .onChange(of:flight) { _,enabled in
                    if enabled { startFlight() }
                    focused = true
                }
                .onChange(of:mesh) { _,enabled in if enabled { measure.enabled = false; flight = false; inspector = true } }
                .onChange(of: measure.enabled) { _, enabled in
                    if enabled { focused = true }
                }
                .task(id: measuredRevision) {
                    await measure.attach(measuredRevision >= 0 ? preview?.octree : nil, revision: measuredRevision)
                }
            if measuredRevision >= 0 {
                SurfaceRuler(instrument: measure) {
                    guard !busy else { return }
                    focused = true
                    measure.pick(SIMD2(repeating: 0.5), lens: lens, revision: revision)
                }
            }
            statusBar
        }
        .inspector(isPresented: $inspector) {
            Controls(document:document,metrics:preview?.metrics ?? [],preview:preview,mesh:meshMode,compare:{ comparing = true },
                     canExport:!busy && !exporting && failure == nil && preview != nil,exportPair:{ save(.pair) },
                     exportStream:{ save(.stream) },exportRecipe:{ save(.recipe) },didExport:{ output = $0 })
                .inspectorColumnWidth(min: 245, ideal: 285, max: 380)
        }
        .sheet(item: $terrainImport) { input in
            TerrainRegionSheet(input: input) { next in
                guard document.project == input.source else {
                    throw StudioError(String(localized:"The project changed during import. Try again."))
                }
                document.change(next, undo: undo, name: String(localized:"Import Region"))
                mesh = false
                inspector = true
                reset()
            }
        }
        .sheet(isPresented:$comparing) {
            CompareViewsSheet(project:document.project,
                              camera:flight ? .flight(eye:eye,forward:forward,zoom:camera.zoom) : .orbit(forward:forward))
        }
        .navigationTitle(Studio.name)
        .navigationSubtitle(document.project.inputName ?? (document.project.name == Studio.sample ? NSLocalizedString(Studio.sample,comment:"Demo name") : document.project.name))
        .toolbar {
            GameLinkButton(document:document)
            StudioHistoryButton(document:document)
            if !Engine.inputExtensions.isEmpty {
                Button("Import", systemImage: "square.and.arrow.down") { importing = true }
                    .help(String(format:NSLocalizedString("Import %@",comment:"Accepted file extensions"),Engine.inputExtensions.joined(separator:", ")))
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(readingTerrain)
            }
            Button("Reset Camera", systemImage: "viewfinder") { reset() }
                .keyboardShortcut("0", modifiers: .command)
            Button("Export", systemImage: "square.and.arrow.up") { save() }
                .primaryStudioAction().keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(busy || exporting || failure != nil || preview == nil)
            Button("Inspector", systemImage: "sidebar.right") { inspector.toggle() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: Engine.inputExtensions.map { $0 == "terrain" ? UTType.folder : UTType(filenameExtension:$0) ?? UTType.data }) { result in
            switch result {
            case .success(let url): Task { await load(url) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { NSAlert(error:error).runModal() }
            }
        }
        .onChange(of:document.project) { output = nil }
        .task {
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            for await active in NotificationCenter.default.notifications(named: .NSProcessInfoPowerStateDidChange)
                .map({ _ in ProcessInfo.processInfo.isLowPowerModeEnabled }) {
                lowPower = active
            }
        }
        .task(id: request) { await refresh(request) }
        .tint(Theme.accent)
    }
    private var displayPicker: some View {
        Picker("Display", selection: $mode) {
            ForEach(displays.indices, id: \.self) { index in
                Text(LocalizedStringKey(displays[index])).tag(index)
            }
        }.labelsHidden()
    }
    private var forward: SIMD3<Float> {
        let y = Float(camera.yaw), p = Float(camera.pitch)
        return SIMD3(sin(y)*cos(p), -sin(p), -cos(y)*cos(p))
    }
    private func startFlight() { eye = SIMD3<Float>(repeating:0.5) - forward * 1.4 }
    private func reset() { camera = Camera(); startFlight() }
    private func navigate(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.intersection([.command,.control,.option]).isEmpty else { return .ignored }
        if measure.enabled {
            switch press.key {
            case .escape: measure.enabled = false; return .handled
            case .delete: measure.clear(); return .handled
            case .return:
                if press.phase == .down && !busy {
                    measure.pick(SIMD2(repeating: 0.5), lens: lens, revision: revision)
                }
                return .handled
            default: break
            }
        }
        switch press.key {
        case .leftArrow: camera.yaw -= 0.075
        case .rightArrow: camera.yaw += 0.075
        case .upArrow: camera.pitch = max(-1.55,camera.pitch - 0.075)
        case .downArrow: camera.pitch = min(1.55,camera.pitch + 0.075)
        default:
            guard flight && !meshMode else { return .ignored }
            let y = Float(camera.yaw), distance: Float = press.modifiers.contains(.shift) ? 0.12 : 0.035
            let right = SIMD3<Float>(cos(y),0,sin(y))
            switch press.characters.lowercased() {
            case "w": eye += forward * distance
            case "s": eye -= forward * distance
            case "a": eye -= right * distance
            case "d": eye += right * distance
            case "e": eye.y += distance
            case "q": eye.y -= distance
            default: return .ignored
            }
        }
        return .handled
    }
    private var stage: some View {
        ZStack {
            Theme.viewportBackground
            if let preview {
                Group {
                    if let tree = preview.octree {
                        GeometryReader { geometry in
                            let size = geometry.size
                            let texture = quality.textureSize(width: size.width, height: size.height,
                                                              displayScale: displayScale, lowPower: lowPower)
                            RayViewport(tree: tree, publication: preview.publication, revision: revision, lens: lens, mode: mode,
                                        texture: texture, pick: measure.pending, instrument: measure) { rendererFailure = $0 }
                                .contentShape(Rectangle())
                                .simultaneousGesture(SpatialTapGesture().onEnded { event in
                                    guard measure.enabled, !busy,
                                          let location = ViewerLens.location(x: event.location.x, y: event.location.y,
                                                                             width: size.width, height: size.height) else { return }
                                    focused = true
                                    measure.pick(location, lens: lens, revision: revision)
                                })
                                .overlay {
                                    if measure.enabled { SurfaceOverlay(lens: lens, ruler: measure.ruler, texture: texture) }
                                }
                        }
                    } else {
                        Viewport(mesh:preview.mesh, revision:revision, camera:camera) { rendererFailure = $0 }
                    }
                }
                    .accessibilityLabel(document.project.name + ", " + NSLocalizedString(preview.octree == nil ? "Mesh" : displays[mode],comment:"Voxel display mode"))
                    .gesture(DragGesture().onChanged { value in
                        focused = true
                        let start = dragStart ?? camera
                        dragStart = start
                        camera.yaw = start.yaw + value.translation.width * 0.008
                        camera.pitch = max(-1.55, min(1.55, start.pitch + value.translation.height * 0.008))
                    }.onEnded { _ in dragStart = nil })
                    .onTapGesture(count: 2) { if !measure.enabled { reset() } }
            }
            if let issue = rendererFailure ?? failure {
                ContentUnavailableView("Preview unavailable", systemImage: "exclamationmark.triangle", description: Text(LocalizedStringKey(issue)))
                    .preferredColorScheme(.dark)
            } else if preview == nil { ProgressView().controlSize(.large) }
        }
        .overlay(alignment:.topLeading) {
            if showMetrics, preview != nil, failure == nil {
                StudioHUD(text:flight ? String(localized:"Fly camera") : String(localized:"Orbit camera")).padding(12).allowsHitTesting(false)
            }
        }
        .overlay(alignment:.topTrailing) {
            if showMetrics, preview?.octree != nil {
                Text("Root chunk resident").font(.caption.bold()).foregroundStyle(Theme.accentLight)
                    .padding(.horizontal,10).padding(.vertical,5).background(Theme.viewportPanel,in:Capsule()).padding(12)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment:.bottomLeading) {
            if hints, preview != nil, failure == nil, !measure.enabled {
                StudioHUD(text:flight ? String(localized:"WASD · Q/E height · Arrow keys to turn") : String(localized:"Drag to orbit · Double-click to reset"))
                    .padding(12).allowsHitTesting(false)
            }
        }
        .overlay(alignment:.bottomTrailing) {
            if mode == 1, !meshMode {
                HStack(spacing:6) {
                    Text("Near")
                    LinearGradient(colors:[.cyan,.purple,.orange],startPoint:.leading,endPoint:.trailing)
                        .frame(width:64,height:6).clipShape(Capsule())
                    Text("Far")
                }.font(.caption).foregroundStyle(Theme.hudText).padding(8).background(Theme.hudFill,in:Capsule())
                    .padding(12).allowsHitTesting(false)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if let preview, !busy, !exporting, !meshMode {
                Text(String(format:NSLocalizedString("%@ cells",comment:"Voxel count"),preview.metrics.first?.1 ?? "")).monospacedDigit()
                if preview.metrics.count > 2 { Text(String(format:NSLocalizedString("Depth %@",comment:"Tree depth"),preview.metrics[2].1)) }
            }
            if busy || exporting || readingTerrain { ProgressView().controlSize(.small) }
            if readingTerrain { Text("Reading terrain…") }
            if exporting { Text("Exporting…") }
            else if let output {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            }
            Spacer()
            Image(systemName: "magnifyingglass")
            Slider(value: $camera.zoom, in: 0.35...3) { Text("Zoom") }.frame(width: 110)
            Text(camera.zoom, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 42)
        }.font(.callout).controlSize(.small).padding(.horizontal, 16).frame(height: 42)
    }

    private func refresh(_ input: Request) async {
        busy = true
        do {
            if !playing { try await Task.sleep(for: .milliseconds(65)) }
            let prior = preview
            let job = Task.detached(priority: .userInitiated) {
                try Engine.preview(input.project,mode:input.mode,time:input.time,previous:prior)
            }
            let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            try Task.checkCancellation()
            rendererFailure = nil
            preview = result
            revision += 1
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            failure = error.localizedDescription
            preview = nil
            playing = false
        }
        busy = false
    }

    private func load(_ url: URL) async {
        // A Terrain 1.3 bundle offers its signed samples as well as its mesh.
        var bricks = false
        if Engine.offersDistanceBricks(url) {
            let alert = NSAlert()
            alert.messageText = String(localized:"This terrain contains distance bricks.")
            alert.informativeText = String(localized:"Read the bricks directly for a solid volume with its caves, or import the combined surface mesh.")
            alert.addButton(withTitle:String(localized:"Read Distance Bricks"))
            alert.addButton(withTitle:String(localized:"Import Surface Mesh"))
            alert.addButton(withTitle:String(localized:"Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: bricks = true
            case .alertSecondButtonReturn: break
            default: return
            }
        } else if url.pathExtension.lowercased() == "terrain" {
            readingTerrain = true
            defer { readingTerrain = false }
            do {
                let preview = try await TerrainImport.prepare(url, source: document.project)
                guard document.project == preview.source else {
                    throw StudioError(String(localized:"The project changed during import. Try again."))
                }
                terrainImport = preview
            } catch { NSAlert(error:error).runModal() }
            return
        }
        do {
            let source = document.project, direct = bricks
            let next = try await Task.detached {
                let scope = url.startAccessingSecurityScopedResource()
                defer { if scope { url.stopAccessingSecurityScopedResource() } }
                return try Engine.importing(url,into:source,distanceBricks:direct)
            }.value
            guard document.project == source else { throw StudioError(String(localized:"The project changed during import. Try again.")) }
            document.change(next, undo: undo, name: String(localized:"Import"))
            if next.isTerrain { mesh = false; inspector = true; reset() }
        } catch { NSAlert(error: error).runModal() }
    }

    private enum ExportKind: Sendable { case snapshot, pair, stream, recipe }

    private func save(_ kind:ExportKind = .snapshot) {
        let source = document.project
        let publication = preview?.publication
        let panel = NSSavePanel()
        let scene: URL?
        if kind == .recipe {
            guard let ext = Engine.recipeMeshExtension(source) else { return }
            let picker = NSOpenPanel()
            picker.message = String(localized:"Choose the original mesh. Its bytes must match the embedded source.")
            picker.allowedContentTypes = [UTType(filenameExtension:ext) ?? .data]
            picker.treatsFilePackagesAsDirectories = true
            guard picker.runModal() == .OK, let mesh = picker.url else { return }
            scene = mesh
            panel.allowedContentTypes = [UTType(exportedAs:Engine.recipeType,conformingTo:.json)]
            let parent = mesh.deletingLastPathComponent()
            panel.directoryURL = ["voxelscan","terrain"].contains(parent.pathExtension.lowercased())
                ? parent.deletingLastPathComponent() : parent
            panel.message = String(localized:"Save beside the mesh or in a parent folder. Keep the mesh with this recipe.")
        } else { scene = nil }
        let suffix = kind == .recipe ? ".svobake" : "." + Engine.outputExtension
        panel.nameFieldStringValue = source.name + (kind == .pair ? " - Rays" : suffix)
        if kind == .pair {
            panel.message = String(localized:"Choose a new folder name. It will contain Scene.svo and Scene.svorefine.")
        }
        if kind == .stream {
            panel.message = String(localized:"Saving over a stream of the same grid publishes the next generation. Unchanged chunks keep their version.")
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    switch kind {
                    case .pair: _ = try RefinedScene.export(source,to:url)
                    case .stream: try Engine.exportStream(source,to:url,publication:publication)
                    case .snapshot: try Engine.export(source,to:url)
                    case .recipe:
                        guard let scene else { throw StudioError("Choose the original OBJ or glTF mesh for this project.") }
                        let scoped = scene.startAccessingSecurityScopedResource()
                        defer { if scoped { scene.stopAccessingSecurityScopedResource() } }
                        try Engine.exportRecipe(source,matching:scene,to:url)
                    }
                }.value
                if source == document.project { output = url }
            } catch let issue as StudioError {
                let message = Bundle.main.localizedString(forKey:issue.message,value:issue.message,table:nil)
                NSAlert(error:StudioError(message)).runModal()
            } catch { NSAlert(error:error).runModal() }
        }
    }
}

private struct RayViewport: NSViewRepresentable {
    let tree: Data
    let publication: SolidPublication?
    let revision: Int
    let lens: ViewerLens
    let mode: Int
    let texture: SIMD2<Int>
    let pick: SurfacePick?
    let instrument: SurfaceInstrument
    let onError: @MainActor (String) -> Void

    func makeCoordinator() -> RayRenderer { RayRenderer() }
    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.autoResizeDrawable = false
        view.framebufferOnly = false
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.colorPixelFormat = .bgra8Unorm
        do { try context.coordinator.prepare(view) }
        catch {
            let message = error.localizedDescription
            Task { @MainActor in onError(message) }
        }
        return view
    }
    func updateNSView(_ view: MTKView, context: Context) {
        let renderer = context.coordinator
        let size = CGSize(width: texture.x, height: texture.y)
        if view.drawableSize != size { view.drawableSize = size }
        if revision != renderer.revision, let gpu = view.device {
            renderer.update(tree, publication:publication, device:gpu)
            renderer.revision = revision
            if renderer.mapping == nil { Task { @MainActor in onError("Unable to allocate the octree buffer.") } }
        }
        renderer.lens = lens
        renderer.mode = mode
        if let pick, pick.revision == revision { renderer.sample(pick, in: view, instrument: instrument) }
        view.needsDisplay = true
    }
}

@MainActor private final class RayRenderer: NSObject, MTKViewDelegate {
    var revision = -1
    var lens = ViewerLens(yaw: Studio.yaw, pitch: Studio.pitch, zoom: 1)
    var mode = 0
    var mapping: MTLBuffer?
    private var chunks: ViewerUpload?

    func update(_ tree: Data, publication: SolidPublication?, device: MTLDevice) {
        if let publication, let queue {
            do {
                let cache = try chunks ?? ViewerUpload(queue:queue)
                mapping = try cache.upload(publication)
                chunks = cache
                return
            } catch {
                // A full mapping also works on devices without the relocation kernel.
            }
        }
        chunks = nil
        mapping = tree.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress else { return nil }
            return device.makeBuffer(bytes:address,length:bytes.count,options:.storageModeShared)
        }
    }
    private var sampler: SurfaceSampler?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLComputePipelineState?

    func prepare(_ view: MTKView) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue(),
              let shader = gpu.makeDefaultLibrary()?.makeFunction(name:"rayViewport") else {
            throw StudioError("Metal ray casting is unavailable.")
        }
        pipeline = try gpu.makeComputePipelineState(function:shader)
        sampler = SurfaceSampler(device: gpu)
        self.queue = queue
        view.device = gpu
        view.delegate = self
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { view.needsDisplay = true }

    func sample(_ pick: SurfacePick, in view: MTKView, instrument: SurfaceInstrument) {
        guard let mapping, let sampler, let queue else {
            Task { @MainActor in instrument.complete(pick.id, sample: nil, failed: true) }
            return
        }
        sampler.sample(pick, size: SIMD2(Int(view.drawableSize.width), Int(view.drawableSize.height)),
                       mapping: mapping, queue: queue, instrument: instrument)
    }

    func draw(in view: MTKView) {
        guard let mapping, let pipeline, let drawable = view.currentDrawable,
              let command = queue?.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else { return }
        var uniforms = lens.uniforms(mode: mode)
        var position = lens.position
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(mapping,offset:0,index:0)
        encoder.setBytes(&uniforms,length:16,index:1)
        encoder.setBytes(&position,length:16,index:2)
        encoder.setTexture(drawable.texture,index:0)
        let size = MTLSize(width:drawable.texture.width,height:drawable.texture.height,depth:1)
        encoder.dispatchThreads(size,threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}
