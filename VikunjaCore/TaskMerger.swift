import Foundation

/// Pure reconciler: applies queued ops on top of a server-fetched task list.
enum TaskMerger {

    static func merge(
        serverTasks: [VikunjaTask],
        ops: [PendingOp],
        labelDirectory: [Int: VikunjaLabel] = [:]
    ) -> [VikunjaTask] {
        var byId: [Int: VikunjaTask] = [:]
        for task in serverTasks { byId[task.id] = task }

        // Track which client UUID maps to which placeholder ID for in-merge lookup.
        var placeholderByClient: [UUID: Int] = [:]

        var deletedIds: Set<Int> = []

        // Changes by task id, replayed onto the copies a parent holds of its
        // subtasks once every op has been applied.
        var changes: [Int: [(VikunjaTask) -> VikunjaTask]] = [:]
        func change(_ op: PendingOp, _ transform: @escaping (VikunjaTask) -> VikunjaTask) {
            guard let id = resolveId(op.ref, placeholderByClient: placeholderByClient) else { return }
            changes[id, default: []].append(transform)
            if let existing = byId[id] { byId[id] = transform(existing) }
        }

        for op in ops {
            switch op.kind {
            case .create(let payload, let placeholderId):
                if case .client(let uuid) = op.ref {
                    placeholderByClient[uuid] = placeholderId
                }
                byId[placeholderId] = synthesize(payload: payload, placeholderId: placeholderId)

            case .update(let update):
                change(op) { apply(update: update, to: $0, labelDirectory: labelDirectory) }

            case .complete:
                change(op) { setDone($0, done: true) }

            case .reopen:
                change(op) { setDone($0, done: false) }

            case .delete:
                guard let id = resolveId(op.ref, placeholderByClient: placeholderByClient) else { continue }
                byId[id] = nil
                deletedIds.insert(id)

            case .relation(let parentRef, let childRef, let kind, let add):
                // Attach/detach placeholder subtask under the parent task so offline-created
                // subtasks appear immediately in the InlineTaskEditor without waiting for a sync.
                guard let parentId = resolveId(parentRef, placeholderByClient: placeholderByClient),
                      var parent = byId[parentId],
                      let childId = resolveId(childRef, placeholderByClient: placeholderByClient),
                      let child = byId[childId] else { continue }
                var relations = parent.relatedTasks ?? [:]
                var kindList = relations[kind] ?? []
                if add {
                    if !kindList.contains(where: { $0.id == child.id }) {
                        kindList.append(child)
                    }
                } else {
                    kindList.removeAll { $0.id == child.id }
                }
                relations[kind] = kindList.isEmpty ? nil : kindList
                parent.relatedTasks = relations.isEmpty ? nil : relations
                byId[parentId] = parent

                // Mirror the link onto the child so a queued subtask stays out
                // of top-level lists (isSubtask) until the next refresh. Done
                // after the parent so the copy in its subtask list stays clean.
                if kind == "subtask" {
                    var child = child
                    var back = child.relatedTasks ?? [:]
                    var parents = back["parenttask"] ?? []
                    if add {
                        if !parents.contains(where: { $0.id == parentId }) {
                            parents.append(byId[parentId] ?? parent)
                        }
                    } else {
                        parents.removeAll { $0.id == parentId }
                    }
                    back["parenttask"] = parents.isEmpty ? nil : parents
                    child.relatedTasks = back.isEmpty ? nil : back
                    byId[childId] = child
                }
            }
        }

        // Without this a subtask checked off offline keeps its old state in
        // its parent's list and progress badge.
        if !changes.isEmpty {
            for (id, task) in byId {
                guard let relations = task.relatedTasks,
                      relations.values.contains(where: { $0.contains { changes[$0.id] != nil } })
                else { continue }
                var task = task
                task.relatedTasks = relations.mapValues { list in
                    list.map { copy in (changes[copy.id] ?? []).reduce(copy) { $1($0) } }
                }
                byId[id] = task
            }
        }

        // A deleted subtask also lives on as a copy inside its parent.
        if !deletedIds.isEmpty {
            for (id, task) in byId {
                guard let relations = task.relatedTasks,
                      relations.values.contains(where: { $0.contains { deletedIds.contains($0.id) } })
                else { continue }
                var task = task
                task.relatedTasks = relations
                    .mapValues { $0.filter { !deletedIds.contains($0.id) } }
                    .filter { !$0.value.isEmpty }
                byId[id] = task
            }
        }

        return Array(byId.values)
    }

    // MARK: - Private helpers

    private static func resolveId(
        _ ref: TaskRef,
        placeholderByClient: [UUID: Int]
    ) -> Int? {
        switch ref {
        case .server(let id): return id
        case .client(let uuid): return placeholderByClient[uuid]
        }
    }

    private static func synthesize(payload: CreatePayload, placeholderId: Int) -> VikunjaTask {
        let formatter = ISO8601DateFormatter()
        let dueString = payload.dueDate.map { formatter.string(from: $0) }
        let reminders = payload.reminders.map {
            VikunjaReminder(reminder: formatter.string(from: $0))
        }
        return VikunjaTask(
            id: placeholderId,
            title: payload.title,
            done: false,
            dueDate: dueString,
            projectId: payload.projectId,
            labels: payload.labels.isEmpty ? nil : payload.labels,
            description: payload.description,
            updated: nil,
            priority: payload.priority,
            reminders: reminders.isEmpty ? nil : reminders,
            repeatAfter: payload.repeatAfter,
            repeatMode: payload.repeatMode,
            relatedTasks: nil,
            startDate: payload.startDate.map { formatter.string(from: $0) }
        )
    }

    private static func apply(
        update: TaskUpdate,
        to task: VikunjaTask,
        labelDirectory: [Int: VikunjaLabel]
    ) -> VikunjaTask {
        // Mutate a copy rather than rebuild field by field: a memberwise rebuild
        // silently drops every field it doesn't name, which is how a queued
        // edit used to make a repeating task look like it had stopped repeating.
        let formatter = ISO8601DateFormatter()
        var out = task
        if let title = update.title { out.title = title }
        if let description = update.description { out.description = description }
        if let projectId = update.projectId { out.projectId = projectId }

        if update.clearDueDate {
            out.dueDate = nil
        } else if let d = update.dueDate {
            out.dueDate = formatter.string(from: d)
        }

        if update.clearStartDate == true {
            out.startDate = nil
        } else if let d = update.startDate {
            out.startDate = formatter.string(from: d)
        }

        if update.clearPriority {
            out.priority = nil
        } else if let p = update.priority {
            out.priority = p
        }

        if let ids = update.labelIds {
            // Resolve names from existing task labels first, falling back to directory.
            var lookup: [Int: VikunjaLabel] = [:]
            for label in task.labels ?? [] { lookup[label.id] = label }
            for (id, label) in labelDirectory { lookup[id] = label }
            out.labels = ids.map { lookup[$0] ?? VikunjaLabel(id: $0, title: "", hexColor: nil) }
        }

        if let dates = update.reminders {
            out.reminders = dates.map { VikunjaReminder(reminder: formatter.string(from: $0)) }
        }

        if update.clearRepeat {
            out.repeatAfter = nil
            out.repeatMode = nil
        } else if let repeatAfter = update.repeatAfter {
            out.repeatAfter = repeatAfter
            out.repeatMode = update.repeatMode ?? 0
        }
        return out
    }

    private static func setDone(_ task: VikunjaTask, done: Bool) -> VikunjaTask {
        var out = task
        out.done = done
        return out
    }
}
