import SwiftUI
import WidgetKit

struct SettingsView: View {
    var store: TaskStore
    var onSave: (() -> Void)? = nil

    @State private var accounts: [VeyrnAccount] = []
    @State private var showBugReport = false
    @State private var showHelp = false

    // Onboarding-only state — shown inline when there are no accounts yet,
    // matching the pre-multi-account first-run flow (no navigating two
    // levels deep just to type a token).
    @State private var name = ""
    @State private var serverKind: AccountServerKind = .custom
    @State private var host = ""
    @State private var token = ""
    @State private var errorMessage: String?
    /// The new account is saved and its first refresh is running. Without this
    /// a second tap on Get Started reported its own account as a duplicate.
    @State private var isConnecting = false

    #if os(iOS)
    // macOS's configured settings is a real `Settings` scene, not a sheet —
    // there's no "Done" button to dismiss (see `macBody`).
    @Environment(\.dismiss) private var dismiss
    #endif
    @AppStorage("vikunja_font_size_offset") private var fontSizeOffset: Int = 0
    @AppStorage(TaskSortPreferences.fieldKey) private var sortField: TaskSortField = .alphabetical
    @AppStorage(TaskSortPreferences.projectTieBreakKey) private var projectTieBreak: ProjectTieBreak = .alphabetical
    @AppStorage(TaskSortPreferences.undatedKey) private var undatedPlacement: UndatedPlacement = .bottom
    @AppStorage(TaskSortPreferences.projectOrderKey) private var projectOrder: ProjectOrder = .server
    @AppStorage("vikunja_telemetry_opt_in") private var telemetryOptIn: Bool = true
    @AppStorage(VikunjaConfig.autoReminderModeKey) private var autoReminderMode: VikunjaConfig.AutoReminderMode = .off
    @AppStorage(VikunjaConfig.autoReminderMinutesKey) private var autoReminderMinutes: Int = VikunjaConfig.autoReminderDefaultMinutes

    #if os(iOS)
    // iPhone only: iPad and Mac keep the root list in a permanent sidebar, so
    // there is no opening page to pick (`LaunchPreferences.isSupported`).
    @AppStorage(LaunchPreferences.pageKey) private var launchPage: LaunchPage = .main
    @AppStorage(LaunchPreferences.projectKey) private var launchProjectKey: String = SidebarItem.inbox.storageKey
    #endif

    #if os(macOS)
    @State private var hotkeyKeyCode: UInt32 = VikunjaConfig.quickAddKeyCode
    @State private var hotkeyModifiers: UInt32 = VikunjaConfig.quickAddModifiers
    #endif

    private var isOnboarding: Bool { accounts.isEmpty }

    /// `.onAppear` can re-fire within one presentation; signal the open once.
    @State private var didSignalFormOpen = false

    var body: some View {
        // Two genuinely different screens. Onboarding stays a single inline form —
        // there is no account yet, so a list of categories would be a menu of things
        // you cannot do, and the pre-multi-account flow deliberately never made you
        // navigate two levels deep just to type a token. Everything after that is
        // organised by platform: iOS/iPadOS keeps a grouped list (still a sheet,
        // still a "Done" button — that's how Settings looks there), while macOS uses
        // its own window with the tabbed layout every native Mac app's Settings uses
        // (see `macBody`).
        if isOnboarding {
            onboardingBody
        } else {
            configuredBody
        }
    }

    // MARK: - Onboarding (no accounts yet)

    private var onboardingBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(macOS)
            // A header-only section collapses into the next one in a macOS form.
            welcomeTitle
                .padding(.horizontal, 30)
                .padding(.top, 20)
                .frame(maxWidth: 600, alignment: .leading)
                .frame(maxWidth: .infinity)
            #endif
            onboardingForm
                #if os(macOS)
                .frame(maxWidth: 600)
                .frame(maxWidth: .infinity)
                #endif

            // Outside the form, so it stays in reach above the keyboard.
            Divider()
            HStack(spacing: 10) {
                Spacer()
                if isConnecting {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").foregroundStyle(.secondary)
                }
                Button("Get Started") { getStarted() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSaveOnboarding || isConnecting)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .onAppear {
            reload()
            if !didSignalFormOpen {
                didSignalFormOpen = true
                VeyrnTelemetry.signInFormOpened(context: "firstRun")
            }
        }
        .sheet(isPresented: $showBugReport) { BugReportSheet() }
        .sheet(isPresented: $showHelp) { HelpSheet() }
    }

