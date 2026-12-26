//
//  CalendarEventLoader.swift
//  VikunjaWidgetApp
//
//  Feeds the Scheduled view its events. Owned by `TodayView`; nothing else reads it.
//
//  Three rules:
//
//  1. **Never block the task list.** `store.upcomingTasks()` is synchronous off cached
//     state and renders immediately; events fill in when EventKit answers. A calendar
//     with many accounts can make `events(matching:)` slow, and tasks must not wait
//     on it.
//  2. **Nothing happens while the master switch is off** — no `EKEventStore`, no
//     query, no observer work. See `CalendarPreferences`.
//  3. **The window starts at the start of today.** Past events never appear. Overdue
//     *tasks* still fold into today the way they always have; that is a task rule and
//     this doesn't touch it.
//

import SwiftUI
import Observation
import EventKit
import WidgetKit
#if os(macOS)
import AppKit
#endif

@MainActor
@Observable
final class CalendarEventLoader {
    /// Events grouped by start-of-day, ready for `TaskListView.events`.
    private(set) var eventsByDay: [Date: [DayItem]] = [:]

    /// The `.EKEventStoreChanged` token, parked in a nonisolated box because `deinit`
    /// is not main-actor isolated and so cannot read this class's isolated storage.
    /// Block-based observers are retained by `NotificationCenter` until removed, so
    /// dropping the unregister would leak one per loader.
    private final class ObserverBox: @unchecked Sendable {
        var tokens: [NSObjectProtocol] = []
    }
    private let box = ObserverBox()
    private var isLoading = false
    /// A reload asked for while one was already running. Dropping it would lose a
    /// change that landed mid-query, so the running load goes round once more.
    private var reloadPending = false
    /// Last counts written to the log. The list reloads on every activation and calendar
    /// change, so it logs only when the counts actually move.
    @ObservationIgnored private var lastLoggedStats: EventFetchStats?

    /// Kept alive for the life of the loader **only so `.EKEventStoreChanged` fires**.
    /// EventKit posts that notification from a live store instance; `EventKitSource`
    /// makes a throwaway store per query, so with nothing holding one open the
    /// notification never arrived and the Scheduled list stayed stale until relaunch
    /// (2026-12). Reads still go through `EventKitSource`. Created lazily in `load()`
    /// once the feature is on and readable, so rule 2 holds.
    private var changeWatcher: EKEventStore?

    deinit {
        for token in box.tokens { NotificationCenter.default.removeObserver(token) }
    }

    /// Begin watching for calendar changes. Idempotent.
    ///
    /// In-app this is a plain `NotificationCenter` observer rather than Calvane's
    /// always-running login item: the view is on screen only while Veyrn is in the
    /// foreground, so there is nothing to keep alive.
    func startObserving() {
        guard box.tokens.isEmpty else { return }
        box.tokens.append(NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.load()
                // This is the job Calvane's login item existed to do. Veyrn is an app
                // you leave open (global-hotkey Quick Add), so an in-app observer covers
                // it without adding a background launch item — which Veyrn could not do
                // invisibly anyway, lacking `LSUIElement`. With Veyrn quit, the widget
                // re-reads the calendar on its own 30-minute reload.
                WidgetCenter.shared.reloadTimelines(ofKind: VeyrnCalendarWidgetKind)
            }
        })
        #if os(macOS)
        // On the Mac `scenePhase` stays `.active` the whole time the app runs, so
        // switching back to Veyrn never reached the scene-active reload in `TodayView`.
        // App activation is the Mac's real "came back to the front".
        box.tokens.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in await self.load() }
        })
        #endif
    }

    func load() async {
        #if DEBUG
        if let events = ScreenshotStage.events {
            let sections = DayGrouping.sections(for: events, in: .current)
            eventsByDay = Dictionary(uniqueKeysWithValues: sections.map { ($0.day, $0.items) })
            return
        }
        #endif
        // Both switches: the feature on, *and* the user wanting events in this list.
        // The widget only needs the first.
        guard CalendarPreferences.isEnabled, CalendarPreferences.showsInScheduled else {
            eventsByDay = [:]
            return
        }
        guard EventKitSource.authorization.canRead else {
            eventsByDay = [:]
            return
        }
        guard !isLoading else {
            reloadPending = true
            return
        }
        if changeWatcher == nil {
            let store = EKEventStore()
            // Touch the store so it is attached to the calendar database and posts
            // change notifications.
            _ = store.calendars(for: .event)
            changeWatcher = store
        }
        isLoading = true
        repeat {
            reloadPending = false
            await fetch()
        } while reloadPending
        isLoading = false
    }

    private func fetch() async {
        let options = WidgetOptionsStore.load()
        let selection = CalendarSelectionStore.load()
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let end = calendar.date(byAdding: .day, value: options.effectiveDaysAhead, to: start)
            ?? start.addingTimeInterval(Double(options.effectiveDaysAhead) * 86_400)

        do {
            let source = EventKitSource(includeAllDay: options.showAllDay,
                                        includeDeclined: options.showDeclined)
            let all = try await source.calendars()
            var (events, stats) = try await source.eventsWithStats(
                from: start, to: end, calendarIDs: selection.resolvedIDs(in: all))
            // After the all-day / declined filters, before grouping — same order as the
            // widget, so both surfaces collapse identically.
            if options.collapseDuplicates {
                let before = events.count
                events = EventDeduplication.collapse(events)
                stats.collapsedDuplicates = before - events.count
            }
            if stats != lastLoggedStats {
                lastLoggedStats = stats
                DiagnosticLog.info(stats.logLine(context: "scheduled"))
            }
            // `DayGrouping` already clamps multi-day events to one item per day and
            // applies the total ordering the widget uses — reuse it rather than
            // re-deriving a second, subtly different order for the list.
            let sections = DayGrouping.sections(for: events, in: calendar)
            eventsByDay = Dictionary(uniqueKeysWithValues: sections.map { ($0.day, $0.items) })
        } catch {
            // Calendar data is user content; log the kind of failure, never the content.
            DiagnosticLog.error("calendar events failed: \(VeyrnError.logDescription(for: error))")
            eventsByDay = [:]
        }
    }
}
