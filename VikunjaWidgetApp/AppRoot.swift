import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Offline indicator

private struct OfflinePill: View {
    let isOnline: Bool
    let pendingCount: Int
    /// The network says we're online but the last refresh timed out — show it
    /// here rather than as an alert; the cached list is still valid.
    var isReconnecting: Bool = false
    /// A refresh is in flight and what's on screen predates it enough to be
    /// worth labelling, rather than silently swapping under the user.
    var isUpdating: Bool = false
    /// Invoked when the pill is tapped in the `.pending` state — the only
    /// state that is interactive. Every other state renders exactly as before.
    var onTapPending: () -> Void = {}

    #if os(macOS)
    /// Whether *we* currently own a pushed cursor. `NSCursor` keeps a global
    /// stack, so every push needs exactly one matching pop — see `.onHover`.
    @SwiftUI.State private var didPushCursor = false
    #endif

    private enum State {
        case offline, reconnecting, pending, updating
    }

    // Pending outranks updating: a queued write the user should know about
    // beats a routine fetch.
    private var state: State? {
        if !isOnline { return .offline }
        if isReconnecting { return .reconnecting }
        if pendingCount > 0 { return .pending }
        if isUpdating { return .updating }
        return nil
    }

    var body: some View {
        if let state {
            if state == .pending {
                Button(action: onTapPending) {
                    capsule(state, interactive: true)
                }
                .buttonStyle(.plain)
                // A bare capsule is dead in the middle — hit-test the whole
                // stroked shape (app.md).
                .contentShape(Capsule())
                .accessibilityLabel("\(pendingCount) pending changes. Tap to review.")
                #if os(macOS)
                .help("Review pending changes")
                // `NSCursor` is a global stack, so an unmatched push leaks the
                // pointing hand over the whole window. Two hazards here: rapid
                // movement can deliver repeated same-value hovers, and SwiftUI
                // does not reliably send `onHover(false)` when a view is
                // *removed* — which is this pill's entire job the moment the
                // queue drains, usually with the cursor still on it. So track
                // ownership and pop on disappear too.
                .onHover { inside in
                    guard inside != didPushCursor else { return }
                    didPushCursor = inside
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear {
                    if didPushCursor {
                        NSCursor.pop()
                        didPushCursor = false
                    }
                }
                #endif
            } else {
                capsule(state, interactive: false)
            }
        }
    }

    /// The capsule itself. `interactive` only grows the vertical padding into a
    /// usable tap target — the non-`.pending` states must look exactly as they
    /// did in 3.2.1, so they stay at 4.
    @ViewBuilder
    private func capsule(_ state: State, interactive: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon(state))
                .font(.system(size: 11, weight: .semibold))
            Text(title(state))
                .font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, interactive ? 6 : 4)
        .background(tint(state).opacity(0.18))
        .foregroundStyle(tint(state))
        .clipShape(Capsule())
    }

    private func icon(_ state: State) -> String {
        switch state {
        case .offline: return "wifi.slash"
        case .reconnecting: return "arrow.triangle.2.circlepath"
        case .pending: return "arrow.up.circle"
        case .updating: return "arrow.clockwise"
        }
    }

    private func title(_ state: State) -> String {
        switch state {
        case .offline: return "Offline"
        case .reconnecting: return "Reconnecting…"
        case .pending: return "\(pendingCount) pending"
        case .updating: return "Updating…"
        }
    }

    private func tint(_ state: State) -> Color {
        switch state {
        case .offline, .reconnecting, .updating: return .secondary
        case .pending: return .orange
        }
    }
}

// MARK: - Sidebar selection

enum SidebarItem: Hashable {
    case inbox
    case today
    case logbook
    case project(Int)
    /// A Vikunja saved filter, by the (negative) id the server lists it under.
    case savedFilter(Int)

    /// Stable string form for persistence: `@SceneStorage` window/tab
    /// restoration on macOS, the launch-page settings in UserDefaults on iOS.
    /// The associated project id rules out a plain `RawRepresentable`
    /// conformance. Don't change these strings — saved values depend on them.
    var storageKey: String {
        switch self {
        case .inbox: return "inbox"
        case .today: return "today"
        case .logbook: return "logbook"
        case .project(let id): return "project:\(id)"
        case .savedFilter(let id): return "filter:\(id)"
        }
    }

