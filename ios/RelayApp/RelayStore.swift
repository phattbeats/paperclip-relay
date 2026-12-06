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
struct ReaderQueueItem: Codable, Identifiable, Hashable {
    enum Kind: String, Codable {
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

        /// How urgently a kind asks for the user, before severity is
        /// considered. A blocker outranks a review that can wait a day.
        var urgency: Int {
            switch self {
            case .blocked: return 5
            case .approval: return 4
            case .decision: return 4
            case .question: return 3
            case .recovery: return 3
            case .review: return 2
            case .other: return 1
            }
        }
    }

    let id: String
    /// Canonical identity: the kind plus the board object it is about. Two
    /// endpoints describing the same approval produce the same key, which is
    /// what makes deduplication a lookup rather than a heuristic.
    let key: String
    let kind: Kind
    let title: String
    let ask: String?
    let whyNow: String?
    let issueID: String?
    let issueIdentifier: String?
    let issueTitle: String?
    let createdAt: String?
    let severity: String?
    /// The board's own flag for "this one is required of you".
    let required: Bool
    let approvalID: String?
    let interactionID: String?
    let decision: Decision?

    static func key(kind: Kind, subjectID: String) -> String {
        "\(kind.rawValue)|\(subjectID)"
    }

    /// Ordering for the queue: required first, then the kind's urgency, then
    /// the board's severity, then recency. Recency alone buried a blocker
    /// under a day of comment notifications.
    static func ranksBefore(_ lhs: ReaderQueueItem, _ rhs: ReaderQueueItem) -> Bool {
        if lhs.required != rhs.required { return lhs.required }
        if lhs.kind.urgency != rhs.kind.urgency { return lhs.kind.urgency > rhs.kind.urgency }
        let left = severityRank(lhs.severity)
        let right = severityRank(rhs.severity)
        if left != right { return left > right }
        let leftDate = Format.date(lhs.createdAt) ?? .distantPast
        let rightDate = Format.date(rhs.createdAt) ?? .distantPast
        if leftDate != rightDate { return leftDate > rightDate }
        return lhs.key < rhs.key
    }

    private static func severityRank(_ severity: String?) -> Int {
        switch severity?.lowercased() {
        case "critical": return 4
        case "high": return 3
        case "medium": return 2
        case "low": return 1
        default: return 0
        }
    }
}

/// Everything needed to read one issue as a document.
///
/// Each section carries its own failure. A broken attachments route must not
/// blank the discussion the user came to read.
struct ReaderIssueContext: Codable {
    var issue: Issue?
    var comments: [IssueComment] = []
    var attachments: [Attachment] = []
    var interactions: [Interaction] = []
    var runs: [IssueRun] = []
    var sectionErrors: [String] = []
    var loading = true
    /// When this context was read from the board. A context restored from the
    /// cache carries the moment it was saved, so the reader can say so.
    var fetchedAt: Date?
    /// True when what is on screen came from the cache rather than the board.
    var isStale = false
}

/// The company pulse the Ops tab shows, held by the store rather than by the
/// view. The console used to keep five datasets in `@State` and refetch them
/// per appearance; this is the same data with one owner.
struct ReaderOpsSnapshot: Codable {
    var dashboard: CompanyDashboard?
    var goals: [CompanyGoal] = []
    var routines: [CompanyRoutine] = []
    var activity: [CompanyActivity] = []
    var organization: [CompanyOrgNode] = []
}

/// One run opened in the inspector.
///
/// A single run record is around 300 KB on the wire, so this is fetched on
/// open and kept keyed by run id: reopening a run is free, and the reader
/// does not re-download a payload it already has.
struct ReaderRunDetail {
    var record: RunRecord?
    var events: [RunEvent] = []
    var log: RunLog?
    var issues: [RunIssueLink] = []
    var loading = true
    var error: String?
}

/// Which issue contexts to warm before the user asks for them.
///
/// Pure and small on purpose: the rule is "the next few issues after the one
/// being read", and it is the one piece of prefetch logic worth a test.
enum RelayPrefetchPlan {
    static func neighbours(of issueID: String,
                           in issues: [Issue],
                           window: Int = 3,
                           alreadyLoaded: Set<String> = []) -> [String] {
        guard window > 0, let index = issues.firstIndex(where: { $0.id == issueID }) else { return [] }
        guard index + 1 < issues.count else { return [] }
        return issues[(index + 1)...]
            .prefix(window)
            .map(\.id)
            .filter { !alreadyLoaded.contains($0) }
    }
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
    /// The queue item the reader should act on next. Advancing it is what
    /// turns the queue from a list into a workflow.
    @Published private(set) var focusedQueueKey: String?
    /// Ops console state, migrated off the console view's own `@State`.
    @Published private(set) var ops = ReaderOpsSnapshot()
    @Published private(set) var opsState: LoadState = .idle
    @Published private(set) var opsError: String?
    /// Run inspector state, keyed by run id.
    @Published private(set) var runs: [String: ReaderRunDetail] = [:]
    /// When the data on screen was saved, when it did not come from the
    /// board. Nil means everything on screen is live.
    @Published private(set) var staleSince: Date?
    @Published private(set) var staleReason: String?
    @Published var message: String?
    @Published var messageIsError = false

