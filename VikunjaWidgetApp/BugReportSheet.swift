import SwiftUI

/// The actual report-a-bug actions: explanation, log size, and the three
/// actions. Shared by `BugReportSheet` (iOS's and onboarding's modal) and the
/// macOS Settings "Support" tab, which shows this directly — no launcher
/// button in between — since a tab is already one click from Settings' root.
///
/// Logging is always on and local-only — nothing is transmitted until the
/// user taps one of the two Send buttons, and View Log exists so the privacy
/// claim below is checkable, not just asserted.
struct BugReportBody: View {
    var onSent: () -> Void = {}

    @State private var showLogViewer = false

    // Loaded once, off the main thread. As a computed property this re-read
    // every log file from disk on every SwiftUI body pass.
    @State private var logByteCount: Int?

    var body: some View {
        Form {
            Section {
                #if os(macOS)
                LabeledContent {
                    Button("View Log") { showLogViewer = true }
                } label: {
                    Text("Diagnostic Log")
                    logSize
                }
                #else
                Button {
                    showLogViewer = true
                } label: {
                    HStack {
                        Label("View Log", systemImage: "doc.text")
                        Spacer(minLength: 8)
                        // `.secondary` would be a pale version of the button's tint.
                        logSize.foregroundStyle(Color.secondary)
                    }
                }
                #endif
            } footer: {
                Text("The log records what Veyrn did — app launches, sync results, errors. It never includes your server address, your API token, or anything about your tasks: no titles, projects, labels, or dates.").formNote()
            }

            Section {
                #if os(macOS)
                HStack {
                    Spacer()
                    Button("Send Without Log") { send(attachLog: false) }
                    Button("Send With Log") { send(attachLog: true) }
                        .buttonStyle(.borderedProminent)
                }
                #else
                Button { send(attachLog: true) } label: {
                    Label("Send With Log", systemImage: "paperclip")
                }
                Button { send(attachLog: false) } label: {
                    Label("Send Without Log", systemImage: "envelope")
                }
                #endif
            } footer: {
                Text("Sends a report to \(BugReportMail.supportAddress).").formNote()
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showLogViewer) {
            LogViewerView()
        }
        .task {
            logByteCount = await Task.detached(priority: .utility) {
                DiagnosticLog.bundledByteCount()
            }.value
        }
    }

    @ViewBuilder
    private var logSize: some View {
        if let logByteCount {
            if logByteCount == 0 {
                Text("Log is empty.")
            } else {
                Text(Int64(logByteCount), format: .byteCount(style: .file))
            }
        }
    }

    private func send(attachLog: Bool) {
        BugReportMail.present(attachLog: attachLog) { onSent() }
    }
}

/// The iOS (and onboarding) entry point: `BugReportBody` wrapped in navigation
/// chrome with a Cancel action, presented as a sheet. macOS's Settings
/// "Support" tab shows `BugReportBody` directly instead — see that type's
/// doc comment.
struct BugReportSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                BugReportBody(onSent: { dismiss() })

                #if os(macOS)
                // macOS has no swipe-to-dismiss, and .cancellationAction
                // placement in a bare sheet's toolbar is easy to miss — give
                // it a visible footer button here instead.
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal)
                .padding(.vertical, 16)
                #endif
            }
            .navigationTitle("Report a Bug")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #endif
    }
}