    init?(storageKey: String) {
        switch storageKey {
        case "inbox": self = .inbox
        case "today": self = .today
        case "logbook": self = .logbook
        default:
            if storageKey.hasPrefix("project:"), let id = Int(storageKey.dropFirst("project:".count)) {
                self = .project(id)
            } else if storageKey.hasPrefix("filter:"), let id = Int(storageKey.dropFirst("filter:".count)) {
                self = .savedFilter(id)
            } else {
                return nil
            }
        }
    }
}

// MARK: - Root view

struct AppRoot: View {
    var store: TaskStore
    @State private var selection: SidebarItem? = .today
    #if os(macOS)
    // Per-window (so per-tab) record of the sidebar selection. macOS restores
    // it along with the window, which the app entry's init always asks for.
    @SceneStorage("sidebarSelection") private var savedSelection = "today"
    #endif
    // iOS/iPadOS only: macOS opens the real `Settings` scene instead (see
    // `openSettings` below).
    @State private var showSettings = false
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var showQuickAdd = false
    @State private var showBulkImport = false
    @State private var showPendingChanges = false
    @State private var searchText = ""
    @State private var showNewProject = false
    @State private var newProjectTitle = ""
    @State private var projectToDelete: VikunjaProject?

    // Drives iPhone NavigationStack
    @State private var navPath: [SidebarItem] = []

    @AppStorage("vikunja_font_size_offset") private var fontSizeOffset: Int = 0
    @AppStorage(TaskSortPreferences.projectOrderKey) private var projectOrder: ProjectOrder = .server
    @Environment(\.horizontalSizeClass) private var sizeClass
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    init(store: TaskStore) {
        self.store = store
        #if os(iOS)
        // Seeded here rather than in `.task`/`.onAppear` so the chosen page is
        // the first thing drawn — no visible jump from the root list. Both
        // slots are set because the size class isn't known this early; the
        // layout in use reads one of them. On anything but an iPhone
        // `destination` is nil, i.e. exactly the defaults these had before.
        let destination = LaunchPreferences.destination
        _navPath = State(initialValue: destination.map { [$0] } ?? [])
        // The split layout (a large iPhone in landscape) always shows the root
        // list in its sidebar, so "Main" leaves the detail pane on its
        // long-standing default instead of an empty placeholder.
        _selection = State(initialValue: destination ?? .today)
        #endif
        #if DEBUG
        if ScreenshotMode.isActive {
            _navPath = State(initialValue: ScreenshotStage.page.map { [$0] } ?? [])
            _selection = State(initialValue: ScreenshotStage.page ?? .today)
        }
        #endif
    }

