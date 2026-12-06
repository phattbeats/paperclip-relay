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
}
