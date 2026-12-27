//
//  TaskFeatureTests.swift
//  VeyrnCalendarTests
//
//  The task-side logic added in 4.0: queued deletes, start dates, note formatting that
//  must not be edited away, bulk labels, demo mode and the share extension.
//

import Testing
import Foundation
@testable import Veyrn

private let iso = ISO8601DateFormatter()

private func day(_ offset: Int, hour: Int = 12) -> Date {
    let cal = Calendar.current
    return cal.date(bySettingHour: hour, minute: 0, second: 0,
                    of: cal.date(byAdding: .day, value: offset, to: Date())!)!
}

private func makeTask(_ id: Int, due: Date? = nil, start: Date? = nil, labels: [Int] = [],
                      repeatAfter: Int? = nil, related: [String: [VikunjaTask]]? = nil) -> VikunjaTask {
    VikunjaTask(id: id, title: "T\(id)", done: false, dueDate: due.map(iso.string(from:)), projectId: 1,
                labels: labels.map { VikunjaLabel(id: $0, title: "L\($0)", hexColor: nil) },
                description: nil, updated: nil, priority: nil, reminders: nil,
                repeatAfter: repeatAfter, relatedTasks: related, startDate: start.map(iso.string(from:)))
}

private func op(_ kind: PendingOp.Kind, on ref: TaskRef) -> PendingOp {
    PendingOp(id: UUID(), timestamp: Date(), ref: ref, kind: kind)
}

@Suite("Queued changes")
struct QueuedChangeTests {
    @Test("a queued delete hides the task and its copy inside a parent")
    func deleteHides() {
        let child = makeTask(2)
        let merged = TaskMerger.merge(serverTasks: [makeTask(1, related: ["subtask": [child]]), child],
                                      ops: [op(.delete, on: .server(2))])
        #expect(merged.map(\.id) == [1])
        #expect(merged[0].subtasks.isEmpty)
    }

    @Test("an edit keeps the fields it doesn't mention")
    func editKeepsRepeat() {
        var update = TaskUpdate()
        update.title = "New"
        let start = day(5)
        let merged = TaskMerger.merge(serverTasks: [makeTask(1, start: start, repeatAfter: 86_400)],
                                      ops: [op(.update(update: update), on: .server(1))])
        #expect(merged[0].title == "New")
        #expect(merged[0].repeatAfter == 86_400)
        #expect(merged[0].startDate == iso.string(from: start))
    }

    @Test("an edit can set and clear a start date")
    func editStartDate() {
        var set = TaskUpdate(); set.startDate = day(3)
        var clear = TaskUpdate(); clear.clearStartDate = true
        let setOp = op(.update(update: set), on: .server(1))
        #expect(TaskMerger.merge(serverTasks: [makeTask(1)], ops: [setOp])[0].isDeferred())
        let both = TaskMerger.merge(serverTasks: [makeTask(1)], ops: [setOp, op(.update(update: clear), on: .server(1))])
        #expect(both[0].effectiveStartDate == nil)
    }

    @Test("changes queued by an older build still decode")
    func oldQueueDecodes() throws {
        var update = TaskUpdate()
        update.title = "x"
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(update)) as? [String: Any])
        object["startDate"] = nil
        object["clearStartDate"] = nil
        let decoded = try JSONDecoder().decode(TaskUpdate.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.title == "x")
        #expect(decoded.clearStartDate == nil)
    }
}

@Suite("Start dates")
struct StartDateTests {
    @Test("a future start defers; today, the past and no start don't")
    func basics() {
        #expect(makeTask(1, start: day(1)).isDeferred())
        #expect(!makeTask(1, start: day(0, hour: 23)).isDeferred())
        #expect(!makeTask(1, start: day(-3)).isDeferred())
        #expect(!makeTask(1).isDeferred())
    }

    @Test("a deadline today or earlier is never hidden by a start date")
    func deadlineWins() {
        #expect(!makeTask(1, due: day(0), start: day(4)).isDeferred())
        #expect(!makeTask(1, due: day(-2), start: day(4)).isDeferred())
        #expect(makeTask(1, due: day(6), start: day(4)).isDeferred())
    }

    @Test("the server's empty date is no start date")
    func emptySentinel() {
        var task = makeTask(1)
        task.startDate = "0001-01-01T00:00:00Z"
        #expect(task.effectiveStartDate == nil)
    }
}

@Suite("Note formatting")
struct NoteFormattingTests {
    @Test("formatting Veyrn can write back is editable")
    func plain() {
        #expect(RichTextUtils.unsupportedContent(in: "<p>5 &lt; 6 <strong>b</strong> <a href=\"https://a.b\">c</a></p><ul><li>x</li></ul>").isEmpty)
    }

    @Test("formatting it can't is reported", arguments: [
        ("<blockquote><p>q</p></blockquote>", RichTextUtils.UnsupportedContent.quote),
        ("<pre><code>x</code></pre>", .codeBlock), ("<p>a</p><hr>", .divider),
        ("<img src=\"/x.png\">", .image), ("<table><tr><td>1</td></tr></table>", .table),
        ("<ul data-type=\"taskList\"><li data-type=\"taskItem\" data-checked=\"true\"><p>x</p></li></ul>", .checklist),
    ])
    func unsupported(html: String, kind: RichTextUtils.UnsupportedContent) {
        #expect(RichTextUtils.unsupportedContent(in: html) == [kind])
    }

