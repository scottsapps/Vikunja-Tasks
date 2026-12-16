//
//  EventDeduplication.swift
//  VeyrnCalendar
//
//  The "Collapse duplicate events" option: the same meeting on two calendars, or several
//  separate invites with identical text, shows once. Pure — runs after the all-day /
//  declined filters and before `DayGrouping`, in both the widget and the Scheduled list.
//

import Foundation

public enum EventDeduplication {

    /// Two events are duplicates when they share all-day-ness, start, end and title
    /// (trimmed, case- and diacritic-insensitive). Calendar and location are deliberately
    /// **not** part of the key — the copies this exists for live on different calendars,
    /// or are separate invites on the same one.
    struct Key: Hashable {
        let isAllDay: Bool
        let start: Date
        let end: Date
        let title: String

        init(_ event: AgendaEvent) {
            isAllDay = event.isAllDay
            start = event.start
            end = event.end
            title = event.title
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
    }

    /// One event per duplicate group, at the position of the group's first member, so the
    /// output order is otherwise the input order.
    ///
    /// The kept copy is the "best" one: not declined, then not tentative, then one with a
    /// location or video link, then the lowest `id`. That choice also makes its flags the
    /// right merged flags — it is declined only if every copy is, and tentative only if no
    /// copy was accepted. Lowest-`id` as the last tie-break keeps the result stable across
    /// timeline generations, which `fill`'s paging cursor relies on.
    public static func collapse(_ events: [AgendaEvent]) -> [AgendaEvent] {
        var slotForKey: [Key: Int] = [:]
        var kept: [AgendaEvent] = []
        kept.reserveCapacity(events.count)

        for event in events {
            let key = Key(event)
            if let slot = slotForKey[key] {
                if isBetter(event, than: kept[slot]) { kept[slot] = event }
            } else {
                slotForKey[key] = kept.count
                kept.append(event)
            }
        }
        return kept
    }

    /// Strict "should `a` replace `b` as the group's representative".
    static func isBetter(_ a: AgendaEvent, than b: AgendaEvent) -> Bool {
        if a.isDeclined != b.isDeclined { return !a.isDeclined }
        if a.isTentative != b.isTentative { return !a.isTentative }
        let aDetail = a.location != nil || a.isVideoConference
        let bDetail = b.location != nil || b.isVideoConference
        if aDetail != bDetail { return aDetail }
        return a.id < b.id
    }
}
