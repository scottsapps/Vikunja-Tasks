//
//  EventDeduplicationTests.swift
//  VeyrnCalendarTests
//
//  The "Collapse duplicate events" option, and the WidgetOptions decode that adding it
//  must not break.
//

import Testing
import Foundation
@testable import Veyrn

private let day = Date(timeIntervalSinceReferenceDate: 819_072_000) // a fixed midnight-ish instant
private let nextDay = day.addingTimeInterval(86_400)
private let ten = day.addingTimeInterval(10 * 3_600)
private let eleven = day.addingTimeInterval(11 * 3_600)

@Suite("EventDeduplication")
struct EventDeduplicationTests {

    @Test("four identical all-day invites on one calendar collapse to one")
    func identicalAllDay() {
        let events = (1...4).map {
            AgendaEvent.fixture(id: "e\($0)", title: "Jury Exercise", start: day, end: nextDay, isAllDay: true)
        }
        let out = EventDeduplication.collapse(events)
        #expect(out.count == 1)
        #expect(out[0].id == "e1")
    }

    @Test("the same timed event on two calendars keeps the non-declined copy")
    func acrossCalendarsPrefersAccepted() {
        let declined = AgendaEvent.fixture(id: "a", title: "Standup", start: ten, end: eleven,
                                           calendarID: "work", isDeclined: true)
        let accepted = AgendaEvent.fixture(id: "b", title: "Standup", start: ten, end: eleven,
                                           calendarID: "home")
        let out = EventDeduplication.collapse([declined, accepted])
        #expect(out.count == 1)
        #expect(out[0].id == "b")
        #expect(out[0].isDeclined == false)
    }

    @Test("accepted beats tentative; detail breaks a tie")
    func tieBreaks() {
        let maybe = AgendaEvent.fixture(id: "a", title: "Sync", start: ten, end: eleven, isTentative: true)
        let plain = AgendaEvent.fixture(id: "b", title: "Sync", start: ten, end: eleven)
        let located = AgendaEvent.fixture(id: "c", title: "Sync", location: "Room 4", start: ten, end: eleven)
        #expect(EventDeduplication.collapse([maybe, plain]).first?.id == "b")
        #expect(EventDeduplication.collapse([plain, located]).first?.id == "c")
    }

    @Test("different start or different title stays separate")
    func distinctKeys() {
        let a = AgendaEvent.fixture(id: "a", title: "Sync", start: ten, end: eleven)
        let laterStart = AgendaEvent.fixture(id: "b", title: "Sync", start: ten.addingTimeInterval(1_800), end: eleven)
        let otherTitle = AgendaEvent.fixture(id: "c", title: "Review", start: ten, end: eleven)
        #expect(EventDeduplication.collapse([a, laterStart]).count == 2)
        #expect(EventDeduplication.collapse([a, otherTitle]).count == 2)
    }

    @Test("all-day and timed with the same title and span stay separate")
    func allDayVersusTimed() {
        let allDay = AgendaEvent.fixture(id: "a", title: "Offsite", start: day, end: nextDay, isAllDay: true)
        let timed = AgendaEvent.fixture(id: "b", title: "Offsite", start: day, end: nextDay)
        #expect(EventDeduplication.collapse([allDay, timed]).count == 2)
    }

    @Test("case, accents and surrounding whitespace don't make a copy distinct")
    func titleNormalisation() {
        let a = AgendaEvent.fixture(id: "a", title: "Café Meeting", start: ten, end: eleven)
        let b = AgendaEvent.fixture(id: "b", title: "  cafe meeting ", start: ten, end: eleven)
        #expect(EventDeduplication.collapse([a, b]).count == 1)
    }

    @Test("a group whose every copy is declined stays declined")
    func allDeclined() {
        let events = ["a", "b"].map {
            AgendaEvent.fixture(id: $0, title: "X", start: ten, end: eleven, isDeclined: true)
        }
        let out = EventDeduplication.collapse(events)
        #expect(out.count == 1)
        #expect(out[0].isDeclined)
    }

    @Test("the kept copy doesn't depend on input order")
    func deterministic() {
        let events = ["d", "b", "c", "a"].map {
            AgendaEvent.fixture(id: $0, title: "X", start: ten, end: eleven)
        }
        let forward = EventDeduplication.collapse(events)
        let backward = EventDeduplication.collapse(events.reversed())
        #expect(forward.map(\.id) == ["a"])
        #expect(backward.map(\.id) == ["a"])
    }

    @Test("non-duplicates keep their input order")
    func preservesOrder() {
        let a = AgendaEvent.fixture(id: "a", title: "One", start: ten, end: eleven)
        let b = AgendaEvent.fixture(id: "b", title: "Two", start: ten, end: eleven)
        let a2 = AgendaEvent.fixture(id: "a2", title: "One", start: ten, end: eleven)
        let c = AgendaEvent.fixture(id: "c", title: "Three", start: ten, end: eleven)
        #expect(EventDeduplication.collapse([a, b, a2, c]).map(\.id) == ["a", "b", "c"])
    }
}

@Suite("WidgetOptions decoding")
struct WidgetOptionsDecodingTests {

    @Test("options saved before collapseDuplicates existed still decode, values intact")
    func legacyBlob() throws {
        let json = #"{"daysAhead":21,"showAllDay":false,"showDeclined":false}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WidgetOptions.self, from: json)
        #expect(decoded.daysAhead == 21)
        #expect(decoded.showAllDay == false)
        #expect(decoded.showDeclined == false)
        #expect(decoded.collapseDuplicates == false)
    }

    @Test("round-trips the new key")
    func roundTrip() throws {
        let options = WidgetOptions(daysAhead: 10, showAllDay: true, showDeclined: false, collapseDuplicates: true)
        let decoded = try JSONDecoder().decode(WidgetOptions.self, from: JSONEncoder().encode(options))
        #expect(decoded == options)
    }

    @Test("defaults to not collapsing")
    func defaultOff() {
        #expect(WidgetOptions.default.collapseDuplicates == false)
    }
}
