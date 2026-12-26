import SwiftUI

/// Multi-select state for one task list. Owned by the screen, not by
/// `TaskListView`, because the button that starts it sits in the screen's
/// toolbar (`taskListRefreshToolbar`). A list handed none — search results,
/// the Logbook — simply has no multi-select.
@Observable
final class TaskSelection {
    private(set) var isActive = false
    var ids: Set<Int> = []

    func begin() {
        ids = []
        isActive = true
    }

    func end() {
        isActive = false
        ids = []
    }

    func toggle(_ id: Int) {
        if ids.remove(id) == nil { ids.insert(id) }
    }
}

/// The bar under a list in multi-select: how many tasks are picked, and what
/// can be done to all of them at once.
struct TaskSelectionBar: View {
    var selection: TaskSelection
    /// The picked tasks that are still in the list.
    var tasks: [VikunjaTask]
    /// Everything that can be picked, for Select All.
    var selectableIds: Set<Int>

    @Environment(TaskStore.self) private var store
    @State private var showDatePicker = false
    @State private var pickedDate = Date()
    @State private var showLabels = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("\(tasks.count) selected")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                Spacer()
                Button("Select All") { selection.ids = selectableIds }
                    .disabled(tasks.count == selectableIds.count)
                Button("Done") { selection.end() }
                    .fontWeight(.semibold)
                    #if os(macOS)
                    .keyboardShortcut(.cancelAction)
                    #endif
            }
            .buttonStyle(.borderless)
            .font(.system(size: 14))

            HStack(spacing: 0) {
                rescheduleMenu
                moveMenu
                Button { showLabels = true } label: { action("Labels", systemImage: "tag") }
                Button { completeAll() } label: { action("Complete", systemImage: "checkmark.circle") }
                Button(role: .destructive) { confirmDelete = true } label: { action("Delete", systemImage: "trash") }
            }
            .buttonStyle(.plain)
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .disabled(tasks.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .sheet(isPresented: $showDatePicker) { datePickerSheet }
        .sheet(isPresented: $showLabels) {
            BulkLabelSheet(tasks: tasks) { changes in
                finish { await store.updateMany(changes) }
            }
        }
        .confirmationDialog(
            Text(inflected: AttributedString(localized: "Delete ^[\(tasks.count) task](inflect: true)?")),
            isPresented: $confirmDelete, titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                let doomed = tasks
                finish { await store.deleteTasks(doomed) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            DeleteTaskMessage()
        }
    }

    private func action(_ title: LocalizedStringKey, systemImage: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage).font(.system(size: 17)).frame(height: 20)
            Text(title).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var rescheduleMenu: some View {
        Menu {
            Button("Today") { reschedule(daysFromToday: 0) }
            Button("Tomorrow") { reschedule(daysFromToday: 1) }
            Button("In a Week") { reschedule(daysFromToday: 7) }
            Button("Choose Date…") {
                pickedDate = Date()
                showDatePicker = true
            }
            Divider()
            Button("Remove Due Date") {
                updateAll { _ in
                    var update = TaskUpdate()
                    update.clearDueDate = true
                    return update
                }
            }
        } label: {
            action("Reschedule", systemImage: "calendar")
        }
    }

    private var moveMenu: some View {
        Menu {
            ForEach(store.writableProjects) { project in
                Button(project.title) {
                    updateAll { task in
                        guard task.projectId != project.id else { return nil }
                        var update = TaskUpdate()
                        update.projectId = project.id
                        return update
                    }
                }
            }
        } label: {
            action("Move", systemImage: "folder")
        }
    }

    private var datePickerSheet: some View {
        NavigationStack {
            DatePicker("Due Date", selection: $pickedDate, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .padding()
                .navigationTitle("Due Date")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showDatePicker = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Reschedule") {
                            showDatePicker = false
                            reschedule(to: pickedDate)
                        }
                    }
                }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 320, minHeight: 340)
        #endif
    }

    private func reschedule(daysFromToday days: Int) {
        reschedule(to: Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date())
    }

    private func reschedule(to date: Date) {
        let due = VikunjaAPI.applyDefaultTime(date)
        updateAll { _ in
            var update = TaskUpdate()
            update.dueDate = due
            return update
        }
    }

    /// `change` returns nil for a task that needs nothing done.
    private func updateAll(_ change: (VikunjaTask) -> TaskUpdate?) {
        let changes = tasks.compactMap { task in change(task).map { (taskId: task.id, update: $0) } }
        finish { await store.updateMany(changes) }
    }

    private func completeAll() {
        let done = tasks
        selection.end()
        for task in done { Task { await store.complete(task: task) } }
    }

    private func finish(_ work: @escaping () async -> Void) {
        selection.end()
        Task { await work() }
    }
}

