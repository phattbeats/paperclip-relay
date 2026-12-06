import SwiftUI

/// Everything waiting on the board user, in one queue.
///
/// This is the default surface because the primary phone loop is triage,
/// read, decide, advance—not browse five endpoint-shaped tabs.
struct DecisionQueueView: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore

    var body: some View {
        List {
            if store.queueState == .loading && store.queue.isEmpty {
                Section {
                    HStack {
                        Spacer()
                        ProgressView("Loading decisions…")
                        Spacer()
                    }
                    .padding(.vertical, 30)
                }
            } else if store.queue.isEmpty {
                Section {
                    EmptyState(title: "Nothing is waiting",
                               message: "The board has no decision, question, review or blocker for you.",
                               actionTitle: "Reload") {
                        Task { await store.reloadQueue(auth: session.credentials) }
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                ForEach(store.queue) { item in
                    ReaderQueueCard(item: item)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            if case .failed(let message) = store.queueState {
                Section {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.orange)
                    Button("Try again") {
                        Task { await store.reloadQueue(auth: session.credentials) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .relayPageBackground()
        .navigationTitle("Decide")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            await store.reloadQueue(auth: session.credentials)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            ReaderMessageView()
        }
    }
}
