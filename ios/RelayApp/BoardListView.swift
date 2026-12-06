import SwiftUI

/// The browse surface: one paged list, board-wide search and a compact view
/// selector. It deliberately has no permanent two-row chip wall.
struct BoardListView: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore

    @State private var query = ""
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                Picker("View", selection: viewSelection) {
                    ForEach(ReaderBoardView.allCases) { view in
                        Text(view.title).tag(view)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("board-view-picker")
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)

            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                searchSection
            } else {
                issueSection
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .relayPageBackground()
        .navigationTitle("Board")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $query, prompt: "Search the whole board")
        .onChange(of: query) { value in
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled else { return }
                await store.search(value, auth: session.credentials)
            }
        }
        .refreshable {
            await store.reloadBoard(auth: session.credentials)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ReaderStaleBanner()
                ReaderMessageView()
            }
        }
    }

    private var viewSelection: Binding<ReaderBoardView> {
        Binding(get: { store.boardView },
                set: { view in
                    Task { await store.selectBoardView(view, auth: session.credentials) }
                })
    }

    @ViewBuilder
    private var issueSection: some View {
        if store.listState == .loading && store.issues.isEmpty {
            Section {
                HStack {
                    Spacer()
                    ProgressView("Loading issues…")
                    Spacer()
                }
                .padding(.vertical, 30)
            }
        } else if store.issues.isEmpty {
            Section {
                EmptyState(title: "No issues here",
                           message: "This board view has no issues.",
                           actionTitle: "Reload") {
                    Task { await store.reloadBoard(auth: session.credentials) }
                }
                .listRowBackground(Color.clear)
            }
        } else {
            Section {
                ForEach(store.issues) { issue in
                    NavigationLink(value: issue.id) {
                        ReaderIssueRow(issue: issue,
                                       agentName: issue.assigneeAgentId.flatMap { store.agentNames[$0] },
                                       projectName: issue.projectId.flatMap { store.projectNames[$0] })
                    }
                    .onAppear {
                        Task {
                            await store.loadNextPageIfNeeded(after: issue, auth: session.credentials)
                            await store.prefetchContext(after: issue.id, auth: session.credentials)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("\(store.boardView.title) issues")
                    Spacer()
                    if let lastUpdated = store.lastUpdated {
                        Text("Updated \(lastUpdated.formatted(.relative(presentation: .named)))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if store.listState == .loading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            } else if !store.hasMore {
                Section {
                    Text("End of list")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
        }

        if case .failed(let message) = store.listState {
            Section {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.orange)
                Button("Try again") {
                    Task { await store.reloadBoard(auth: session.credentials) }
                }
            }
        }
    }

    @ViewBuilder
    private var searchSection: some View {
        if store.searching {
            Section {
                HStack {
                    Spacer()
                    ProgressView("Searching…")
                    Spacer()
                }
            }
        } else if store.searchResults.isEmpty {
            Section {
                EmptyState(title: "No matches",
                           message: "The board has no result for “\(query)”.")
                .listRowBackground(Color.clear)
            }
        } else {
            Section("Board results") {
                ForEach(store.searchResults) { result in
                    if result.type == "issue" {
                        NavigationLink(value: result.id) {
                            searchRow(result)
                        }
                    } else {
                        searchRow(result)
                    }
                }
            }
        }
    }

    private func searchRow(_ result: CompanySearchResponse.Result) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(result.title ?? result.type.capitalized)
                .font(.body.weight(.medium))
            if let snippet = result.snippet, !snippet.isEmpty {
                Text(snippet)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
            }
            HStack {
                Text(result.type.capitalized)
                if let updatedAt = result.updatedAt {
                    Text(Format.relative(updatedAt))
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
}
