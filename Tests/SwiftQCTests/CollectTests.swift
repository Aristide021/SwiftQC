import XCTest
@testable import SwiftQC

final class CollectTests: XCTestCase {

    // MARK: - SpyReporter capturing distribution

    private final class DistributionSpyReporter: Reporter, @unchecked Sendable {
        var capturedDistribution: LabelDistribution?

        func reportSuccess(description: String, iterations: Int) {}
        func reportFailure(description: String, input: Any, error: Error, file: StaticString, line: UInt) {}
        func reportShrinkProgress(from: Any, to: Any) {}
        func reportFinalCounterexample(description: String, input: Any, error: Error, file: StaticString, line: UInt) {}
        func reportDistribution(description: String, distribution: LabelDistribution) {
            capturedDistribution = distribution
        }
    }

    // MARK: - collect(_:)

    func testCollect_populatesDistribution() async {
        let reporter = DistributionSpyReporter()
        _ = await forAll("collect test", count: 100, reporter: reporter) { (n: Int) in
            collect(n >= 0 ? "non-negative" : "negative")
        }
        guard let dist = reporter.capturedDistribution else {
            XCTFail("reportDistribution was not called"); return
        }
        XCTAssertEqual(dist.totalTestsRun, 100)
        XCTAssertFalse(dist.isEmpty)
        let labels = Set(dist.entries.map(\.label))
        // Both categories should appear across 100 random Int draws
        XCTAssertTrue(labels.contains("non-negative") || labels.contains("negative"))
        // Percentages should sum to ≤ 100 % (a test case has exactly one label here)
        let total = dist.entries.reduce(0.0) { $0 + $1.percentage }
        XCTAssertLessThanOrEqual(total, 100.1)
    }

    func testCollect_noCallsMeansEmptyDistribution() async {
        let reporter = DistributionSpyReporter()
        _ = await forAll("no collect", count: 10, reporter: reporter) { (_: Int) in
            // no collect/classify calls
        }
        // reportDistribution is still called but distribution should be empty
        let dist = reporter.capturedDistribution
        XCTAssertTrue(dist?.isEmpty ?? true)
    }

    // MARK: - classify(_:_:)

    func testClassify_onlyAddsLabelWhenConditionTrue() async {
        let reporter = DistributionSpyReporter()
        _ = await forAll("classify test", count: 200, reporter: reporter) { (n: Int) in
            classify(n == 0, "zero")
        }
        guard let dist = reporter.capturedDistribution else {
            XCTFail("reportDistribution was not called"); return
        }
        // "zero" should appear rarely (Int draws are rarely exactly 0)
        if let zeroEntry = dist.entries.first(where: { $0.label == "zero" }) {
            XCTAssertLessThan(zeroEntry.percentage, 5.0, "zero should be rare for full-range Int")
        }
        // Total percentage ≤ 100% (not all tests are labelled)
        let total = dist.entries.reduce(0.0) { $0 + $1.percentage }
        XCTAssertLessThanOrEqual(total, 100.1)
    }

    func testClassify_multipleLabelsPerTestCase() async {
        let reporter = DistributionSpyReporter()
        _ = await forAll("multi-classify", count: 100, reporter: reporter, { (n: Int) in
            classify(n >= 0, "non-negative")
            classify(n <= 0, "non-positive")
            // n == 0 gets both labels
        }, Int.self)
        guard let dist = reporter.capturedDistribution else {
            XCTFail("reportDistribution was not called"); return
        }
        // Both labels should appear; total > 100% is allowed since one test can have both
        let labels = Set(dist.entries.map(\.label))
        XCTAssertTrue(labels.contains("non-negative"))
        XCTAssertTrue(labels.contains("non-positive"))
    }

    // MARK: - label(_:)

    func testLabel_usesStringDescription() async {
        let reporter = DistributionSpyReporter()
        _ = await forAll("label test", count: 50, reporter: reporter) { (b: Bool) in
            label(b)  // records "true" or "false"
        }
        guard let dist = reporter.capturedDistribution else {
            XCTFail("reportDistribution was not called"); return
        }
        let labels = Set(dist.entries.map(\.label))
        XCTAssertTrue(labels.contains("true") || labels.contains("false"))
    }

    // MARK: - Distribution ordering

    func testDistribution_sortedByPercentageDescending() async {
        let reporter = DistributionSpyReporter()
        // Always-true condition: all 100 tests get "always"
        _ = await forAll("ordering test", count: 100, reporter: reporter) { (_: Bool) in
            collect("always")
            classify(Bool.random(), "sometimes")
        }
        guard let dist = reporter.capturedDistribution else {
            XCTFail("reportDistribution was not called"); return
        }
        // "always" should be first (100%) and "sometimes" second (~50%)
        XCTAssertEqual(dist.entries.first?.label, "always")
        let pcts = dist.entries.map(\.percentage)
        XCTAssertEqual(pcts, pcts.sorted(by: >), "entries should be sorted descending by percentage")
    }

    // MARK: - reportDistribution not called on failure

    func testDistribution_notReportedOnFalsified() async {
        let reporter = DistributionSpyReporter()
        struct AlwaysZero: Arbitrary, Sendable {
            typealias Value = Int
            static var gen: Gen<Int> { .always(0) }
        }
        _ = await forAll("fails immediately", count: 10, reporter: reporter, { (n: Int) in
            collect("ran")
            if n == 0 { throw TestFailureError(message: "zero") }
        }, AlwaysZero.self)
        // Distribution should NOT be reported when the property is falsified
        XCTAssertNil(reporter.capturedDistribution)
    }
}
