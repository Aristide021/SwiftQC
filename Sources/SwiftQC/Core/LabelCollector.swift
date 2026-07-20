// LabelCollector.swift
// SwiftQC — per-test label collection for distribution statistics

// MARK: - Collector

/// Accumulates labels for a single test-case execution.
///
/// Injected via task-local storage before each test case so `collect(_:)`
/// and `classify(_:_:)` can write to it without threading a context object
/// through every property closure.
final class LabelCollector: @unchecked Sendable {
    private var _labels: [String] = []

    func add(_ label: String) {
        _labels.append(label)
    }

    /// Deduplicated labels collected during this test case.
    var labels: Set<String> {
        Set(_labels)
    }
}

// MARK: - Task-local injection

enum LabelContext {
    @TaskLocal static var collector: LabelCollector? = nil
}

// MARK: - Distribution summary

/// A summary of how labels were distributed across all test cases in a run.
public struct LabelDistribution: Sendable {

    /// One entry in the distribution.
    public struct Entry: Sendable {
        /// The label string.
        public let label: String
        /// Number of test cases that carried this label.
        public let count: Int
        /// Percentage of all test cases that carried this label (0–100).
        public let percentage: Double
    }

    /// Entries sorted by percentage descending.
    public let entries: [Entry]
    /// Total number of test cases that ran successfully.
    public let totalTestsRun: Int

    /// `true` when no `collect` or `classify` calls were made during the run.
    public var isEmpty: Bool { entries.isEmpty }

    /// Public initializer — used by the TUI renderer to create empty initial state.
    public init(entries: [Entry], totalTestsRun: Int) {
        self.entries = entries
        self.totalTestsRun = totalTestsRun
    }

    /// Builds a distribution from per-test label sets collected across all runs.
    static func compute(from testLabels: [Set<String>], totalTestsRun: Int) -> LabelDistribution {
        var counts: [String: Int] = [:]
        for labels in testLabels {
            for label in labels {
                counts[label, default: 0] += 1
            }
        }
        let divisor = Double(max(1, totalTestsRun))
        let entries = counts
            .map { label, count in
                Entry(label: label, count: count, percentage: Double(count) / divisor * 100.0)
            }
            .sorted { $0.percentage > $1.percentage }
        return LabelDistribution(entries: entries, totalTestsRun: totalTestsRun)
    }
}
