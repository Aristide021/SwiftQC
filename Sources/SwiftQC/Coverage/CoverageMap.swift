// CoverageMap.swift
// SwiftQC — Swift wrapper around the SanCov edge-count C API.
//
// Usage: compile your test target with `-sanitize-coverage=edge -sanitize=address`
// (or `-sanitize-coverage=edge` alone). SwiftQC then automatically tracks which
// edges were hit and uses that signal to guide generation toward inputs that
// explore new code paths.
//
// Without instrumentation `CoverageMap.isInstrumented` returns `false` and all
// coverage-related logic in PropertyRunner becomes a no-op — zero overhead.

import SwiftQCSanCov

/// Read-only access to the SanCov edge-coverage state for the running binary.
public enum CoverageMap {

    /// `true` when the binary was compiled with SanCov and the init callback fired.
    public static var isInstrumented: Bool {
        swiftqc_sancov_is_instrumented() != 0
    }

    /// Total unique edges seen since program start. Monotonically increasing.
    public static var totalEdges: Int {
        Int(swiftqc_sancov_total_edges())
    }

    /// Total instrumented edges present in the binary (== guard count).
    public static var totalGuards: Int {
        Int(swiftqc_sancov_guard_count())
    }

    /// Captures the current edge count for later comparison.
    public static func snapshot() -> EdgeSnapshot {
        EdgeSnapshot(edgeCount: totalEdges)
    }

    /// Number of new unique edges hit since `snapshot` was taken.
    public static func newEdgeCount(since snapshot: EdgeSnapshot) -> Int {
        max(0, totalEdges - snapshot.edgeCount)
    }
}

/// A lightweight point-in-time record of the edge-coverage count.
public struct EdgeSnapshot: Sendable {
    public let edgeCount: Int
}
