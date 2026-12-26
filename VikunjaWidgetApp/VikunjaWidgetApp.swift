import SwiftUI
import UserNotifications
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import UIKit

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BackgroundRefresh.register()
        UIApplication.shared.registerForRemoteNotifications()
        ChangeBeacon.registerForNudges()
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        Task {
            guard await ChangeBeacon.shouldSync(forRemoteNotification: userInfo) else {
                completionHandler(.noData); return
            }
            do {
                // Use `performSync` rather than `store.refresh()` even when the app
                // happens to be foregrounded: a silent push can arrive with the
                // process launched into the background where `TaskStore` state isn't
                // meaningful. The foreground store catches up via the existing
                // `scenePhase → active` → `refreshIfStale(60)`.
                let count = try await BackgroundRefresh.performSync(reason: "nudge", verifyReminders: true)
                DiagnosticLog.info("nudge sync done: \(count) tasks")
                completionHandler(.newData)
            } catch {
                DiagnosticLog.warn("nudge sync failed: \(VeyrnError.logDescription(for: error))")
                completionHandler(.failed)
            }
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        DiagnosticLog.warn("push registration failed: \(VeyrnError.logDescription(for: error))")
        ChangeBeacon.disableForSession(reason: "push registration failed")
    }
}

class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        if let item = connectionOptions.shortcutItem {
            ShortcutRouting.route(item)
        }
    }

    func windowScene(_ windowScene: UIWindowScene,
                     performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        ShortcutRouting.route(shortcutItem)
        completionHandler(true)
    }
}

enum ShortcutRouting {
    static func route(_ item: UIApplicationShortcutItem) {
        let action: ShortcutRouter.ShortcutAction
        switch item.type {
        case "net.angstreich.VikunjaWidgetApp.NewTask": action = .newTask
        case "net.angstreich.VikunjaWidgetApp.Today":   action = .today
        default: return
        }
        ShortcutRouter.shared.pendingAction = action
        // Post so onReceive fires even if onChange misses the transition window
        NotificationCenter.default.post(name: .vikunjaShortcutFired, object: nil)
    }
}
#endif

#if os(macOS)
extension Notification.Name {
    static let veyrnNudgeReceived = Notification.Name("net.angstreich.VikunjaWidgetApp.nudgeReceived")
}

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.registerForRemoteNotifications()
        ChangeBeacon.registerForNudges()
    }

    // On macOS the app is by definition running to receive a push, so
    // `TaskStore` *is* meaningful — hence posting for `AppRoot` to pick up
    // rather than calling `BackgroundRefresh.performSync` (which doesn't
    // exist on macOS anyway).
    func application(_ application: NSApplication,
                     didReceiveRemoteNotification userInfo: [String: Any]) {
        Task {
            guard await ChangeBeacon.shouldSync(forRemoteNotification: userInfo) else { return }
            NotificationCenter.default.post(name: .veyrnNudgeReceived, object: nil)
        }
    }

    func application(_ application: NSApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        DiagnosticLog.warn("push registration failed: \(VeyrnError.logDescription(for: error))")
        ChangeBeacon.disableForSession(reason: "push registration failed")
    }
}
#endif

