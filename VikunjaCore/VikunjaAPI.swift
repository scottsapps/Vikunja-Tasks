import Foundation

enum VikunjaAPI {
    private static var baseURL: String { VikunjaConfig.baseURL }

    /// Own session rather than `URLSession.shared` so `waitsForConnectivity`
    /// can be set: a cold radio then waits for a route instead of failing
    /// instantly with "The request timed out." The widget extension stays
    /// bounded regardless — `VikunjaTimelineProvider` races its fetch against
    /// its own 10s `withTimeout`.
    ///
    /// `timeoutIntervalForResource` was 45 s and is now **25 s**. With
    /// `waitsForConnectivity` the request timeout doesn't start until a
    /// connection exists, so the resource ceiling is what a stalled request
    /// actually costs — and on macOS ~35% of refreshes were burning the full
    /// 45 s (see the open timeout issue). 25 s halves the staleness window and
    /// stops one stuck request from blocking later refreshes for that long,
    /// while keeping real headroom over the 20 s request timeout for a cold
    /// radio or a VPN still coming up, which is what the 2.7.4 fix needed.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    /// Companion to `session`, used for exactly one situation: a GET whose
    /// metrics show `hadNoConnectionAttempt()` — `session`'s own
    /// connectivity wait is stuck, awake, and (confirmed 2026-09-11) that
    /// can survive even a fresh `URLSession` across a full app relaunch, so
    /// retrying on `session` again just requeues into the same stuck wait.
    /// `waitsForConnectivity = false` forces an immediate attempt instead of
    /// asking the (stuck) path evaluator first — the same difference that
    /// lets `curl`/Safari reach the same host while `session` sits waiting.
    private static let directSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 25
        return URLSession(configuration: config)
    }()

    /// Whether a failed v2 request should be re-thrown instead of retried on
    /// v1. The fallback exists for servers that don't speak v2 — it can't help
    /// with failures that aren't about the API version, and the second request
    /// fails the same way a moment later.
    ///
    /// - Cancellation is our own doing (quitting, switching accounts); a
    ///   second full fetch would paper over it.
    /// - A gateway error (502/503/504) came from a proxy or CDN that couldn't
    ///   reach Vikunja. The request never arrived, so it says nothing at all
    ///   about v2 support.
    /// - A connectivity failure — overwhelmingly a request the machine slept
    ///   through — likewise never reached a server that could have had an
    ///   opinion about v2. Retrying it on v1 is actively harmful: it drops the
    ///   refresh onto the per-project fan-out, 17–18 requests where v2 needs 4,
    ///   which is the path with the whole stall history. Build 74's overnight
    ///   log downgraded 21 times this way, and the fan-out then got caught by
    ///   the *next* sleep, turning one dead request into a failed refresh.
    private static func v1FallbackIsPointless(_ error: Error) -> Bool {
        VeyrnError.isCancellation(error)
            || VeyrnError.isGatewayFailure(error)
            || VeyrnError.isConnectivityOnly(error)
    }

    // MARK: - Projects

    static func createProject(title: String) async throws -> VikunjaProject {
        let body = try JSONSerialization.data(withJSONObject: ["title": title])
        if supportsAPIv2 {
            return try await postV2("/projects", body: body, as: VikunjaProject.self)
        }
        return try await put("/projects", body: body, as: VikunjaProject.self)
    }

    static func deleteProject(id: Int) async throws {
        if supportsAPIv2 {
            try await deleteV2("/projects/\(id)")
            return
        }
        let request = makeRequest("/projects/\(id)", method: "DELETE")
        _ = try await send(request)
    }

    /// `expand=permissions` adds each project's `max_permission`, which is how
    /// the app knows a project is read-only before a write bounces off it.
    /// Both flavors accept it; a server that doesn't just leaves the field out.
    static func fetchAllProjects() async throws -> [VikunjaProject] {
        try await fetchProjectList().projects
    }

    /// The user's projects, plus their saved filters as a separate list. Every
    /// caller but the app itself wants only the former (`fetchAllProjects`).
    static func fetchProjectList() async throws -> (projects: [VikunjaProject], savedFilters: [VikunjaProject]) {
        let all = try await fetchRawProjects()
        // The server appends every saved filter to *each page* of the project
        // list, so past one page the same filter arrives more than once — and
        // `projectMap`'s `uniqueKeysWithValues` traps on a duplicate id.
        var seen: Set<Int> = []
        let unique = all.filter { seen.insert($0.id).inserted }
        return (
            projects: droppingArchived(unique.filter { $0.id > 0 }),
            savedFilters: unique.filter { $0.isSavedFilter && !$0.isArchivedProject }
        )
    }

    private static func fetchRawProjects() async throws -> [VikunjaProject] {
        if supportsAPIv2 {
            do {
                return try await getV2Paged("/projects?expand=permissions", perPage: 100)
            } catch {
                if v1FallbackIsPointless(error) { throw error }
                DiagnosticLog.warn("v2 fetchAllProjects failed (\(VeyrnError.logDescription(for: error))) — falling back to v1")
            }
        }
        var all: [VikunjaProject] = []
        var page = 1
        let size = pageSize(50)
        while true {
            let batch = try await get("/projects?expand=permissions&per_page=\(size)&page=\(page)", as: [VikunjaProject].self)
            all.append(contentsOf: batch)
            // Real projects only: the filters repeated on every page would
            // otherwise keep a short last page looking full, forever.
            if batch.filter({ $0.id > 0 }).count < size { break }
            page += 1
        }
        return all
    }

    /// Archived projects — and everything nested under one — never reach the
    /// rest of the app. Filtering at this boundary rather than in each view is
    /// what makes all five independent fetch sites (app refresh, background
    /// refresh, both widget providers, the Watch) agree for free. The task
    /// fetch inherits it too: `fetchAllUndoneTasks(projects:)` scopes itself to
    /// the ids it is handed, so an archived project's tasks are never fetched
    /// on v1 and are filtered out of the global v2 response.
    ///
    /// Descendants are walked rather than trusting each project's own flag.
    /// Vikunja only started cascading the archive flag to sub-projects in
    /// 2.6.0, so a project archived on an older server still has unflagged
    /// children — and hiding a parent while keeping its children would strand
    /// them as fake roots in the sidebar's tree.
    private static func droppingArchived(_ projects: [VikunjaProject]) -> [VikunjaProject] {
        let archivedRoots = Set(projects.filter(\.isArchivedProject).map(\.id))
        guard !archivedRoots.isEmpty else { return projects }

        // `uniquingKeysWith` rather than `uniqueKeysWithValues`: a duplicate id
        // would trap, and this runs in the widget and Watch processes too.
        let parents = Dictionary(
            projects.map { ($0.id, $0.parentId) },
            uniquingKeysWith: { first, _ in first }
        )
        func hasArchivedAncestor(_ id: Int) -> Bool {
            var cursor: Int? = id
            // A parent cycle in server data would otherwise spin forever; the
            // chain can't legitimately be longer than the project count.
            var hops = 0
            while let current = cursor, hops <= parents.count {
                if archivedRoots.contains(current) { return true }
                cursor = parents[current] ?? nil
                hops += 1
            }
            return false
        }

        let kept = projects.filter { !hasArchivedAncestor($0.id) }
        let hidden = projects.count - kept.count
        // Logged only when the number moves. This runs on every refresh in
        // five processes; a steady "3 hidden" line each poll would push real
        // history off the end of the rolling log for no new information.
        if hidden > 0, hidden != lastLoggedArchivedCount {
            DiagnosticLog.info("projects: \(hidden) archived hidden, \(kept.count) shown")
        }
        lastLoggedArchivedCount = hidden
        return kept
    }

    private static var lastLoggedArchivedCount = 0

    // MARK: - Tasks (undone)

    static func fetchAllUndoneTasks(projects: [VikunjaProject]? = nil) async throws -> [VikunjaTask] {
        let projectList: [VikunjaProject]
        if let projects {
            projectList = projects
        } else {
            projectList = try await fetchAllProjects()
        }

        // v2 replaces the whole per-project fan-out with one paged endpoint.
        // That matters beyond tidiness: the fan-out is what triggers the
        // macOS stall — requests that never get a connection slot at all
        // (`no connection attempt`), 1–2 per refresh, killing the whole
        // refresh. One request can't contend with itself.
        if supportsAPIv2 {
            do {
                let tasks = try await fetchAllUndoneTasksV2(
                    knownProjectIds: Set(projectList.map(\.id))
                )
                DiagnosticLog.info("fetch path: v2, \(tasks.count) undone")
                return tasks
            } catch {
                if v1FallbackIsPointless(error) { throw error }
                DiagnosticLog.warn("v2 task fetch failed (\(VeyrnError.logDescription(for: error))) — falling back to v1 fan-out")
            }
        }

        return try await fetchTasksAcrossProjects(projectList.map(\.id), done: false)
    }

    /// Bounded fan-out: at most `maxConcurrentProjectFetches` in flight rather
    /// than one per project. Twelve simultaneous requests is what leaves one
    /// or two queued behind connection slots they never get; four keeps the
    /// client's own scheduler out of the picture. Used for v1 servers and as
    /// the v2 fallback.
    private static let maxConcurrentProjectFetches = 4

    private static func fetchTasksAcrossProjects(_ projectIds: [Int], done: Bool, page: Int = 1) async throws -> [VikunjaTask] {
        var combined: [VikunjaTask] = []
        var next = 0
        try await withThrowingTaskGroup(of: [VikunjaTask].self) { group in
            func addNext() {
                guard next < projectIds.count else { return }
                let projectId = projectIds[next]
                next += 1
                group.addTask { try await fetchTasksRetrying(projectId: projectId, done: done, page: page) }
            }
            for _ in 0..<min(maxConcurrentProjectFetches, projectIds.count) { addNext() }
            while let batch = try await group.next() {
                combined.append(contentsOf: batch)
                addNext()
            }
        }
        return combined
    }

    /// One retry for a single project before the whole refresh is written off.
    /// The task group cancels every sibling on the first throw, so one stalled
    /// request was discarding eleven successful ones — 46% of refreshes failed
    /// this way on macOS. Still all-or-nothing overall: a partial result would
    /// silently make a project's tasks vanish from the lists.
    private static func fetchTasksRetrying(projectId: Int, done: Bool, page: Int) async throws -> [VikunjaTask] {
        do {
            return try await fetchTasks(projectId: projectId, done: done, page: page)
        } catch {
            // Never retry a cancellation — that's the group tearing down.
            guard !VeyrnError.isCancellation(error),
                  VeyrnError.isConnectivityOnly(error) || VeyrnError.isRetryable(error)
            else { throw error }
            DiagnosticLog.warn("project \(projectId) fetch failed (\(VeyrnError.logDescription(for: error))) — retrying once")
            return try await fetchTasks(projectId: projectId, done: done, page: page)
        }
    }

    // MARK: - Saved filters

    /// Ids of the open tasks a saved filter matches. The server evaluates the
    /// filter — Veyrn never parses Vikunja's filter language — and the caller
    /// shows its own up-to-date copies of those tasks, so a change queued
    /// offline is reflected here like in any other list.
    ///
    /// A current server ANDs `done = false` onto the filter; an older one
    /// ignores it and returns completed matches too, which the caller drops.
    static func fetchTaskIds(inSavedFilter id: Int) async throws -> [Int] {
        if supportsAPIv2 {
            do {
                let tasks: [VikunjaTask] = try await getV2Paged(
                    "/projects/\(id)/tasks?filter=done+%3D+false", perPage: 200)
                return tasks.map(\.id)
            } catch {
                if v1FallbackIsPointless(error) { throw error }
                DiagnosticLog.warn("v2 saved filter fetch failed (\(VeyrnError.logDescription(for: error))) — falling back to v1")
            }
        }
        return try await fetchTasks(projectId: id, done: false).map(\.id)
    }

    // MARK: - Trash (Vikunja 2.8+, v2 only)

    /// `≥ 2.8.0` — deleted tasks and projects are kept for 30 days and can be
    /// restored. Before that a delete is final. Cached and cleared like the
    /// other capability flags.
    static var supportsTrash: Bool {
        VikunjaConfig.isDemo || UserDefaults(suiteName: VikunjaConfig.appGroupSuite)?
            .bool(forKey: DiagnosticLog.serverSupportsTrashDefaultsKey) ?? false
    }

    /// How long the server keeps something in the trash.
    static let trashRetentionDays = 30

    struct TrashedItem: Decodable, Identifiable {
        let id: Int
        let title: String
        let deletedAt: String?
        let projectId: Int?

        enum CodingKeys: String, CodingKey {
            case id, title
            case deletedAt = "deleted_at"
            case projectId = "project_id"
        }

        var deletedDate: Date? {
            deletedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
        }
    }

    /// Newest first, which is the server's order. One page is plenty: this is
    /// for finding something just deleted by mistake.
    static func fetchTrashedTasks() async throws -> [TrashedItem] {
        guard supportsTrash else { throw V2NotAvailable() }
        let page: V2Page<TrashedItem> = try await getV2("/tasks/deleted?per_page=50&page=1", as: V2Page<TrashedItem>.self)
        return page.items ?? []
    }

    static func fetchTrashedProjects() async throws -> [TrashedItem] {
        guard supportsTrash else { throw V2NotAvailable() }
        let page: V2Page<TrashedItem> = try await getV2("/projects/deleted?per_page=50&page=1", as: V2Page<TrashedItem>.self)
        return page.items ?? []
    }

    static func restoreTask(id: Int) async throws {
        guard supportsTrash else { throw V2NotAvailable() }
        try await postV2("/tasks/\(id)/restore", body: Data("{}".utf8))
    }

    static func restoreProject(id: Int) async throws {
        guard supportsTrash else { throw V2NotAvailable() }
        try await postV2("/projects/\(id)/restore", body: Data("{}".utf8))
    }

    // MARK: - Tasks (done / logbook)

    static func fetchDoneTasks(page: Int = 1) async throws -> [VikunjaTask] {
        // v2 replaces the per-project-fan-out-then-merge with one request: the
        // server's own "50 most recently completed overall" is a strictly
        // better page 1 than v1's "50 done per project". Deliberately does not
        // follow total_pages here — `page` is the logbook's own paging, not a
        // full-drain loop.
        if supportsAPIv2 {
            do {
                let path = "/tasks?filter=done+%3D+true&sort_by=done_at&order_by=desc&per_page=50&page=\(page)"
                let result: V2Page<VikunjaTask> = try await getV2(path, as: V2Page<VikunjaTask>.self)
                let tasks = result.items ?? []
                return tasks.sorted { ($0.updatedDate ?? .distantPast) > ($1.updatedDate ?? .distantPast) }
            } catch {
                if v1FallbackIsPointless(error) { throw error }
                DiagnosticLog.warn("v2 fetchDoneTasks failed (\(VeyrnError.logDescription(for: error))) — falling back to v1")
            }
        }
        let projectList = try await fetchAllProjects()
        let tasks = try await fetchTasksAcrossProjects(projectList.map(\.id), done: true, page: page)
        return tasks.sorted { ($0.updatedDate ?? .distantPast) > ($1.updatedDate ?? .distantPast) }
    }

    // MARK: - Single task (includes related_tasks from the server)

    /// Public routed fetch — v2 when available (bare object, `related_tasks`
    /// included with no `expand` needed), v1 fallback on any failure. Internal
    /// callers that pre-fetch as part of a v1 read-modify-write mutation
    /// (`setDone`, the v1 branch of `updateTask`) use `fetchTaskV1` directly so
    /// a v1 mutation never mixes a v2 read with a v1 write.
    static func fetchTask(id: Int) async throws -> VikunjaTask {
        if supportsAPIv2 {
            do {
                return try await getV2("/tasks/\(id)", as: VikunjaTask.self)
            } catch {
                if v1FallbackIsPointless(error) { throw error }
                DiagnosticLog.warn("v2 fetchTask failed (\(VeyrnError.logDescription(for: error))) — falling back to v1")
            }
        }
        return try await fetchTaskV1(id: id)
    }

    private static func fetchTaskV1(id: Int) async throws -> VikunjaTask {
        return try await get("/tasks/\(id)", as: VikunjaTask.self)
    }

    // MARK: - Server info

    /// Fetches server metadata. Unauthenticated on the server side, but goes
    /// through the normal request path (the bearer header is harmless here).
    ///
    /// **v2 first, ungated, then v1.** This is the call that decides whether
    /// the rest of the app uses v2, so it can't be gated by that decision —
    /// it just asks. Vikunja deprecates v1 in 3.0 and removes it in 4.0; a
    /// v1-only probe would then fail, leave the v2 flag false, and send every
    /// request to an API that no longer exists. A server that answers
    /// `/api/v2/info` has v2 by definition (`servedByV2`). Older servers 404
    /// there and get the v1 probe they always had.
    static func fetchServerInfo() async throws -> VikunjaServerInfo {
        do {
            var info = try await getV2("/info", as: VikunjaServerInfo.self)
            info.servedByV2 = true
            return info
        } catch {
            if v1FallbackIsPointless(error) { throw error }
        }
        return try await get("/info", as: VikunjaServerInfo.self)
    }

    // MARK: - Mutations

    static func deleteTask(id: Int) async throws {
        if supportsAPIv2 {
            try await deleteV2("/tasks/\(id)")
            return
        }
        let request = makeRequest("/tasks/\(id)", method: "DELETE")
        _ = try await send(request)
    }

    /// v2: a single merge-patch `{"done": true/false}` — confirmed server-side
    /// that a repeating task still reschedules (server keeps `done:false` and
    /// advances `due_date`), identical to v1's full-POST behavior. No v1
    /// fallback on failure (ground rule: mutations route by flag, never retry
    /// on v1 — the flag is only true after the server itself reported ≥2.4.0).
    static func completeTask(id: Int) async throws {
        if supportsAPIv2 {
            try await patchV2("/tasks/\(id)", body: ["done": true])
            return
        }
        try await setDone(id: id, done: true)
    }

    static func reopenTask(id: Int) async throws {
        if supportsAPIv2 {
            try await patchV2("/tasks/\(id)", body: ["done": false])
            return
        }
        try await setDone(id: id, done: false)
    }

    /// v1 only. Toggle done state while preserving every other field. Vikunja's
    /// Go server treats fields omitted from the JSON body as zero-valued (e.g.
    /// `due_date` becomes `0001-01-01`), which silently wipes the due date. The
    /// web client avoids this by sending the full task object — we mirror that
    /// here by fetching the current task and re-posting it with `done`
    /// overridden. Uses `fetchTaskV1`, not the routed `fetchTask`, so this v1
    /// mutation never reads via v2.
    private static func setDone(id: Int, done: Bool) async throws {
        var task = try await fetchTaskV1(id: id)
        task.done = done
        let body = try JSONEncoder().encode(task)
        let request = makeRequest("/tasks/\(id)", method: "POST", body: body)
        _ = try await send(request)
    }

    static func createTask(
        projectId: Int,
        title: String,
        description: String? = nil,
        dueDate: Date? = nil,
        priority: Int? = nil,
        labelIds: [Int] = [],
        reminders: [Date] = [],
        repeatAfter: Int? = nil,
        repeatMode: Int? = nil,
        startDate: Date? = nil
    ) async throws -> VikunjaTask {
        let body = taskCreateBody(
            title: title, description: description, dueDate: dueDate, priority: priority,
            reminders: reminders, repeatAfter: repeatAfter, repeatMode: repeatMode,
            startDate: startDate
        )
        let data = try JSONSerialization.data(withJSONObject: body)
        // Create stays under the project on v2 too — there is no flat
        // `POST /tasks` (405). Same body dictionary as the v1 path.
        let task: VikunjaTask
        if supportsAPIv2 {
            task = try await postV2("/projects/\(projectId)/tasks", body: data, as: VikunjaTask.self)
        } else {
            task = try await put("/projects/\(projectId)/tasks", body: data, as: VikunjaTask.self)
        }

        // Vikunja ignores labels on task creation — assign each via dedicated endpoint
        if !labelIds.isEmpty {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for labelId in labelIds {
                    group.addTask { try await addLabelToTask(taskId: task.id, labelId: labelId) }
                }
                try await group.waitForAll()
            }
        }

        // Re-fetch so the returned task includes the newly assigned labels.
        // Vikunja's create/label responses don't embed the full label objects.
        return try await fetchTask(id: task.id)
    }

    /// The create body, shared by the single-task path and every entry of a v2
    /// bulk create (2.5.0+ accepts exactly the same fields per entry). Kept in
    /// one place so the two can't drift — e.g. the local-8-PM snap that
    /// `applyDefaultTime` does to a bare due date.
    private static func taskCreateBody(
        title: String,
        description: String?,
        dueDate: Date?,
        priority: Int?,
        reminders: [Date],
        repeatAfter: Int?,
        repeatMode: Int?,
        startDate: Date?
    ) -> [String: Any] {
        var body: [String: Any] = ["title": title]
        if let startDate {
            body["start_date"] = ISO8601DateFormatter().string(from: startOfDay(startDate))
        }
        if let description, !description.isEmpty { body["description"] = description }
        if let dueDate {
            body["due_date"] = ISO8601DateFormatter().string(from: applyDefaultTime(dueDate))
        }
        if let priority { body["priority"] = priority }
        if !reminders.isEmpty {
            body["reminders"] = reminders.map { ["reminder": ISO8601DateFormatter().string(from: $0)] }
        }
        if let repeatAfter, repeatAfter > 0 {
            body["repeat_after"] = repeatAfter
            body["repeat_mode"] = repeatMode ?? 0
        }
        return body
    }

    // MARK: - Bulk task creation (Vikunja 2.5.0+, v2 only)

    /// One task in a bulk-create request. `Outbox`'s `CreatePayload` would be
    /// the natural argument type, but `Outbox.swift` isn't in the Watch
    /// targets' `VikunjaCore` include lists and `VikunjaAPI.swift` is, so the
    /// API layer takes its own small value type and `TaskStore` maps into it.
    struct NewTask {
        let title: String
        let description: String?
        let dueDate: Date?
        let priority: Int?
        let reminders: [Date]
        let repeatAfter: Int?
        let repeatMode: Int?
        let startDate: Date?

        init(title: String, description: String? = nil, dueDate: Date? = nil,
             priority: Int? = nil, reminders: [Date] = [],
             repeatAfter: Int? = nil, repeatMode: Int? = nil, startDate: Date? = nil) {
            self.startDate = startDate
            self.title = title
            self.description = description
            self.dueDate = dueDate
            self.priority = priority
            self.reminders = reminders
            self.repeatAfter = repeatAfter
            self.repeatMode = repeatMode
        }
    }

    /// The server's hard cap on one bulk-create request (`maxItems: 100` in the
    /// 2.5.0 schema). Callers cap each batch at this, so a 250-task import
    /// becomes three accepted requests rather than one rejected one.
    static let bulkCreateMaxTasks = 100

    private struct BulkCreateResponse: Decodable { let tasks: [VikunjaTask]? }

    /// Creates up to `bulkCreateMaxTasks` tasks in one project in a single
    /// atomic request. Returns the created tasks **in payload order**, which is
    /// what the caller uses to remap placeholder ids.
    ///
    /// Atomicity is what lets this coexist with the "v2 mutations never
    /// auto-retry" invariant: the server documents that if any task is invalid
    /// none are created, so a non-2xx response means nothing landed and the
    /// caller may fall back to per-task creates without risking duplicates. A
    /// 201 means *all* of them landed.
    ///
    /// Labels are read-only at create time here too (same as the single-task
    /// endpoint) — attach them afterwards with `setLabels`.
    static func createTasksBulk(projectId: Int, tasks: [NewTask]) async throws -> [VikunjaTask] {
        guard supportsBulkTaskCreate else { throw V2NotAvailable() }
        let slice = Array(tasks.prefix(bulkCreateMaxTasks))
        guard !slice.isEmpty else { return [] }
        let entries = slice.map {
            taskCreateBody(title: $0.title, description: $0.description, dueDate: $0.dueDate,
                           priority: $0.priority, reminders: $0.reminders,
                           repeatAfter: $0.repeatAfter, repeatMode: $0.repeatMode,
                           startDate: $0.startDate)
        }
        let data = try JSONSerialization.data(withJSONObject: ["tasks": entries])
        let response = try await postV2("/projects/\(projectId)/tasks/bulk",
                                        body: data, as: BulkCreateResponse.self)
        return response.tasks ?? []
    }

    /// Replaces a task's entire label set in one request (2.5.0+). Used right
    /// after `createTasksBulk`, where the task is brand new and has no labels
    /// yet, so "replace" is simply "attach these" — one request instead of one
    /// per label.
    static func setLabels(taskId: Int, labelIds: [Int]) async throws {
        guard supportsBulkTaskCreate else { throw V2NotAvailable() }
        let body = try JSONSerialization.data(withJSONObject: ["labels": labelIds.map { ["id": $0] }])
        try await putV2("/tasks/\(taskId)/labels/bulk", body: body)
    }

    // MARK: - Labels

    /// Allowed characters for a *value* inside a query string. `.urlQueryAllowed`
    /// permits characters that are legal in a query as a whole but change its
    /// meaning inside a value — `&` starts a new parameter, `+` decodes as a
    /// space, `=`/`?`/`#` are structural — so a search for "R&D" or "a+b" was
    /// silently mangled into the wrong query.
    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&+=?#")
        return set
    }()

    static func fetchLabels(search: String = "") async throws -> [VikunjaLabel] {
        let encoded = search.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? search
        if supportsAPIv2 {
            do {
                // v2 renamed the label search param s→q.
                let path = search.isEmpty ? "/labels" : "/labels?q=\(encoded)"
                return try await getV2Paged(path, perPage: 50)
            } catch {
                if v1FallbackIsPointless(error) { throw error }
                DiagnosticLog.warn("v2 fetchLabels failed (\(VeyrnError.logDescription(for: error))) — falling back to v1")
            }
        }
        var all: [VikunjaLabel] = []
        var page = 1
        let size = pageSize(50)
        while true {
            let path = search.isEmpty
                ? "/labels?per_page=\(size)&page=\(page)"
                : "/labels?s=\(encoded)&per_page=\(size)&page=\(page)"
            let batch = try await get(path, as: [VikunjaLabel].self)
            all += batch
            if batch.count < size { break }
            page += 1
        }
        return all
    }

    static func createLabel(title: String) async throws -> VikunjaLabel {
        let body = try JSONSerialization.data(withJSONObject: ["title": title])
        if supportsAPIv2 {
            return try await postV2("/labels", body: body, as: VikunjaLabel.self)
        }
        return try await put("/labels", body: body, as: VikunjaLabel.self)
    }

    /// v2 attach is a body-POST with the same shape as v1 (verb PUT→POST) —
    /// `POST /tasks/{id}/labels/{labelId}` (path-only form) is 405.
    static func addLabelToTask(taskId: Int, labelId: Int) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["label_id": labelId])
        if supportsAPIv2 {
            try await postV2("/tasks/\(taskId)/labels", body: body)
            return
        }
        let request = makeRequest("/tasks/\(taskId)/labels", method: "PUT", body: body)
        _ = try await send(request)
    }

    // MARK: - Task relations (subtasks)

    /// v2 add is a body-POST with the same shape as v1 (verb PUT→POST) — the
    /// path-only form is 405. Remove is identical to v1 on both flavors.
    static func addRelation(taskId: Int, otherTaskId: Int, kind: String = "subtask") async throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "other_task_id": otherTaskId,
            "relation_kind": kind,
        ])
        if supportsAPIv2 {
            try await postV2("/tasks/\(taskId)/relations", body: body)
            return
        }
        let request = makeRequest("/tasks/\(taskId)/relations", method: "PUT", body: body)
        _ = try await send(request)
    }

    static func removeRelation(taskId: Int, otherTaskId: Int, kind: String = "subtask") async throws {
        let path = "/tasks/\(taskId)/relations/\(kind)/\(otherTaskId)"
        if supportsAPIv2 {
            try await deleteV2(path)
            return
        }
        let request = makeRequest(path, method: "DELETE")
        _ = try await send(request)
    }

    // MARK: - Date helpers

    /// Where a bare due date lands when the user has no server setting. Kept
    /// as the fallback rather than Vikunja's own (which rounds to the nearest
    /// upcoming hour) because a deadline that moves depending on when you
    /// typed it is worse than one that is always the same.
    static let fallbackDefaultDueTime = (hour: 20, minute: 0)

    /// Snaps a date to the default due time, preserving the calendar day in
    /// local time. That time is the user's Vikunja **default due time**
    /// setting when the server is 2.6.0+ and they have set one, and 8 PM local
    /// otherwise.
    ///
    /// Reads the App Group cache rather than the network, so the widgets, the
    /// Watch and the bulk importer all snap to the same time without a request
    /// of their own — `refreshDefaultDueTimeIfSupported()` is what fills it.
    static func applyDefaultTime(_ date: Date) -> Date {
        let local = TimeZone.current
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = local
        var comps = cal.dateComponents([.year, .month, .day], from: date)
        let time = cachedDefaultDueTime ?? fallbackDefaultDueTime
        comps.hour = time.hour
        comps.minute = time.minute
        comps.second = 0
        comps.timeZone = local
        return cal.date(from: comps) ?? date
    }

    /// Where a bare start date lands: the first moment of that day, local time —
    /// the task is meant to be there when the day begins.
    static func startOfDay(_ date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }

    private static var cachedDefaultDueTime: (hour: Int, minute: Int)? {
        guard let raw = UserDefaults(suiteName: VikunjaConfig.appGroupSuite)?
            .string(forKey: DiagnosticLog.serverDefaultDueTimeDefaultsKey) else { return nil }
        return parsedDefaultDueTime(raw)
    }

    /// Mirrors Vikunja's own `parseUserDefaultTime`: exactly `HH:MM`, 24-hour,
    /// zero-padded, `00:00`–`23:59`. Anything else counts as unset — the web
    /// client does the same, so the two agree on which values are junk.
    static func parsedDefaultDueTime(_ raw: String) -> (hour: Int, minute: Int)? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }

    /// `GET /user` → `settings.frontend_settings.defaultDueTime`.
    ///
    /// Parsed with `JSONSerialization`, not `Codable`, on purpose:
    /// `frontend_settings` is documented as "arbitrary settings used only by
    /// the frontend — any JSON value, stored and returned verbatim". It is a
    /// free-form blob outside the API contract, so it can legitimately be
    /// absent, `null`, or some shape a future web release invents. Every step
    /// is a conditional cast: an unexpected shape yields `nil` (fall back to
    /// 8 PM), never a thrown decode error that would look like a server fault.
    /// Both spellings of the key, likeliest first.
    ///
    /// `frontend_settings` is written by the web client, which runs its entire
    /// request payload — nested objects included — through `objectToSnakeCase`
    /// on the way out and `objectToCamelCase` on the way back. So the stored,
    /// on-the-wire name is **`default_due_time`**, even though Vikunja's own
    /// `IFrontendSettings` type calls the field `defaultDueTime`: that spelling
    /// only ever exists in the browser's memory. Build 88 read the TypeScript
    /// model and assumed it described the stored shape, so it looked for a key
    /// that is never on the wire, found nothing, and said nothing.
    ///
    /// Both are accepted rather than just the correct one: the blob is
    /// free-form and outside the API contract, so nothing stops a future web
    /// release — or another client — writing either spelling.
    private static let defaultDueTimeKeys = ["default_due_time", "defaultDueTime"]

    static func fetchServerDefaultDueTime() async throws -> String? {
        let data = try await getV2Raw("/user")
        let object = try? JSONSerialization.jsonObject(with: data)
        guard let root = object as? [String: Any],
              let settings = root["settings"] as? [String: Any],
              let frontend = settings["frontend_settings"] as? [String: Any] else { return nil }
        for key in defaultDueTimeKeys {
            if let raw = frontend[key] as? String, parsedDefaultDueTime(raw) != nil {
                return raw
            }
        }
        return nil
    }

    /// Refreshes the cached default due time. Called once per app refresh;
    /// never from the widget or Watch, which just read what the app cached.
    ///
    /// Silent on failure by design. The likeliest failure is an API token
    /// minted without the user-read right, and **Vikunja answers 401 — not
    /// 403 — for a missing permission**, the same status a revoked token
    /// gives. Raising that would turn an optional nicety into the blocking
    /// "check your token" alert that a failed task write earns. So a failure
    /// leaves the previous value in force: a flaky network can never silently
    /// move the time tasks get filed at.
    static func refreshDefaultDueTimeIfSupported() async {
        guard supportsUserDefaultDueTime else { return }
        let defaults = UserDefaults(suiteName: VikunjaConfig.appGroupSuite)
        let previous = defaults?.string(forKey: DiagnosticLog.serverDefaultDueTimeDefaultsKey)

        let fetched: String?
        do {
            fetched = try await fetchServerDefaultDueTime()
            hasLoggedDefaultDueTimeFailure = false
        } catch {
            // Once per run of failures, not once per refresh: an under-scoped
            // token fails *every* poll, and repeating the same warning every
            // five minutes would evict the rest of the log.
            if !hasLoggedDefaultDueTimeFailure {
                hasLoggedDefaultDueTimeFailure = true
                DiagnosticLog.warn("default due time unavailable (\(VeyrnError.logDescription(for: error)))"
                                   + " — keeping \(describeDefaultDueTime(previous))")
            }
            return
        }

        if fetched != previous {
            if let fetched {
                defaults?.set(fetched, forKey: DiagnosticLog.serverDefaultDueTimeDefaultsKey)
            } else {
                defaults?.removeObject(forKey: DiagnosticLog.serverDefaultDueTimeDefaultsKey)
            }
        }

        // On every change, and once per launch besides. Build 88 logged only
        // on change, which made "the setting is unset" and "the setting hasn't
        // moved" equally silent — and that is exactly what hid the wrong key:
        // the request succeeded, matched nothing, and left no trace either
        // way. One line per launch is worth the volume, because it is the only
        // thing that says which time is actually in force.
        if fetched != previous || !hasLoggedDefaultDueTime {
            hasLoggedDefaultDueTime = true
            DiagnosticLog.info("default due time: \(describeDefaultDueTime(fetched))")
        }
    }

    private static var hasLoggedDefaultDueTimeFailure = false
    private static var hasLoggedDefaultDueTime = false

    static func describeDefaultDueTime(_ value: String?) -> String {
        guard let value else {
            return String(format: "%02d:%02d (Veyrn default)",
                          fallbackDefaultDueTime.hour, fallbackDefaultDueTime.minute)
        }
        return "\(value) (server setting)"
    }

    // MARK: - Task update

    /// The headline v2 win: merge-patch means only the changed fields are ever
    /// sent, so omitted fields structurally can't be clobbered — no pre-fetch
    /// needed for the patch itself (V-2). This eliminates the 2.7.1 bug class
    /// on v2 servers. No v1 fallback on failure (mutations route by flag).
    static func updateTask(id: Int, update: TaskUpdate) async throws -> VikunjaTask {
        if supportsAPIv2 {
            try await updateTaskV2(id: id, update: update)
            // Re-fetch so the returned task includes updated labels — same
            // contract as v1 below.
            return try await fetchTask(id: id)
        }
        return try await updateTaskV1(id: id, update: update)
    }

    private static func updateTaskV2(id: Int, update: TaskUpdate) async throws {
        let iso = ISO8601DateFormatter()
        var body: [String: Any] = [:]

        if let title = update.title { body["title"] = title }
        if let description = update.description { body["description"] = description }
        if let projectId = update.projectId { body["project_id"] = projectId }

        // Merge-patch needs an *explicit* null to clear a field and an
        // *absent* key for "no change" — JSONSerialization dictionaries can
        // express that distinction; Codable can't.
        if update.clearDueDate {
            body["due_date"] = NSNull()
        } else if let due = update.dueDate {
            body["due_date"] = iso.string(from: due)
        }

        if update.clearStartDate == true {
            body["start_date"] = NSNull()
        } else if let start = update.startDate {
            body["start_date"] = iso.string(from: start)
        }

        if update.clearPriority {
            // 0 is Vikunja's "unset" sentinel for priority — not null (V-priority note).
            body["priority"] = 0
        } else if let priority = update.priority {
            body["priority"] = priority
        }

        if let reminders = update.reminders {
            // [] clears all reminders (merge-patch replaces arrays wholesale, V-12).
            body["reminders"] = reminders.map { ["reminder": iso.string(from: $0)] }
        }

        if update.clearRepeat {
            body["repeat_after"] = 0
            body["repeat_mode"] = 0
        } else if let repeatAfter = update.repeatAfter {
            body["repeat_after"] = repeatAfter
            body["repeat_mode"] = update.repeatMode ?? 0
        }

        if !body.isEmpty {
            try await patchV2("/tasks/\(id)", body: body)
        }

        if let labelIds = update.labelIds {
            try await syncLabelsV2(taskId: id, desiredLabelIds: labelIds)
        }
    }

    /// Diffs current label ids against desired and attaches/detaches only the
    /// difference (V-10) — merge-patch has no array-diff semantics for labels,
    /// they're a separate sub-resource on both API flavors.
    private static func syncLabelsV2(taskId: Int, desiredLabelIds: [Int]) async throws {
        let current = try await getV2("/tasks/\(taskId)", as: VikunjaTask.self)
        let currentIds = Set((current.labels ?? []).map(\.id))
        let desiredIds = Set(desiredLabelIds)

        for labelId in desiredIds.subtracting(currentIds) {
            try await addLabelToTask(taskId: taskId, labelId: labelId)
        }
        for labelId in currentIds.subtracting(desiredIds) {
            try await deleteV2("/tasks/\(taskId)/labels/\(labelId)")
        }
    }

    /// v1 only: Vikunja's Go server treats every field omitted from the JSON
    /// body as zero-valued, so a partial update silently wipes unrelated
    /// fields — e.g. adding a reminder (body has `reminders` but no
    /// `due_date`) clears the due date, and adding a due date clears existing
    /// reminders. Mirror the web client / `setDone`: fetch the current task,
    /// overlay only the changed fields, and re-post the full object so
    /// nothing gets clobbered. Uses `fetchTaskV1` throughout so this v1
    /// mutation never mixes in a v2 read.
    private static func updateTaskV1(id: Int, update: TaskUpdate) async throws -> VikunjaTask {
        let iso = ISO8601DateFormatter()
        var task = try await fetchTaskV1(id: id)

        if let title = update.title { task.title = title }
        if let description = update.description { task.description = description }
        if let projectId = update.projectId { task.projectId = projectId }

        if update.clearDueDate {
            task.dueDate = "0001-01-01T00:00:00Z"
        } else if let due = update.dueDate {
            task.dueDate = iso.string(from: due)
        }

        if update.clearStartDate == true {
            task.startDate = "0001-01-01T00:00:00Z"
        } else if let start = update.startDate {
            task.startDate = iso.string(from: start)
        }

        if update.clearPriority {
            task.priority = 0
        } else if let priority = update.priority {
            task.priority = priority
        }

        if let reminders = update.reminders {
            task.reminders = reminders.map { VikunjaReminder(reminder: iso.string(from: $0)) }
        }

        if update.clearRepeat {
            task.repeatAfter = 0
            task.repeatMode = 0
        } else if let repeatAfter = update.repeatAfter {
            task.repeatAfter = repeatAfter
            task.repeatMode = update.repeatMode ?? 0
        }

        if let labelIds = update.labelIds {
            // Resolve against the labels already on the task; unknown ids fall back
            // to an id-only stub (Vikunja keys labels by id on update).
            var lookup: [Int: VikunjaLabel] = [:]
            for label in task.labels ?? [] { lookup[label.id] = label }
            task.labels = labelIds.map { lookup[$0] ?? VikunjaLabel(id: $0, title: "", hexColor: nil) }
        }

        let body = try JSONEncoder().encode(task)
        _ = try await post("/tasks/\(id)", body: body, as: VikunjaTask.self)
        // Re-fetch so the returned task includes updated labels.
        // Vikunja's POST /tasks/{id} response doesn't reliably embed label objects.
        return try await fetchTaskV1(id: id)
    }

    // MARK: - Private helpers

    private static func fetchTasks(projectId: Int, done: Bool, page: Int = 1) async throws -> [VikunjaTask] {
        let filter = done ? "done+%3D+true" : "done+%3D+false"
        var all: [VikunjaTask] = []
        var currentPage = page
        let size = pageSize(50)
        while true {
            let path = "/projects/\(projectId)/tasks?filter=\(filter)&per_page=\(size)&page=\(currentPage)"
            let batch = try await get(path, as: [VikunjaTask].self)
            all.append(contentsOf: batch)
            if batch.count < size { break }
            currentPage += 1
        }
        return all
    }

    private static func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        let request = makeRequest(path)
        let (data, _) = try await send(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func put<T: Decodable>(_ path: String, body: Data, as type: T.Type) async throws -> T {
        let request = makeRequest(path, method: "PUT", body: body)
        let (data, _) = try await send(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func post<T: Decodable>(_ path: String, body: Data, as type: T.Type) async throws -> T {
        let request = makeRequest(path, method: "POST", body: body)
        let (data, _) = try await send(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - API v2 (preferred flavor for everything, v1 stays as fallback)
    //
    // v2 is used for every call when the server supports it: reads try v2 and
    // fall back to v1 per-call on any non-cancellation failure; mutations
    // route by the flag with no automatic v1 retry (a timed-out v2 mutation
    // may already have been applied server-side — replaying on v1 could
    // double-create or double-toggle). Verified against Vikunja 2.4.0 before
    // writing this: create is POST /projects/{id}/tasks (no flat POST
    // /tasks), PATCH is merge-patch (explicit null clears, absent key means no
    // change), label/relation attach are body-POSTs, GET /tasks/{id} returns
    // `related_tasks` with no `expand` needed. See API_V2_MIGRATION_PLAN.md's
    // fact table for the full list.
    //
    // Gated on the server version cached by the `/info` probe (`fetchServerInfo`
    // stays on v1 forever — it's the thing that decides the version), so a
    // fresh install's first refresh is v1 and a server that answers `/info`
    // optimistically but not the rest of `/api/v2` can't break anyone on the
    // read side. `VikunjaConfig.syncActiveMirror()` clears the cached flag on
    // every account switch, since it's a single App Group key but different
    // accounts can point at servers on different versions.

    private static var v2BaseURL: String {
        let host = VikunjaConfig.host.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(host)/api/v2"
    }

    private static var supportsAPIv2: Bool {
        VikunjaConfig.isDemo || UserDefaults(suiteName: VikunjaConfig.appGroupSuite)?
            .bool(forKey: DiagnosticLog.serverSupportsV2DefaultsKey) ?? false
    }

    /// `≥ 2.5.0` — the atomic bulk task-create endpoint and the bulk label
    /// replace that goes with it. Strictly narrower than `supportsAPIv2`
    /// (`≥ 2.4.0`), so it never has to be checked together with it. Cached the
    /// same way and cleared by the same account switch. Not `private`:
    /// `TaskStore` decides whether to coalesce a run of queued creates before
    /// it calls the API. False until the launch's first `/info` probe lands,
    /// which just means an early drain takes the per-task path.
    static var supportsBulkTaskCreate: Bool {
        VikunjaConfig.isDemo || UserDefaults(suiteName: VikunjaConfig.appGroupSuite)?
            .bool(forKey: DiagnosticLog.serverSupportsBulkCreateDefaultsKey) ?? false
    }

    /// `≥ 2.6.0` — the user-level **default due time** setting. Narrower again
    /// than `supportsBulkTaskCreate` (`≥ 2.5.0`), cached the same way, cleared
    /// by the same account switch. Gates only the `GET /user` request: the
    /// setting lives in the free-form `frontend_settings` blob, which an older
    /// server would happily return without the key, so this saves a pointless
    /// round trip rather than guarding correctness.
    private static var supportsUserDefaultDueTime: Bool {
        UserDefaults(suiteName: VikunjaConfig.appGroupSuite)?
            .bool(forKey: DiagnosticLog.serverSupportsDefaultDueTimeDefaultsKey) ?? false
    }

    private struct V2Page<T: Decodable>: Decodable {
        let items: [T]?
        let page: Int?
        let totalPages: Int?

        enum CodingKeys: String, CodingKey {
            case items, page
            case totalPages = "total_pages"
        }
    }

    /// Thrown by `searchDoneTasks` when the server doesn't support v2 — there
    /// is no v1 equivalent for server-side search, so `TaskStore` catches this
    /// (and any other failure) the same way: fall back to client-side
    /// filtering of what's already loaded.
    private struct V2NotAvailable: Error {}

    // MARK: - v2 request plumbing

    private static func getV2<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        let request = makeRequest(path, base: v2BaseURL)
        let (data, _) = try await send(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// For responses whose shape isn't a contract — today just `GET /user`,
    /// whose `frontend_settings` is a free-form blob parsed by hand.
    private static func getV2Raw(_ path: String) async throws -> Data {
        let request = makeRequest(path, base: v2BaseURL)
        let (data, _) = try await send(request)
        return data
    }

    /// Page requests in flight at once once page 1 has said how many there
    /// are. Small on purpose: Vikunja rate-limits per user, and the widget's
    /// fetch shares its 10 s budget with whatever else the server is doing.
    private static let maxConcurrentPageFetches = 4

    /// Fetches every page of a v2 list. Page 1 goes alone, since only its
    /// `total_pages` says how many more there are; the rest go
    /// `maxConcurrentPageFetches` at a time and are reassembled in page order.
    /// `pathWithoutPage` may already carry its own query (e.g. a `q=` search
    /// term) — `per_page`/`page` are appended with the right separator either
    /// way.
    ///
    /// `total_pages` is trusted because the server computes it from the page
    /// size it actually served: since Vikunja 2.7, v2 caps `per_page` at
    /// `service.maxitemsperpage` (default 50) without saying so, and checked
    /// against the 2.7 source, the cap is applied before `total_pages` is
    /// worked out. An empty page 1 ends the walk early, as before.
    private static func getV2Paged<T: Decodable & Sendable>(_ pathWithoutPage: String, perPage: Int) async throws -> [T] {
        let separator = pathWithoutPage.contains("?") ? "&" : "?"
        let size = pageSize(perPage)
        func path(page: Int) -> String {
            "\(pathWithoutPage)\(separator)per_page=\(size)&page=\(page)"
        }

        let first: V2Page<T> = try await getV2(path(page: 1), as: V2Page<T>.self)
        let firstItems = first.items ?? []
        let totalPages = first.totalPages ?? 1
        guard totalPages > 1, !firstItems.isEmpty else { return firstItems }

        var pages: [Int: [T]] = [1: firstItems]
        try await withThrowingTaskGroup(of: (Int, [T]).self) { group in
            var next = 2
            func addNext() {
                guard next <= totalPages else { return }
                let page = next
                let pagePath = path(page: page)
                next += 1
                group.addTask {
                    let decoded: V2Page<T> = try await getV2(pagePath, as: V2Page<T>.self)
                    return (page, decoded.items ?? [])
                }
            }
            for _ in 0..<maxConcurrentPageFetches { addNext() }
            while let fetched = try await group.next() {
                pages[fetched.0] = fetched.1
                addNext()
            }
        }
        return (1...totalPages).flatMap { pages[$0] ?? [] }
    }

    /// The page size to ask for: what the caller wants, capped at the
    /// server's `service.maxitemsperpage` once the `/info` probe has reported
    /// it. Asking for more is harmless on v2 (the server caps silently and
    /// `total_pages` follows), but the v1 loops stop at the first short page,
    /// so a request larger than the cap would end them after page 1.
    static func pageSize(_ wanted: Int) -> Int {
        let cap = UserDefaults(suiteName: VikunjaConfig.appGroupSuite)?
            .integer(forKey: DiagnosticLog.serverMaxItemsPerPageDefaultsKey) ?? 0
        return cap > 0 ? min(wanted, cap) : wanted
    }

    private static func postV2<T: Decodable>(_ path: String, body: Data, as type: T.Type) async throws -> T {
        let request = makeRequest(path, method: "POST", body: body, base: v2BaseURL)
        let (data, _) = try await send(request)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private static func postV2(_ path: String, body: Data) async throws {
        let request = makeRequest(path, method: "POST", body: body, base: v2BaseURL)
        _ = try await send(request)
    }

    /// Bodies must be `JSONSerialization` dictionaries, not `JSONEncoder`
    /// output: merge-patch needs an *explicit* `NSNull()` for a clear and an
    /// *absent* key for "no change", a distinction `Codable` can't express.
    private static func patchV2(_ path: String, body: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: body)
        let request = makeRequest(path, method: "PATCH", body: data, base: v2BaseURL)
        _ = try await send(request, acceptingNotModified: true)
    }

    private static func putV2(_ path: String, body: Data) async throws {
        let request = makeRequest(path, method: "PUT", body: body, base: v2BaseURL)
        _ = try await send(request)
    }

    private static func deleteV2(_ path: String) async throws {
        let request = makeRequest(path, method: "DELETE", base: v2BaseURL)
        _ = try await send(request)
    }

    private static func fetchAllUndoneTasksV2(knownProjectIds: Set<Int>) async throws -> [VikunjaTask] {
        // Asks for 200, which servers before 2.7 honoured: at 50 a 165-task
        // account took four round trips, undercutting the point of leaving the
        // fan-out behind. Since 2.7 the server caps it at
        // `service.maxitemsperpage` (default 50), and `pageSize` asks for the
        // cap outright once `/info` has reported it. Pages 2+ then go out in
        // parallel (`getV2Paged`), so the extra pages cost little extra time.
        let all: [VikunjaTask] = try await getV2Paged("/tasks?filter=done+%3D+false", perPage: 200)
        // v2 is a global endpoint, so constrain it to the same universe the v1
        // fan-out would have covered. Without this, a task in a project the app
        // doesn't list would appear with no project — and the app's own count
        // is the contract the rest of the code was written against.
        return all.filter { knownProjectIds.contains($0.projectId) }
    }

    // MARK: - Logbook search (Phase 3, v2 only)

    /// Searches the server's *entire* completion history in one call — v1 can
    /// only filter what's already been paged in locally. v2 only: throws
    /// `V2NotAvailable` when the server doesn't support it, which `TaskStore`
    /// treats the same as any other failure (fall back to client-side
    /// filtering). The query is percent-encoded and never logged — `send(_:)`
    /// already strips query strings from its log lines.
    static func searchDoneTasks(query: String) async throws -> [VikunjaTask] {
        guard supportsAPIv2 else { throw V2NotAvailable() }
        let encoded = query.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? query
        let path = "/tasks?filter=done+%3D+true&q=\(encoded)&sort_by=done_at&order_by=desc&per_page=50&page=1"
        let result: V2Page<VikunjaTask> = try await getV2(path, as: V2Page<VikunjaTask>.self)
        return result.items ?? []
    }

    private static func makeRequest(_ path: String, method: String = "GET", body: Data? = nil, base: String? = nil) -> URLRequest {
        let baseURL = base ?? self.baseURL
        var request = URLRequest(url: URL(string: "\(baseURL)\(path)")!, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("Bearer \(VikunjaConfig.apiToken)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    // MARK: - Request chokepoint (logging + status validation)

    /// Every request goes through here — the single place that validates the
    /// status code and writes a diagnostic line. Successful GETs only bump a
    /// counter (see `beginRequestBatch`); everything else (mutations, non-2xx,
    /// transport errors) gets its own line. `path` is `request.url?.path`
    /// only — never `.absoluteString` and never the query string, since
    /// `fetchLabels(search:)` puts the user's search text in `?s=`.
    ///
    /// `acceptingNotModified` is opt-in per call and used only by `patchV2`: a
    /// merge-patch that changes nothing answers 304, which is the write landing
    /// in the state the caller asked for, not a failure. Nothing here sends
    /// conditional headers, so a 304 anywhere else would be a genuine surprise —
    /// and on a GET it would hand back an empty body to decode.
    private static func send(
        _ request: URLRequest,
        acceptingNotModified: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? "?"

        // Demo mode: answered on the device, never put on the network. Judged
        // by the request's own address, not the active account, so a switch
        // mid-flight can't send a request to the wrong one.
        if DemoServer.handles(request) { return try DemoServer.respond(to: request) }

        // Three failures here are not really failures, and all three are
        // repaired by simply asking again — the first two on `session`
        // again, the third on `directSession` since `session` itself is
        // what's stuck:
        //
        // 1. **We were frozen for it.** `timeoutIntervalForResource` is a
        //    wall-clock deadline and it counts time the machine spent asleep,
        //    so a request in flight when a Mac sleeps is failed the moment it
        //    wakes, however healthy the network. Not a rare edge: build 74's
        //    overnight Mac log had 94 of these and *not one* had spent 20 s of
        //    awake time against the 25 s ceiling (longest 18.2 s, most under
        //    6 s). A closed laptop on a dock hits it every poll cycle.
        // 2. **The pooled connection died under us** (`networkConnectionLost`).
        //    A fresh request builds a new connection and gets through; the same
        //    iOS log shows one on a reused HTTP/3 connection, failing at 8.8 s
        //    with the response never completing, immediately after which an
        //    organic refresh succeeded in ~1 s.
        // 3. **`session`'s own connectivity wait is stuck** — awake the whole
        //    time, and `MetricsCollector.hadNoConnectionAttempt()` is true:
        //    the request never left `waitsForConnectivity`'s internal queue
        //    to even try. Confirmed at both severities: a rare, self-healing
        //    one-off (2026-08-11), and a self-hosted user whose account
        //    failed 100% of attempts for ~50 min across several full app
        //    relaunches — a fresh `URLSession` alone doesn't clear it, so the
        //    retry uses `directSession` to skip the wait instead.
        //
        // 4. **A connected request that goes silent** (build 125). Awake, the
        //    connection and TLS completed, then no response ever started —
        //    seen on both Mac and iPhone on 2026-10-23 while Cloudflare could
        //    not reach the origin (the Mac's same-minute requests came back
        //    522 after 19.6 s; the origin's own log showed nothing arriving
        //    and every request that did arrive answered in under 25 ms). The
        //    first GET attempt therefore gets a short `stallTimeout`, and a
        //    timeout against it retries once on a fresh connection — the
        //    iPhone's own retry went through in 1.4 s once it happened.
        //
        // Deliberately **not** retried: any other awake timeout, where the
        // network genuinely was tried and didn't answer for the full
        // `timeoutInterval` — a second pass just doubles the wait.
        //
        // **GETs only.** A mutation that failed may perfectly well have landed
        // on the server; replaying it could double-create or double-toggle.
        // Same reasoning that keeps v2 mutations from falling back to v1 — a
        // transport failure says nothing about whether the write applied. Each
        // case retries at most once: failing the retry the same way is a real
        // failure for the caller to handle.
        let retryAllowed = (method == "GET")
        var retried = false
        var useDirectSession = false
        // Only the first GET attempt is short; the retry gets the request's
        // normal 20 s, so the worst case is `stallTimeout` + 20 s.
        let stallTimeout: TimeInterval = 10

        // Honour an earlier 429's `Retry-After` without touching the network:
        // another request inside the window would only be refused again and
        // could stretch the server's penalty. Per process — the app, each
        // widget and the Watch keep their own window.
        if let remaining = rateLimitRemaining() {
            DiagnosticLog.info("✗ rate limited \(method) \(path) — \(Int(remaining.rounded(.up))) s of Retry-After left, not sent")
            throw APIError.rateLimited(retryAfter: remaining)
        }

        while true {
            let stopwatch = DiagnosticLog.Stopwatch()
            // Per-request delegate purely to collect metrics; see `phaseSummary`.
            let metrics = MetricsCollector()
            let activeSession = useDirectSession ? directSession : session
            let shortFirstAttempt = retryAllowed && !retried
            var attempt = request
            if shortFirstAttempt { attempt.timeoutInterval = min(request.timeoutInterval, stallTimeout) }

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await activeSession.data(for: attempt, delegate: metrics)
            } catch {
                let elapsed = DiagnosticLog.elapsed(stopwatch)
                // The freeze check is what narrows case 1 from "any
                // connectivity blip" to "we were frozen for it": both hold.
                let frozenThroughIt = VeyrnError.isConnectivityOnly(error)
                    && DiagnosticLog.wasFrozen(during: stopwatch)
                // Case 3: awake (not case 1) and the metrics confirm the
                // request never even attempted a connection.
                let stuckWaitingForConnectivity = VeyrnError.isConnectivityOnly(error)
                    && !frozenThroughIt
                    && metrics.hadNoConnectionAttempt()
                // Case 4: our own short first-attempt timeout fired while awake.
                let wentSilent = shortFirstAttempt
                    && (error as NSError).domain == NSURLErrorDomain
                    && (error as NSError).code == NSURLErrorTimedOut
                    && !frozenThroughIt && !stuckWaitingForConnectivity
                let willRetry = (frozenThroughIt || VeyrnError.isConnectionLost(error) || stuckWaitingForConnectivity || wentSilent)
                    && retryAllowed && !retried

                let line = "✗ \(VeyrnError.logDescription(for: error)) \(method) \(path) (\(elapsed)) \(metrics.phaseSummary())"
                    + (willRetry ? (stuckWaitingForConnectivity ? " — retrying direct" : " — retrying") : "")
                // A cancelled request is expected — we quit, switched accounts,
                // or a task group tore down its siblings. Logging it at ERROR
                // made routine teardown read as failure. A request we're about
                // to reissue isn't a failure either, and logging it as one
                // buried the real errors in a night's worth of sleep noise.
                if VeyrnError.isCancellation(error) || willRetry {
                    DiagnosticLog.info(line)
                } else {
                    DiagnosticLog.error(line)
                }

                if willRetry {
                    retried = true
                    useDirectSession = stuckWaitingForConnectivity || wentSilent
                    continue
                }
                throw error
            }

            let elapsed = DiagnosticLog.elapsed(stopwatch)
            guard let http = response as? HTTPURLResponse else {
                DiagnosticLog.error("✗ non-HTTP response \(method) \(path) (\(elapsed))")
                throw APIError.badStatus(-1)
            }
            let noChange = acceptingNotModified && http.statusCode == 304
            guard (200...299).contains(http.statusCode) || noChange else {
                DiagnosticLog.warn("← \(http.statusCode) \(method) \(path) (\(elapsed)) \(metrics.phaseSummary())")
                switch http.statusCode {
                case 403 where isJSON(http):
                    // Vikunja's errors are JSON (`application/json` on v1,
                    // `application/problem+json` on v2); a CDN or proxy 403 is
                    // an HTML page. Only Vikunja's own 403 means "no right to
                    // this item" — see `APIError.isForbidden`.
                    throw APIError.forbidden
                case 429:
                    let retryAfter = retryAfterSeconds(http)
                    if let retryAfter { startRateLimitWindow(seconds: retryAfter) }
                    throw APIError.rateLimited(retryAfter: retryAfter)
                default:
                    throw APIError.badStatus(http.statusCode)
                }
            }

            if method == "GET" {
                bumpRequestCounter(bytes: data.count)
            } else {
                DiagnosticLog.info("← \(http.statusCode) \(method) \(path) (\(elapsed))\(noChange ? " no change" : "")")
            }
            return (data, http)
        }
    }

    private static func isJSON(_ response: HTTPURLResponse) -> Bool {
        let type = response.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        return type.contains("json")
    }

    // MARK: - Rate limiting (Retry-After)

    /// Longest `Retry-After` Veyrn will sit out. Vikunja's limiter works in
    /// windows of about a minute; the cap stops a misconfigured server or proxy
    /// from silencing the app for hours with one header.
    private static let maxRetryAfter: TimeInterval = 300

    private static let rateLimitLock = NSLock()
    private static var rateLimitedUntil: Date?

    /// `Retry-After` as whole seconds — the only form Vikunja sends. The
    /// HTTP-date form is ignored, which just means no window is started.
    private static func retryAfterSeconds(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespaces),
              let seconds = Int(raw), seconds > 0 else { return nil }
        return min(TimeInterval(seconds), maxRetryAfter)
    }

    /// `Date()`, not a monotonic clock, on purpose: the window is the server's
    /// wall-clock window, so time spent asleep counts towards it.
    private static func startRateLimitWindow(seconds: TimeInterval) {
        rateLimitLock.lock()
        rateLimitedUntil = Date().addingTimeInterval(seconds)
        rateLimitLock.unlock()
    }

    /// Seconds left in the current `Retry-After` window, or nil when requests
    /// may go out.
    static func rateLimitRemaining() -> TimeInterval? {
        rateLimitLock.lock()
        defer { rateLimitLock.unlock() }
        guard let until = rateLimitedUntil else { return nil }
        let remaining = until.timeIntervalSinceNow
        if remaining <= 0 {
            rateLimitedUntil = nil
            return nil
        }
        return remaining
    }

    // MARK: - Request batch counters (for TaskStore.refresh()'s summary line)

    private static let counterLock = NSLock()
    private static var requestCount = 0
    private static var bytesReceived = 0

    static func beginRequestBatch() {
        counterLock.lock()
        requestCount = 0
        bytesReceived = 0
        counterLock.unlock()
    }

    static func takeRequestBatch() -> (count: Int, bytes: Int) {
        counterLock.lock()
        defer { counterLock.unlock() }
        return (requestCount, bytesReceived)
    }

    private static func bumpRequestCounter(bytes: Int) {
        counterLock.lock()
        requestCount += 1
        bytesReceived += bytes
        counterLock.unlock()
    }

    enum APIError: Error, LocalizedError {
        case badStatus(Int)
        /// A 403 carrying Vikunja's own JSON error body: the user has no
        /// right to *this* project or task. Distinct from `.badStatus(403)`,
        /// which is a 403 from something in front of Vikunja (a CDN or proxy
        /// error page) and says nothing about the item.
        case forbidden
        /// A 429, with the server's `Retry-After` in seconds when it sent one
        /// (Vikunja 2.7+ does). Also thrown without a request while an earlier
        /// `Retry-After` is still running — see `send(_:)`.
        case rateLimited(retryAfter: TimeInterval?)

        var statusCode: Int {
            switch self {
            case .badStatus(let code): return code
            case .forbidden: return 403
            case .rateLimited: return 429
            }
        }

        var isClient4xx: Bool {
            (400...499).contains(statusCode)
        }

        /// The credential was refused. **Vikunja answers 401 for an
        /// under-scoped API token, not 403** — a token missing "Tasks →
        /// Update" reads tasks fine and 401s every write. A queued write that
        /// hits this is still perfectly good and must be kept: it lands once
        /// the token is fixed. A 403 only counts here when it didn't come from
        /// Vikunja (`.badStatus(403)`): with no way to tell what refused it,
        /// keeping the write is the safe side. Vikunja's own 403 is
        /// `isForbidden`, which is about the item, not the token.
        var isAuthFailure: Bool {
            if case .badStatus(let code) = self { return code == 401 || code == 403 }
            return false
        }

        /// Vikunja itself refused this write because the user may only read
        /// the project (or task) it touches — a read-only share. Fixing the
        /// token can't help, so a queued write that hits this is dropped on
        /// its own instead of holding up every write behind it.
        var isForbidden: Bool {
            if case .forbidden = self { return true }
            return false
        }

        /// The task really is gone server-side — the only 4xx where silently
        /// discarding a queued edit is the right answer.
        var isGone: Bool {
            statusCode == 404 || statusCode == 410
        }

        /// Server asking us to slow down. Transient, so a queued write waits
        /// rather than being thrown away.
        var isRateLimited: Bool {
            statusCode == 429
        }

        var errorDescription: String? {
            "Server returned HTTP \(statusCode)"
        }
    }
}

/// Collects `URLSessionTaskMetrics` for one request so a failure can say *which
/// phase* stalled instead of leaving us to guess between a dead pooled
/// connection, a blackholed route, and a resolver hang. Attached as a
/// per-request delegate by `VikunjaAPI.send(_:)` and read only on failure.
///
/// Deliberately logs **no** host and **no** remote address — only phase names,
/// durations, and booleans.
final class MetricsCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var last: URLSessionTaskTransactionMetrics?
    private var transactionCount = 0

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.lock()
        last = metrics.transactionMetrics.last
        transactionCount = metrics.transactionMetrics.count
        lock.unlock()
    }

    /// True when the last transaction recorded zero lifecycle timestamps —
    /// DNS, connect, and request all nil — meaning the task never left
    /// `URLSession`'s internal queue to attempt a connection at all.
    ///
    /// Racy by a hair, same as `phaseSummary()`: `didFinishCollecting` isn't
    /// guaranteed to land before `data(for:)` throws, so this can read
    /// `false` on a request that *was* stuck, simply because metrics hadn't
    /// arrived yet. That's the safe direction to be wrong in — a caller
    /// gating a retry on this under-fires rather than misfires.
    func hadNoConnectionAttempt() -> Bool {
        lock.lock()
        let m = last
        lock.unlock()
        guard let m else { return false }
        return m.domainLookupStartDate == nil && m.connectStartDate == nil && m.requestStartDate == nil
    }

    func phaseSummary() -> String {
        lock.lock()
        let m = last
        let attempts = transactionCount
        lock.unlock()

        // Delivery of didFinishCollecting isn't strictly ordered before
        // `data(for:)` returns, so this can legitimately be empty.
        guard let m else { return "[metrics: none collected]" }

        var parts: [String] = ["reused=\(m.isReusedConnection)"]
        if let proto = m.networkProtocolName { parts.append(proto) }

        func duration(_ from: Date?, _ to: Date?) -> String? {
            guard let from, let to else { return nil }
            return String(format: "%.0f ms", to.timeIntervalSince(from) * 1000)
        }

        // The whole point: a phase with a start and no end is where it died.
        let phases: [(String, Date?, Date?)] = [
            ("dns", m.domainLookupStartDate, m.domainLookupEndDate),
            ("connect", m.connectStartDate, m.connectEndDate),
            ("tls", m.secureConnectionStartDate, m.secureConnectionEndDate),
            ("request", m.requestStartDate, m.requestEndDate),
            ("response", m.responseStartDate, m.responseEndDate),
        ]
        var stalled = false
        for (name, start, end) in phases {
            if let d = duration(start, end) {
                parts.append("\(name) \(d)")
            } else if start != nil, end == nil {
                parts.append("\(name) ✗ never completed")
                stalled = true
                break
            }
        }
        if !stalled {
            if hadNoConnectionAttempt() {
                // Never even attempted a connection — the request sat waiting
                // for one. This is the shape a stale/exhausted connection pool
                // would take.
                parts.append("no connection attempt")
            } else if m.requestEndDate != nil, m.responseStartDate == nil {
                parts.append("response ✗ never started")
            }
        }
        if attempts > 1 { parts.append("attempts=\(attempts)") }
        return "[" + parts.joined(separator: ", ") + "]"
    }
}
