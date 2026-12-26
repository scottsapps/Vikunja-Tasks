import SwiftUI

struct WatchRootView: View {
    @Bindable var store: WatchStore
    @State private var openScheduled = false
    #if DEBUG
    @State private var openInbox = ScreenshotMode.route == "inbox"
    #endif

    var body: some View {
        NavigationStack {
            List {
                NavigationLink {
                    ScheduledListView(store: store)
                } label: {
                    Label("Scheduled", systemImage: "calendar")
                }
                NavigationLink {
                    InboxListView(store: store)
                } label: {
                    Label("Inbox", systemImage: "tray")
                }
            }
            .navigationTitle("Veyrn")
            .navigationDestination(isPresented: $openScheduled) {
                ScheduledListView(store: store)
            }
            #if DEBUG
            .navigationDestination(isPresented: $openInbox) { InboxListView(store: store) }
            #endif
        }
        .onOpenURL { url in
            if url.host == "scheduled" { openScheduled = true }
        }
        .task {
            store.loadFromCache()
            await store.refresh()
            #if DEBUG
            if ScreenshotMode.isActive {
                openScheduled = ["scheduled", "add"].contains(ScreenshotMode.route)
                try? await Task.sleep(for: .seconds(3))
                ScreenshotMode.markReady()
            }
            #endif
        }
    }
}

#if DEBUG
extension View {
    /// App Store screenshots: moves the list past the Refresh button so the
    /// picture shows tasks. Does nothing unless `ScreenshotMode` is active.
    func screenshotScroll(to id: Int?) -> some View {
        ScrollViewReader { proxy in
            task(id: id) {
                guard ScreenshotMode.isActive, let id else { return }
                try? await Task.sleep(for: .seconds(1.5))
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }
}
#endif
