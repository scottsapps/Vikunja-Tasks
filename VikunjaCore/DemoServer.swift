import Foundation

/// Demo mode's stand-in for a Vikunja server: answers the API v2 requests
/// Veyrn makes from a small set of sample data kept on this device.
///
/// It sits behind `VikunjaAPI.send(_:)`, the one place every request passes
/// through, so the outbox, the merger, the widgets and the Watch all run their
/// normal code against it and nothing above needs a "demo" branch. `host` is
/// under `.invalid`, a name reserved never to resolve: a request that somehow
/// got past `handles(_:)` could not reach anyone.
///
/// The data lives in the App Group, so the app, its widgets and the share
/// extension see one copy. It is written the first time it is asked for, wiped
/// with the demo account, and kept fresh by `load()`: every date moves forward
/// by however many days have passed, so "Today" is never empty.
enum DemoServer {
    static let host = "https://demo.invalid"
    static let token = "veyrn-demo-account"

    static let storeKey = "veyrn.demo.data.v1"
    private static let dateFields = ["due_date", "start_date", "done_at", "deleted_at", "updated"]
    private static let lock = NSLock()

    private static var defaults: UserDefaults? { UserDefaults(suiteName: VikunjaConfig.appGroupSuite) }

    static func handles(_ request: URLRequest) -> Bool {
        request.url?.host == URL(string: host)?.host
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        defaults?.removeObject(forKey: storeKey)
    }

    // MARK: - Requests

    static func respond(to request: URLRequest) throws -> (Data, HTTPURLResponse) {
        lock.lock()
        defer { lock.unlock() }

        guard let url = request.url else { throw VikunjaAPI.APIError.badStatus(400) }
        let body = request.httpBody
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        let query = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? [])
            .reduce(into: [String: String]()) { result, item in
                result[item.name] = item.value?
                    .replacingOccurrences(of: "+", with: " ")
                    .removingPercentEncoding
            }
        let path = url.pathComponents.filter { !["/", "api", "v1", "v2"].contains($0) }

        var state = load()
        let result = try handle(method: request.httpMethod ?? "GET", path: path, query: query, body: body, state: &state)
        if request.httpMethod != "GET" { save(state) }