    var body: some View {
        Group {
            if !VikunjaConfig.isConfigured {
                SettingsView(store: store, onSave: { Task { await store.refresh(reason: "settings") } })
            } else if sizeClass == .compact {
                compactLayout   // iPhone: NavigationStack
            } else {
                regularLayout   // iPad / Mac: NavigationSplitView
            }
        }
        .environment(\.fontSizeOffset, fontSizeOffset)
        #if os(iOS)
        .onAppear {
            if let action = ShortcutRouter.shared.pendingAction {
                ShortcutRouter.shared.pendingAction = nil
                consumeShortcut(action)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .vikunjaShortcutFired)) { _ in
            if let action = ShortcutRouter.shared.pendingAction {
                ShortcutRouter.shared.pendingAction = nil
                consumeShortcut(action)
            }
        }
        #endif
        #if os(macOS)
        .onAppear {
            if let restored = SidebarItem(storageKey: savedSelection), restored != selection {
                selection = restored
            }
        }
        .onChange(of: selection) { _, item in
            savedSelection = (item ?? .today).storageKey
        }
        .onReceive(NotificationCenter.default.publisher(for: .veyrnNudgeReceived)) { _ in
            // Nobody asked for this refresh, so nothing about it should ever
            // raise a dialog — 502/503/504 route into the pill instead.
            Task {
                await store.refresh(background: true, reason: "nudge")
                // The list from that refresh may still be behind the change the
                // nudge signalled; confirm each armed reminder task-by-task.
                await ReminderScheduler.verifyPending(reason: "nudge")
            }
        }
        #endif
        .task {
            // The launch page may name a project this account no longer has
            // (deleted, or the choice was made on another account) — the
            // cached project list is already loaded, so catch it before the
            // "Project not found" placeholder shows.
            if !store.projects.isEmpty { pruneVanishedProject(from: store.projects) }
            #if DEBUG
            if ScreenshotMode.isActive {
                #if os(macOS)
                await ScreenshotStage.placeWindow()
                if let page = ScreenshotStage.page { selection = page }
                #endif
                await store.refresh(reason: "screenshot")
                ScreenshotStage.unfoldProjects(in: store)
                if ScreenshotMode.route == "quickadd" { showQuickAdd = true }
                try? await Task.sleep(for: .seconds(2))
                #if os(macOS)
                await ScreenshotStage.settleWindow()
                #endif
                try? await Task.sleep(for: .seconds(1))
                ScreenshotMode.markReady()
                return
            }
            #endif
            _ = await ReminderScheduler.requestPermission()
            guard VikunjaConfig.isConfigured else { return }
            #if os(iOS)
            // A BGTask wake launches the whole app into the background, where
            // this refresh duplicates the one BackgroundRefresh is already
            // doing — and then gets frozen mid-flight when iOS re-suspends us,
            // "completing" half an hour later against stale state. Let the
            // background task own that path; the foreground refresh happens on
            // the scenePhase → active transition.
            if UIApplication.shared.applicationState == .background {
                DiagnosticLog.info("launch context: background — launch refresh skipped")
                return
            }
            DiagnosticLog.info("launch context: foreground")
            #endif
            await store.refreshWithRetry()
            store.startPolling()
        }
        .onDisappear { store.stopPolling() }
        .onOpenURL { handleDeepLink($0) }
        .onChange(of: store.projects) { _, projects in
            pruneVanishedProject(from: projects)
        }
        .onChange(of: store.savedFilters) { pruneVanishedProject(from: store.projects) }
        #if os(iOS)
        .onChange(of: scenePhase) { _, phase in
            // The opening page is applied on the way *out*, not on the way
            // back: the app is then already on it when it reappears, and
            // anything that arrives with the return — a deep link, a Quick
            // Action, a tapped reminder — runs afterwards and wins, instead of
            // racing a reset that could stomp it.
            if phase == .background { applyOpeningPage() }
        }
        // Last used is whatever is on screen, however it got there — a tap, a
        // Quick Action or a deep link. Each layout records only its own state
        // so the idle one can't overwrite it, and neither records while
        // backgrounding, where `applyOpeningPage()` would otherwise file the
        // opening page itself as the page the user was last on.
        .onChange(of: navPath) { _, path in
            guard scenePhase == .active, sizeClass == .compact else { return }
            LaunchPreferences.recordLastUsed(path.last)
        }
        .onChange(of: selection) { _, item in
            guard scenePhase == .active, sizeClass != .compact else { return }
            LaunchPreferences.recordLastUsed(item)
        }
        #endif
        .alert("Error", isPresented: Binding(
            get: { store.error != nil },
            set: { if !$0 { store.error = nil } }
        )) {
            Button("OK", role: .cancel) { store.error = nil }
        } message: {
            Text(store.error ?? "")
        }
        .alert(Text(verbatim: store.advisory?.title ?? ""), isPresented: Binding(
            get: { store.advisory != nil },
            set: { if !$0 { store.advisory = nil } }
        )) {
            Button("OK", role: .cancel) { store.advisory = nil }
        } message: {
            Text(verbatim: store.advisory?.message ?? "")
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(store: store, onSave: { Task { await store.refresh(reason: "settings") } })
        }
        .sheet(isPresented: $showQuickAdd) {
            QuickAddSheet(store: store, defaultProjectId: currentProjectId)
        }
        .sheet(isPresented: $showBulkImport) {
            BulkImportSheet(store: store)
        }
        .sheet(isPresented: $showPendingChanges) {
            PendingChangesSheet(store: store)
        }
        .environment(store)
    }

