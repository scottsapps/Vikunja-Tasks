import SwiftUI

/// Tasks and projects in Vikunja's trash (2.8+), with a way back. There is
/// deliberately no "delete permanently": the server empties the trash itself,
/// and this screen is for undoing a mistake, not for making a final one.
struct RecentlyDeletedSheet: View {
    var store: TaskStore
    @Environment(\.dismiss) private var dismiss

    @State private var tasks: [VikunjaAPI.TrashedItem] = []
    @State private var projects: [VikunjaAPI.TrashedItem] = []
    @State private var isLoading = true
    @State private var restoring: Set<String> = []
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if tasks.isEmpty && projects.isEmpty {
                    if let errorMessage {
                        ContentUnavailableView("Couldn't load deleted items", systemImage: "exclamationmark.triangle",
                                               description: Text(verbatim: errorMessage))
                    } else {
                        ContentUnavailableView("Nothing deleted recently", systemImage: "trash")
                    }
                } else {
                    list
                }
            }
            .navigationTitle("Recently Deleted")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 500, minHeight: 380, idealHeight: 500)
        #endif
        .task { await load() }
    }

    private var list: some View {
        List {
            if let errorMessage {
                Text(verbatim: errorMessage).font(.callout).foregroundStyle(.red)
            }
            if !projects.isEmpty {
                Section("Projects") {
                    ForEach(projects) { project in
                        row(project, key: "project:\(project.id)", icon: "folder.fill") {
                            try await store.restoreProject(id: project.id)
                            projects.removeAll { $0.id == project.id }
                        }
                    }
                }
            }
            if !tasks.isEmpty {
                Section {
                    ForEach(tasks) { task in
                        row(task, key: "task:\(task.id)", icon: "circle") {
                            try await store.restoreTask(id: task.id)
                            tasks.removeAll { $0.id == task.id }
                        }
                    }
                } header: {
                    Text("Tasks")
                } footer: {
                    Text("Vikunja removes deleted items for good after \(VikunjaAPI.trashRetentionDays) days.")
                }
            }
        }
    }

    private func row(
        _ item: VikunjaAPI.TrashedItem, key: String, icon: String, restore: @escaping () async throws -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title).lineLimit(2)
                HStack(spacing: 4) {
                    if let projectId = item.projectId, let name = store.projectMap[projectId] {
                        Text(verbatim: name)
                    }
                    if let deleted = item.deletedDate {
                        Text(deleted, format: .dateTime.month(.abbreviated).day())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if restoring.contains(key) {
                ProgressView().controlSize(.small)
            } else {
                Button("Restore") {
                    restoring.insert(key)
                    errorMessage = nil
                    Task {
                        do { try await restore() } catch { errorMessage = VeyrnError.message(for: error) }
                        restoring.remove(key)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func load() async {
        // Projects separately and quietly: the server lists those only for
        // their admins, and being refused shouldn't hide the tasks.
        async let deletedProjects = try? VikunjaAPI.fetchTrashedProjects()
        do {
            tasks = try await VikunjaAPI.fetchTrashedTasks()
        } catch {
            if !VeyrnError.isCancellation(error) { errorMessage = VeyrnError.message(for: error) }
        }
        projects = await deletedProjects ?? []
        isLoading = false
    }
}
