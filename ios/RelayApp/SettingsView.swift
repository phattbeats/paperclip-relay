import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore

    @State private var companies: [Company] = []
    @State private var tokenDraft = ""
    @State private var email = ""
    @State private var password = ""
    @State private var working = false
    @State private var keys: [BoardAPIKey] = []
    @State private var message: String?

    var body: some View {
        NavigationView {
            Form {
                Section("Connection") {
                    TextField("Server URL", text: $session.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    if companies.contains(where: { $0.id == session.companyId }) {
                        Picker("Company", selection: companySelection) {
                            ForEach(companies) { Text($0.displayName).tag($0.id) }
                        }
                    } else {
                        LabeledRow(label: "Company", value: session.companyId)
                    }
                    LabeledRow(label: "Board key", value: session.hasBoardToken ? "stored" : "none")
                    LabeledRow(label: "Session", value: session.hasSessionCookie ? "active" : "none")
                    Button("Reload board") {
                        Task { await store.refresh(auth: session.credentials) }
                    }
                }

                Section {
                    SecureField("New board key (pcp_board_…)", text: $tokenDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Replace board key") {
                        session.setBoardToken(tokenDraft)
                        tokenDraft = ""
                        // A different key can see a different slice of the
                        // same company, so what the previous key read is
                        // dropped rather than shown under the new one.
                        store.clearCache()
                        message = "Board key saved to the Keychain"
                    }
                    .disabled(tokenDraft.isEmpty)
                    Button("Sign in (email + password)") {
                        Task { await signIn() }
                    }
                    .disabled(email.isEmpty || password.isEmpty || working)
                    TextField("Email", text: $email)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    SecureField("Password", text: $password)
                    Button("Sign out", role: .destructive) {
                        session.clearCredentials()
                        password = ""
                        store.clearCache()
                        message = "Credentials cleared"
                    }
                } header: {
                    Text("Credentials")
                }

                if !keys.isEmpty {
                    Section {
                        ForEach(keys) { key in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(key.name).font(.subheadline)
                                Text("expires \(Format.absolute(key.expiresAt))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    } header: {
                        Text("Board keys on the server")
                    } footer: {
                        Text("Relay lists company-admin keys for audit only. Creating or revoking keys stays in the web board: a phone should not casually mint credentials or lock another device out.")
                    }
                }

                if let message {
                    Section {
                        Text(message).font(.footnote).foregroundColor(.secondary)
                    }
                }

                Section("About") {
                    LabeledRow(label: "Version", value: Bundle.main.appVersion)
                    LabeledRow(label: "Target", value: "iOS 16.0+")
                }
            }
            .navigationTitle("Settings")
            .relayBannerInset()
            .task {
                await loadCompanies()
                await loadKeys()
            }
        }
        .navigationViewStyle(.stack)
    }

    private var companySelection: Binding<String> {
        Binding(get: { session.companyId }, set: { id in
            guard id != session.companyId else { return }
            session.companyId = id
            // A different company is a different board: the saved copy of the
            // one being left must not paint under the new one.
            store.clearCache()
        })
    }

    private func loadCompanies() async {
        guard session.credentials.isConfigured,
              let rows = try? await BoardService().companies(auth: session.credentials) else { return }
        companies = Company.selectable(in: rows)
    }

    private func loadKeys() async {
        guard session.credentials.isConfigured else { return }
        keys = (try? await BoardService().boardAPIKeys(auth: session.credentials)) ?? []
    }

    private func signIn() async {
        working = true
        defer { working = false }
        do {
            let cookie = try await BoardService().signIn(baseURL: session.baseURL, email: email, password: password)
            session.setSessionCookie(cookie)
            password = ""
            message = "Signed in"
            store.clearCache()
            await store.refresh(auth: session.credentials)
        } catch {
            message = (error as? RelayAPIError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct LabeledRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack {
            Text(label).foregroundColor(.secondary)
            Spacer()
            Text(value)
        }
        .font(.callout)
    }
}

extension Bundle {
    var appVersion: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
