import Foundation
import Combine

/// The board views the reader can page through.
///
/// These are deliberately the board's own status presets. The phone does not
/// invent a second vocabulary for the same work.
enum ReaderBoardView: String, CaseIterable, Identifiable {
    case active
    case backlog
    case done
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .active: return "Active"
        case .backlog: return "Backlog"
        case .done: return "Done"
        case .all: return "All"
        }
    }

    var filter: IssueListFilter {
        switch self {
        case .active:
            return IssueListFilter(statuses: ["todo", "in_progress", "monitoring", "in_review", "blocked"])
        case .backlog:
            return IssueListFilter(statuses: ["backlog"])
        case .done:
            return IssueListFilter(statuses: ["done", "cancelled"])
        case .all:
            return IssueListFilter(statuses: nil)
        }
    }
}

/// One thing waiting on the board user.
///
/// The old client spread these across Issues, Inbox and Approvals. The
/// reader has one queue so the user does not have to learn which endpoint a
/// decision happened to come from.
struct ReaderQueueItem: Identifiable, Hashable {
    enum Kind: String {
        case approval
        case question
        case review
        case blocked
        case decision
        case recovery
        case other

        var title: String {
            switch self {
            case .approval: return "Approval"
            case .question: return "Question"
            case .review: return "Review"
            case .blocked: return "Blocked"
            case .decision: return "Decision"
            case .recovery: return "Recovery"
            case .other: return "Needs you"
            }
        }

        var symbol: String {
            switch self {
            case .approval: return "checkmark.seal.fill"
            case .question: return "bubble.left.and.bubble.right.fill"
            case .review: return "eye.fill"
            case .blocked: return "exclamationmark.octagon.fill"
            case .decision: return "questionmark.circle.fill"
            case .recovery: return "arrow.clockwise.circle.fill"
            case .other: return "bell.fill"
            }
        }
    }

    let id: String
    let kind: Kind
    let title: String
    let ask: String?
    let whyNow: String?
    let issueID: String?
    let issueIdentifier: String?
    let issueTitle: String?
    let createdAt: String?
    let severity: String?
    let approvalID: String?
    let interactionID: String?
    let decision: Decision?
}

/// Everything needed to read one issue as a document.
///
/// Each section carries its own failure. A broken attachments route must not
/// blank the discussion the user came to read.
struct ReaderIssueContext {
    var issue: Issue?
    var comments: [IssueComment] = []
    var attachments: [Attachment] = []
    var interactions: [Interaction] = []
    var runs: [IssueRun] = []
    var sectionErrors: [String] = []
    var loading = true
}

/// The rebuilt app's single state owner.
///
/// It keeps one normalized issue list, one decision queue and one issue
/// context. Views read immutable values and send commands here; they do not
/// fetch independently or keep a second copy of an issue after a write.
@MainActor
final class RelayStore: ObservableObject {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    @Published private(set) var issues: [Issue] = []
    @Published private(set) var queue: [ReaderQueueItem] = []
    @Published private(set) var agents: [Agent] = []
    @Published private(set) var projects: [Project] = []
    @Published private(set) var searchResults: [CompanySearchResponse.Result] = []
    @Published private(set) var contexts: [String: ReaderIssueContext] = [:]
    @Published private(set) var boardView: ReaderBoardView = .active
    @Published private(set) var listState: LoadState = .idle
    @Published private(set) var queueState: LoadState = .idle
    @Published private(set) var hasMore = true
    @Published private(set) var searching = false
    @Published private(set) var lastUpdated: Date?
    @Published var message: String?
    @Published var messageIsError = false

    private let service: BoardService
    private let pageSize = 50
    private var listGeneration = 0
    private var searchGeneration = 0

    init(service: BoardService = BoardService()) {
        self.service = service
    }

