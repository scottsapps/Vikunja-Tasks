//
//  EventFetchStats.swift
//  VeyrnCalendar
//
//  Counts from one calendar fetch for DiagnosticLog — enough to answer "why is this
//  declined event still showing?" from a bug report without logging any content.
//

import Foundation

/// Counts from one calendar fetch, for the diagnostic log. **Counts only** — never titles,
/// locations, attendees or calendar names (DiagnosticLog privacy contract).
public struct EventFetchStats: Sendable, Equatable {
    /// Events returned by EventKit, excluding cancelled ones, before any filtering.
    public var total = 0
    public var allDay = 0
    /// Recognised as declined by the current user.
    public var declined = 0
    public var tentative = 0
    /// Has a guest list but no attendee marked as the current user (e.g. sent to a
    /// distribution list) — declined detection can't see these.
    public var noCurrentUserAttendee = 0
    public var droppedAllDay = 0
    public var droppedDeclined = 0
    /// Events folded away by `EventDeduplication.collapse` (0 when the option is off).
    public var collapsedDuplicates = 0

    public init() {}

    /// The single log line both the widget and the Scheduled list write.
    public func logLine(context: String) -> String {
        "calendar fetch (\(context)): total=\(total) allDay=\(allDay) declined=\(declined) "
            + "tentative=\(tentative) noCurrentUserAttendee=\(noCurrentUserAttendee) "
            + "droppedAllDay=\(droppedAllDay) droppedDeclined=\(droppedDeclined) "
            + "collapsedDuplicates=\(collapsedDuplicates)"
    }
}
