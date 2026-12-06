import XCTest
@testable import Relay

/// The Ops sub-panes are a set of independent sections, and the rule that
/// keeps them usable is that one dead route cannot blank the pane. These
/// tests are that rule, exercised on the pure folding the loaders share, so
/// they hold for every pane rather than for one pane's endpoints.
@MainActor
final class RelayPaneTests: XCTestCase {

    private struct Boom: LocalizedError {
        let label: String
        var errorDescription: String? { "\(label) is down" }
    }

    /// The day-one break: a pane whose second route fails must still show
    /// the sections that answered, and must name the route that did not.
    func testOneFailedSectionLeavesTheOthersOnScreen() {
        var failures: [String] = []
        var summary: String?
        var rows: [String] = ["kept"]

        RelayStore.fold(Result<String, Error>.success("spend"), label: "spend", into: &failures) { summary = $0 }
        RelayStore.fold(Result<[String], Error>.failure(Boom(label: "by agent")),
                        label: "spend by agent",
                        into: &failures) { rows = $0 }

        XCTAssertEqual(summary, "spend")
        XCTAssertEqual(rows, ["kept"], "a failed section must not clear what already answered")
        XCTAssertEqual(failures, ["spend by agent: by agent is down"])
        XCTAssertEqual(RelayStore.paneError(failures), "spend by agent: by agent is down")
    }

    func testEveryFailureIsReportedOnItsOwnLine() {
        var failures: [String] = []
        RelayStore.fold(Result<String, Error>.failure(Boom(label: "a")), label: "a", into: &failures) { _ in }
        RelayStore.fold(Result<String, Error>.failure(Boom(label: "b")), label: "b", into: &failures) { _ in }

        XCTAssertEqual(RelayStore.paneError(failures), "a: a is down\nb: b is down")
    }

    func testAPaneThatFullyAnsweredReportsNoError() {
        var failures: [String] = []
        var applied = 0
        RelayStore.fold(Result<Int, Error>.success(1), label: "one", into: &failures) { applied += $0 }
        RelayStore.fold(Result<Int, Error>.success(2), label: "two", into: &failures) { applied += $0 }

        XCTAssertEqual(applied, 3)
        XCTAssertNil(RelayStore.paneError(failures))
    }

    /// A capture must never throw past the pane: a pane that lets one route's
    /// error escape blanks every other section with it.
    func testCaptureTurnsAThrowIntoAFailure() async {
        let failed = await RelayStore.capture { () async throws -> Int in throw Boom(label: "route") }
        switch failed {
        case .success:
            XCTFail("a throwing call must not come back as a success")
        case .failure(let error):
            XCTAssertEqual(RelayStore.message(for: error), "route is down")
        }

        let succeeded = await RelayStore.capture { 7 }
        XCTAssertEqual(try? succeeded.get(), 7)
    }
}
