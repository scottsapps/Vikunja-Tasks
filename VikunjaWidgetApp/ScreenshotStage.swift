import SwiftUI
#if DEBUG
#if os(macOS)
import AppKit
#endif

/// Puts the app on the screen a store screenshot needs. Inert outside
/// `ScreenshotMode`; every hook elsewhere is one line that calls in here.
///
/// Routes: `lists` (the project list), `scheduled`, `calendar` (Scheduled with
/// events), `quickadd`, `editor`, `select`, `filter`.
enum ScreenshotStage {
    static var page: SidebarItem? {
        guard ScreenshotMode.isActive else { return nil }
        return switch ScreenshotMode.route {
        case "lists": nil
        case "filter": .savedFilter(-2)
        default: .today
        }
    }

    static var events: [AgendaEvent]? {
        guard ScreenshotMode.isActive else { return nil }
        guard ScreenshotMode.route == "calendar" else { return [] }
        let dates = ISO8601DateFormatter()
        return (ScreenshotMode.data["events"] as? [[String: Any]] ?? []).compactMap { raw in
            guard let title = raw["title"] as? String,
                  let start = (raw["start"] as? String).flatMap(dates.date(from:)),
                  let end = (raw["end"] as? String).flatMap(dates.date(from:)),
                  let rgb = raw["color"] as? [Double], rgb.count == 3 else { return nil }
            return AgendaEvent(
                id: title, title: title, location: nil, start: start, end: end,
                isAllDay: raw["all_day"] as? Bool ?? false,
                calendarColor: CodableColor(red: rgb[0], green: rgb[1], blue: rgb[2]), calendarID: title)
        }
    }

    /// Titles of the tasks to open or pick.
    static var taskTitles: [String] {
        ScreenshotMode.argument("Tasks")?.components(separatedBy: "|") ?? []
    }

    /// Subprojects start folded; the pictures show them.
    @MainActor static func unfoldProjects(in store: TaskStore) {
        for parent in Set(store.projects.compactMap(\.parentId)) where parent != 0 && !store.projectExpansion.expanded.contains(parent) {
            store.projectExpansion.toggle(parent)
        }
    }

    #if os(macOS)
    @MainActor private static var backdrop: NSWindow?

    /// The capture is a piece of the screen, so the window sits on a plain
    /// sheet of its own rather than on whatever is open behind it.
    @MainActor static func placeWindow() async {
        guard ScreenshotMode.isActive, let size = ScreenshotMode.argument("Window")?.split(separator: "x").compactMap({ Double($0) }),
              size.count == 2, let screen = NSScreen.main else { return }
        while NSApp.windows.first(where: { $0.canBecomeMain }) == nil { try? await Task.sleep(for: .milliseconds(100)) }
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
        let origin = NSPoint(x: screen.frame.midX - size[0] / 2, y: screen.frame.midY - size[1] / 2)
        let frame = NSRect(origin: origin, size: NSSize(width: size[0], height: size[1]))
        let sheet = NSWindow(contentRect: frame.insetBy(dx: -40, dy: -40), styleMask: .borderless, backing: .buffered, defer: false)
        sheet.backgroundColor = .white
        sheet.isReleasedWhenClosed = false
        backdrop = sheet
        window.setFrame(frame, display: true)
        window.level = .floating
        sheet.level = .floating
        NSApp.activate(ignoringOtherApps: true)
        sheet.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        splitView(in: window.contentView)?.setPosition(230, ofDividerAt: 0)
    }

    @MainActor private static func splitView(in view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        return view as? NSSplitView ?? view.subviews.lazy.compactMap { splitView(in: $0) }.first
    }

    /// An inactive app draws its window greyed. Also puts the cursor after
    /// prefilled text, which AppKit selects.
    @MainActor static func settleWindow() async {
        for _ in 0..<20 where !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .milliseconds(250))
        }
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
        }
    }
    #endif
}

private struct ScreenshotTaskStage: ViewModifier {
    let tasks: [VikunjaTask]
    @Binding var editingTask: VikunjaTask?
    let selection: TaskSelection?

    func body(content: Content) -> some View {
        content.task(id: tasks.count) {
            guard ScreenshotMode.isActive, !tasks.isEmpty else { return }
            let picked = tasks.filter { ScreenshotStage.taskTitles.contains($0.title) }
            switch ScreenshotMode.route {
            case "editor":
                editingTask = picked.first
            case "select":
                selection?.begin()
                selection?.ids = Set(picked.map(\.id))
            default: break
            }
        }
    }
}
#endif

extension View {
    @ViewBuilder
    func screenshotStage(tasks: [VikunjaTask], editingTask: Binding<VikunjaTask?>, selection: TaskSelection?) -> some View {
        #if DEBUG
        modifier(ScreenshotTaskStage(tasks: tasks, editingTask: editingTask, selection: selection))
        #else
        self
        #endif
    }
}
