import SwiftUI
import WidgetKit

/// "Add to Veyrn" in the share sheet: the shared page or text as a new task,
/// ready to adjust before it is saved.
struct ShareView: View {
    let items: [NSExtensionItem]
    let onFinish: () -> Void
    let onCancel: () -> Void

    @State private var title = ""
    @State private var notes = ""
    @State private var projects: [VikunjaProject] = []
    @State private var projectId: Int?
    @State private var hasDueDate = false
    @State private var dueDate = Date()
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trimmedTitle.isEmpty && projectId != nil && !isSaving && !isLoading }

    var body: some View {
        NavigationStack {
            Group {
                if !VikunjaConfig.isConfigured {
                    ContentUnavailableView("Not signed in", systemImage: "person.crop.circle",
                                           description: Text("Open Veyrn and add your account first."))
                } else if !isLoading && projects.isEmpty {
                    ContentUnavailableView("No projects yet", systemImage: "folder",
                                           description: Text("Open Veyrn once so it can load your projects."))
                } else {
                    form
                }
            }
            .navigationTitle("New Task")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Add") { save() }
                            .disabled(!canSave)
                            .keyboardShortcut(.return, modifiers: .command)
                    }
                }
            }
        }
        .task { await prepare() }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Task title", text: $title, axis: .vertical)
                    .lineLimit(1...4)
                TextField("Notes", text: $notes, axis: .vertical)
                    .lineLimit(3...8)
            }
            Section {
                Picker("Project", selection: $projectId) {
                    ForEach(projects) { project in
                        Text(verbatim: project.title).tag(Optional(project.id))
                    }
                }
                Toggle("Due Date", isOn: $hasDueDate.animation())
                if hasDueDate {
                    DatePicker("Date", selection: $dueDate, displayedComponents: .date)
                }
            }
            if let errorMessage {
                Text(verbatim: errorMessage).font(.callout).foregroundStyle(.red)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
    }

    private func prepare() async {
        guard isLoading else { return }
        // Starts watching the network now, so `save()` knows the answer.
        _ = Reachability.shared
        // The app and the widgets keep this current; asking the server here
        // would make the sheet wait on the network before it could be used.
        projects = (WidgetCache.load()?.projects ?? []).filter { !$0.isReadOnly && !$0.isArchivedProject }
        projectId = (projects.first { $0.title.lowercased() == "inbox" } ?? projects.first)?.id
        let draft = await SharedContent.draft(from: items)
        title = draft.title
        notes = draft.notes
        isLoading = false
    }

    private func save() {
        guard canSave, let projectId, let accountId = VikunjaConfig.activeAccount?.id else { return }
        isSaving = true
        errorMessage = nil
        let title = String(trimmedTitle.prefix(SharedDraft.maxTitleLength))
        let description = SharedDraft.html(fromPlainText: notes)
        let due = hasDueDate ? VikunjaAPI.applyDefaultTime(dueDate) : nil

        func queue() {
            ShareInbox.add(ShareInbox.Item(
                id: UUID(), accountId: accountId, projectId: projectId, title: title,
                description: description, dueDate: due, createdAt: Date()
            ))
            DiagnosticLog.info("share: queued for the app")
            onFinish()
        }

        guard Reachability.shared.isOnline || VikunjaConfig.isDemo else { return queue() }
        Task {
            do {
                let task = try await VikunjaAPI.createTask(
                    projectId: projectId, title: title, description: description, dueDate: due)
                DiagnosticLog.info("share: created task \(task.id)")
                ShareInbox.noteServerChanged()
                TelemetryCounters.increment(event: "TaskCreated", source: "share")
                // The widgets read this cache first and wouldn't show the task
                // until the app next refreshed.
                if let cached = WidgetCache.load() {
                    WidgetCache.save(tasks: cached.tasks + [task], projects: cached.projects)
                    WidgetCenter.shared.reloadAllTimelines()
                }
                onFinish()
            } catch where VeyrnError.isConnectivityOnly(error) || VeyrnError.isGatewayFailure(error) {
                queue()
            } catch {
                DiagnosticLog.warn("share: create failed (\(VeyrnError.logDescription(for: error)))")
                errorMessage = VeyrnError.message(for: error)
                isSaving = false
            }
        }
    }
}