    #if os(iOS)
    /// The offline/pending indicator, as a real view pinned above the bottom
    /// edge rather than a `ToolbarItem(placement: .status)`.
    ///
    /// Two things went wrong with the toolbar version, both confirmed on an
    /// iPhone 17 Pro simulator (iOS 26) against a token that could read but
    /// not write:
    ///
    /// 1. **The label never rendered.** `.status` lands in the bottom bar on
    ///    iOS, where the item is collapsed to an icon-only circular button and
    ///    the "N pending" text is dropped entirely. All the user ever saw was a
    ///    small orange arrow, alone at the bottom of the screen — reported in
    ///    the wild as "the tiny pink up-arrow doesn't seem to do anything."
    /// 2. **A toolbar belongs to one screen.** Attached to `compactLayout`'s
    ///    root list, it disappeared the moment you pushed into Scheduled, the
    ///    Inbox or a project — which is where tasks actually get added, so the
    ///    indicator was absent exactly when it was needed.
    ///
    /// As a `safeAreaInset` on the shared container it keeps its text, stays
    /// put across every push, and reaches **iPad** too — `regularLayout`'s
    /// toolbar is inside `#if os(macOS)`, so iPad had no indicator at all.
    /// macOS keeps `.status`, where the capsule renders correctly.
    ///
    /// Renders nothing (and so insets nothing) when there's no state to show,
    /// and stays out of onboarding, where there's no account to be pending on.
    ///
    /// **Applied inside the navigation content, at `.top`** — via
    /// `.pendingStatusBanner()` on the root list and on the pushed
    /// destination, not once on the outer container. Both outer edges are
    /// occupied by iOS 26's floating chrome and the pill lands on top of it:
    /// at `.bottom` it sat over the `.searchable` field (which every pushed
    /// list has and the root list doesn't, so no fixed offset clears it
    /// everywhere), and at `.top` on the container it sat over the floating
    /// navigation bar title. Inset from *within* the navigation content it
    /// lands in the gap between the nav bar and the list, clear of both.
    ///
    /// That means **three** attachment sites — the iPhone root list, the
    /// iPhone pushed destination, and the iPad detail pane — because a
    /// `NavigationStack`'s root and its destinations are separate view trees
    /// with no shared ancestor inside the navigation chrome. Search for
    /// `pendingStatusBar` and keep them in step: a screen that loses the
    /// modifier silently loses the indicator, which is the whole bug.
    @ViewBuilder
    private var pendingStatusBar: some View {
        if VikunjaConfig.isConfigured {
            OfflinePill(
                isOnline: store.canReachServer,
                pendingCount: store.pendingChangeCount,
                isReconnecting: store.transientRefreshFailure,
                isUpdating: store.isShowingStaleData,
                onTapPending: { showPendingChanges = true }
            )
            .padding(.top, 4)
            .padding(.bottom, 6)
        }
    }

    #endif

    // MARK: - iPhone layout (NavigationStack)

