import SwiftUI

// MARK: - Grouping modes

enum GroupingMode {
    case byDate       // Today / Tomorrow / EEE, MMM d — for Today & project views
    case noGrouping   // flat list — for Inbox
    case byCompletionDate // for Logbook
}

// MARK: - TaskListView

struct TaskListView: View {
    var tasks: [VikunjaTask]
    var mode: GroupingMode
    @Environment(TaskStore.self) private var store

    // Tag filter (used by project view)
    var activeTagFilter: Set<String> = []
    var suppressUpcomingDueDate: Bool = false

    /// Calendar events keyed by start-of-day, shown above that day's tasks in
    /// `.byDate` mode only (3.5). **The empty default is load-bearing**: it is what
    /// keeps `InboxView`, `ProjectView` and `LogbookView` untouched by this feature
    /// without any of them knowing it exists.
    var events: [Date: [DayItem]] = [:]

    /// Move tasks whose start date is still ahead into a "Starts Later" section
    /// at the end. Off for search results and saved filters, which must show
    /// everything they matched.
    var separatesDeferred = true

    /// Multi-select, for the screens that offer it.
    var selection: TaskSelection? = nil

    /// Folded away until asked for: the point of a start date is not to see
    /// the task yet. The header keeps the count in view, so nothing is lost.
    @AppStorage("veyrn_show_starts_later") private var showDeferred = false

    // Ordering preference — @AppStorage rather than a plain read so the list
    // redraws the moment it changes in Settings.
    @AppStorage(TaskSortPreferences.fieldKey) private var sortField: TaskSortField = .alphabetical
    @AppStorage(TaskSortPreferences.projectTieBreakKey) private var projectTieBreak: ProjectTieBreak = .alphabetical
    @AppStorage(TaskSortPreferences.undatedKey) private var undatedPlacement: UndatedPlacement = .bottom

    private var sortOrder: TaskSortOrder {
        TaskSortOrder(field: sortField, projectTieBreak: projectTieBreak, undated: undatedPlacement)
    }

    // Sheet editor state
    @State private var editingTask: VikunjaTask? = nil
    @State private var taskToDelete: VikunjaTask? = nil

