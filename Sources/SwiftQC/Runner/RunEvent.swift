// RunEvent.swift
// SwiftQC — structured event stream for TUI and external observers.
//
// PropertyRunner emits RunEvents via RunObserver (task-local channel).
// The TUI consumes them on its own isolated Task at a rate-limited render loop.
// Library users who don't use the TUI pay zero cost — the nil-continuation
// fast path in RunObserver.emit() is a single branch with no allocation.

/// A structured event emitted by `PropertyRunner` during a test run.
///
/// Events flow through an `AsyncStream<RunEvent>` set up by the observer
/// (typically the TUI renderer or a test spy). The stream is accessed via
/// `RunObserver.$continuation` task-local storage.
public enum RunEvent: Sendable {

    // ── Lifecycle ────────────────────────────────────────────────────────────

    /// Emitted once at the start of a `forAll` call.
    case started(description: String, planned: Int, seed: UInt64)

    /// Emitted when multiple properties run in sequence (inference mode).
    case propertyStarted(description: String, index: Int, total: Int)

    // ── Per-iteration ─────────────────────────────────────────────────────────

    /// Emitted after each successful test iteration.
    case iteration(index: Int, edgesCovered: Int, corpusSize: Int)

    /// Emitted when an iteration discovered at least one new coverage edge.
    case coverageGrew(iteration: Int, newEdges: Int)

    /// Emitted when a choice sequence was saved to the corpus.
    /// Distinct from `coverageGrew` — same moment now, but not always
    /// once mutation is introduced.
    case corpusEntrySaved(iteration: Int, corpusSize: Int)

    /// Periodic snapshot of the label distribution as it builds.
    /// Emitted every `max(1, planned / 10)` iterations so the TUI can
    /// show distribution evolving in real time, not just at the end.
    case distributionSnapshot(iteration: Int, distribution: LabelDistribution)

    // ── Shrinking ─────────────────────────────────────────────────────────────

    /// Emitted when shrinking begins on the initial failing input.
    case shrinkStarted(inputDescription: String)

    /// Emitted when shrinking finds a strictly smaller failing input.
    /// The TUI shows this; rejected candidates do NOT get their own event —
    /// that would cause terminal flicker at high shrink rates.
    case shrinkImproved(from: String, to: String, step: Int)

    // ── Terminal ──────────────────────────────────────────────────────────────

    /// Emitted after all planned iterations pass.
    case succeeded(
        iterations: Int,
        distribution: LabelDistribution,
        edgesCovered: Int,
        totalGuards: Int,
        corpusSize: Int
    )

    /// Emitted after shrinking completes on a falsified property.
    case falsified(
        inputDescription: String,
        errorDescription: String,
        shrinks: Int,
        seed: UInt64
    )
}
