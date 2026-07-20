import XCTest
@testable import SwiftQC

final class TUITests: XCTestCase {

    // Spy that records every RunEvent emitted during a forAll run.
    final class EventSpy: @unchecked Sendable {
        var events: [RunEvent] = []
        func record(_ e: RunEvent) { events.append(e) }
    }

    private func collectEvents(
        count: Int = 20,
        _ body: @escaping (Int) async throws -> Void
    ) async -> [RunEvent] {
        let spy = EventSpy()
        let (stream, continuation) = AsyncStream<RunEvent>.makeStream()

        let collectTask = Task {
            for await event in stream {
                spy.record(event)
            }
        }

        await RunObserver.$continuation.withValue(continuation) {
            _ = await forAll("tui test", count: count, { (n: Int) in
                try await body(n)
            }, Int.self)
        }
        continuation.finish()
        await collectTask.value
        return spy.events
    }

    // MARK: - started

    func testRunEvent_started_isFirst() async {
        let events = await collectEvents(count: 10) { _ in }
        XCTAssertEqual(events.first.map { if case .started = $0 { return true }; return false }, true)
    }

    func testRunEvent_started_hasCorrectPlannedCount() async {
        let events = await collectEvents(count: 42) { _ in }
        if case .started(_, let planned, _) = events.first! {
            XCTAssertEqual(planned, 42)
        } else {
            XCTFail("Expected .started as first event")
        }
    }

    // MARK: - iteration

    func testRunEvent_iteration_countMatchesRuns() async {
        let events = await collectEvents(count: 15) { _ in }
        let iterations = events.filter { if case .iteration = $0 { return true }; return false }
        XCTAssertEqual(iterations.count, 15)
    }

    func testRunEvent_iteration_indicesAreSequential() async {
        let events = await collectEvents(count: 10) { _ in }
        let indices = events.compactMap { e -> Int? in
            if case .iteration(let i, _, _) = e { return i }; return nil
        }
        XCTAssertEqual(indices, Array(0..<10))
    }

    // MARK: - distributionSnapshot

    func testRunEvent_distributionSnapshot_emittedAtInterval() async {
        let events = await collectEvents(count: 100) { (n: Int) in
            collect(n >= 0 ? "non-negative" : "negative")
        }
        let snapshots = events.filter { if case .distributionSnapshot = $0 { return true }; return false }
        // With count=100 and snapshotInterval=10, expect ~10 snapshots
        XCTAssertGreaterThanOrEqual(snapshots.count, 5)
    }

    // MARK: - succeeded

    func testRunEvent_succeeded_isLast_onSuccess() async {
        let events = await collectEvents(count: 10) { _ in }
        XCTAssertEqual(events.last.map { if case .succeeded = $0 { return true }; return false }, true)
    }

    func testRunEvent_succeeded_iterationCount() async {
        let events = await collectEvents(count: 10) { _ in }
        if case .succeeded(let iters, _, _, _, _) = events.last! {
            XCTAssertEqual(iters, 10)
        } else {
            XCTFail("Expected .succeeded as last event")
        }
    }

    // MARK: - falsified + shrinkStarted + shrinkImproved

    func testRunEvent_falsified_emittedOnFailure() async {
        let events = await collectEvents(count: 10) { (n: Int) in
            if n > Int.min { throw TestFailureError(message: "always fails") }
        }
        let falsified = events.filter { if case .falsified = $0 { return true }; return false }
        XCTAssertEqual(falsified.count, 1)
    }

    func testRunEvent_shrinkStarted_beforeFalsified() async {
        let events = await collectEvents(count: 10) { (n: Int) in
            if n > Int.min { throw TestFailureError(message: "always fails") }
        }
        let shrinkIdx = events.firstIndex { if case .shrinkStarted = $0 { return true }; return false }
        let falsifiedIdx = events.firstIndex { if case .falsified = $0 { return true }; return false }
        XCTAssertNotNil(shrinkIdx)
        XCTAssertNotNil(falsifiedIdx)
        if let s = shrinkIdx, let f = falsifiedIdx { XCTAssertLessThan(s, f) }
    }

    func testRunEvent_noFalsified_whenPropertyPasses() async {
        let events = await collectEvents(count: 10) { _ in }
        let falsified = events.filter { if case .falsified = $0 { return true }; return false }
        XCTAssertTrue(falsified.isEmpty)
    }
}
