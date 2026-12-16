//  Vendored from Calvane Widget — AgendaKit/Sources/AgendaKit/UI/AllDayChipView.swift @ c2994b2.
//  Calvane is retired; this copy is canonical. See skill/references/calendar.md.
//
//  AllDayChipView.swift
//  VeyrnCalendar
//
//  The all-day chip (§5.3): a rounded rectangle filled with the calendar color, white bold
//  text, sized to its content — it does NOT stretch to full width.
//
//  Declined invites lose the fill: a calendar-colored outline, secondary struck-through
//  text, dimmed to 0.7 like `EventRowView`. "Maybe" replies keep the fill at 0.8.
//

import SwiftUI

struct AllDayChipView: View {
    let item: DayItem
    let metrics: Metrics

    @Environment(\.agendaTintOnly) private var tintOnly

    private var isDeclined: Bool { item.event.isDeclined }
    /// Declined wins if both are set, matching `EventRowView`.
    private var isTentative: Bool { item.event.isTentative && !isDeclined }

    var body: some View {
        HStack(spacing: 0) {
            label
                .layoutPriority(1)
            Spacer(minLength: 0)
        }
        .opacity(isDeclined ? 0.7 : (isTentative ? 0.8 : 1))
    }

    @ViewBuilder
    private var label: some View {
        let text = Text(item.event.title.isEmpty ? " " : item.event.title)
            .font(metrics.chipFont)
            .strikethrough(isDeclined)
            .lineLimit(1)

        if isDeclined {
            // No fill: an outline in the calendar color (plain `.secondary` when color
            // collapses to tint), so a declined chip can't be mistaken for an accepted one.
            text
                .foregroundStyle(.secondary)
                .padding(metrics.chipPadding)
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.chipCornerRadius, style: .continuous)
                        .strokeBorder(
                            tintOnly
                                ? AnyShapeStyle(.secondary)
                                : AnyShapeStyle(Color(cgColor: item.event.calendarColor.cgColor)),
                            lineWidth: 1.5)
                )
        } else if tintOnly {
            // Outline instead of fill so chips stay distinct when color collapses (§10).
            text
                .foregroundStyle(.primary)
                .padding(metrics.chipPadding)
                .overlay(
                    RoundedRectangle(cornerRadius: metrics.chipCornerRadius, style: .continuous)
                        .strokeBorder(.primary, lineWidth: 1.5)
                )
        } else {
            text
                .foregroundStyle(.white)
                .padding(metrics.chipPadding)
                .background(
                    Color(cgColor: item.event.calendarColor.cgColor),
                    in: RoundedRectangle(cornerRadius: metrics.chipCornerRadius, style: .continuous)
                )
        }
    }
}
