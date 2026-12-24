import CompanionFormat
import PhotosUI
import SwiftUI

struct PhotoObjectScreen: View {
    @State private var items: [PhotosPickerItem] = []
    @State private var measurement = ""
    @State private var job: UUID?
    @State private var status = PhotoReconstruction.Status()
    @State private var problem: String?
    @State private var object: VoxelScan.Prepared?
    @State private var reviewing = false
    @FocusState private var measuring: Bool

    private var centimetres: Double? { try? Double(measurement, format: .number) }
    private var validSize: Bool { measurement.isEmpty || (1...1000).contains(centimetres ?? 0) }

    var body: some View {
        List {
            if !PhotoReconstruction.supported {
                ContentUnavailableView("Photo reconstruction unavailable", systemImage: "camera.fill",
                                       description: Text("This device cannot build a model from photos. You can still try voxelising the sample in Room."))
                    .accessibilityIdentifier("object.unsupported")
            } else if job != nil {
                Section {
                    ProgressView(value: status.fraction) { Text(status.message) }
                        .accessibilityIdentifier("object.progress")
                    Button("Cancel", role: .cancel) { job = nil }
                } footer: {
                    Text("Keep Voxel Scan open and your iPhone unlocked while the model is built.")
                }
            } else {
                selection
                Section {
                    Button("Build 3D model", systemImage: "cube") {
                        measuring = false
                        problem = nil
                        status = .init()
                        job = UUID()
                    }
                    .disabled(items.count < PhotoReconstruction.minimum || !validSize)
                    .accessibilityIdentifier("object.build")
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    }
                } footer: {
                    Text("Reconstruction runs on this iPhone. Voxel Scan removes its temporary copies when the job ends. The model and octree contain no original photos.")
                }
            }
        }
        .navigationTitle("Object from photos")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { measuring = false }
            }
        }
        .task(id: job) {
            guard let current = job else { return }
            do {
                let model = try await PhotoReconstruction().build(items, longestSideCM: centimetres) { update in
                    if job == current { status = update }
                }
                guard !Task.isCancelled, job == current else { return }
                object = model
                reviewing = true
            } catch {
                guard !Task.isCancelled, job == current else { return }
                problem = error.localizedDescription
            }
            job = nil
        }
        .navigationDestination(isPresented: $reviewing) {
            if let object {
                ReviewScreen(object: object)
                    .navigationTitle("Review")
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onChange(of: reviewing) { _, visible in
            if !visible { object = nil }
        }
    }

    @ViewBuilder private var selection: some View {
        let pickerTitle = items.isEmpty ? "Choose photos" : "Change selection (\(items.count))"
        Section {
            Label("Keep the object still in soft, even light. A textured, matte surface works best.", systemImage: "sun.max")
            Label("Walk around it at two heights. Keep most of the previous view in each new shot.", systemImage: "arrow.triangle.2.circlepath")
        } header: {
            Text("Take photos with Camera")
        }
        Section {
            PhotosPicker(selection: $items, maxSelectionCount: PhotoReconstruction.maximum, selectionBehavior: .ordered,
                         matching: .images, preferredItemEncoding: .current) {
                Label(pickerTitle, systemImage: "photo.on.rectangle")
            }
            .accessibilityIdentifier("object.photos")
            .onChange(of: items) { problem = nil }
        } footer: {
            Text("Choose \(PhotoReconstruction.minimum)–\(PhotoReconstruction.maximum) overlapping photos. Aim for 20 or more to cover every side. A single photo cannot show the back.")
        }
        Section {
            LabeledContent("Longest side (cm)") {
                TextField("Auto", text: $measurement)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .focused($measuring)
                    .accessibilityLabel("Longest side in centimetres")
            }
        } footer: {
            if validSize {
                Text("Optional. Enter the measured length for a known scale, or leave it empty to use the model’s estimated size.")
            } else {
                Text("Enter a length between 1 and 1,000 cm.").foregroundStyle(.red)
            }
        }
    }
}
