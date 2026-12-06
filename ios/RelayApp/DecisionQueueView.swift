import SwiftUI

/// Everything waiting on the board user, in one queue.
///
/// This is the default surface because the primary phone loop is triage,
/// read, decide, advance—not browse five endpoint-shaped tabs.
struct DecisionQueueView: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: store.focusedQueueKey) { key in
                    guard let key, let item = store.queue.first(where: { $0.key == key }) else { return }
                    withAnimation { proxy.scrollTo(item.id, anchor: .top) }
                }
        }
    }

    private var list: some View {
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
                        Task { await store.reloadQueue(auth: session.credentials, resetResolved: true) }
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                ForEach(store.queue) { item in
                    ReaderQueueCard(item: item)
                        .id(item.id)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .overlay(alignment: .leading) {
                            // The focused item is the one to act on next.
                            // The queue advances on it as items are resolved.
                            if item.key == store.focusedQueueKey {
                                Capsule()
                                    .fill(RelayDesign.accent)
                                    .frame(width: 3)
                                    .padding(.vertical, 10)
                                    .accessibilityHidden(true)
                            }
                        }
                }
            }

            if case .failed(let message) = store.queueState {
                Section {
                    Text(message)
                        .font(.footnote)
                        .foregroundColor(.orange)
                    Button("Try again") {
                        Task { await store.reloadQueue(auth: session.credentials, resetResolved: true) }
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
            await store.reloadQueue(auth: session.credentials, resetResolved: true)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ReaderStaleBanner()
                ReaderMessageView()
            }
        }
    }
}
