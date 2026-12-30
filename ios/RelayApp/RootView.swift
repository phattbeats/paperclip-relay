import SwiftUI
import Combine
import UIKit

/// The rebuilt application shell.
///
/// The product is organized around the operator's loop—triage, read, decide,
/// advance—not around the board's endpoint groups. Decide is the default;
/// Board is the paged browse/search surface; Ops keeps the existing company
/// console available without competing with issue reading.
struct RootView: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var splashVisible = true

    var body: some View {
        ZStack {
            Group {
                if session.credentials.isReady {
                    // Rebuilt per company, so every open pane reloads when
                    // the company is switched in Settings.
                    ReaderShell()
                        .id(session.companyId)
                } else if session.credentials.isConfigured {
                    CompanyLookupView()
                } else {
                    SetupView()
                }
            }

            if splashVisible {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()
                    .overlay {
                        PaperclipSplashView()
                            .padding(.bottom, 60)
                    }
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        // Keyed on the company rather than run once at launch: a sign-in
        // finishes after launch, and the board has to load then too.
        .task(id: session.credentials.isReady ? session.companyId : "") {
            guard session.credentials.isReady else { return }
            // Paint from the saved copy first: a cold launch on a bad
            // connection should open readable, not on a spinner.
            store.hydrate(auth: session.credentials)
            await store.refresh(auth: session.credentials)
        }
        .task { await handOffFromSplash() }
        .onChange(of: scenePhase) { phase in
            guard phase == .active, session.credentials.isReady else { return }
            Task { await store.refresh(auth: session.credentials) }
        }
    }

    private func handOffFromSplash() async {
        try? await Task.sleep(nanoseconds: 900_000_000)
        guard !Task.isCancelled else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            splashVisible = false
        }
    }
}

/// Signed in, but the company is not known yet.
///
/// Every board route carries the company ID. With a blank one the server
/// answers "API route not found" for each pane, so nothing that reads the
/// board is shown until the ID is in hand.
struct CompanyLookupView: View {
    @EnvironmentObject private var session: SessionStore

    @State private var attempt = 0
    @State private var choices: [Company] = []
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            if !choices.isEmpty {
                Text("Choose a company")
                    .font(.headline)
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(choices) { company in
                            Button { session.companyId = company.id } label: {
                                Text(company.displayName)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                Button("Sign out", role: .destructive) { session.clearCredentials() }
            } else if let error {
                Text("Could not find your company")
                    .font(.headline)
                Text(error)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try again") { attempt += 1 }
                Button("Sign out", role: .destructive) { session.clearCredentials() }
            } else {
                ProgressView("Finding your company")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .relayPageBackground()
        .task(id: attempt) { await lookUp() }
    }

    private func lookUp() async {
        error = nil
        do {
            let companies = try await BoardService().companies(auth: session.credentials)
            let open = Company.selectable(in: companies)
            if open.isEmpty {
                error = "This account does not belong to an active company on this board."
            } else if open.count == 1 {
                session.companyId = open[0].id
            } else {
                choices = open
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = (error as? RelayAPIError)?.errorDescription ?? error.localizedDescription
        }
    }
}

struct ReaderShell: View {
    @EnvironmentObject private var store: RelayStore

    @State private var selection = "decide"
    @State private var decidePath: [String] = []
    @State private var boardPath: [String] = []

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack(path: $decidePath) {
                DecisionQueueView()
                    .navigationDestination(for: String.self) { issueID in
                        IssueReaderView(issueID: issueID)
                    }
            }
            .tabItem { Label("Decide", systemImage: "checklist") }
            .badge(store.queue.count)
            .tag("decide")

            NavigationStack(path: $boardPath) {
                BoardListView()
                    .navigationDestination(for: String.self) { issueID in
                        IssueReaderView(issueID: issueID)
                    }
            }
            .tabItem { Label("Board", systemImage: "list.bullet.rectangle") }
            .tag("board")

            NavigationStack {
                ConsoleView()
            }
            .tabItem { Label("Ops", systemImage: "building.2") }
            .tag("ops")
        }
        .tint(RelayDesign.accent)
        .task {
            // The screenshot harness still opens a named surface. Humans
            // always start on Decide.
            switch SessionStore.launchTab {
            case "board", "ops": selection = SessionStore.launchTab
            default: selection = "decide"
            }
            if let issueID = SessionStore.launchIssue {
                if selection == "board" { boardPath = [issueID] }
                else if selection == "decide" { decidePath = [issueID] }
            }
        }
    }
}

/// First-run setup. The board key remains the preferred path because it can
/// be long-lived; email sign-in remains available for a normal board user.
struct SetupView: View {
    @EnvironmentObject private var session: SessionStore

    @State private var email = ""
    @State private var password = ""
    @State private var token = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        NavigationView {
            Form {
                Section {
                    VStack(spacing: 12) {
                        PaperclipShape()
                            .stroke(RelayDesign.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                            .frame(width: 54, height: 54)
                            .padding(14)
                            .background(RelayDesign.accentSoft, in: Circle())
                        Text("Paperclip Relay")
                            .font(.title2.weight(.bold))
                        Text("Read, decide and move work from your phone.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                }

                Section("Board") {
                    TextField("Server URL", text: $session.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }

                Section("Board API key") {
                    SecureField("Board API key (pcp_board_…)", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save board key") {
                        session.setBoardToken(token)
                        token = ""
                    }
                    .disabled(token.isEmpty)
                }

                Section("Or sign in") {
                    TextField("Email", text: $email)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                    SecureField("Password", text: $password)
                    Button {
                        Task { await signIn() }
                    } label: {
                        if working { ProgressView() } else { Text("Sign in") }
                    }
                    .disabled(email.isEmpty || password.isEmpty || working)
                }

                if let error {
                    Section {
                        Text(error).foregroundColor(.red).font(.footnote)
                    }
                }
            }
            .navigationTitle("Paperclip Relay")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)
            .relayPageBackground()
        }
        .navigationViewStyle(.stack)
    }

    private func signIn() async {
        working = true
        error = nil
        defer { working = false }
        do {
            let cookie = try await BoardService().signIn(baseURL: session.baseURL,
                                                         email: email,
                                                         password: password)
            session.setSessionCookie(cookie)
            password = ""
        } catch {
            self.error = (error as? RelayAPIError)?.errorDescription ?? error.localizedDescription
        }
    }
}
