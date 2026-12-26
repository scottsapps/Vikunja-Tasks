import SwiftUI

/// How much of what's being edited carries a label.
enum LabelCoverage {
    case none, some, all

    var icon: String {
        switch self {
        case .none: return "circle"
        case .some: return "minus.circle.fill"
        case .all:  return "checkmark.circle.fill"
        }
    }
}

/// One label in a picker: check, colour dot, title. Every label picker uses
/// this row so they stay identical.
struct LabelPickerRow: View {
    var label: VikunjaLabel
    var coverage: LabelCoverage
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: coverage.icon)
                    .foregroundStyle(coverage == .none ? Color.secondary : Color.accentColor)
                Circle()
                    .fill(Color(vikunjaHex: label.hexColor) ?? Color.accentColor)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text(label.title).foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(coverage == .all ? .isSelected : [])
    }
}

/// The label rows plus the empty state, for use inside a sheet's stack.
struct LabelPickerList: View {
    /// Passed in, not read from the environment: Quick Add's floating panel on
    /// the Mac is hosted outside the app's view tree.
    var store: TaskStore
    var coverage: (VikunjaLabel) -> LabelCoverage
    var onTap: (VikunjaLabel) -> Void

    var body: some View {
        List {
            ForEach(store.labels.sorted { $0.title.localizedCompare($1.title) == .orderedAscending }) { label in
                LabelPickerRow(label: label, coverage: coverage(label)) { onTap(label) }
            }
            if store.labels.isEmpty {
                Text("No labels yet").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Labels")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

extension View {
    /// A `NavigationStack { List }` in a macOS sheet has no intrinsic height to
    /// speak of: the sheet collapses to its title and buttons and shows no rows
    /// at all. Every label picker sheet needs this. iOS sizes sheets itself.
    func labelPickerSheetSize() -> some View {
        #if os(macOS)
        frame(minWidth: 320, idealWidth: 360, minHeight: 380, idealHeight: 440)
        #else
        self
        #endif
    }
}

/// Picks labels for one task: the task editor and Quick Add.
struct LabelPickerSheet: View {
    var store: TaskStore
    @Binding var selection: Set<Int>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LabelPickerList(
                store: store,
                coverage: { selection.contains($0.id) ? .all : .none },
                onTap: { selection.formSymmetricDifference([$0.id]) }
            )
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .labelPickerSheetSize()
    }
}