        let data = try JSONSerialization.data(withJSONObject: result)
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"])
        else { throw VikunjaAPI.APIError.badStatus(-1) }
        return (data, response)
    }

    private typealias Object = [String: Any]

    private struct State {
        var day: Date
        var nextId: Int
        var projects: [Object]
        var labels: [Object]
        var tasks: [Object]
        /// `[task, other, kind]`, one direction only; the inverse is derived.
        var relations: [Object]
    }

    private static func handle(
        method: String, path: [String], query: [String: String], body: Object, state: inout State
    ) throws -> Any {
        func id(_ index: Int) throws -> Int {
            guard path.indices.contains(index), let id = Int(path[index]) else { throw VikunjaAPI.APIError.badStatus(404) }
            return id
        }
        func taskIndex(_ id: Int, inTrash: Bool = false) throws -> Int {
            guard let index = state.tasks.firstIndex(where: {
                $0["id"] as? Int == id && ($0["deleted_at"] != nil) == inTrash
            }) else { throw VikunjaAPI.APIError.badStatus(404) }
            return index
        }

        switch (method, path.first, path.count) {
        case ("GET", "projects", 1):
            return page(state.projects.filter { $0["deleted_at"] == nil } + [savedFilter])
        case ("GET", "projects", 2) where path[1] == "deleted":
            return page(state.projects.filter { $0["deleted_at"] != nil })
        case ("POST", "projects", 1):
            var project = body
            project["id"] = takeId(&state)
            state.projects.append(project)
            return project
        case ("DELETE", "projects", 2):
            let target = try id(1)
            guard let index = state.projects.firstIndex(where: { $0["id"] as? Int == target }) else {
                throw VikunjaAPI.APIError.badStatus(404)
            }
            state.projects[index]["deleted_at"] = string(Date())
            return Object()
        case ("POST", "projects", 3) where path[2] == "restore":
            let target = try id(1)
            guard let index = state.projects.firstIndex(where: { $0["id"] as? Int == target }) else {
                throw VikunjaAPI.APIError.badStatus(404)
            }
            state.projects[index]["deleted_at"] = nil
            return state.projects[index]

        case ("GET", "projects", 3) where path[2] == "tasks":
            let target = try id(1)
            let open = liveTasks(state).filter { $0["done"] as? Bool != true }
            let matching = target < -1
                ? open.filter { ($0["priority"] as? Int ?? 0) >= 3 }
                : open.filter { $0["project_id"] as? Int == target }
            return page(matching.map { expanded($0, state) })
        case ("POST", "projects", 3) where path[2] == "tasks":
            return expanded(insertTask(body, project: try id(1), state: &state), state)
        case ("POST", "projects", 4) where path[3] == "bulk":
            let project = try id(1)
            let entries = body["tasks"] as? [Object] ?? []
            return ["tasks": entries.map { insertTask($0, project: project, state: &state) }]

        case ("GET", "tasks", 1):
            let done = query["filter"]?.contains("true") ?? false
            let search = query["q"]?.lowercased() ?? ""
            var tasks = liveTasks(state).filter { ($0["done"] as? Bool ?? false) == done }
            if !search.isEmpty {
                tasks = tasks.filter { ($0["title"] as? String ?? "").lowercased().contains(search) }
            }
            if done { tasks.sort { ($0["done_at"] as? String ?? "") > ($1["done_at"] as? String ?? "") } }
            return page(tasks.map { expanded($0, state) })
        case ("GET", "tasks", 2) where path[1] == "deleted":
            return page(state.tasks.filter { $0["deleted_at"] != nil }
                .sorted { ($0["deleted_at"] as? String ?? "") > ($1["deleted_at"] as? String ?? "") })
        case ("GET", "tasks", 2):
            return expanded(state.tasks[try taskIndex(id(1))], state)
        case ("PATCH", "tasks", 2):
            let index = try taskIndex(id(1))
            patch(&state.tasks[index], with: body)
            return expanded(state.tasks[index], state)
        case ("DELETE", "tasks", 2):
            state.tasks[try taskIndex(id(1))]["deleted_at"] = string(Date())
            return Object()
        case ("POST", "tasks", 3) where path[2] == "restore":
            let index = try taskIndex(id(1), inTrash: true)
            state.tasks[index]["deleted_at"] = nil
            return expanded(state.tasks[index], state)

        case ("POST", "tasks", 3) where path[2] == "labels":
            let index = try taskIndex(id(1))
            var ids = state.tasks[index]["label_ids"] as? [Int] ?? []
            if let label = body["label_id"] as? Int, !ids.contains(label) { ids.append(label) }
            state.tasks[index]["label_ids"] = ids
            return Object()
        case ("PUT", "tasks", 4) where path[2] == "labels":
            let labels = body["labels"] as? [Object] ?? []
            state.tasks[try taskIndex(id(1))]["label_ids"] = labels.compactMap { $0["id"] as? Int }
            return Object()
        case ("DELETE", "tasks", 4) where path[2] == "labels":
            let index = try taskIndex(id(1))
            let label = try id(3)
            state.tasks[index]["label_ids"] = (state.tasks[index]["label_ids"] as? [Int] ?? []).filter { $0 != label }
            return Object()
        case ("POST", "tasks", 3) where path[2] == "relations":
            state.relations.append([
                "task": try id(1), "other": body["other_task_id"] as? Int ?? 0,
                "kind": body["relation_kind"] as? String ?? "subtask",
            ])
            return Object()
        case ("DELETE", "tasks", 5) where path[2] == "relations":
            let task = try id(1), other = try id(4)
            state.relations.removeAll {
                $0["task"] as? Int == task && $0["other"] as? Int == other && $0["kind"] as? String == path[3]
            }
            return Object()

        case ("GET", "labels", 1):
            return page(state.labels)
        case ("POST", "labels", 1):
            var label = body
            label["id"] = takeId(&state)
            state.labels.append(label)
            return label
        case ("GET", "info", 1):
            return ["version": "demo"]
        default:
            throw VikunjaAPI.APIError.badStatus(404)
        }
    }

    // MARK: - Tasks

    private static func liveTasks(_ state: State) -> [Object] {
        let projects = Set(state.projects.filter { $0["deleted_at"] == nil }.compactMap { $0["id"] as? Int })
        return state.tasks.filter {
            $0["deleted_at"] == nil && projects.contains($0["project_id"] as? Int ?? 0)
        }
    }

    private static func insertTask(_ body: Object, project: Int, state: inout State) -> Object {
        var task = body
        task["id"] = takeId(&state)
        task["project_id"] = project
        task["done"] = false
        task["updated"] = string(Date())
        state.tasks.append(task)
        return task
    }

    /// Merge-patch, as the real server does it: an explicit null clears.
    private static func patch(_ task: inout Object, with body: Object) {
        for (key, value) in body {
            task[key] = value is NSNull ? nil : value
        }
        task["updated"] = string(Date())
        guard let done = body["done"] as? Bool else { return }
        task["done_at"] = done ? string(Date()) : nil

        // A repeating task is rescheduled instead of finished.
        let monthly = task["repeat_mode"] as? Int == 1
        let interval = task["repeat_after"] as? Int ?? 0
        guard done, monthly || interval > 0, var due = date(task["due_date"]) else { return }
        repeat {
            due = Calendar.current.date(byAdding: monthly ? .month : .second, value: monthly ? 1 : interval, to: due)
                ?? .distantFuture
        } while due <= Date()
        task["due_date"] = string(due)
        task["done"] = false
        task["done_at"] = nil
    }

    /// A stored task as the API returns it, with its labels and related tasks.
    private static func expanded(_ task: Object, _ state: State) -> Object {
        var out = task
        let labelIds = task["label_ids"] as? [Int] ?? []
        out["labels"] = labelIds.compactMap { id in state.labels.first { $0["id"] as? Int == id } }

        var related: [String: [Object]] = [:]
        func attach(_ id: Any?, as kind: String) {
            guard let other = state.tasks.first(where: { $0["id"] as? Int == id as? Int && $0["deleted_at"] == nil }) else { return }
            related[kind, default: []].append(other)
        }
        for relation in state.relations {
            let kind = relation["kind"] as? String ?? "subtask"
            if relation["task"] as? Int == task["id"] as? Int {
                attach(relation["other"], as: kind)
            } else if relation["other"] as? Int == task["id"] as? Int, kind == "subtask" {
                attach(relation["task"], as: "parenttask")
            }
        }
        out["related_tasks"] = related
        return out
    }

    private static func page(_ items: [Object]) -> Object {
        ["items": items, "page": 1, "total_pages": 1]
    }

    private static func takeId(_ state: inout State) -> Int {
        state.nextId += 1
        return state.nextId
    }

    // MARK: - Storage

    private static func load() -> State {
        guard let data = defaults?.data(forKey: storeKey),
              let raw = (try? JSONSerialization.jsonObject(with: data)) as? Object,
              let day = date(raw["day"]) else {
            let state = sampleData(now: Date())
            save(state)
            return state
        }
        var state = State(
            day: day, nextId: raw["next_id"] as? Int ?? 1000,
            projects: raw["projects"] as? [Object] ?? [], labels: raw["labels"] as? [Object] ?? [],
            tasks: raw["tasks"] as? [Object] ?? [], relations: raw["relations"] as? [Object] ?? []
        )
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let elapsed = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: today).day ?? 0
        if elapsed > 0 {
            state.day = today
            for index in state.tasks.indices {
                for field in dateFields {
                    guard let old = date(state.tasks[index][field]),
                          let new = calendar.date(byAdding: .day, value: elapsed, to: old) else { continue }
                    state.tasks[index][field] = string(new)
                }
            }
            save(state)
        }
        return state
    }

    private static func save(_ state: State) {
        let raw: Object = [
            "day": string(state.day), "next_id": state.nextId, "projects": state.projects,
            "labels": state.labels, "tasks": state.tasks, "relations": state.relations,
        ]
        defaults?.set(try? JSONSerialization.data(withJSONObject: raw), forKey: storeKey)
    }

    private static func string(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    // MARK: - Sample data

    /// Listed among the projects under a negative id, as the server does it.
    private static var savedFilter: Object {
        ["id": -2, "title": String(localized: "High Priority", comment: "Demo mode: name of a sample saved filter")]
    }

    private static func sampleData(now: Date) -> State {
        let calendar = Calendar.current
        func day(_ offset: Int, hour: Int = 17) -> String {
            let base = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) ?? now
            return string(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base) ?? base)
        }

        let projects: [Object] = [
            // Matched by title everywhere in Veyrn, so it isn't translated.
            ["id": 1, "title": "Inbox"],
            ["id": 2, "title": String(localized: "Home", comment: "Demo mode: sample project"), "hex_color": "2e9e5b"],
            ["id": 3, "title": String(localized: "Work", comment: "Demo mode: sample project"), "hex_color": "2f6fdf"],
            ["id": 4, "title": String(localized: "Website Launch", comment: "Demo mode: sample project"), "hex_color": "e0793a", "parent_project_id": 3],
        ]
        let labels: [Object] = [
            ["id": 11, "title": String(localized: "errand", comment: "Demo mode: sample label"), "hex_color": "f2b134"],
            ["id": 12, "title": String(localized: "calls", comment: "Demo mode: sample label"), "hex_color": "8e5bd0"],
        ]

        var tasks: [Object] = []
        func add(_ title: String, project: Int, _ extra: Object = [:]) {
            var task: Object = ["id": 101 + tasks.count, "title": title, "project_id": project,
                                "done": false, "updated": string(now)]
            task.merge(extra) { $1 }
            tasks.append(task)
        }
        func note(_ text: String) -> String { "<p>" + text + "</p>" }
        // A few of the samples are tips, so the demo shows what to try.
        let comment: StaticString = "Demo mode: sample task title"
        add(String(localized: "Send the quarterly report", comment: comment), project: 3, ["due_date": day(0), "priority": 4])
        add(String(localized: "Pick up dry cleaning", comment: comment), project: 2, ["due_date": day(0), "label_ids": [11]])
        add(String(localized: "Try Quick Add: type “Buy milk tomorrow @9am”", comment: comment), project: 2, [
            "due_date": day(0),
            "description": note(String(localized: "Choose New Task and type it just like that. Veyrn picks out the date and the reminder for you.", comment: "Demo mode: sample task notes")),
        ])
        add(String(localized: "Water the plants", comment: comment), project: 2,
            ["due_date": day(1), "repeat_after": 3 * 86_400, "repeat_mode": 0])
        add(String(localized: "Review the homepage design", comment: comment), project: 4, ["due_date": day(1), "priority": 3])
        add(String(localized: "Plan the launch", comment: comment), project: 4, [
            "due_date": day(3),
            "description": note(String(localized: "Agree on the date first, then work backwards.", comment: "Demo mode: sample task notes")),
        ])
        add(String(localized: "Write the announcement", comment: comment), project: 4)
        add(String(localized: "Test on a phone", comment: comment), project: 4, ["done": true, "done_at": day(-1)])
        add(String(localized: "Renew the car insurance", comment: comment), project: 2,
            ["due_date": day(20), "start_date": day(10, hour: 0)])
        add(String(localized: "Open this task to see what it can hold", comment: comment), project: 1, [
            "description": note(String(localized: "Notes, a due date, a start date, a reminder, a priority, labels, and subtasks. Try a few, then choose Save.", comment: "Demo mode: sample task notes")),
        ])
        add(String(localized: "Book a table for Friday", comment: comment), project: 1, ["label_ids": [12]])
        add(String(localized: "Buy stamps", comment: comment), project: 2, ["done": true, "done_at": day(-1)])
        add(String(localized: "Submit expenses", comment: comment), project: 3, ["done": true, "done_at": day(-2)])
        add(String(localized: "Delete this task, then choose Undo", comment: comment), project: 1, [
            "description": note(String(localized: "Use the trash button at the bottom. The Undo button stays for a few seconds.", comment: "Demo mode: sample task notes")),
        ])
        add(String(localized: "Ready for your own tasks? Add your server in Settings", comment: comment), project: 1, [
            "description": note(String(localized: "Go to Settings, then Accounts, to add your Vikunja server. You can delete the demo there, too.", comment: "Demo mode: sample task notes")),
        ])

        return State(
            day: now, nextId: 1000, projects: projects, labels: labels, tasks: tasks,
            relations: [["task": 106, "other": 107, "kind": "subtask"], ["task": 106, "other": 108, "kind": "subtask"]]
        )
    }
}
