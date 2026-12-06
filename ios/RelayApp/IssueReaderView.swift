import SwiftUI

/// An issue as a readable document, with actions kept available at the
/// bottom instead of buried below the whole thread in a Form.
struct IssueReaderView: View {
    let issueID: String

    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore

    @State private var showingStatus = false
    @State private var showingComposer = false
    @State private var selectedInteraction: Interaction?
    @State private var selectedRun: RunInspectorTarget?
    @State private var selectedStatus = "todo"
    @State private var selectedPriority = "medium"
    @State private var statusNote = ""
    @State private var saving = false

    private var context: ReaderIssueContext {
        store.contexts[issueID] ?? ReaderIssueContext()
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if context.isStale {
                    Label("Saved copy", systemImage: "clock.arrow.circlepath")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.orange)
                }

                if let issue = context.issue {
                    header(issue)
                    descriptionSection(issue)
                } else if context.loading {
                    ProgressView("Opening issue…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                }

                questionsSection
                attachmentsSection
                runsSection
                discussionSection

                if !context.sectionErrors.isEmpty {
                    section("Could not load", systemImage: "exclamationmark.triangle") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(context.sectionErrors, id: \.self) { error in
                                Text(error)
                                    .font(.footnote)
                                    .foregroundColor(.orange)
                            }
                            Button("Reload context") {
                                Task { await store.loadContext(issueID: issueID, auth: session.credentials) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(RelayDesign.background.ignoresSafeArea())
        .navigationTitle(context.issue?.identifier ?? "Issue")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if let previous = neighbour(offset: -1) {
                    NavigationLink(value: previous.id) {
                        Image(systemName: "chevron.left")
                    }
                    .accessibilityLabel("Previous issue")
                }
                if let next = neighbour(offset: 1) {
                    NavigationLink(value: next.id) {
                        Image(systemName: "chevron.right")
                    }
                    .accessibilityLabel("Next issue")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ReaderStaleBanner()
                ReaderMessageView()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar
        }
        .task(id: issueID) {
            // A saved copy paints first so the reader opens on content even
            // when the board is unreachable; the live read replaces it.
            store.restoreCachedContext(issueID: issueID)
            await store.loadContext(issueID: issueID, auth: session.credentials)
            if let issue = store.contexts[issueID]?.issue {
                selectedStatus = issue.status
                selectedPriority = issue.priority ?? "medium"
            }
            // Warm the issues the reader is likely to swipe to next.
            await store.prefetchContext(after: issueID, auth: session.credentials)
        }
        .sheet(isPresented: $showingStatus) {
            statusSheet
        }
        .sheet(isPresented: $showingComposer) {
            ReaderCommentComposer(issueID: issueID)
        }
        .sheet(item: $selectedInteraction) { interaction in
            InteractionQuestionsSheet(interactionID: interaction.id, issueID: issueID) {
                await store.loadContext(issueID: issueID, auth: session.credentials)
                await store.reloadQueue(auth: session.credentials)
            }
        }
        .sheet(item: $selectedRun) { target in
            RunInspectorView(runId: target.runId, issueIdentifier: target.issueIdentifier)
        }
    }

    private func header(_ issue: Issue) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StatusBadge(status: issue.status)
                if let priority = issue.priority {
                    Text(priority.capitalized)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text(Format.relative(issue.lastActivityAt ?? issue.updatedAt))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text(issue.title)
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 14) {
                Label(issue.assigneeAgentId.flatMap { store.agentNames[$0] } ?? "Unassigned",
                      systemImage: "person")
                Label(issue.projectId.flatMap { store.projectNames[$0] } ?? "No project",
                      systemImage: "folder")
            }
            .font(.caption)
            .foregroundColor(.secondary)

            if issue.isUnreadForMe == true {
                Label("Unread", systemImage: "circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(RelayDesign.accent)
            }
        }
    }

    @ViewBuilder
    private func descriptionSection(_ issue: Issue) -> some View {
        if let description = issue.description, !description.isEmpty {
            section("Description", systemImage: "doc.text") {
                MarkdownView(source: description)
            }
        }
    }

    @ViewBuilder
    private var questionsSection: some View {
        if !context.interactions.isEmpty {
            section("Questions", systemImage: "bubble.left.and.bubble.right") {
                VStack(spacing: 10) {
                    ForEach(context.interactions) { interaction in
                        Button {
                            selectedInteraction = interaction
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(interaction.title ?? interaction.kind ?? "Question")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                if let prompt = interaction.payload?.prompt {
                                    Text(prompt)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var attachmentsSection: some View {
        if !context.attachments.isEmpty {
            section("Attachments", systemImage: "paperclip") {
                VStack(spacing: 8) {
                    ForEach(context.attachments) { attachment in
                        AttachmentRow(attachment: attachment, auth: session.credentials)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var runsSection: some View {
        if !context.runs.isEmpty {
            section("Runs", systemImage: "bolt") {
                VStack(spacing: 8) {
                    ForEach(context.runs) { run in
                        Button {
                            selectedRun = RunInspectorTarget(runId: run.runId,
                                                              issueIdentifier: context.issue?.identifier)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text((run.status ?? "unknown").replacingOccurrences(of: "_", with: " ").capitalized)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                    Text(Format.relative(run.finishedAt ?? run.startedAt ?? run.createdAt))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if let cost = run.costLabel {
                                    Text(cost)
                                        .font(.caption.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            .padding(12)
                            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var discussionSection: some View {
        section("Discussion", systemImage: "text.bubble") {
            if context.loading && context.comments.isEmpty {
                ProgressView()
            } else if context.comments.isEmpty {
                Text("No comments yet.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(context.comments) { comment in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: comment.authorType == "agent" ? "cpu" : "person")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                Text(authorName(comment))
                                    .font(.caption.weight(.semibold))
                                Text(Format.relative(comment.createdAt))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            MarkdownView(source: comment.body)
                        }
                        .padding(.bottom, 10)
                        .overlay(alignment: .bottom) { Divider() }
                    }
                }
            }
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            Button {
                showingStatus = true
            } label: {
                Label("Update", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                showingComposer = true
            } label: {
                Label("Comment", systemImage: "square.and.pencil")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .disabled(context.issue == nil)
    }

    private var statusSheet: some View {
        NavigationView {
            Form {
                Section("Status") {
                    Picker("Status", selection: $selectedStatus) {
                        ForEach(["backlog", "todo", "in_progress", "monitoring", "in_review", "blocked", "done", "cancelled"], id: \.self) { value in
                            Text(value.replacingOccurrences(of: "_", with: " ").capitalized).tag(value)
                        }
                    }
                }
                Section("Priority") {
                    Picker("Priority", selection: $selectedPriority) {
                        ForEach(["low", "medium", "high", "critical"], id: \.self) { value in
                            Text(value.capitalized).tag(value)
                        }
                    }
                }
                Section {
                    TextField("Optional note", text: $statusNote, axis: .vertical)
                        .lineLimit(2...6)
                } header: {
                    Text("Note")
                } footer: {
                    Text("The note travels in the same write as the status change, which the board requires for review decisions.")
                }
            }
            .navigationTitle("Update issue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { showingStatus = false }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(saving ? "Saving…" : "Save") {
                        Task { await saveStatus() }
                    }
                    .disabled(saving)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func saveStatus() async {
        saving = true
        defer { saving = false }
        let changed = await store.updateIssue(issueID: issueID,
                                              status: selectedStatus,
                                              priority: selectedPriority,
                                              note: statusNote,
                                              auth: session.credentials)
        if changed {
            statusNote = ""
            showingStatus = false
        }
    }

    private func authorName(_ comment: IssueComment) -> String {
        if let agentID = comment.authorAgentId, let name = store.agentNames[agentID] {
            return name
        }
        switch comment.authorType {
        case "agent": return "Agent"
        case "user": return "Board"
        default: return comment.authorType ?? "Unknown"
        }
    }

    private func neighbour(offset: Int) -> Issue? {
        guard let index = store.issues.firstIndex(where: { $0.id == issueID }) else { return nil }
        let target = index + offset
        guard store.issues.indices.contains(target) else { return nil }
        return store.issues[target]
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String,
                                        systemImage: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The comment composer. The created comment is appended from the POST
/// response, so a slow or failed re-read cannot make a successful post look
/// lost.
struct ReaderCommentComposer: View {
    let issueID: String

    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: RelayStore
    @Environment(\.dismiss) private var dismiss
    @State private var bodyText = ""
    @State private var sending = false

    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $bodyText)
                    .frame(minHeight: 220)
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                Text("Markdown is supported.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding()
            .navigationTitle("Comment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(sending ? "Posting…" : "Post") {
                        Task { await post() }
                    }
                    .disabled(sending || bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func post() async {
        sending = true
        defer { sending = false }
        if await store.postComment(issueID: issueID, body: bodyText, auth: session.credentials) {
            dismiss()
        }
    }
}
