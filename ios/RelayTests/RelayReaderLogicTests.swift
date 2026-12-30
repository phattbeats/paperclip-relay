import XCTest
@testable import Relay

/// Paging and prefetch are the two rules that decide whether a long list
/// feels like a list. Both are pure, so both are tested without a network.
@MainActor
final class RelayReaderLogicTests: XCTestCase {

    private func issue(_ index: Int) -> Issue {
        Issue(id: "issue-\(index)", identifier: "PHA-\(index)", title: "Issue \(index)", status: "todo")
    }

    private func issues(_ count: Int) -> [Issue] {
        (0..<count).map(issue)
    }

    func testABlankCompanyIsSignedInButNotReady() {
        var auth = Credentials(baseURL: "https://board.example", companyId: "",
                               boardToken: nil, sessionCookie: "cookie")
        XCTAssertTrue(auth.isConfigured)
        XCTAssertFalse(auth.isReady)
        auth.companyId = "company-1"
        XCTAssertTrue(auth.isReady)
        auth.sessionCookie = nil
        XCTAssertFalse(auth.isReady)
    }

    func testCompanyChoicesSkipArchivedAndSortByName() {
        let b = Company(id: "2", name: "Beta", issuePrefix: "BET", status: "active")
        let a = Company(id: "1", name: "alpha", issuePrefix: "ALP", status: nil)
        let old = Company(id: "3", name: "Aged", issuePrefix: "AGE", status: "archived")
        XCTAssertEqual(Company.selectable(in: [b, old, a]).map(\.id), ["1", "2"])
        XCTAssertTrue(Company.selectable(in: [old]).isEmpty)
    }

    func testCompanyWithoutANameShowsItsPrefix() {
        XCTAssertEqual(Company(id: "1", name: "", issuePrefix: "PHA", status: nil).displayName, "PHA")
        XCTAssertEqual(Company(id: "1", name: nil, issuePrefix: nil, status: nil).displayName, "1")
    }

    func testPagingStartsBeforeTheLastRow() {
        let rows = issues(50)
        XCTAssertFalse(RelayStore.shouldLoadMore(after: rows[10], in: rows, hasMore: true, loading: false))
        XCTAssertTrue(RelayStore.shouldLoadMore(after: rows[45], in: rows, hasMore: true, loading: false))
        XCTAssertTrue(RelayStore.shouldLoadMore(after: rows[49], in: rows, hasMore: true, loading: false))
    }

    func testPagingStopsAtTheEndAndWhileLoading() {
        let rows = issues(50)
        XCTAssertFalse(RelayStore.shouldLoadMore(after: rows[49], in: rows, hasMore: false, loading: false))
        XCTAssertFalse(RelayStore.shouldLoadMore(after: rows[49], in: rows, hasMore: true, loading: true))
    }

    func testPagingIgnoresAnIssueThatIsNotInTheList() {
        let rows = issues(5)
        XCTAssertFalse(RelayStore.shouldLoadMore(after: issue(99), in: rows, hasMore: true, loading: false))
    }

    func testPrefetchWarmsTheNextIssues() {
        let rows = issues(10)
        XCTAssertEqual(RelayPrefetchPlan.neighbours(of: "issue-2", in: rows),
                       ["issue-3", "issue-4", "issue-5"])
    }

    func testPrefetchSkipsWhatIsAlreadyLoaded() {
        let rows = issues(10)
        XCTAssertEqual(RelayPrefetchPlan.neighbours(of: "issue-2", in: rows, alreadyLoaded: ["issue-3"]),
                       ["issue-4", "issue-5"])
    }

    func testPrefetchStopsAtTheEndOfTheList() {
        let rows = issues(4)
        XCTAssertEqual(RelayPrefetchPlan.neighbours(of: "issue-2", in: rows), ["issue-3"])
        XCTAssertTrue(RelayPrefetchPlan.neighbours(of: "issue-3", in: rows).isEmpty)
    }

    func testPrefetchIgnoresAnUnknownIssue() {
        XCTAssertTrue(RelayPrefetchPlan.neighbours(of: "nope", in: issues(5)).isEmpty)
    }

    /// A queue item's key is what deduplication and the resolved-set are
    /// built on, so two endpoints naming the same object must produce one key.
    func testQueueKeysAreStableAcrossSources() {
        XCTAssertEqual(ReaderQueueItem.key(kind: .approval, subjectID: "ap-1"), "approval|ap-1")
        XCTAssertNotEqual(ReaderQueueItem.key(kind: .approval, subjectID: "ap-1"),
                          ReaderQueueItem.key(kind: .question, subjectID: "ap-1"))
    }
}