    @Test("lists open with one marker each and save back unchanged")
    @MainActor func listMarkers() {
        let html = "<ul>\n<li>One\n<ul>\n<li>Inner</li>\n</ul></li>\n</ul>\n<ol>\n<li>First</li>\n<li>Second</li>\n</ol>"
        let notes = RichTextUtils.attributedString(from: html)
        // The text view draws the markers; any in the text would show twice.
        #expect(notes.string == "One\nInner\nFirst\nSecond\n")
        #expect(RichTextUtils.html(from: notes) == html)
    }
}

@Suite("Bulk labels")
struct BulkLabelTests {
    @Test("each task keeps its own other labels, and unchanged tasks are skipped")
    func union() {
        let updates = LabelChanges.updates(
            for: [makeTask(1, labels: [1, 2]), makeTask(2, labels: [3]), makeTask(3, labels: [2, 9])],
            changes: [9: true, 1: false])
        #expect(updates.map(\.taskId) == [1, 2])
        #expect(updates.map { $0.update.labelIds ?? [] } == [[2, 9], [3, 9]])
    }
}

@Suite("Shared drafts")
struct SharedDraftTests {
    @Test("a page becomes its title with the address as notes")
    func page() {
        let draft = SharedDraft(pageTitle: "Vikunja", text: "Vikunja", url: URL(string: "https://vikunja.io/a?b=1&c=2"))
        #expect(draft.title == "Vikunja")
        #expect(draft.notes == "https://vikunja.io/a?b=1&c=2")
        #expect(SharedDraft.html(fromPlainText: draft.notes)
            == "<p><a href=\"https://vikunja.io/a?b=1&amp;c=2\">https://vikunja.io/a?b=1&amp;c=2</a></p>")
    }

    @Test("an untitled address falls back to its host")
    func bareLink() {
        #expect(SharedDraft(pageTitle: nil, text: "https://vikunja.io/x", url: URL(string: "https://vikunja.io/x")).title == "vikunja.io")
    }

    @Test("text splits into a title line and notes, with markup escaped")
    func text() {
        let draft = SharedDraft(pageTitle: nil, text: "Buy <b> milk\nand eggs\n\nsoon", url: nil)
        #expect(draft.title == "Buy <b> milk")
        #expect(draft.notes == "and eggs\n\nsoon")
        #expect(SharedDraft.html(fromPlainText: "a <b>\nc\n\nd") == "<p>a &lt;b&gt;<br>c</p><p>d</p>")
        #expect(SharedDraft.html(fromPlainText: "  ") == nil)
    }

    @Test("a long paragraph keeps all of its text in the notes")
    func longParagraph() {
        let text = String(repeating: "word ", count: 80).trimmingCharacters(in: .whitespaces)
        let draft = SharedDraft(pageTitle: nil, text: text, url: nil)
        #expect(draft.title.count <= 120)
        #expect(draft.notes == text)
    }

    @Test("queued shares come back only for the account they were made on")
    func inbox() {
        let suite = "ShareInboxTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let mine = UUID()
        func item(_ account: UUID, _ title: String, _ time: Double) -> ShareInbox.Item {
            .init(id: UUID(), accountId: account, projectId: 1, title: title, description: nil, dueDate: nil,
                  createdAt: Date(timeIntervalSince1970: time))
        }
        let second = item(mine, "b", 2), first = item(mine, "a", 1)
        for entry in [second, first, item(UUID(), "other", 0)] { ShareInbox.add(entry, to: defaults) }
        #expect(ShareInbox.items(for: mine, in: defaults) == [first, second])
        ShareInbox.remove(first, from: defaults)
        #expect(ShareInbox.items(for: mine, in: defaults) == [second])
    }
}

@Suite("Sidebar storage keys")
struct SidebarItemTests {
    @Test("every kind survives being saved", arguments: [
        SidebarItem.inbox, .today, .logbook, .project(7), .savedFilter(-3),
    ])
    func roundTrip(item: SidebarItem) {
        #expect(SidebarItem(storageKey: item.storageKey) == item)
    }
}

@Suite("Server address")
struct ServerAddressTests {
    @Test("what people type or paste becomes the base address", arguments: [
        ("tasks.example.com", "https://tasks.example.com"),
        ("  https://tasks.example.com/ \n", "https://tasks.example.com"),
        ("https://tasks.example.com/api/v1", "https://tasks.example.com"),
        ("tasks.example.com/api/v2/", "https://tasks.example.com"),
        ("https://tasks.example.com/api", "https://tasks.example.com"),
        ("https://tasks.example.com/login?next=1", "https://tasks.example.com"),
        ("HTTPS://tasks.example.com", "https://tasks.example.com"),
        ("http://192.168.1.5:3456/", "http://192.168.1.5:3456"),
        ("192.168.1.5:3456", "http://192.168.1.5:3456"),
        ("10.0.0.7/api/v1", "http://10.0.0.7"),
        ("172.20.0.2:3456", "http://172.20.0.2:3456"),
        ("172.40.0.2", "https://172.40.0.2"),
        ("8.8.8.8", "https://8.8.8.8"),
        ("nas.local:3456", "http://nas.local:3456"),
        ("localhost:3456", "http://localhost:3456"),
        ("10.example.com", "https://10.example.com"),
        ("https://example.com/vikunja/", "https://example.com/vikunja"),
        ("https://api.example.com", "https://api.example.com"),
        ("", ""),
    ])
    func normalize(input: String, expected: String) {
        #expect(VikunjaConfig.normalizedHost(input) == expected)
        #expect(VikunjaConfig.normalizedHost(expected) == expected)
    }
}
