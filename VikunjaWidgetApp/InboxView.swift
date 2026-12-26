import SwiftUI

struct InboxView: View {
    var store: TaskStore
    @State private var selection = TaskSelection()

    var body: some View {
        TaskListView(
            tasks: store.inboxTasks(),
            mode: .noGrouping,
            selection: selection
        )
        .navigationTitle("Inbox")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .quickAddToolbarItem(store: store)
        .taskListRefreshToolbar(store: store, selection: selection)
        .refreshable {
            await store.refresh()
        }
        .overlay {
            if store.isLoading && store.inboxTasks().isEmpty {
                ProgressView()
            }
        }
    }
}
