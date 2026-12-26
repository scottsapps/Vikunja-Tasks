import SwiftUI

/// The calendar shown under the Start Date chip, in the task editor and in
/// Quick Add's expanded form. A visible Remove button, because the chips' own
/// "Clear" lives in a context menu most people never open.
struct StartDatePicker: View {
    @Binding var date: Date?
    var onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DatePicker(
                "",
                selection: Binding(get: { date ?? Date() }, set: { date = $0 }),
                displayedComponents: .date
            )
            .datePickerStyle(.graphical)

            HStack(alignment: .firstTextBaseline) {
                Text("Until this day, the task waits under Starts Later.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Remove") {
                    date = nil
                    onRemove()
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 4)
    }

    /// What Add → Start Date starts from: tomorrow, or the due day if sooner.
    static func suggested(due: Date?) -> Date {
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date())) ?? Date()
        guard let due else { return tomorrow }
        return min(tomorrow, Calendar.current.startOfDay(for: due))
    }

    /// Never `DayLabel.compact`: that calls a past day "Overdue", and a start
    /// date that has passed only means the task has started.
    static func chipLabel(_ date: Date) -> String {
        let day = Calendar.current.isDateInToday(date) ? DayLabel.today
            : Calendar.current.isDateInTomorrow(date) ? DayLabel.tomorrow
            : date.formatted(.dateTime.month(.abbreviated).day())
        return String(localized: "Starts \(day)", comment: "Chip on a task with a start date, e.g. Starts Aug 28")
    }
}
