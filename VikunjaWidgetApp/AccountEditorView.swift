import SwiftUI

/// Create or edit a single account. Saving in create mode adds the account
/// and immediately switches to it; saving in edit mode on the active account
/// re-syncs the mirror and refreshes (or, if the host changed, runs the full
/// switch path — a different host is a different dataset).
struct AccountEditorView: View {
    enum Mode {
        case create
        case edit(VeyrnAccount)
    }

    var mode: Mode
    var store: TaskStore
    var onComplete: () -> Void

    @State private var name = ""
    @State private var serverKind: AccountServerKind = .custom
    @State private var host = ""
    @State private var token = ""
    @State private var errorMessage: String?
    @State private var showDeleteConfirm = false

    @Environment(\.dismiss) private var dismiss

    private var isEditMode: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var editingAccount: VeyrnAccount? {
        if case .edit(let account) = mode { return account }
        return nil
    }

    /// `.onAppear` can re-fire within one presentation; signal the open once.
    @State private var didSignalFormOpen = false

    var body: some View {
        NavigationStack {
            fields
            .navigationTitle(isEditMode ? "Edit Account" : "Add Account")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear {
                loadInitial()
                if !isEditMode, !didSignalFormOpen {
                    didSignalFormOpen = true
                    VeyrnTelemetry.signInFormOpened(context: "addAccount")
                }
            }
            .confirmationDialog(
                "Delete \"\(editingAccount?.name ?? "")\"?",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) { deleteAccount() }
                Button("Cancel", role: .cancel) {}
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    // MARK: - Fields

    private var fields: some View {
        Form {
            AccountFormSections(name: $name, serverKind: $serverKind, host: $host, token: $token,
                                errorMessage: errorMessage)

            if isEditMode {
                Section {
                    Button("Delete Account", role: .destructive) {
                        showDeleteConfirm = true
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty &&
        !host.trimmingCharacters(in: .whitespaces).isEmpty &&
        !token.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func loadInitial() {
        guard let account = editingAccount else { return }
        name = account.name
        host = account.host
        token = VikunjaConfig.token(for: account.id)
        serverKind = account.host == VikunjaConfig.vikunjaCloudHost ? .cloud : .custom
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        errorMessage = nil

        if let original = editingAccount {
            let updated = VeyrnAccount(id: original.id, name: trimmedName, host: trimmedHost)
            do {
                try VikunjaConfig.updateAccount(updated, token: trimmedToken)
            } catch VikunjaConfig.AccountError.duplicateName {
                errorMessage = "An account is already named \"\(trimmedName)\"."
                return
            } catch {
                return
            }

            let isActive = VikunjaConfig.activeAccountId == original.id
            let hostChanged = original.host != trimmedHost
            Task {
                if isActive {
                    if hostChanged {
                        await store.switchAccount(to: original.id, reason: .hostEdited)
                    } else {
                        await store.refresh()
                    }
                }
                onComplete()
            }
            dismiss()
        } else {
            let account = VeyrnAccount(id: UUID(), name: trimmedName, host: trimmedHost)
            do {
                try VikunjaConfig.addAccount(account, token: trimmedToken)
            } catch VikunjaConfig.AccountError.limitReached {
                errorMessage = "Maximum of 5 accounts."
                VeyrnTelemetry.signInFormError(reason: "limitReached")
                return
            } catch VikunjaConfig.AccountError.duplicateName {
                errorMessage = "An account is already named \"\(trimmedName)\"."
                VeyrnTelemetry.signInFormError(reason: "duplicateName")
                return
            } catch {
                return
            }

            VeyrnTelemetry.signal("SignedIn", parameters: [
                "serverKind": serverKind == .cloud ? "cloud" : "custom",
            ])

            Task {
                await store.switchAccount(to: account.id, reason: .newAccount)
                onComplete()
            }
            dismiss()
        }
    }

    private func deleteAccount() {
        guard let account = editingAccount else { return }
        let wasActive = VikunjaConfig.activeAccountId == account.id
        VikunjaConfig.deleteAccount(id: account.id)
        Task {
            if wasActive {
                await store.handleAccountDeleted()
            }
            onComplete()
        }
        dismiss()
    }
}