    var body: some View {
        ZStack(alignment: .bottom) {
            if filteredTasks.isEmpty && events.isEmpty {
                emptyState
            } else {
                switch mode {
                case .byDate:
                    byDateContent
                case .noGrouping:
                    flatContent
                case .byCompletionDate:
                    logbookContent
                }
            }

            // Undo toast — shows when a task was just completed or deleted
            if !store.pendingUndo.isEmpty || !store.pendingDelete.isEmpty {
                VStack(spacing: 8) {
                    if !store.pendingDelete.isEmpty { deleteUndoBar }
                    if !store.pendingUndo.isEmpty { completeUndoBar }
                }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .padding(.bottom, 12)
                    .padding(.horizontal, 16)
                    .zIndex(10)
            }
        }
        .screenshotStage(tasks: tasks, editingTask: $editingTask, selection: selection)
        .animation(.easeInOut(duration: 0.25), value: store.pendingUndo.isEmpty)
        .animation(.easeInOut(duration: 0.25), value: store.pendingDelete.isEmpty)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let selection, selection.isActive {
                // Only rows on screen: Select All must not reach into a folded
                // "Starts Later" and delete tasks nobody can see.
                let visible = activeTasks + (showDeferred ? deferredTasks : [])
                let selectable = visible.filter { !store.isReadOnly($0) }
                TaskSelectionBar(
                    selection: selection,
                    tasks: selectable.filter { selection.ids.contains($0.id) },
                    selectableIds: Set(selectable.map(\.id))
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { editingTask != nil },
            set: { if !$0 { editingTask = nil } }
        )) {
            if let task = editingTask {
                InlineTaskEditor(task: task, onDelete: {
                    editingTask = nil
                    taskToDelete = task
                }, onDismiss: {
                    editingTask = nil
                })
                #if os(iOS)
                .presentationDragIndicator(.visible)
                #endif
            }
        }
        .confirmationDialog(
            "Delete \"\(taskToDelete?.title ?? "")\"?",
            isPresented: Binding(get: { taskToDelete != nil }, set: { if !$0 { taskToDelete = nil } }),
            titleVisibility: .visible
        ) {
            if let task = taskToDelete {
                Button("Delete Task", role: .destructive) {
                    Task { await store.deleteTask(task: task) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            DeleteTaskMessage()
        }
    }

    // MARK: - Undo bar

    private var completeUndoBar: some View {
        undoBar {
            if store.pendingUndo.count == 1, let title = store.pendingUndo.values.first?.title {
                Text("“\(title)” completed")
            } else {
                Text("^[\(store.pendingUndo.count) task](inflect: true) completed")
            }
        } undo: {
            for id in store.pendingUndo.keys { store.undoComplete(taskId: id) }
        }
    }

    private var deleteUndoBar: some View {
        undoBar {
            if store.pendingDelete.count == 1, let title = store.pendingDelete.values.first?.title {
                Text("“\(title)” deleted")
            } else {
                Text("^[\(store.pendingDelete.count) task](inflect: true) deleted")
            }
        } undo: {
            store.undoDeletes()
        }
    }

    private func undoBar<Label: View>(
        @ViewBuilder label: () -> Label, undo: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            label()
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            Button("Undo") { withAnimation { undo() } }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 6, y: 2)
    }

    // MARK: - Filtered tasks

    private var filteredTasks: [VikunjaTask] {
        guard !activeTagFilter.isEmpty else { return tasks }
        return tasks.filter { task in
            let taskTags = Set(task.labels?.map(\.title) ?? [])
            return activeTagFilter.isSubset(of: taskTags)
        }
    }

    private var activeTasks: [VikunjaTask] {
        separatesDeferred ? filteredTasks.filter { !$0.isDeferred() } : filteredTasks
    }

    /// Soonest to start first.
    private var deferredTasks: [VikunjaTask] {
        guard separatesDeferred else { return [] }
        return filteredTasks.filter { $0.isDeferred() }
            .sorted { ($0.effectiveStartDate ?? .distantFuture) < ($1.effectiveStartDate ?? .distantFuture) }
    }

    @ViewBuilder
    private var deferredSection: some View {
        let deferred = deferredTasks
        if !deferred.isEmpty {
            Section {
                if showDeferred {
                    ForEach(deferred, id: \.id) { task in
                        taskRowOrEditor(task)
                            .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                            .listRowSeparator(.hidden)
                    }
                }
            } header: {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showDeferred.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text("Starts Later").textCase(.uppercase)
                        Text("\(deferred.count)").monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(showDeferred ? 90 : 0))
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - By-date grouped content

    private var byDateContent: some View {
        let groups = dateGroups(activeTasks)
        return List {
            ForEach(groups, id: \.label) { group in
                Section {
                    ForEach(group.events) { item in
                        EventRow(item: item)
                            .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                            .listRowSeparator(.hidden)
                    }
                    ForEach(group.tasks, id: \.id) { task in
                        taskRowOrEditor(task)
                            .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    sectionHeader(group.label)
                }
            }
            deferredSection
        }
        .listStyle(.plain)
        // `List` pads every row out to a minimum height (44pt on iOS) for touch
        // targets. A task row is two lines and clears it comfortably; a one-line
        // `EventRow` does not, so a day of meetings renders as a ladder of
        // widely-spaced rows. Lowering the floor lets the event rows hug their
        // content — task rows are unaffected because they were never the ones
        // being padded.
        .environment(\.defaultMinListRowHeight, 8)
    }

    // MARK: - Flat content (Inbox)

    private var flatContent: some View {
        List {
            ForEach(sortOrder.sorted(activeTasks, projectNames: store.projectMap), id: \.id) { task in
                taskRowOrEditor(task)
                    .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                    .listRowSeparator(.hidden)
            }
            deferredSection
        }
        .listStyle(.plain)
    }

    // MARK: - Logbook content

    private var logbookContent: some View {
        List {
            ForEach(tasks, id: \.id) { task in
                LogbookRow(
                    task: task,
                    projectName: store.projectMap[task.projectId] ?? "",
                    onReopen: { Task { await store.reopen(task: task) } }
                )
                .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
    }

    // MARK: - Row

    @ViewBuilder
    private func taskRowOrEditor(_ task: VikunjaTask) -> some View {
        TaskRow(
            task: task,
            projectName: store.projectMap[task.projectId] ?? "",
            onTap: {
                if let selection, selection.isActive {
                    if !store.isReadOnly(task) { selection.toggle(task.id) }
                } else {
                    editingTask = task
                }
            },
            onComplete: { Task { await store.complete(task: task) } },
            suppressUpcomingDueDate: suppressUpcomingDueDate,
            isReadOnly: store.isReadOnly(task),
            isSelected: selection.flatMap { $0.isActive ? $0.ids.contains(task.id) : nil }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !store.isReadOnly(task), selection?.isActive != true {
                Button(role: .destructive) {
                    taskToDelete = task
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader(_ label: String) -> some View {
        Text(label.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 4)
    }

    private struct DateGroup {
        let label: String
        let sortKey: Date
        let tasks: [VikunjaTask]
        var events: [DayItem] = []
    }

    private func dateGroups(_ tasks: [VikunjaTask]) -> [DateGroup] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())

        // The undated bucket rides the same date sort as every other group, so
        // moving it to the top is a matter of keying it before every real day
        // instead of after. Overdue tasks are folded into `today` above, so
        // nothing else can ever land on .distantPast.
        let noDateKey: Date = undatedPlacement == .top ? .distantPast : .distantFuture

        var buckets: [Date: [VikunjaTask]] = [:]

        for task in tasks {
            if let due = task.effectiveDueDate {
                let day = cal.startOfDay(for: due)
                let bucket = day < today ? today : day
                buckets[bucket, default: []].append(task)
            } else {
                buckets[noDateKey, default: []].append(task)
            }
        }

        // Days that have events but no tasks still need a bucket. Events are always
        // dated, so they can never reach the undated sentinel keys and the
        // top/bottom placement of "No Date" is unaffected.
        var days = Set(buckets.keys)
        days.formUnion(events.keys)

        return days.sorted().compactMap { day -> DateGroup? in
            let dayTasks = sortOrder.sorted(buckets[day] ?? [], projectNames: store.projectMap)
            let dayEvents = events[day] ?? []
            guard !dayTasks.isEmpty || !dayEvents.isEmpty else { return nil }
            let label = day == noDateKey ? DayLabel.noDate : DayLabel.groupHeader(day)
            return DateGroup(label: label, sortKey: day, tasks: dayTasks, events: dayEvents)
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: mode == .byCompletionDate ? "archivebox" : "checkmark.circle")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(emptyMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyMessage: String {
        switch mode {
        case .byDate: return "Nothing due"
        case .noGrouping: return "Inbox is empty"
        case .byCompletionDate: return "Nothing completed yet"
        }
    }
}
