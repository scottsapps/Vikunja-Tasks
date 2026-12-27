import Testing
import Foundation
@testable import Veyrn

@Suite("Offline subtasks")
struct TaskMergerTests {

    private func payload(_ title: String) -> CreatePayload {
        CreatePayload(title: title, projectId: 1, description: nil, dueDate: nil, priority: nil,
                      labels: [], reminders: [], repeatAfter: nil, repeatMode: nil)
    }

    private func create(_ title: String, _ uuid: UUID, _ pid: Int) -> PendingOp {
        PendingOp(id: UUID(), timestamp: Date(), ref: .client(uuid),
                  kind: .create(payload: payload(title), placeholderId: pid))
    }

    private func relation(_ p: UUID, _ c: UUID, add: Bool = true) -> PendingOp {
        PendingOp(id: UUID(), timestamp: Date(), ref: .client(p),
                  kind: .relation(parentRef: .client(p), childRef: .client(c), kind: "subtask", add: add))
    }

    @Test("remap rewrites relation refs and keeps the op id")
    func remapRelation() {
        let suite = "TaskMergerTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let outbox = Outbox(defaults: defaults)
        let p = UUID(), c = UUID(), other = UUID()
        let rel = relation(p, c)
        outbox.append(rel)
        outbox.append(create("x", other, -9))
        outbox.remap(client: p, toServer: 10)
        outbox.remap(client: c, toServer: 11)
        let got = outbox.ops.first { $0.id == rel.id }
        guard case .relation(let pr, let cr, _, _)? = got?.kind else {
            Issue.record("relation op missing"); return
        }
        #expect(pr == .server(10))
        #expect(cr == .server(11))
        #expect(outbox.ops.count == 2)
        if case .client(let u) = outbox.ops[1].ref { #expect(u == other) } else { Issue.record("unrelated op changed") }
    }

    @Test("queued child attaches to parent and is marked a subtask")
    func mergeAdd() {
        let p = UUID(), c = UUID()
        let merged = TaskMerger.merge(serverTasks: [], ops: [create("P", p, -1), create("C", c, -2), relation(p, c)])
        let parent = merged.first { $0.id == -1 }
        let child = merged.first { $0.id == -2 }
        #expect(parent?.subtasks.count == 1)
        #expect(child?.isSubtask == true)
        #expect(parent?.isSubtask == false)
    }

    private func task(_ id: Int, done: Bool = false, related: [String: [VikunjaTask]]? = nil) -> VikunjaTask {
        VikunjaTask(id: id, title: "T\(id)", done: done, dueDate: nil, projectId: 1, labels: nil,
                    description: nil, updated: nil, priority: nil, reminders: nil, relatedTasks: related)
    }

    private func op(_ kind: PendingOp.Kind, on ref: TaskRef) -> PendingOp {
        PendingOp(id: UUID(), timestamp: Date(), ref: ref, kind: kind)
    }

    @Test("a subtask added offline joins an existing task's own subtasks")
    func addToExisting() {
        let c = UUID()
        let link = op(.relation(parentRef: .server(1), childRef: .client(c), kind: "subtask", add: true), on: .server(1))
        let merged = TaskMerger.merge(serverTasks: [task(1, related: ["subtask": [task(2)]])],
                                      ops: [create("C", c, -1), link])
        #expect(merged.first { $0.id == 1 }?.subtasks.map(\.id) == [2, -1])
        #expect(merged.first { $0.id == -1 }?.isSubtask == true)
    }

    @Test("checking a subtask off and on shows in its parent")
    func toggleShowsInParent() {
        // The finished one is in no open list, only inside its parent.
        let parent = task(1, related: ["subtask": [task(2), task(3, done: true)]])
        let ops = [op(.complete, on: .server(2)), op(.reopen, on: .server(3))]
        let merged = TaskMerger.merge(serverTasks: [parent, task(2)], ops: ops)
        #expect(merged.first { $0.id == 1 }?.subtasks.map(\.done) == [true, false])
        #expect(merged.first { $0.id == 2 }?.done == true)
        let again = TaskMerger.merge(serverTasks: [parent, task(2)], ops: ops + [op(.reopen, on: .server(2))])
        #expect(again.first { $0.id == 1 }?.subtasks.map(\.done) == [false, false])
    }

    @Test("a queued subtask can be renamed and checked off before it's sent")
    func editQueuedSubtask() {
        let c = UUID()
        var rename = TaskUpdate(); rename.title = "Renamed"
        let link = op(.relation(parentRef: .server(1), childRef: .client(c), kind: "subtask", add: true), on: .server(1))
        let merged = TaskMerger.merge(serverTasks: [task(1)], ops: [
            create("C", c, -1), link, op(.update(update: rename), on: .client(c)), op(.complete, on: .client(c))])
        let sub = merged.first { $0.id == 1 }?.subtasks.first
        #expect(sub?.title == "Renamed")
        #expect(sub?.done == true)
    }

    @Test("relation removal clears both sides")
    func mergeRemove() {
        let p = UUID(), c = UUID()
        let merged = TaskMerger.merge(serverTasks: [], ops: [
            create("P", p, -1), create("C", c, -2), relation(p, c), relation(p, c, add: false)])
        #expect(merged.first { $0.id == -1 }?.subtasks.isEmpty == true)
        #expect(merged.first { $0.id == -2 }?.isSubtask == false)
    }
}
