import SwiftUI

/// One of the user's Vikunja saved filters. The filter itself is made and
/// edited in Vikunja; this shows the open tasks it matches.
struct SavedFilterView: View {
    let filter: VikunjaProject
    var store: TaskStore

    @State private var selection = TaskSelection()
    @State private var loadFailed = false

    /// Re-run when a different filter is shown, and after every refresh: a
    /// change made anywhere may have moved tasks in or out of the filter.
    private struct LoadKey: Equatable {
        let filterId: Int
        let refreshedAt: Date?
    }

    var body: some View {
        Group {
            if let tasks = store.tasks(inSavedFilter: filter.id) {
                // Not split into "Starts Later": a filter may be about start
                // dates, and it should show exactly what it says it does.
                TaskListView(tasks: tasks, mode: .byDate, separatesDeferred: false, selection: selection)
            } else if loadFailed {
                ContentUnavailableView(
                    "Couldn't load this filter",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("Check your connection, then refresh.")
                )
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(filter.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .quickAddToolbarItem(store: store)
        .taskListRefreshToolbar(store: store, selection: selection)
        .refreshable { await store.refresh() }
        .task(id: LoadKey(filterId: filter.id, refreshedAt: store.lastRefreshAt)) {
            loadFailed = false
            let loaded = await store.loadSavedFilter(id: filter.id)
            if !Task.isCancelled { loadFailed = !loaded }
        }
        .onChange(of: filter.id) { selection.end() }
    }
}