    private var compactLayout: some View {
        NavigationStack(path: $navPath) {
            List {
                Section {
                    NavigationLink(value: SidebarItem.inbox) {
                        Label("Inbox", systemImage: "tray.fill")
                    }
                    .badge(store.activeCount(store.inboxTasks()))

                    NavigationLink(value: SidebarItem.today) {
                        Label("Scheduled", systemImage: "star.fill")
                    }
                    .badge(todayCount)

                    NavigationLink(value: SidebarItem.logbook) {
                        Label("Logbook", systemImage: "archivebox.fill")
                    }
                }

                Section {
                    ForEach(store.projectTree(expanded: store.projectExpansion.expanded, order: projectOrder)) { row in
                        let project = row.project
                        // The chevron is a sibling of the NavigationLink, not
                        // inside its label: a Button nested in a NavigationLink
                        // never fires on iOS — the whole row navigates instead.
                        HStack(spacing: 11) {
                            NavigationLink(value: SidebarItem.project(project.id)) {
                                HStack(spacing: 11) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(Color(vikunjaHex: project.hexColor) ?? Color.accentColor)
                                        .imageScale(.large)
                                        .frame(width: 26)
                                    Text(project.title)
                                }
                            }
                            if row.hasChildren {
                                Spacer()
                                projectExpandChevron(for: row)
                            }
                        }
                        .padding(.leading, CGFloat(min(row.depth, 3)) * 16)
                        .badge(projectBadgeCount(for: row))
                        // Backup route to the chevron: long-press the row.
                        .contextMenu {
                            if row.hasChildren {
                                Button {
                                    store.projectExpansion.toggle(project.id)
                                } label: {
                                    Label(row.expanded ? "Collapse Subprojects" : "Expand Subprojects",
                                          systemImage: row.expanded ? "chevron.up" : "chevron.down")
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                projectToDelete = project
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Projects")
                        Spacer()
                        Button { showNewProject = true } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                        }
                    }
                }

                if !store.savedFilters.isEmpty {
                    Section("Filters") {
                        ForEach(store.savedFilters) { filter in
                            NavigationLink(value: SidebarItem.savedFilter(filter.id)) {
                                Label(filter.title, systemImage: "line.3.horizontal.decrease.circle")
                            }
                        }
                    }
                }
            }
            #if os(iOS)
            .listStyle(.insetGrouped)
            // Site 1 of 3 — see `pendingStatusBar`.
            .safeAreaInset(edge: .top, spacing: 0) { pendingStatusBar }
            #endif
            .navigationTitle("Veyrn")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationDestination(for: SidebarItem.self) { item in
                Group {
                    if !searchText.isEmpty {
                        TaskListView(tasks: searchResults(for: item), mode: item == .logbook ? .byCompletionDate : .byDate, separatesDeferred: false)
                            .navigationTitle("Search Results")
                    } else {
                        destinationView(for: item)
                    }
                }
                #if os(iOS)
                // Site 2 of 3 — the pushed screens, which is where Quick Add
                // actually lives and where the indicator used to vanish.
                .safeAreaInset(edge: .top, spacing: 0) { pendingStatusBar }
                #endif
                .searchable(text: $searchText, prompt: "Search tasks")
                .task(id: searchText) {
                    if item == .logbook { store.updateLogbookSearch(searchText) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showQuickAdd = true } label: {
                        Image(systemName: "square.and.pencil")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showBulkImport = true } label: {
                        Image(systemName: "arrow.down.doc")
                    }
                }
                ToolbarItem(placement: .navigation) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gear")
                    }
                }
                // No `.status` pill here — it lives in `pendingStatusBar` on
                // the shared container so it survives a push and keeps its
                // label. See that property for why.
            }
            .overlay {
                if store.isLoading && store.undoneTasks.isEmpty {
                    ProgressView()
                }
            }
            .alert("New Project", isPresented: $showNewProject) {
                TextField("Project name", text: $newProjectTitle)
                Button("Create") {
                    let title = newProjectTitle.trimmingCharacters(in: .whitespaces)
                    if !title.isEmpty { Task { await store.createProject(title: title) } }
                    newProjectTitle = ""
                }
                Button("Cancel", role: .cancel) { newProjectTitle = "" }
            }
            .confirmationDialog(
                "Delete \"\(projectToDelete?.title ?? "")\"?",
                isPresented: Binding(get: { projectToDelete != nil }, set: { if !$0 { projectToDelete = nil } }),
                titleVisibility: .visible
            ) {
                if let project = projectToDelete {
                    Button("Delete Project and All Tasks", role: .destructive) {
                        Task { await store.deleteProject(id: project.id) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                DeleteProjectMessage(project: projectToDelete, store: store)
            }
        }
    }

    // MARK: - iPad / Mac layout (NavigationSplitView)

    private var regularLayout: some View {
        NavigationSplitView {
            Sidebar(selection: $selection, store: store, onSettings: { showSettings = true })
        } detail: {
            Group {
                if !searchText.isEmpty {
                    TaskListView(tasks: searchResults(for: selection), mode: selection == .logbook ? .byCompletionDate : .byDate, separatesDeferred: false)
                        .navigationTitle("Search Results")
                } else {
                    destinationView(for: selection)
                }
            }
            #if os(iOS)
            // Site 3 of 3 — iPad's detail pane. `regularLayout`'s `.toolbar`
            // below is macOS-only, so before this iPad had no indicator at all.
            .safeAreaInset(edge: .top, spacing: 0) { pendingStatusBar }
            #endif
            .searchable(text: $searchText, prompt: "Search tasks")
            // Keyed on selection too (unlike the iPhone destination, which is
            // pushed fresh per item) — the split-view detail is one long-lived
            // Group, so switching sidebar items alone wouldn't otherwise
            // re-evaluate this against the new selection.
            .task(id: "\(String(describing: selection))|\(searchText)") {
                if selection == .logbook { store.updateLogbookSearch(searchText) }
            }
        }
        #if os(macOS)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { openSettings() } label: {
                    Label("Settings", systemImage: "gear")
                }
                .help("Settings")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showQuickAdd = true } label: {
                    Label("New Task", systemImage: "square.and.pencil")
                }
                .keyboardShortcut("n", modifiers: .command)
                .help("New Task (⌘N)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { showBulkImport = true } label: {
                    Label("Bulk Import", systemImage: "arrow.down.doc")
                }
                .help("Bulk Import Tasks")
            }
            ToolbarItem(placement: .status) {
                OfflinePill(isOnline: store.canReachServer, pendingCount: store.pendingChangeCount, isReconnecting: store.transientRefreshFailure, isUpdating: store.isShowingStaleData, onTapPending: { showPendingChanges = true })
            }
        }
        #endif
    }

    // MARK: - Destination view (shared)

    @ViewBuilder
    private func destinationView(for item: SidebarItem?) -> some View {
        switch item {
        case .inbox:
            InboxView(store: store)
        case .today:
            TodayView(store: store)
        case .logbook:
            LogbookView(store: store)
        case .project(let id):
            if let project = store.projects.first(where: { $0.id == id }) {
                ProjectView(project: project, store: store)
            } else {
                ContentUnavailableView("Project not found", systemImage: "questionmark.circle")
            }
        case .savedFilter(let id):
            if let filter = store.savedFilters.first(where: { $0.id == id }) {
                SavedFilterView(filter: filter, store: store)
            } else {
                ContentUnavailableView("Filter not found", systemImage: "questionmark.circle")
            }
        case nil:
            ContentUnavailableView("Select a list", systemImage: "sidebar.left")
        }
    }

    // MARK: - Helpers

    /// The project currently on screen, if the user is inside one — a task
    /// started from the toolbar (or ⌘N) then begins in that project instead of
    /// the Inbox. The Mac's global quick-add panel is deliberately not part of
    /// this: it fires from other apps, where there is no view to inherit from.
    private var currentProjectId: Int? {
        let item: SidebarItem? = sizeClass == .compact ? navPath.last : selection
        if case .project(let id) = item { return id }
        return nil
    }

    // MARK: - Nested project rows (iPhone list)

    /// Expand/collapse control for a project row, called only when
    /// `row.hasChildren`. Sits at the row's trailing edge, as a sibling of
    /// the `NavigationLink` rather than inside its label — a `Button` nested
    /// in a `NavigationLink`'s label never fires on iOS, the whole row
    /// navigates instead. A leading chevron would also have reserved space
    /// in front of every parent's own folder icon, making it look indented
    /// relative to sibling leaf projects at the same depth. Real `Button`
    /// turning rather than popping. The hit area is 44 pt wide and as tall
    /// as the row allows: it sits flush against the NavigationLink's own
    /// disclosure arrow, and the old 16 pt target was routinely missed on
    /// small iPhones (taps opened the project instead). Glyph size unchanged.
    private func projectExpandChevron(for row: TaskStore.ProjectTreeRow) -> some View {
        Button {
            store.projectExpansion.toggle(row.project.id)
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(row.expanded ? 90 : 0))
                .animation(.easeInOut(duration: 0.2), value: row.expanded)
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.expanded ? Text("Collapse \(row.project.title)") : Text("Expand \(row.project.title)"))
    }

    /// Collapsed parent → own + every descendant's task count, so collapsing
    /// hides no work; expanded → its own count only, children showing theirs.
    private func projectBadgeCount(for row: TaskStore.ProjectTreeRow) -> Int {
        if row.hasChildren && !row.expanded {
            return store.rolledUpTaskCount(for: row.project)
        }
        return store.activeCount(store.tasks(for: row.project))
    }

    #if os(iOS)
    /// Returns the app to the user's chosen opening page. Runs every time the
    /// app leaves the foreground, so the setting isn't a launch-only curiosity
    /// — "Last Used" is the option for staying put. A no-op on iPad and for
    /// "Last Used", where the destination is already what's on screen.
    private func applyOpeningPage() {
        // Not just belt-and-braces: without this an iPad would have its
        // selection reset to Scheduled on every trip through the background.
        guard LaunchPreferences.isSupported else { return }
        let destination = LaunchPreferences.destination
        let path = destination.map { [$0] } ?? []
        if navPath != path { navPath = path }
        if selection != (destination ?? .today) { selection = destination ?? .today }
    }
    #endif

    /// Drops a selection pointing at a project that isn't in `projects`.
    private func pruneVanishedProject(from projects: [VikunjaProject]) {
        if case .project(let id) = selection, !projects.contains(where: { $0.id == id }) {
            selection = .inbox
        }
        if let last = navPath.last, case .project(let id) = last,
           !projects.contains(where: { $0.id == id }) {
            navPath = Array(navPath.dropLast())
        }
        // `savedFilters` is set in the same pass as `projects`.
        if case .savedFilter(let id) = selection, !store.savedFilters.contains(where: { $0.id == id }) {
            selection = .inbox
        }
        if let last = navPath.last, case .savedFilter(let id) = last,
           !store.savedFilters.contains(where: { $0.id == id }) {
            navPath = Array(navPath.dropLast())
        }
    }

    private var todayCount: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return store.upcomingTasks().filter {
            guard let d = $0.effectiveDueDate else { return false }
            return cal.startOfDay(for: d) <= today
        }.count
    }

    private func searchResults(for item: SidebarItem?) -> [VikunjaTask] {
        // On v2 servers, a Logbook search is answered server-side against the
        // entire completion history (see `TaskStore.updateLogbookSearch`) —
        // prefer that over filtering only what's already paged in locally.
        if item == .logbook, let serverResults = store.logbookSearchResults {
            return serverResults
        }
        let q = searchText.lowercased()
        let pool = item == .logbook ? store.doneTasks : store.undoneTasks
        return pool.filter {
            $0.title.lowercased().contains(q) ||
            ($0.description ?? "").lowercased().contains(q) ||
            ($0.labels ?? []).contains { $0.title.lowercased().contains(q) }
        }
    }

    #if os(iOS)
    private func consumeShortcut(_ action: ShortcutRouter.ShortcutAction) {
        switch action {
        case .newTask:
            showQuickAdd = true
        case .today:
            if sizeClass == .compact { navPath = [.today] }
            else { selection = .today }
        }
    }
    #endif

    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "vikunja" else { return }

        // Calendar widget taps. iOS reaches Calendar.app directly via
        // `OpenCalendarIntent` and never gets here; macOS has no `calshow:` handler, so
        // the hop through the app is unavoidable there. Calvane could make that hop
        // invisible because it set `LSUIElement`; Veyrn is a normal windowed app, so its
        // window comes forward on the way. See `VeyrnCalendar/UI/DeepLink.swift`.
        if url.host == "calendar",
           let stamp = url.pathComponents.dropFirst().first.flatMap(Int.init) {
            #if os(macOS)
            // `calshow:` is unclaimed on macOS — opening it raises LaunchServices'
            // "no application set to open the URL" panel, which is what a widget tap
            // did through build 104. `CalendarLauncher` scripts Calendar instead.
            CalendarLauncher.open(day: Date(timeIntervalSinceReferenceDate: TimeInterval(stamp)))
            #else
            // Only reached on iOS 17, where the widget has no `OpenURLIntent` to open
            // Calendar itself. On 18+ the tap never comes through the app at all.
            UIApplication.shared.open(calendarLaunchURL(stamp: stamp))
            #endif
            return
        }

        if url.host == "calendar-settings" {
            #if os(macOS)
            openSettings()
            #else
            showSettings = true
            #endif
            return
        }

        guard url.host == "task",
              let idStr = url.pathComponents.dropFirst().first,
              let taskId = Int(idStr),
              let task = store.undoneTasks.first(where: { $0.id == taskId })
        else { return }

        let dest = SidebarItem.project(task.projectId)
        if sizeClass == .compact {
            navPath = [dest]
        } else {
            selection = dest
        }
    }
}