    private var welcomeTitle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Welcome to Veyrn")
                .font(.title2)
                .fontWeight(.semibold)
                .foregroundStyle(Color.primary)
            Text("Connect to your Vikunja instance.")
                .font(.body)
                .foregroundStyle(Color.secondary)
        }
        .textCase(nil)
    }

    private var onboardingForm: some View {
        Form {
            #if os(iOS)
            Section {
                EmptyView()
            } header: {
                welcomeTitle
            }
            #endif

            AccountFormSections(name: $name, serverKind: $serverKind, host: $host, token: $token,
                                errorMessage: errorMessage)
                .disabled(isConnecting)

            demoSection
                .disabled(isConnecting)
                .opacity(isConnecting ? 0.4 : 1)

            // Kept in both layouts, so someone who cannot sign in still has a
            // way to report why.
            helpSection
        }
        .formStyle(.grouped)
    }

    // MARK: - Configured settings

    private var configuredBody: some View {
        #if os(macOS)
        macBody
        #else
        iosBody
        #endif
    }

    #if os(iOS)
    // MARK: iOS/iPadOS: grouped list, organised into panes

    private var iosBody: some View {
        NavigationStack {
            List {
                Section("Account") {
                    NavigationLink {
                        AccountsPane(store: store, onChange: onSave)
                    } label: {
                        settingsRow("Accounts", systemImage: "person.crop.circle",
                                    detail: VikunjaConfig.activeAccount.map { Text(verbatim: $0.name) })
                    }
                }

                Section("Tasks") {
                    if LaunchPreferences.isSupported {
                        NavigationLink {
                            pane("Opening Page") { openingPageSection }
                        } label: {
                            settingsRow("Opening Page", systemImage: "arrow.forward.square",
                                        detail: Text(launchPage.title))
                        }
                    }

                    NavigationLink {
                        pane("Project & Task Order") { projectAndTaskOrderSection }
                    } label: {
                        settingsRow("Project & Task Order", systemImage: "arrow.up.arrow.down")
                    }

                    NavigationLink {
                        pane("Automatic Reminders") { autoReminderSection }
                    } label: {
                        settingsRow("Automatic Reminders", systemImage: "bell",
                                    detail: Text(autoReminderSummary))
                    }

                    NavigationLink {
                        CalendarSettingsView()
                            .navigationTitle("Calendar")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        settingsRow("Calendar", systemImage: "calendar",
                                    detail: Text(CalendarSettingsSummary.current))
                    }
                }

                Section("Appearance") {
                    NavigationLink {
                        pane("Task Font Size") { fontSizeSection }
                    } label: {
                        settingsRow("Task Font Size", systemImage: "textformat.size",
                                    detail: Text(fontSizeLabel))
                    }
                }

                Section("Privacy") {
                    // One switch. A pane of its own would be more taps for less.
                    Toggle(isOn: $telemetryOptIn) {
                        Label("Share anonymous usage analytics", systemImage: "chart.bar")
                    }
                    .onChange(of: telemetryOptIn) { _, v in
                        UserDefaults.standard.set(v, forKey: "vikunja_telemetry_opt_in")
                    VeyrnTelemetry.setOptIn(v)
                    }
                }

                Section {
                    // Pushed directly, not through `pane(_:)` — a WKWebView
                    // collapses to zero height inside a form row.
                    NavigationLink {
                        HelpView()
                    } label: {
                        settingsRow("Help", systemImage: "questionmark.circle")
                    }

                    // A plain row, not a pane: this already is the report-a-bug
                    // screen's one meaningful action, so tapping it goes straight
                    // to the sheet instead of a landing page in between.
                    Button {
                        showBugReport = true
                    } label: {
                        Label("Report a Bug", systemImage: "ladybug")
                    }
                } header: {
                    Text("Help")
                } footer: {
                    Text("Sends a report to \(BugReportMail.supportAddress). You choose whether to attach the diagnostic log, and you can read it first.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    // "Done", not "Cancel": every setting here applies immediately
                    // (@AppStorage, accounts save in their own editor), so there is
                    // nothing to cancel.
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .onAppear { reload() }
        .sheet(isPresented: $showBugReport) {
            BugReportSheet()
        }
    }

    /// Every detail pane is the same shape: a titled form of the same sections
    /// the Mac's Settings tabs show.
    private func pane<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Form {
            content()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// A root row: icon, name, and the current value on the trailing edge so the list
    /// answers "what is this set to?" without opening anything.
    ///
    /// `detail` is a `Text` rather than a `String` so each caller decides whether its
    /// value is translatable (`Text("Small")`) or user data that must not be
    /// (`Text(verbatim: accountName)`).
    private func settingsRow(
        _ title: LocalizedStringKey,
        systemImage: String,
        detail: Text? = nil
    ) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer(minLength: 8)
            detail?
                .foregroundStyle(.secondary)
        }
        // The whole row is the target, not just the words in it.
        .contentShape(Rectangle())
    }

    // MARK: - Opening page (iOS)

    @ViewBuilder
    private var openingPageSection: some View {
        Section {
            // All four choices visible and tappable at once — a `.menu` picker
            // hid them behind a second tap, which was the whole complaint.
            Picker("Opening Page", selection: $launchPage) {
                ForEach(LaunchPage.allCases) { page in
                    Text(page.title).tag(page)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } footer: {
            Text("Where Veyrn goes when you open it, every time. Main is the list of Inbox, Scheduled, Logbook and your projects; Last Used leaves you where you were.")
        }

        if launchPage == .project {
            Section {
                // A flat menu, deliberately — a disclosure chevron is
                // meaningless in a `.menu` Picker, and every project must stay
                // selectable (this is how someone picks their opening page).
                // Nested projects are just indented by leading spaces so the
                // hierarchy stays legible; the tree is walked fully expanded so
                // none is hidden. Unlike the four fixed pages above, a project
                // list can run long, so it keeps the menu style.
                Picker("Project", selection: $launchProjectKey) {
                    Text("Inbox").tag(SidebarItem.inbox.storageKey)
                    ForEach(store.projectTree(expanded: Set(store.visibleProjects(order: projectOrder).map(\.id)), order: projectOrder)) { row in
                        Text(String(repeating: "   ", count: min(row.depth, 3)) + row.project.title)
                            .tag(SidebarItem.project(row.project.id).storageKey)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }
    #endif

    #if os(macOS)
    // MARK: macOS: a tabbed window, like every other Mac app's Settings

    private var macBody: some View {
        TabView {
            // Analytics lives here too (3.5) — macOS has no separate Privacy
            // tab, one switch doesn't earn a whole one, and Accounts is the
            // closest thing this window has to a "General" tab.
            AccountsPane(store: store, onChange: onSave)
                .tabItem { Label("Accounts", systemImage: "person.crop.circle") }

            // Task Order + Appearance share a tab; Calendar does not (3.5) —
            // its calendar chooser can run to a dozen rows once access is
            // granted, and that used to visually push Task Order out of the
            // same tab. `.formStyle(.grouped)` is what actually gives this
            // the boxed-section look every native Mac Settings window has —
            // a bare `Form` renders almost flush with the window edge.
            Form {
                projectAndTaskOrderSection
                fontSizeSection
                quickAddSection
                autoReminderSection
            }
            .formStyle(.grouped)
            .tabItem { Label("Tasks", systemImage: "checklist") }

            CalendarSettingsView()
            .tabItem { Label("Calendar", systemImage: "calendar") }

            // The hosted Help page, same WebView as iOS's pushed "Help" row.
            HelpView()
                .tabItem { Label("Help", systemImage: "questionmark.circle") }

            // The tab *is* the report-a-bug screen — no launcher button in
            // between, since clicking the tab is already the one step.
            BugReportBody()
                .tabItem { Label("Support", systemImage: "ladybug") }
        }
        // No padding on the `TabView` itself — that would also pad the tab
        // bar inward, away from the window edge, which no native Mac
        // Settings window does. `.formStyle(.grouped)` gives the Form tabs
        // their own inset, and a WKWebView fills the Help tab on its own.
        .frame(width: 520, height: 480)
        .onAppear { reload() }
    }
    #endif

    // MARK: - Automatic reminders

    private var autoReminderSection: some View {
        Section {
            Picker("Remind me about dated tasks", selection: $autoReminderMode) {
                Text("Off").tag(VikunjaConfig.AutoReminderMode.off)
                Text("At the due time").tag(VikunjaConfig.AutoReminderMode.atDueTime)
                Text("On the due day at…").tag(VikunjaConfig.AutoReminderMode.fixedTime)
            }
            if autoReminderMode == .fixedTime {
                DatePicker("Reminder time", selection: autoReminderTime, displayedComponents: .hourAndMinute)
            }
        } header: {
            // On iOS the page is already titled this.
            #if os(macOS)
            Text("Automatic Reminders")
            #endif
        } footer: {
            Text("New tasks you add with a due date get a reminder automatically. Typing a time with @, like “@3pm”, sets that task’s reminder instead. Only applies to tasks created in Veyrn on this device.").formNote()
        }
    }

    /// `autoReminderMinutes` (minutes after midnight) as a `Date` today, for
    /// the hour-and-minute picker.
    private var autoReminderTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(bySettingHour: autoReminderMinutes / 60, minute: autoReminderMinutes % 60,
                                      second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                autoReminderMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
            }
        )
    }

    private var autoReminderSummary: LocalizedStringKey {
        switch autoReminderMode {
        case .off:        return "Off"
        case .atDueTime:  return "At due time"
        case .fixedTime:
            let time = (Calendar.current.date(bySettingHour: autoReminderMinutes / 60,
                                              minute: autoReminderMinutes % 60, second: 0, of: Date()) ?? Date())
                .formatted(date: .omitted, time: .shortened)
            return "\(time)"
        }
    }

    // MARK: - Appearance

    private var fontSizeSection: some View {
        Section {
            Picker("Font Size", selection: $fontSizeOffset) {
                Text("Small").tag(-1)
                Text("Medium").tag(0)
                Text("Large").tag(2)
                Text("Extra Large").tag(4)
            }
            .pickerStyle(.segmented)
        } header: {
            // On iOS the page is already titled this.
            #if os(macOS)
            Text("Task Font Size")
            #endif
        } footer: {
            Text("Applies to task titles in every list.").formNote()
        }
    }

    private var fontSizeLabel: LocalizedStringKey {
        switch fontSizeOffset {
        case ..<0:  return "Small"
        case 0:     return "Medium"
        case 1...2: return "Large"
        default:    return "Extra Large"
        }
    }

    #if os(macOS)
    private var quickAddSection: some View {
        Section {
            HotkeyRecorderView(keyCode: $hotkeyKeyCode, modifiers: $hotkeyModifiers)
                .onChange(of: hotkeyKeyCode) { _, _ in saveHotkey() }
                .onChange(of: hotkeyModifiers) { _, _ in saveHotkey() }
        } header: {
            Text("Quick Add Shortcut")
        } footer: {
            Text("Click to record a new global shortcut (default: ⌃Space)").formNote()
        }
    }
    #endif

    // MARK: - Help

    private var helpSection: some View {
        Section {
            // Stuck on where to get the API token? This is the one piece of
            // Help content onboarding actually needs.
            Button {
                showHelp = true
            } label: {
                Label("Help", systemImage: "questionmark.circle")
            }

            Button {
                showBugReport = true
            } label: {
                Label("Report a Bug", systemImage: "ladybug")
            }
        } header: {
            Text("Help")
        } footer: {
            // Interpolated, not written out: a fork that changes
            // `BugReportMail.supportAddress` would otherwise still show this
            // project's address to its own users.
            Text("Sends a report to \(BugReportMail.supportAddress). You choose whether to attach the diagnostic log, and you can read it first.").formNote()
        }
    }

    // MARK: - Project & task order

    @ViewBuilder
    private var projectAndTaskOrderSection: some View {
        projectOrderSection
        taskOrderSection
    }

    private var projectOrderSection: some View {
        Section {
            Picker("Order projects by", selection: $projectOrder) {
                ForEach(ProjectOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Project Order")
        } footer: {
            Text("Server Order matches the order shown on the Vikunja web app and other Vikunja clients. Alphabetical always sorts projects by title.").formNote()
        }
    }

    private var taskOrderSection: some View {
        Section {
            Picker("Sort tasks by", selection: $sortField) {
                ForEach(TaskSortField.allCases) { field in
                    Text(field.title).tag(field)
                }
            }
            .pickerStyle(.segmented)

            if sortField == .project {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Within each project", selection: $projectTieBreak) {
                        ForEach(ProjectTieBreak.allCases) { tieBreak in
                            Text(tieBreak.title).tag(tieBreak)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("Projects run in alphabetical order; this orders the tasks inside each one.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Picker("Tasks with no date", selection: $undatedPlacement) {
                ForEach(UndatedPlacement.allCases) { placement in
                    Text(placement.title).tag(placement)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Task Order")
        } footer: {
            Text(orderExplanation).formNote()
        }
    }

    private var orderExplanation: String {
        let within: String
        switch sortField {
        case .alphabetical: within = "by title"
        case .priority:     within = "highest priority first, then by title"
        case .project:      within = "by project, then "
            + (projectTieBreak == .priority ? "by priority" : "by title")
        }
        let undated = undatedPlacement == .top ? "above" : "below"
        return "Scheduled and project lists stay grouped by day, with each day ordered \(within). "
            + "Tasks with no due date sit \(undated) the dated ones. The Inbox uses the same order without the day grouping."
    }

    // MARK: - Helpers

    private var canSaveOnboarding: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !host.trimmingCharacters(in: .whitespaces).isEmpty &&
        !token.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: - Demo mode

    private var demoSection: some View {
        Section {
            Button {
                startDemo()
            } label: {
                Label("Try the Demo", systemImage: "play.circle")
            }
        } header: {
            Text("No server yet?")
        } footer: {
            Text("Explore Veyrn with sample tasks. They stay on this device, and you can delete the demo in Settings at any time.").formNote()
        }
    }

    private func startDemo() {
        let account = VeyrnAccount(
            id: UUID(),
            name: String(localized: "Demo", comment: "Name of the demo-mode account"),
            host: DemoServer.host
        )
        DemoServer.reset()
        errorMessage = nil
        // Before the account exists: nothing the demo itself does is counted.
        VeyrnTelemetry.signal("Demo.started")
        guard (try? VikunjaConfig.addAccount(account, token: DemoServer.token)) != nil else { return }
        WidgetCenter.shared.reloadAllTimelines()
        Task {
            await store.switchAccount(to: account.id, reason: .newAccount)
            reload()
            onSave?()
        }
    }

    private func getStarted() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = VikunjaConfig.normalizedHost(host)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)

        let account = VeyrnAccount(id: UUID(), name: trimmedName, host: trimmedHost)
        errorMessage = nil
        do {
            try VikunjaConfig.addAccount(account, token: trimmedToken)
        } catch VikunjaConfig.AccountError.duplicateName {
            errorMessage = "An account is already named \"\(trimmedName)\"."
            VeyrnTelemetry.signInFormError(reason: "duplicateName")
            return
        } catch {
            return
        }

        VeyrnTelemetry.signal("SignedIn", parameters: [
            "serverKind": serverKind == .cloud ? "cloud" : "custom",
        ])

        host = trimmedHost
        isConnecting = true
        WidgetCenter.shared.reloadAllTimelines()
        Task {
            await store.switchAccount(to: account.id, reason: .newAccount)
            isConnecting = false
            reload()
            onSave?()
        }
    }

    private func reload() {
        accounts = VikunjaConfig.accounts
        #if os(iOS)
        // A chosen project can disappear underneath the setting — deleted, or
        // the choice was made on another account. Without this the menu picker
        // renders blank on a tag it can't find.
        if case .project(let id) = SidebarItem(storageKey: launchProjectKey),
           !store.projects.isEmpty,
           !store.projects.contains(where: { $0.id == id }) {
            launchProjectKey = SidebarItem.inbox.storageKey
        }
        #endif
    }

    #if os(macOS)
    private func saveHotkey() {
        VikunjaConfig.quickAddKeyCode = hotkeyKeyCode
        VikunjaConfig.quickAddModifiers = hotkeyModifiers
        NotificationCenter.default.post(name: .vikunjaHotkeyChanged, object: nil)
    }
    #endif
}
