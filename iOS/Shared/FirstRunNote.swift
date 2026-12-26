import SwiftUI

/// The note shown once, before anything else, saying what the app does with what it sees.
struct FirstRunNote: View {
    let title: String
    let points: [(symbol: String, text: String)]
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                ForEach(points.indices, id: \.self) { index in
                    Label {
                        Text(points[index].text)
                    } icon: {
                        Image(systemName: points[index].symbol).foregroundStyle(.tint)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: done) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(24)
            .accessibilityIdentifier("first-run.continue")
        }
        .interactiveDismissDisabled()
    }
}

/// Remembers that the first-run note was read.
enum FirstRun {
    static let key = AppLaunch.preference("firstRunNoteRead")

    static var isNeeded: Bool {
        get { !UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(!newValue, forKey: key) }
    }
}