    private let service: BoardService
    private let cache: RelayCache
    private let pageSize = 50
    private var listGeneration = 0
    private var searchGeneration = 0
    private var contextsInFlight: Set<String> = []
    /// Queue keys the user has already resolved. They stay suppressed until
    /// the next explicit reload, so an automatic refresh cannot resurrect an
    /// approval the board has not caught up with yet.
    private var resolvedQueueKeys: Set<String> = []

    init(service: BoardService = BoardService(), cache: RelayCache = RelayCache()) {
        self.service = service
        self.cache = cache
    }

    var agentNames: [String: String] {
        Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0.name) })
    }

    var projectNames: [String: String] {
        Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
    }

    var agentById: [String: Agent] {
        Dictionary(uniqueKeysWithValues: agents.map { ($0.id, $0) })
    }

    // MARK: - Cache

    /// Paint from the cache before the network answers.
    ///
    /// This is what makes a cold launch on a bad connection readable instead
    /// of a spinner. Everything it loads is marked stale; the first
    /// successful read replaces it and clears the mark.
    func hydrate(auth: Credentials) {
        if let entry = cache.read(RelayCache.Key.board(boardView), as: [Issue].self) {
            issues = entry.value
            hasMore = entry.value.count == pageSize
            listState = .loaded
            markStale("list", since: entry.fetchedAt, reason: "Showing the last saved copy of this list.")
        }
        if let entry = cache.read(RelayCache.Key.queue, as: [ReaderQueueItem].self) {
            queue = entry.value
            queueState = .loaded
            focusedQueueKey = queue.first?.key
            markStale("queue", since: entry.fetchedAt, reason: "Showing the last saved copy of your queue.")
        }
        if let entry = cache.read(RelayCache.Key.reference, as: ReaderReference.self) {
            agents = entry.value.agents
            projects = entry.value.projects
        }
    }

    private struct StaleMark {
        let since: Date
        let reason: String
    }

    /// Which surfaces are currently showing saved data, and since when.
    ///
    /// Staleness is per surface: a list that just refreshed live must not
    /// clear the banner for a queue that is still showing last night's copy.
    private var staleMarks: [String: StaleMark] = [:]

    private func markStale(_ surface: String, since: Date, reason: String) {
        if let existing = staleMarks[surface], existing.since <= since { return }
        staleMarks[surface] = StaleMark(since: since, reason: reason)
        publishStale()
    }

    private func markLive(_ surface: String) {
        guard staleMarks[surface] != nil else { return }
        staleMarks[surface] = nil
        publishStale()
    }

    /// The banner reports the oldest stale surface: the honest answer to
    /// "how old is this" is the oldest thing on screen, not the newest.
    private func publishStale() {
        let oldest = staleMarks.values.min { $0.since < $1.since }
        staleSince = oldest?.since
        staleReason = oldest?.reason
    }

    /// Forget everything saved. Used when the credentials change, because a
    /// different board key can see a different company and the cache is not
    /// namespaced by company.
    func clearCache() {
        cache.removeAll()
        staleMarks.removeAll()
        publishStale()
    }

    // MARK: - Refresh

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
            cache.write(ReaderReference(agents: agents, projects: projects), key: RelayCache.Key.reference)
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
            cache.write(page, key: RelayCache.Key.board(boardView))
            markLive("list")
        } catch {
            guard generation == listGeneration else { return }
            // A failed read with saved rows on screen is an offline read, not
            // an error screen. Blanking the list here is how the old client
            // turned a tunnel into a dead app.
            if issues.isEmpty {
                listState = .failed(Self.message(for: error))
            } else {
                listState = .loaded
                markStale("list", since: Date(), reason: Self.message(for: error))
            }
            show(error)
        }
    }

    /// Whether a row appearing on screen should pull the next page.
    ///
    /// The old trigger was "the last row", which on a long list means the
    /// user waits for a whole network round trip after the list has already
    /// run out. Five rows of runway is enough for the next page to arrive
    /// before it is needed.
    static func shouldLoadMore(after issue: Issue,
                               in issues: [Issue],
                               hasMore: Bool,
                               loading: Bool,
                               runway: Int = 5) -> Bool {
        guard hasMore, !loading else { return false }
        guard let index = issues.firstIndex(where: { $0.id == issue.id }) else { return false }
        return index >= issues.count - runway
    }

    /// Append the next page. Offset paging is the board contract; the old
    /// client exposed `offset` but never sent it, which created a hard 100-row
    /// ceiling.
    func loadNextPageIfNeeded(after issue: Issue, auth: Credentials) async {
        guard Self.shouldLoadMore(after: issue,
                                  in: issues,
                                  hasMore: hasMore,
                                  loading: listState == .loading) else { return }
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
            // Keep what is already on screen: a failed page is not a reason
            // to throw away fifty rows the user is reading.
            listState = .loaded
            markStale("list", since: Date(), reason: Self.message(for: error))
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

    // MARK: - Queue

    /// Reload the queue. `resetResolved` is true only for a reload the user
    /// asked for; an automatic reload after an action must not resurrect an
    /// item the user just answered.
    func reloadQueue(auth: Credentials, resetResolved: Bool = false) async {
        if resetResolved { resolvedQueueKeys.removeAll() }
        queueState = .loading
        do {
            async let attention = service.attention(auth: auth, view: "mine", limit: 100)
            async let approvals = service.approvals(auth: auth, status: "pending")
            async let decisions = service.decisions(auth: auth, status: "open", limit: 50)
            let built = Self.makeQueue(attention: try await attention,
                                       approvals: try await approvals,
                                       decisions: try await decisions,
                                       resolved: resolvedQueueKeys)
            queue = built
            queueState = .loaded
            cache.write(built, key: RelayCache.Key.queue)
            if focusedQueueKey == nil || !built.contains(where: { $0.key == focusedQueueKey }) {
                focusedQueueKey = built.first?.key
            }
            markLive("queue")
        } catch {
            if queue.isEmpty {
                queueState = .failed(Self.message(for: error))
            } else {
                queueState = .loaded
                markStale("queue", since: Date(), reason: Self.message(for: error))
            }
            show(error)
        }
    }

    /// Build the queue from the three sources the board exposes.
    ///
    /// Deduplication is by canonical key, not by endpoint: the attention feed
    /// and the approvals list both describe the same pending approval, and
    /// the attention feed and the decisions list both describe the same
    /// decision. The richer record wins — a decision from the decisions list
    /// carries its options, and a decision card without options cannot be
    /// answered.
    static func makeQueue(attention: AttentionResponse,
                          approvals: [Approval],
                          decisions: [Decision],
                          resolved: Set<String> = []) -> [ReaderQueueItem] {
        var items: [ReaderQueueItem] = []
        var seen = Set<String>()

        let decisionsByID = Dictionary(decisions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func append(_ item: ReaderQueueItem) {
            guard !seen.contains(item.key), !resolved.contains(item.key) else { return }
            seen.insert(item.key)
            items.append(item)
        }

        for item in attention.items ?? [] {
            let kind: ReaderQueueItem.Kind
            switch item.sourceKind {
            case "approval": kind = .approval
            case "issue_thread_interaction": kind = .question
            case "review": kind = .review
            case "blocker_attention": kind = .blocked
            case "recovery_action": kind = .recovery
            case "decision": kind = .decision
            default: kind = .other
            }

            let subjectID = item.subject?.id ?? item.id
            let approvalID = kind == .approval ? subjectID : nil
            let interactionID = kind == .question ? subjectID : nil

            // A decision the decisions list already carries is added below,
            // with its options. Adding the attention copy as well would show
            // the same question twice, once unanswerable.
            if kind == .decision, decisionsByID[subjectID] != nil { continue }

            append(ReaderQueueItem(id: item.id,
                                   key: ReaderQueueItem.key(kind: kind, subjectID: subjectID),
                                   kind: kind,
                                   title: item.subject?.title ?? item.relatedIssue?.title ?? kind.title,
                                   ask: item.subject?.title,
                                   whyNow: item.whyNow,
                                   issueID: item.issueID,
                                   issueIdentifier: item.relatedIssue?.identifier ?? item.subject?.identifier,
                                   issueTitle: item.relatedIssue?.title,
                                   createdAt: item.activityAt ?? item.updatedAt ?? item.createdAt,
                                   severity: item.severity,
                                   required: item.required ?? false,
                                   approvalID: approvalID,
                                   interactionID: interactionID,
                                   decision: nil))
        }

        for approval in approvals {
            append(ReaderQueueItem(id: "approval-\(approval.id)",
                                   key: ReaderQueueItem.key(kind: .approval, subjectID: approval.id),
                                   kind: .approval,
                                   title: approval.payload?.displayTitle ?? "Approval request",
                                   ask: approval.payload?.body,
                                   whyNow: nil,
                                   issueID: approval.payload?.issueId,
                                   issueIdentifier: approval.payload?.sourceIssue,
                                   issueTitle: nil,
                                   createdAt: approval.updatedAt ?? approval.createdAt,
                                   severity: nil,
                                   required: false,
                                   approvalID: approval.id,
                                   interactionID: nil,
                                   decision: nil))
        }

        for decision in decisions {
            append(ReaderQueueItem(id: "decision-\(decision.id)",
                                   key: ReaderQueueItem.key(kind: .decision, subjectID: decision.id),
                                   kind: .decision,
                                   title: decision.title ?? "Decision",
                                   ask: decision.body,
                                   whyNow: nil,
                                   issueID: decision.originIssueId,
                                   issueIdentifier: nil,
                                   issueTitle: nil,
                                   createdAt: decision.createdAt,
                                   severity: nil,
                                   required: false,
                                   approvalID: nil,
                                   interactionID: nil,
                                   decision: decision))
        }

        return items.sorted(by: ReaderQueueItem.ranksBefore)
    }

    /// Remove a resolved item and move focus to whatever followed it.
    private func resolveQueueItem(key: String) {
        guard let index = queue.firstIndex(where: { $0.key == key }) else { return }
        let next = queue.indices.contains(index + 1) ? queue[index + 1] : nil
        resolvedQueueKeys.insert(key)
        queue.remove(at: index)
        if focusedQueueKey == key {
            focusedQueueKey = next?.key ?? queue.first?.key
        }
        cache.write(queue, key: RelayCache.Key.queue)
    }

    // MARK: - Issue context

    /// Show the saved copy of an issue, if there is one, before the live
    /// read lands. Nothing is marked stale here: the banner is driven by the
    /// read that follows, so a normal launch never flashes a warning.
    func restoreCachedContext(issueID: String) {
        guard contexts[issueID] == nil,
              let saved = cache.read(RelayCache.Key.context(issueID), as: ReaderIssueContext.self) else { return }
        var restored = saved.value
        restored.loading = false
        restored.isStale = true
        contexts[issueID] = restored
    }

    /// Read one issue in stages. The header paints from the issue call; each
    /// supporting section then succeeds or fails independently.
    func loadContext(issueID: String, auth: Credentials) async {
        contextsInFlight.insert(issueID)
        defer { contextsInFlight.remove(issueID) }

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
        context.fetchedAt = Date()
        context.isStale = false

        // A read where nothing at all arrived is a failed read: fall back to
        // the saved copy and say so, rather than replacing a readable issue
        // with an empty one.
        if context.issue == nil && context.comments.isEmpty,
           let saved = cache.read(RelayCache.Key.context(issueID), as: ReaderIssueContext.self) {
            var restored = saved.value
            restored.isStale = true
            restored.loading = false
            restored.sectionErrors = context.sectionErrors
            contexts[issueID] = restored
            markStale("context-\(issueID)", since: saved.fetchedAt, reason: "Showing the last saved copy of this issue.")
            return
        }

        contexts[issueID] = context
        cache.write(context, key: RelayCache.Key.context(issueID))
        cache.pruneContexts()
        markLive("context-\(issueID)")
    }

    /// Warm the contexts the reader is about to ask for.
    ///
    /// Bounded, deduplicated and best-effort: a prefetch that fails is
    /// silent, because nothing the user asked for has failed. It is skipped
    /// entirely when the last read came back stale, so an offline phone does
    /// not burn battery retrying a board it cannot reach.
    func prefetchContext(after issueID: String, auth: Credentials) async {
        guard staleSince == nil else { return }
        let loaded = Set(contexts.keys)
        let targets = RelayPrefetchPlan.neighbours(of: issueID, in: issues, alreadyLoaded: loaded)
        for target in targets where !contextsInFlight.contains(target) {
            await loadContext(issueID: target, auth: auth)
        }
    }

    func postComment(issueID: String, body: String, auth: Credentials) async -> Bool {
        do {
            let created = try await service.postComment(issueId: issueID, body: body, auth: auth)
            var context = contexts[issueID] ?? ReaderIssueContext()
            if !context.comments.contains(where: { $0.id == created.id }) {
                context.comments.append(created)
            }
            contexts[issueID] = context
            cache.write(context, key: RelayCache.Key.context(issueID))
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
            cache.write(context, key: RelayCache.Key.context(issueID))
            messageIsError = false
            message = "Issue updated."
            return true
        } catch {
            show(error)
            return false
        }
    }

    func createIssue(title: String,
                     description: String?,
                     priority: String,
                     assigneeAgentId: String?,
                     auth: Credentials) async -> Bool {
        do {
            let created = try await service.createIssue(title: title,
                                                        description: description,
                                                        priority: priority,
                                                        assigneeAgentId: assigneeAgentId,
                                                        auth: auth)
            issues.insert(created, at: 0)
            messageIsError = false
            message = "Created \(created.identifier ?? "issue")."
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
            resolveQueueItem(key: ReaderQueueItem.key(kind: .approval, subjectID: approvalID))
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
            resolveQueueItem(key: ReaderQueueItem.key(kind: .decision, subjectID: decision.id))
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
            resolveQueueItem(key: ReaderQueueItem.key(kind: .question, subjectID: interactionID))
            var context = contexts[issueID] ?? ReaderIssueContext()
            context.interactions.removeAll { $0.id == interactionID }
            contexts[issueID] = context
            cache.write(context, key: RelayCache.Key.context(issueID))
            messageIsError = false
            message = accept ? "Accepted." : "Declined."
            return true
        } catch {
            show(error)
            return false
        }
    }

    // MARK: - Ops

    /// The company pulse. Each call owns its own failure so one dead route
    /// does not blank the pane.
    func loadOps(auth: Credentials) async {
        opsState = .loading
        var failures: [String] = []
        var snapshot = ops

        do { snapshot.dashboard = try await service.dashboard(auth: auth) }
        catch { failures.append("pulse: \(Self.message(for: error))") }
        do { snapshot.goals = try await service.goals(auth: auth) }
        catch { failures.append("goals: \(Self.message(for: error))") }
        do { snapshot.routines = try await service.routines(auth: auth) }
        catch { failures.append("routines: \(Self.message(for: error))") }
        do { snapshot.activity = try await service.activity(auth: auth) }
        catch { failures.append("activity: \(Self.message(for: error))") }
        do { snapshot.organization = try await service.organization(auth: auth) }
        catch { failures.append("organization: \(Self.message(for: error))") }

        ops = snapshot
        opsError = failures.isEmpty ? nil : failures.joined(separator: "\n")
        opsState = failures.isEmpty ? .loaded : .failed(opsError ?? "Could not read the company.")
    }

    func runRoutine(id: String, auth: Credentials) async -> Bool {
        do {
            try await service.runRoutine(id: id, auth: auth)
            messageIsError = false
            message = "Routine started."
            await loadOps(auth: auth)
            return true
        } catch {
            show(error)
            return false
        }
    }

    func setRoutineTrigger(id: String, enabled: Bool, auth: Credentials) async -> Bool {
        do {
            try await service.setRoutineTrigger(id: id, enabled: enabled, auth: auth)
            messageIsError = false
            message = enabled ? "Routine schedule enabled." : "Routine schedule paused."
            await loadOps(auth: auth)
            return true
        } catch {
            show(error)
            return false
        }
    }

    // MARK: - Run inspector

    /// Open a run. A run already in memory is not refetched: the payload is
    /// large and the user is reading it, not polling it.
    func loadRun(id: String, auth: Credentials, force: Bool = false) async {
        if !force, let existing = runs[id], existing.record != nil, !existing.loading {
            return
        }
        var detail = ReaderRunDetail()
        detail.loading = true
        runs[id] = detail

        do {
            detail.record = try await service.run(id: id, auth: auth)
        } catch {
            detail.error = Self.message(for: error)
        }
        // The events, log and touched issues each own their failure: a run
        // whose log has been rotated away is still worth inspecting.
        detail.events = (try? await service.runEvents(id: id, auth: auth)) ?? []
        detail.log = try? await service.runLog(id: id, auth: auth)
        detail.issues = (try? await service.runIssues(id: id, auth: auth)) ?? []
        detail.loading = false
        runs[id] = detail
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

    static func message(for error: Error) -> String {
        (error as? RelayAPIError)?.errorDescription ?? error.localizedDescription
    }
}

/// The reference data the reader resolves names against.
struct ReaderReference: Codable {
    var agents: [Agent] = []
    var projects: [Project] = []
}