extension Text {
    /// For dialog titles and messages. The system draws those from a plain
    /// string and shows `^[2 task](inflect: true)` as written, so the plural
    /// has to be worked out before it gets there.
    init(inflected string: AttributedString) {
        self.init(verbatim: String(string.inflected().characters))
    }
}

/// What a delete means here: how it can be taken back depends on the server.
struct DeleteTaskMessage: View {
    var body: some View {
        if VikunjaAPI.supportsTrash {
            Text("Deleted tasks can be restored from Recently Deleted in the Logbook for \(VikunjaAPI.trashRetentionDays) days.")
        } else {
            Text("You'll have a few seconds to undo.")
        }
    }
}

// MARK: - Labels for several tasks

/// Adds or removes labels across several tasks. Labels only some of them have
/// show a dash and are left alone unless tapped, so opening this and pressing
/// Done never flattens the differences between tasks.
private struct BulkLabelSheet: View {
    var tasks: [VikunjaTask]
    var onApply: ([(taskId: Int, update: TaskUpdate)]) -> Void

    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    /// Label id → put on every task (true) or taken off every task (false).
    @State private var changes: [Int: Bool] = [:]

    private enum Coverage { case none, some, all }

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.labels.sorted { $0.title.localizedCompare($1.title) == .orderedAscending }) { label in
                    let coverage = coverage(of: label.id)
                    Button {
                        changes[label.id] = coverage != .all
                    } label: {
                        HStack {
                            Image(systemName: icon(coverage))
                                .foregroundStyle(coverage == .none ? Color.secondary : Color.accentColor)
                            Text(label.title).foregroundStyle(.primary)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(coverage == .all ? .isSelected : [])
                }
                if store.labels.isEmpty {
                    Text("No labels yet").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Labels")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        let updates = LabelChanges.updates(for: tasks, changes: changes)
                        dismiss()
                        if !updates.isEmpty { onApply(updates) }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 320, idealWidth: 360, minHeight: 380, idealHeight: 440)
        #endif
    }

    private func coverage(of labelId: Int) -> Coverage {
        if let forced = changes[labelId] { return forced ? .all : .none }
        let count = tasks.filter { ($0.labels ?? []).contains { $0.id == labelId } }.count
        return count == 0 ? .none : count == tasks.count ? .all : .some
    }

    private func icon(_ coverage: Coverage) -> String {
        switch coverage {
        case .none: return "circle"
        case .some: return "minus.circle.fill"
        case .all:  return "checkmark.circle.fill"
        }
    }
}

enum LabelChanges {
    /// One update per task whose labels actually change. A `TaskUpdate` carries
    /// a task's *whole* label set, so each is worked out from its own labels.
    static func updates(for tasks: [VikunjaTask], changes: [Int: Bool]) -> [(taskId: Int, update: TaskUpdate)] {
        tasks.compactMap { task in
            let current = Set((task.labels ?? []).map(\.id))
            var wanted = current
            for (labelId, on) in changes {
                if on { wanted.insert(labelId) } else { wanted.remove(labelId) }
            }
            guard wanted != current else { return nil }
            var update = TaskUpdate()
            update.labelIds = wanted.sorted()
            return (task.id, update)
        }
    }
}
