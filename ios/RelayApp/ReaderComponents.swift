import SwiftUI
import UIKit

/// A dense issue row for the Board surface.
///
/// It carries the signals needed to decide whether to open the issue without
/// spending a network call: recency, unread state, ownership and project.
struct ReaderIssueRow: View {
    let issue: Issue
    let agentName: String?
    let projectName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                if issue.isUnreadForMe == true {
                    Circle()
                        .fill(RelayDesign.accent)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel("Unread")
                }
                Text(issue.identifier ?? "—")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundColor(RelayDesign.accent)
                StatusBadge(status: issue.status)
                Spacer(minLength: 6)
                Text(Format.relative(issue.lastActivityAt ?? issue.updatedAt))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Text(issue.title)
                .font(.body.weight(.medium))
                .foregroundColor(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                if let priority = issue.priority {
                    Label(priority.capitalized, systemImage: prioritySymbol(priority))
                        .foregroundColor(priorityColor(priority))
                }
                if let agentName {
                    Label(agentName, systemImage: "person")
                }
                if let projectName {
                    Label(projectName, systemImage: "folder")
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary)
            .lineLimit(1)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("issue-row-\(issue.id)")
    }

    private func prioritySymbol(_ priority: String) -> String {
        switch priority {
        case "critical": return "exclamationmark.triangle.fill"
        case "high": return "arrow.up"
        case "low": return "arrow.down"
        default: return "minus"
        }
    }

    private func priorityColor(_ priority: String) -> Color {
        switch priority {
        case "critical": return .red
        case "high": return .orange
        default: return .secondary
        }
    }
}