    var agentNames: [String: String] {
        Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0.name) })
    }

    var projectNames: [String: String] {
        Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
    }

    /// Load the surfaces the first screen needs. The selected issue view is
    /// fetched first; queue and reference data run beside it rather than
    /// fanning out ten list variants up front.
    func refresh(auth: Credentials) async {
        async let list: Void = reloadBoard(auth: auth)
        async let decisions: Void = reloadQueue(auth: auth)
        async let reference: Void = reloadReference(auth: auth)
        _ = await (list, decisions, reference)
        lastUpdated = Date()
    }

    func reloadReference(auth: Credentials) async {
        do {
            async let agentRows = service.agents(auth: auth)
            async let projectRows = service.projects(auth: auth)
            agents = try await agentRows
            projects = try await projectRows
        } catch {
            show(error)
        }
    }

    func selectBoardView(_ view: ReaderBoardView, auth: Credentials) async {
        guard view != boardView else { return }
        boardView = view
        await reloadBoard(auth: auth)
    }

    /// Replace the list for the selected view with page one.
    func reloadBoard(auth: Credentials) async {
        listGeneration += 1
        let generation = listGeneration
        listState = .loading
        do {
            let page = try await service.issues(auth: auth,
                                                limit: pageSize,
                                                offset: 0,
                                                filter: boardView.filter)
            guard generation == listGeneration else { return }
            issues = page
            hasMore = page.count == pageSize
            listState = .loaded
        } catch {
            guard generation == listGeneration else { return }
            listState = .failed(Self.message(for: error))
            show(error)
        }
    }

    /// Append the next page. Offset paging is the board contract; the old
    /// client exposed `offset` but never sent it, which created a hard 100-row
    /// ceiling.
    func loadNextPageIfNeeded(after issue: Issue, auth: Credentials) async {
        guard hasMore, listState != .loading, issue.id == issues.last?.id else { return }
        listState = .loading
        do {
            let page = try await service.issues(auth: auth,
                                                limit: pageSize,
                                                offset: issues.count,
                                                filter: boardView.filter)
            let existing = Set(issues.map(\.id))
            issues.append(contentsOf: page.filter { !existing.contains($0.id) })
            hasMore = page.count == pageSize
            listState = .loaded
        } catch {
            listState = .failed(Self.message(for: error))
            show(error)
        }
    }

    /// Board-wide search. Results stay tappable and are resolved to an issue
    /// when opened; searching only the loaded page was the old visibility bug.
    func search(_ query: String, auth: Credentials) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchGeneration += 1
        let generation = searchGeneration
        guard !text.isEmpty else {
            searchResults = []
            searching = false
            return
        }
        searching = true
        do {
            let response = try await service.search(auth: auth, query: text, limit: 40)
            guard generation == searchGeneration else { return }
            searchResults = response.results
        } catch {
            guard generation == searchGeneration else { return }
            searchResults = []
            show(error)
        }
        searching = false
    }

    func reloadQueue(auth: Credentials) async {
        queueState = .loading
        do {
            async let attention = service.attention(auth: auth, view: "mine", limit: 100)
            async let approvals = service.approvals(auth: auth, status: "pending")
            async let decisions = service.decisions(auth: auth, status: "open", limit: 50)
            queue = Self.makeQueue(attention: try await attention,
                                   approvals: try await approvals,
                                   decisions: try await decisions)
            queueState = .loaded
        } catch {
            queueState = .failed(Self.message(for: error))
            show(error)
        }
    }

    private static func makeQueue(attention: AttentionResponse,
                                  approvals: [Approval],
                                  decisions: [Decision]) -> [ReaderQueueItem] {
        var items: [ReaderQueueItem] = []
        var represented = Set<String>()

        for item in attention.items ?? [] {
            let kind: ReaderQueueItem.Kind
            switch item.sourceKind {
            case "approval": kind = .approval
            case "issue_thread_interaction": kind = .question
            case "review": kind = .review
            case "blocker_attention": kind = .blocked
            case "recovery_action": kind = .recovery
            default: kind = .other
            }
            let approvalID = kind == .approval ? item.subject?.id : nil
            let interactionID = kind == .question ? item.subject?.id : nil
            let key = approvalID ?? interactionID ?? item.id
            represented.insert(key)
            items.append(ReaderQueueItem(id: item.id,
                                         kind: kind,
                                         title: item.subject?.title ?? item.relatedIssue?.title ?? kind.title,
                                         ask: item.subject?.title,
                                         whyNow: item.whyNow,
                                         issueID: item.issueID,
                                         issueIdentifier: item.relatedIssue?.identifier ?? item.subject?.identifier,
                                         issueTitle: item.relatedIssue?.title,
                                         createdAt: item.activityAt ?? item.updatedAt ?? item.createdAt,
                                         severity: item.severity,
                                         approvalID: approvalID,
                                         interactionID: interactionID,
                                         decision: nil))
        }

        for approval in approvals where !represented.contains(approval.id) {
            items.append(ReaderQueueItem(id: "approval-\(approval.id)",
                                         kind: .approval,
                                         title: approval.payload?.displayTitle ?? "Approval request",
                                         ask: approval.payload?.body,
                                         whyNow: nil,
                                         issueID: approval.payload?.issueId,
                                         issueIdentifier: approval.payload?.sourceIssue,
                                         issueTitle: nil,
                                         createdAt: approval.updatedAt ?? approval.createdAt,
                                         severity: nil,
                                         approvalID: approval.id,
                                         interactionID: nil,
                                         decision: nil))
        }

        for decision in decisions {
            items.append(ReaderQueueItem(id: "decision-\(decision.id)",
                                         kind: .decision,
                                         title: decision.title ?? "Decision",
                                         ask: decision.body,
                                         whyNow: nil,
                                         issueID: decision.originIssueId,
                                         issueIdentifier: nil,
                                         issueTitle: nil,
                                         createdAt: decision.createdAt,
                                         severity: nil,
                                         approvalID: nil,
                                         interactionID: nil,
                                         decision: decision))
        }

        return items.sorted { lhs, rhs in
            let left = Format.date(lhs.createdAt) ?? .distantPast
            let right = Format.date(rhs.createdAt) ?? .distantPast
            return left > right
        }
    }

    /// Read one issue in stages. The header paints from the issue call; each
    /// supporting section then succeeds or fails independently.
    func loadContext(issueID: String, auth: Credentials) async {
        var context = ReaderIssueContext()
        do {
            context.issue = try await service.issue(id: issueID, auth: auth)
            upsert(context.issue!)
        } catch {
            context.sectionErrors.append("Issue: \(Self.message(for: error))")
        }

        do {
            context.comments = try await service.comments(issueId: issueID, auth: auth)
                .sorted { (Format.date($0.createdAt) ?? .distantPast) < (Format.date($1.createdAt) ?? .distantPast) }
        } catch {
            context.sectionErrors.append("Discussion: \(Self.message(for: error))")
        }

        do {
            context.attachments = try await service.attachments(issueId: issueID, auth: auth)
        } catch {
            context.sectionErrors.append("Attachments: \(Self.message(for: error))")
        }

        do {
            context.interactions = try await service.interactions(issueId: issueID, auth: auth)
                .filter { $0.status == "pending" }
        } catch {
            context.sectionErrors.append("Questions: \(Self.message(for: error))")
        }

        do {
            context.runs = try await service.issueRuns(issueId: issueID, auth: auth)
        } catch {
            context.sectionErrors.append("Runs: \(Self.message(for: error))")
        }

        context.loading = false
        contexts[issueID] = context
    }

    func postComment(issueID: String, body: String, auth: Credentials) async -> Bool {
        do {
            let created = try await service.postComment(issueId: issueID, body: body, auth: auth)
            var context = contexts[issueID] ?? ReaderIssueContext()
            if !context.comments.contains(where: { $0.id == created.id }) {
                context.comments.append(created)
            }
            contexts[issueID] = context
            messageIsError = false
            message = "Comment posted."
            return true
        } catch {
            show(error)
            return false
        }
    }

    /// Status, priority and the board-required note travel in one PATCH.
    func updateIssue(issueID: String,
                     status: String?,
                     priority: String?,
                     note: String?,
                     auth: Credentials) async -> Bool {
        do {
            let updated = try await service.updateIssue(id: issueID,
                                                        status: status,
                                                        priority: priority,
                                                        comment: note,
                                                        auth: auth)
            upsert(updated)
            var context = contexts[issueID] ?? ReaderIssueContext()
            context.issue = updated
            contexts[issueID] = context
            messageIsError = false
            message = "Issue updated."
            return true
        } catch {
            show(error)
            return false
        }
    }

    func decide(approvalID: String, approve: Bool, note: String?, auth: Credentials) async -> Bool {
        do {
            if approve {
                try await service.approve(id: approvalID, note: note, auth: auth)
            } else {
                try await service.reject(id: approvalID, note: note, auth: auth)
            }
            queue.removeAll { $0.approvalID == approvalID }
            messageIsError = false
            message = approve ? "Approved." : "Rejected."
            return true
        } catch {
            show(error)
            return false
        }
    }

    func decide(_ decision: Decision, option: DecisionOption, text: String?, auth: Credentials) async -> Bool {
        do {
            var inputs: [String: String] = [:]
            if let text, !text.isEmpty { inputs[option.id] = text }
            try await service.decide(id: decision.id, optionId: option.id, inputValues: inputs, auth: auth)
            queue.removeAll { $0.id == "decision-\(decision.id)" }
            messageIsError = false
            message = "Decision recorded."
            return true
        } catch {
            show(error)
            return false
        }
    }

    func resolveInteraction(issueID: String, interactionID: String, accept: Bool, reason: String?, auth: Credentials) async -> Bool {
        do {
            if accept {
                try await service.acceptInteraction(issueId: issueID, interactionId: interactionID, auth: auth)
            } else {
                try await service.rejectInteraction(issueId: issueID, interactionId: interactionID, reason: reason, auth: auth)
            }
            queue.removeAll { $0.interactionID == interactionID }
            var context = contexts[issueID] ?? ReaderIssueContext()
            context.interactions.removeAll { $0.id == interactionID }
            contexts[issueID] = context
            messageIsError = false
            message = accept ? "Accepted." : "Declined."
            return true
        } catch {
            show(error)
            return false
        }
    }

    func dismissMessage() {
        message = nil
    }

    private func upsert(_ issue: Issue) {
        guard let index = issues.firstIndex(where: { $0.id == issue.id }) else { return }
        issues[index] = issue
    }

    private func show(_ error: Error) {
        messageIsError = true
        message = Self.message(for: error)
    }

    private static func message(for error: Error) -> String {
        (error as? RelayAPIError)?.errorDescription ?? error.localizedDescription
    }
}
