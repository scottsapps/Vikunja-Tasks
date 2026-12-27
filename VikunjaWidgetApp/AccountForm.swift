import SwiftUI

enum AccountServerKind { case cloud, custom }

/// The name, server and token fields, as `Form` sections. Shared by the
/// welcome screen and the account editor so they stay identical.
///
/// Example values are `prompt:`s and the labels are hidden: on macOS a `Form`
/// turns a field's title into a leading label column, which would strand
/// "https://tasks.example.com" out in the margin. See
/// `Text.asPrompt` for why the prompts are styled.
struct AccountFormSections: View {
    @Binding var name: String
    @Binding var serverKind: AccountServerKind
    @Binding var host: String
    @Binding var token: String
    var errorMessage: String?

    @State private var showTokenHelp = false

    var body: some View {
        Section {
            TextField("Account Name", text: $name, prompt: Text("Personal").asPrompt)
                .accountField()
                .onChange(of: name) { _, newValue in
                    if newValue.count > VikunjaConfig.maxAccountNameLength {
                        name = String(newValue.prefix(VikunjaConfig.maxAccountNameLength))
                    }
                }
        } header: {
            Text("Account Name")
        } footer: {
            // Only once the limit is in sight.
            if name.count >= VikunjaConfig.maxAccountNameLength - 8 {
                note("\(name.count)/\(VikunjaConfig.maxAccountNameLength) characters")
            }
        }

        Section {
            Picker("Server", selection: $serverKind) {
                Text("Custom server").tag(AccountServerKind.custom)
                Text("Vikunja Cloud").tag(AccountServerKind.cloud)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: serverKind) { _, kind in
                if kind == .cloud { host = VikunjaConfig.vikunjaCloudHost }
            }

            if serverKind == .custom {
                TextField("Server", text: $host, prompt: Text(verbatim: "https://tasks.example.com").asPrompt)
                    .accountField()
                    #if os(iOS)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
            }
        } header: {
            Text("Server")
        } footer: {
            if serverKind == .custom {
                note("The address you use to open Vikunja in a browser.")
            }
        }

        Section {
            SecureField("API Token", text: $token, prompt: Text(verbatim: "tk_…").asPrompt)
                .accountField()
                #if os(iOS)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                #endif
        } header: {
            Text("API Token")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                note("Vikunja → Profile → Settings → API Tokens")
                note("Recommended: set a long expiration (1 year or more) and grant all permissions.")
                Button("How do I get a token?") { showTokenHelp = true }
                    #if os(macOS)
                    .buttonStyle(.link)
                    #else
                    .buttonStyle(.borderless)
                    #endif
                    .font(.caption)
                    .sheet(isPresented: $showTokenHelp) { HelpSheet(section: "getting-started") }
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).formNote()
    }
}

private extension View {
    func accountField() -> some View {
        labelsHidden()
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension Text {
    /// Example text for an empty field. An unbordered macOS field draws its
    /// prompt dark enough to read as a value already typed; iOS dims it itself,
    /// and dimming it twice makes it unreadable.
    var asPrompt: Text {
        #if os(macOS)
        foregroundStyle(.tertiary)
        #else
        self
        #endif
    }
}

extension View {
    /// A form section's footer. iOS styles footers itself; macOS draws them in
    /// body text unless told otherwise.
    func formNote() -> some View {
        #if os(macOS)
        font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        #else
        self
        #endif
    }
}
