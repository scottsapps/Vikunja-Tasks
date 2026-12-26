import SwiftUI

struct AddTaskView: View {
    @Bindable var store: WatchStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var parsed: QuickAddResult?

    var body: some View {
        // Scrolls: a date, project and label are already taller than the screen.
        ScrollView {
            VStack(spacing: 8) {
                TextField("New task", text: $text)
                    .onSubmit { parse() }
                if let p = parsed {
                    ParsedChips(result: p)
                    Button("Add") {
                        Task { await store.create(from: p); dismiss() }
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Review") { parse() }
                        .disabled(text.isEmpty)
                }
            }
        }
        #if DEBUG
        .task {
            guard let shot = ScreenshotMode.argument("Text") else { return }
            text = shot
            parse()
        }
        #endif
        .navigationTitle("New Task")
    }

    private func parse() {
        let normalized = DictationNormalizer.normalize(text)
        parsed = QuickAddParser.parse(normalized,
                                      knownProjects: store.projects.filter { !$0.isReadOnly },
                                      knownLabels: store.labels)
    }
}
