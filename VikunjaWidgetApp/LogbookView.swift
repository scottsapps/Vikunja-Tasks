import SwiftUI

struct LogbookView: View {
    var store: TaskStore
    @State private var showDeleted = false

    var body: some View {
        TaskListView(
            tasks: store.doneTasks,
            mode: .byCompletionDate
        )
        .navigationTitle("Logbook")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if VikunjaAPI.supportsTrash {
                ToolbarItem(placement: .primaryAction) {
                    Button { showDeleted = true } label: {
                        Label("Recently Deleted", systemImage: "trash")
                    }
                    .help("Recently Deleted")
                }
            }
        }
        .sheet(isPresented: $showDeleted) { RecentlyDeletedSheet(store: store) }
        .task {
            await store.refreshLogbook()
        }
        .refreshable {
            await store.refreshLogbook()
        }
    }
}