/// One queue item. The card keeps the ask and the action together so a
/// decision does not require learning which board endpoint produced it.
struct ReaderQueueCard: View {
    let item: ReaderQueueItem

    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore
    @State private var note = ""
    @State private var working = false
    @State private var answering = false
    @State private var typedDecision: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: item.kind.symbol)
                    .foregroundColor(kindColor)
                Text(item.kind.title)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(kindColor)
                Spacer()
                Text(Format.relative(item.createdAt))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Text(item.title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            if let identifier = item.issueIdentifier {
                Text(identifier)
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundColor(RelayDesign.accent)
            }

            if let ask = item.ask, !ask.isEmpty, ask != item.title {
                MarkdownView(source: ask)
            }
            if let whyNow = item.whyNow, !whyNow.isEmpty {
                Label(whyNow, systemImage: "clock")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if item.kind == .approval {
                TextField("Decision note (optional)", text: $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                HStack(spacing: 10) {
                    Button {
                        Task { await resolveApproval(approve: true) }
                    } label: {
                        Label("Approve", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button(role: .destructive) {
                        Task { await resolveApproval(approve: false) }
                    } label: {
                        Label("Reject", systemImage: "xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .disabled(working)
            }

            if item.kind == .question, let issueID = item.issueID, let interactionID = item.interactionID {
                HStack(spacing: 10) {
                    Button {
                        answering = true
                    } label: {
                        Label("Answer", systemImage: "text.bubble")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        Task { await resolveInteraction(issueID: issueID, interactionID: interactionID, accept: true) }
                    } label: {
                        Label("Accept", systemImage: "checkmark")
                    }
                    .buttonStyle(.bordered)
                }
                .disabled(working)
                .sheet(isPresented: $answering) {
                    InteractionQuestionsSheet(interactionID: interactionID, issueID: issueID) {
                        await store.reloadQueue(auth: session.credentials)
                    }
                }
            }

            if let decision = item.decision, let options = decision.options, !options.isEmpty {
                VStack(spacing: 8) {
                    ForEach(options) { option in
                        if option.freeText == true {
                            TextField(option.label ?? "Answer", text: decisionBinding(option.id), axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button {
                            Task { await choose(decision, option) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label ?? option.id)
                                        .foregroundColor(.primary)
                                    if let description = option.description, !description.isEmpty {
                                        Text(description)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(10)
                            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .disabled(working)
                    }
                }
            }

            if let issueID = item.issueID {
                NavigationLink(value: issueID) {
                    Label("Read full context", systemImage: "doc.text")
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .relayGlassCard(radius: RelayDesign.compactRadius)
        .accessibilityIdentifier("queue-card-\(item.id)")
    }

    private var kindColor: Color {
        switch item.kind {
        case .approval: return .green
        case .question: return .blue
        case .review: return .purple
        case .blocked: return .red
        case .decision: return .orange
        case .recovery: return .teal
        case .other: return .secondary
        }
    }

    private func decisionBinding(_ optionID: String) -> Binding<String> {
        Binding(get: { typedDecision[optionID] ?? "" },
                set: { typedDecision[optionID] = $0 })
    }

    private func resolveApproval(approve: Bool) async {
        guard let approvalID = item.approvalID else { return }
        working = true
        defer { working = false }
        _ = await store.decide(approvalID: approvalID,
                               approve: approve,
                               note: note,
                               auth: session.credentials)
    }

    private func resolveInteraction(issueID: String, interactionID: String, accept: Bool) async {
        working = true
        defer { working = false }
        _ = await store.resolveInteraction(issueID: issueID,
                                           interactionID: interactionID,
                                           accept: accept,
                                           reason: note,
                                           auth: session.credentials)
    }

    private func choose(_ decision: Decision, _ option: DecisionOption) async {
        working = true
        defer { working = false }
        _ = await store.decide(decision,
                               option: option,
                               text: typedDecision[option.id],
                               auth: session.credentials)
    }
}

/// A small, typed feedback surface. Success and failure cannot be confused,
/// and the message clears itself instead of occupying the screen forever.
struct ReaderMessageView: View {
    @EnvironmentObject private var store: RelayStore

    var body: some View {
        if let message = store.message {
            HStack(spacing: 8) {
                Image(systemName: store.messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundColor(store.messageIsError ? .orange : .green)
                Text(message)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button {
                    store.dismissMessage()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss message")
            }
            .padding(12)
            .relayGlassCard(radius: RelayDesign.compactRadius)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .task(id: message) {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                store.dismissMessage()
            }
        }
    }
}

/// The explicit stale-data state.
///
/// A reader that shows saved content without saying so is lying; this is the
/// one place that says it, so the list, the queue and the issue reader cannot
/// disagree about whether the user is looking at the board or at a copy.
struct ReaderStaleBanner: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore

    var body: some View {
        if let since = store.staleSince {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(RelayCachePolicy.staleLabel(fetchedAt: since))
                        .font(.footnote.weight(.semibold))
                    if let reason = store.staleReason, !reason.isEmpty {
                        Text(reason)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Button("Retry") {
                    Task { await store.refresh(auth: session.credentials) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
            }
            .padding(12)
            .relayGlassCard(radius: RelayDesign.compactRadius)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .accessibilityIdentifier("stale-banner")
        }
    }
}

/// Status pill. The board's status vocabulary is fixed, so this is a
/// fixed map rather than a colour scale — a status should look the same
/// every time it appears.
struct StatusBadge: View {
    let status: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.bold))
            .foregroundColor(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var label: String {
        status.replacingOccurrences(of: "_", with: " ")
    }

    private var color: Color {
        switch status {
        case "done": return .green
        case "in_progress": return .blue
        case "in_review": return .purple
        case "blocked": return .red
        case "todo": return .orange
        case "monitoring": return .teal
        case "cancelled": return .secondary
        default: return .secondary
        }
    }
}

/// One attachment, with its image shown inline when the board will serve
/// one.
struct AttachmentRow: View {
    let attachment: Attachment
    let auth: Credentials

    @State private var image: UIImage?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: attachment.isImage ? "photo" : "paperclip")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(attachment.displayName)
                    .font(.callout)
                    .lineLimit(2)
                Spacer()
                if !attachment.sizeLabel.isEmpty {
                    Text(attachment.sizeLabel)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            if attachment.isImage {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else if loading {
                    ProgressView()
                } else if failed {
                    Text("The preview could not be loaded.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .task { await loadImage() }
    }

    private func loadImage() async {
        guard attachment.isImage, image == nil, !failed else { return }
        loading = true
        defer { loading = false }
        do {
            let data = try await BoardService().attachmentContent(id: attachment.id, auth: auth)
            guard let decoded = UIImage(data: data) else {
                failed = true
                return
            }
            image = decoded
        } catch {
            failed = true
        }
    }
}
