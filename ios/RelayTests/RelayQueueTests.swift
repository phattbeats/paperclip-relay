import XCTest
@testable import Relay

/// The queue is built from three endpoints that overlap. These tests are the
/// contract for that overlap: one board object is one card, the answerable
/// copy wins, and the order puts what is required of the user first.
@MainActor
final class RelayQueueTests: XCTestCase {

    private func attention(_ items: [AttentionItem]) -> AttentionResponse {
        AttentionResponse(companyId: "company",
                          generatedAt: nil,
                          totalCount: items.count,
                          deskBadgeCount: items.count,
                          countsBySourceKind: nil,
                          items: items,
                          nextCursor: nil,
                          viewCounts: nil)
    }

    private func item(id: String,
                      sourceKind: String,
                      subjectID: String,
                      title: String,
                      severity: String? = nil,
                      required: Bool? = nil,
                      createdAt: String? = nil) -> AttentionItem {
        AttentionItem(id: id,
                      sourceKind: sourceKind,
                      subject: AttentionSubject(kind: sourceKind,
                                                id: subjectID,
                                                identifier: nil,
                                                title: title,
                                                status: nil,
                                                href: nil,
                                                metadata: nil),
                      whyNow: nil,
                      severity: severity,
                      required: required,
                      inlineResolvable: nil,
                      decisionVerbs: nil,
                      relatedIssue: nil,
                      createdAt: createdAt,
                      updatedAt: createdAt,
                      activityAt: createdAt,
                      rank: nil)
    }

    private func approval(id: String) -> Approval {
        Approval(id: id,
                 type: "request_board_approval",
                 status: "pending",
                 payload: nil,
                 requestedByAgentId: nil,
                 requestedByUserId: nil,
                 createdAt: nil,
                 updatedAt: nil,
                 decidedAt: nil,
                 decisionNote: nil)
    }

    private func decision(id: String, title: String) -> Decision {
        Decision(id: id,
                 title: title,
                 body: nil,
                 status: "open",
                 ruleKey: nil,
                 originIssueId: nil,
                 originAgentId: nil,
                 createdAt: nil,
                 options: [DecisionOption(id: "yes", label: "Yes", description: nil, freeText: nil)])
    }

    /// The attention feed and the approvals list both describe the same
    /// pending approval. The user must see one card.
    func testApprovalInBothSourcesAppearsOnce() {
        let queue = RelayStore.makeQueue(
            attention: attention([item(id: "att-1", sourceKind: "approval", subjectID: "ap-1", title: "Ship it")]),
            approvals: [approval(id: "ap-1")],
            decisions: [])

        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.first?.kind, .approval)
        XCTAssertEqual(queue.first?.approvalID, "ap-1")
        XCTAssertEqual(queue.first?.key, "approval|ap-1")
    }

    /// A decision named by the attention feed is dropped in favour of the
    /// decisions-list copy, which is the one carrying the options. A decision
    /// card without options cannot be answered.
    func testDecisionPrefersTheCopyWithOptions() {
        let queue = RelayStore.makeQueue(
            attention: attention([item(id: "att-2", sourceKind: "decision", subjectID: "dec-1", title: "Pick a model")]),
            approvals: [],
            decisions: [decision(id: "dec-1", title: "Pick a model")])

        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.first?.kind, .decision)
        XCTAssertEqual(queue.first?.decision?.options?.count, 1)
    }

    func testResolvedItemsStaySuppressed() {
        let queue = RelayStore.makeQueue(
            attention: attention([item(id: "att-1", sourceKind: "approval", subjectID: "ap-1", title: "Ship it")]),
            approvals: [approval(id: "ap-1")],
            decisions: [],
            resolved: ["approval|ap-1"])

        XCTAssertTrue(queue.isEmpty)
    }

    func testRequiredAndUrgentItemsSortFirst() {
        let queue = RelayStore.makeQueue(
            attention: attention([
                item(id: "att-review", sourceKind: "review", subjectID: "iss-1", title: "Review", createdAt: "2026-12-06T10:00:00.000Z"),
                item(id: "att-blocked", sourceKind: "blocker_attention", subjectID: "iss-2", title: "Blocked", severity: "high", createdAt: "2026-12-05T10:00:00.000Z"),
                item(id: "att-required", sourceKind: "approval", subjectID: "ap-9", title: "Required", required: true, createdAt: "2026-12-01T10:00:00.000Z"),
            ]),
            approvals: [],
            decisions: [])

        XCTAssertEqual(queue.map(\.title), ["Required", "Blocked", "Review"])
    }

    func testRecencyBreaksTiesWithinAKind() {
        let queue = RelayStore.makeQueue(
            attention: attention([
                item(id: "att-old", sourceKind: "approval", subjectID: "ap-1", title: "Old", createdAt: "2026-12-01T10:00:00.000Z"),
                item(id: "att-new", sourceKind: "approval", subjectID: "ap-2", title: "New", createdAt: "2026-12-06T10:00:00.000Z"),
            ]),
            approvals: [],
            decisions: [])

        XCTAssertEqual(queue.map(\.title), ["New", "Old"])
    }

    func testEmptySourcesProduceAnEmptyQueue() {
        XCTAssertTrue(RelayStore.makeQueue(attention: attention([]), approvals: [], decisions: []).isEmpty)
    }
}
