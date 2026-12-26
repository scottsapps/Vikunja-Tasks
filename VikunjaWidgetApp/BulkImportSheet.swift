import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

struct BulkImportSheet: View {
    var store: TaskStore
    @Environment(\.dismiss) private var dismiss

    @State private var spec: BulkImportSpec?
    @State private var parseError: String?
    @State private var phase: Phase = .idle
    @State private var isDragTargeted = false

    // fileImporter is only used on iOS; macOS uses NSOpenPanel directly.
    @State private var showFilePicker = false

    enum Phase: Equatable {
        case idle
        case importing
        case done(count: Int)
    }

    var body: some View {
        NavigationStack {
            Form {
                fileSection
                if let spec {
                    previewSections(spec)
                } else {
                    formatSection
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Bulk Import")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbarContent }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 480)
        #endif
        // On the whole sheet, so a file can be dropped anywhere on it.
        .overlay {
            if isDragTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isDragTargeted)
        .onDrop(of: [UTType.fileURL, UTType.plainText], isTargeted: $isDragTargeted) { providers in
            handleDrop(providers)
        }
        #if os(iOS)
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.plainText, .text],
            onCompletion: { result in
                switch result {
                case .success(let url): loadFile(from: url)
                case .failure(let err): parseError = err.localizedDescription
                }
            }
        )
        #endif
    }

    // MARK: - Sub-views

    /// Dragging in a file makes sense with room for a second window.
    private var suggestsDragAndDrop: Bool {
        #if os(macOS)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if case .done = phase {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        } else {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                if phase == .importing {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Import") {
                        guard let spec else { return }
                        Task { await importTasks(spec) }
                    }
                    .disabled(spec.map { resolvedProject(for: $0) == nil } ?? true)
                }
            }
        }
    }

    @ViewBuilder
    private var fileSection: some View {
        if case .done(let count) = phase {
            Section {
                Label {
                    Text("^[\(count) task](inflect: true) queued for creation.")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        } else {
            Section {
                Button {
                    pickFile()
                } label: {
                    Label(spec == nil ? "Choose File" : "Choose Different File",
                          systemImage: "doc.badge.plus")
                }
                .disabled(phase == .importing)
            } footer: {
                if let parseError {
                    Text(parseError).formNote().foregroundStyle(.red)
                } else if spec == nil, suggestsDragAndDrop {
                    Text("Or drag a file here.").formNote()
                }
            }
        }
    }

    private var formatSection: some View {
        Section {
            Text(verbatim: """
                Work
                urgent, feature
                2024-04-01 Fix the login bug
                2024-04-03 Write release notes
                """)
                .font(.system(.callout, design: .monospaced))
        } header: {
            Text("File Format")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Line 1: the project's name").formNote()
                Text("Line 2: labels separated by commas, or a blank line").formNote()
                Text("Every other line: a due date (yyyy-mm-dd), then the task's title").formNote()
            }
        }
    }

    @ViewBuilder
    private func previewSections(_ spec: BulkImportSpec) -> some View {
        let isBlocked = resolvedProject(for: spec) == nil
        Section {
            LabeledContent("Project") {
                HStack(spacing: 4) {
                    Text(spec.projectName)
                    if isBlocked {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                    }
                }
            }
            if !spec.labelTitles.isEmpty {
                LabeledContent("Labels") {
                    Text(spec.labelTitles.joined(separator: ", "))
                }
            }
        } footer: {
            // Said outright: it is why Import is unavailable.
            if isBlocked { importBlockedReason(for: spec).formNote() }
        }

        Section {
            ForEach(spec.tasks) { task in
                LabeledContent {
                    Text(task.dueDate.formatted(.dateTime.month(.abbreviated).day().year()))
                        .fixedSize()
                } label: {
                    Text(task.title)
                }
            }
        } header: {
            Text("^[\(spec.tasks.count) Task](inflect: true)")
        } footer: {
            if !spec.skippedLines.isEmpty {
                Label {
                    Text("^[\(spec.skippedLines.count) line](inflect: true) couldn't be read and will be skipped.").formNote()
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
    }

    // MARK: - File picking

    private func pickFile() {
#if os(macOS)
        // NSOpenPanel must be created and presented on the main thread.
        // Task { @MainActor in } guarantees that even if the call site escapes
        // the View's implicit actor context. beginSheetModal attaches the panel
        // to the existing sheet window rather than floating it separately.
        Task { @MainActor in
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.plainText, .text]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.message = "Choose a task import file"
            if let window = NSApp.keyWindow {
                panel.beginSheetModal(for: window) { response in
                    guard response == .OK, let url = panel.url else { return }
                    loadFile(from: url)
                }
            } else {
                panel.begin { response in
                    guard response == .OK, let url = panel.url else { return }
                    loadFile(from: url)
                }
            }
        }
#else
        showFilePicker = true
#endif
    }

    // MARK: - Drag & drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        // File dragged from Finder: provider carries a file URL.
        // loadDataRepresentation is more reliable than loadObject(ofClass: URL.self)
        // for cross-process Finder drags.
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                guard let data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                DispatchQueue.main.async { loadFile(from: url) }
            }
            return true
        }

        // Plain text dragged directly (e.g. from a text editor selection).
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.plainText.identifier) { data, _ in
                guard let data, let text = String(data: data, encoding: .utf8) else { return }
                DispatchQueue.main.async { parseText(text) }
            }
            return true
        }

        return false
    }

    // MARK: - Loading & parsing

    private func loadFile(from url: URL) {
        spec = nil
        parseError = nil
        phase = .idle

        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            parseText(text)
        } catch {
            parseError = "Could not read file: \(error.localizedDescription)"
        }
    }

    private func parseText(_ text: String) {
        switch BulkImportParser.parse(text) {
        case .success(let s):
            spec = s
            parseError = nil
        case .failure(let err):
            spec = nil
            parseError = err.localizedDescription
        }
    }

    // MARK: - Import

    /// The project the import goes into. Only writable projects match, so a
    /// project shared read-only blocks the import up front instead of every
    /// task bouncing off the server.
    private func resolvedProject(for spec: BulkImportSpec) -> VikunjaProject? {
        matchingProject(in: store.writableProjects, for: spec)
    }

    private func matchingProject(in projects: [VikunjaProject], for spec: BulkImportSpec) -> VikunjaProject? {
        projects.first { $0.title.lowercased() == spec.projectName.lowercased() }
            ?? projects.first { $0.title.lowercased().hasPrefix(spec.projectName.lowercased()) }
    }

    private func importBlockedReason(for spec: BulkImportSpec) -> Text {
        if resolvedProject(for: spec) != nil { return Text(verbatim: "") }
        if matchingProject(in: store.projects, for: spec) != nil {
            return Text("Project '\(spec.projectName)' is shared with you as read-only, so tasks can't be imported into it.")
        }
        return Text("Project '\(spec.projectName)' not found in your Vikunja account.")
    }

    private func importTasks(_ spec: BulkImportSpec) async {
        guard let project = resolvedProject(for: spec) else { return }
        phase = .importing
        DiagnosticLog.breadcrumb("bulkImport")
        DiagnosticLog.info("bulk import: \(spec.tasks.count) tasks, \(spec.labelTitles.count) labels")
        defer { DiagnosticLog.endBreadcrumb("bulkImport") }

        var resolvedLabels: [VikunjaLabel] = []
        for title in spec.labelTitles {
            if let existing = store.labels.first(where: { $0.title.lowercased() == title.lowercased() }) {
                resolvedLabels.append(existing)
            } else if store.canReachServer {
                if let created = try? await VikunjaAPI.createLabel(title: title) {
                    resolvedLabels.append(created)
                    await MainActor.run { store.labels.append(created) }
                }
            }
        }

        for task in spec.tasks {
            store.createTask(
                projectId: project.id,
                title: task.title,
                dueDate: task.dueDate,
                labels: resolvedLabels
            )
        }

        phase = .done(count: spec.tasks.count)
    }
}