@main
struct VikunjaWidgetAppEntry: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    #endif
    #if os(macOS)
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) var appDelegate
    #endif
    @State private var store = TaskStore.shared
    #if os(macOS)
    @State private var panelController = QuickAddPanelController()
    #endif

    @Environment(\.scenePhase) private var scenePhase

    init() {
        VeyrnTelemetry.initialize()
        DiagnosticLog.registerCrashHandlers()
        // Before the first line of this session, so the environment block at
        // the top of the file describes the build that's actually running.
        DiagnosticLog.refreshHeader()
        HangWatchdog.start()
        // Version and build on the launch line, not just in the header: the
        // header is re-stamped to the *current* build, so on a log spanning an
        // update it no longer describes the older entries below it (a build-62
        // header sat above entries written by 60 and 61). This makes each
        // session self-identifying.
        let (version, build) = DiagnosticLog.appVersionAndBuild()
        // The foreground/background trigger is logged separately by AppRoot:
        // UIApplication.applicationState read this early in App.init() hasn't
        // settled and reports .active even for a BGTask wake, which is how
        // build 63 logged "app launch (foreground)" one line above
        // "launched into background".
        DiagnosticLog.info("app launch: Veyrn \(version) (\(build)), configured=\(VikunjaConfig.isConfigured), accounts=\(VikunjaConfig.accounts.count)")
        VikunjaConfig.cleanupOrphanedKeychainItemsIfNeeded()
        #if os(macOS)
        VikunjaConfig.registerHotkeyDefaults()
        // Reopen windows and tabs after quitting even when the system's "Close
        // windows when quitting an application" is on, which it is by default.
        // `set`, not `register`: registered defaults rank below the global
        // domain that the system setting writes to.
        UserDefaults.standard.set(true, forKey: "NSQuitAlwaysKeepsWindows")
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            DiagnosticLog.info("app will terminate")
            DiagnosticLog.flushSync()
        }
        #endif
        #if os(iOS)
        WatchSessionProvider.shared.activate()
        #endif
        UNUserNotificationCenter.current().delegate = NotificationResponseHandler.shared
        ReminderScheduler.registerCategory()
    }

    var body: some Scene {
        WindowGroup(id: mainWindowID) {
            AppRoot(store: store)
                #if os(macOS)
                .onAppear {
                    #if DEBUG
                    if ScreenshotMode.isActive { return }
                    #endif
                    panelController.setup(store: store)
                }
                // Without this, every `vikunja://` URL that arrives while Veyrn is
                // already running opens *another* window: macOS treats a URL as an
                // external event, and a `WindowGroup` whose windows claim no events
                // answers by making a new one (four calendar-widget taps, four
                // windows — build 105). `allowing: ["*"]` lets the window already on
                // screen claim the event instead, so the deep link lands there.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 900, height: 600)
        .handlesExternalEvents(matching: ["*"])
        // The stock File → New Window claims ⌘N, which the toolbar's New Task
        // button already owns, so the menu advertised a shortcut that never
        // opened a window. Replace it with New Tab on ⌘T, as in Safari/Finder.
        .commands {
            CommandGroup(replacing: .newItem) {
                NewTabButton(windowID: mainWindowID)
            }
        }
        #endif
        .onChange(of: scenePhase) { _, newPhase in
            DiagnosticLog.info("scenePhase → \(newPhase)")
            // A backgrounded (iOS: suspended) process must not be mistaken for
            // a hung one — see HangWatchdog.pause().
            if newPhase == .active { HangWatchdog.resume() } else { HangWatchdog.pause() }
            if newPhase == .active {
                Task {
                    store.importSharedTasks()
                    await store.drainOutbox()
                    // A task the share extension just created isn't in our list
                    // yet, so "fresh enough" doesn't apply.
                    await store.refreshIfStale(maxAge: ShareInbox.takeServerChanged() ? 0 : 60, reason: "scenePhase")
                }
            }
            #if os(iOS)
            if newPhase == .background {
                BackgroundRefresh.schedule()
            }
            #endif
        }
        #if os(macOS)
        // A real Settings scene, not a sheet: Cmd-, and a proper window with
        // the tabbed layout every native Mac app's Settings uses (see
        // `SettingsView.macBody`) — the toolbar gear button and the
        // `calendar-settings` deep link both open this via `openSettings()`
        // rather than the `showSettings` sheet flag iOS/iPadOS still use.
        Settings {
            SettingsView(store: store, onSave: { Task { await store.refresh(reason: "settings") } })
        }
        #endif
    }
}

/// The main `WindowGroup`'s id — macOS's New Tab opens it when no window is
/// open to tab onto.
private let mainWindowID = "main"

#if os(macOS)
/// File → New Tab (⌘T). With a Veyrn window in front, asks AppKit for a new
/// tab in it, the same path as the tab bar's "+" button. With no window
/// open there is nothing to tab onto, so it opens a fresh window instead.
private struct NewTabButton: View {
    let windowID: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Tab") {
            let tabbed = NSApp.keyWindow != nil
                && NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
            if !tabbed { openWindow(id: windowID) }
        }
        .keyboardShortcut("t", modifiers: .command)
    }
}
#endif
