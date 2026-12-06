import XCTest
@testable import Relay

/// The cache is the reason the app opens readable with no network, so its
/// failure modes are the ones worth pinning: a foreign schema must be
/// discarded rather than decoded, a torn file must be dropped rather than
/// trusted, and a saved value must always know how old it is.
final class RelayCacheTests: XCTestCase {
    private var directory: URL!
    private var cache: RelayCache!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("relay-cache-tests-\(UUID().uuidString)", isDirectory: true)
        cache = RelayCache(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRoundTripsAValueWithItsTimestamp() throws {
        let fetchedAt = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(cache.write(["a", "b"], key: "board-active", fetchedAt: fetchedAt))

        let entry = cache.read("board-active", as: [String].self)
        XCTAssertEqual(entry?.value, ["a", "b"])
        XCTAssertEqual(entry?.schemaVersion, RelayCache.schemaVersion)
        XCTAssertEqual(entry?.fetchedAt.timeIntervalSince1970 ?? 0, fetchedAt.timeIntervalSince1970, accuracy: 1)
    }

    func testMissingKeyReadsAsNil() {
        XCTAssertNil(cache.read("nothing-here", as: [String].self))
    }

    /// The day-one break: a payload written by another schema version must be
    /// dropped, not decoded into a shape it was never written in.
    func testForeignSchemaIsDiscarded() throws {
        let url = cache.fileURL(for: "queue")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let foreign = RelayCacheEntry(schemaVersion: RelayCache.schemaVersion + 1,
                                      fetchedAt: Date(),
                                      value: ["stale"])
        try encoder.encode(foreign).write(to: url)

        XCTAssertNil(cache.read("queue", as: [String].self))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "a foreign-schema file must be deleted, not left to fail again next launch")
    }

    func testCorruptFileIsDiscarded() throws {
        let url = cache.fileURL(for: "queue")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("this is not json".utf8).write(to: url)

        XCTAssertNil(cache.read("queue", as: [String].self))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testKeyIsSanitizedIntoAFilename() {
        let url = cache.fileURL(for: "context/../../etc/passwd")
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, directory.lastPathComponent)
        XCTAssertFalse(url.path.contains(".."))
    }

    func testPruneKeepsTheNewestContexts() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for index in 0..<6 {
            cache.write(ReaderIssueContext(loading: false),
                        key: RelayCache.Key.context("issue-\(index)"),
                        fetchedAt: base.addingTimeInterval(TimeInterval(index) * 60))
        }
        let dropped = cache.pruneContexts(keeping: 3)
        XCTAssertEqual(dropped, 3)
        XCTAssertNotNil(cache.read(RelayCache.Key.context("issue-5"), as: ReaderIssueContext.self))
        XCTAssertNotNil(cache.read(RelayCache.Key.context("issue-4"), as: ReaderIssueContext.self))
        XCTAssertNotNil(cache.read(RelayCache.Key.context("issue-3"), as: ReaderIssueContext.self))
        XCTAssertNil(cache.read(RelayCache.Key.context("issue-0"), as: ReaderIssueContext.self))
    }

    func testPolicyCallsAnOldValueStale() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertFalse(RelayCachePolicy.isStale(fetchedAt: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(RelayCachePolicy.isStale(fetchedAt: now.addingTimeInterval(-3600), now: now))
    }

    /// Two companies on one phone must not read each other's saved board.
    /// The namespace is the whole reason this cannot happen.
    func testTwoCompaniesDoNotShareAKey() throws {
        let companyA = RelayCache.Key.namespace("company-a")
        let companyB = RelayCache.Key.namespace("company-b")

        XCTAssertTrue(cache.write(["a"], key: RelayCache.Key.board(.active, namespace: companyA)))
        XCTAssertTrue(cache.write(["b"], key: RelayCache.Key.board(.active, namespace: companyB)))

        XCTAssertEqual(cache.read(RelayCache.Key.board(.active, namespace: companyA), as: [String].self)?.value, ["a"])
        XCTAssertEqual(cache.read(RelayCache.Key.board(.active, namespace: companyB), as: [String].self)?.value, ["b"])
    }

    /// Pruning one company's contexts must not delete another company's.
    func testPruneOnlyTouchesItsOwnNamespace() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let companyA = RelayCache.Key.namespace("company-a")
        let companyB = RelayCache.Key.namespace("company-b")
        for index in 0..<4 {
            cache.write(ReaderIssueContext(loading: false),
                        key: RelayCache.Key.context("issue-\(index)", namespace: companyA),
                        fetchedAt: base.addingTimeInterval(TimeInterval(index) * 60))
            cache.write(ReaderIssueContext(loading: false),
                        key: RelayCache.Key.context("issue-\(index)", namespace: companyB),
                        fetchedAt: base.addingTimeInterval(TimeInterval(index) * 60))
        }

        let dropped = cache.pruneContexts(keeping: 2, prefix: RelayCache.Key.contextPrefix(namespace: companyA))
        XCTAssertEqual(dropped, 2)
        XCTAssertNil(cache.read(RelayCache.Key.context("issue-0", namespace: companyA), as: ReaderIssueContext.self))
        for index in 0..<4 {
            XCTAssertNotNil(cache.read(RelayCache.Key.context("issue-\(index)", namespace: companyB),
                                       as: ReaderIssueContext.self),
                            "another company's context must survive this company's prune")
        }
    }

    /// Signing out of one company must not throw away another's saved copy.
    func testRemoveNamespaceLeavesOtherCompaniesAlone() throws {
        let companyA = RelayCache.Key.namespace("company-a")
        let companyB = RelayCache.Key.namespace("company-b")
        cache.write(["a"], key: RelayCache.Key.queue(namespace: companyA))
        cache.write(["b"], key: RelayCache.Key.queue(namespace: companyB))

        cache.removeNamespace(companyA)

        XCTAssertNil(cache.read(RelayCache.Key.queue(namespace: companyA), as: [String].self))
        XCTAssertEqual(cache.read(RelayCache.Key.queue(namespace: companyB), as: [String].self)?.value, ["b"])
    }
}
