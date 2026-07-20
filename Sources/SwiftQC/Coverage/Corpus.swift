// Corpus.swift
// SwiftQC — stores choice sequences that discovered new coverage edges.
//
// The corpus is used by PropertyRunner when coverage guidance is active:
// inputs that hit new edges are saved, then occasionally replayed (with light
// mutation) as seeds for subsequent test cases — steering generation toward
// under-explored code paths.

/// Accumulates choice sequences that discovered at least one new coverage edge.
final class Corpus: @unchecked Sendable {

    private var entries: [[ChoiceNode]] = []

    /// Whether any interesting inputs have been collected.
    var isEmpty: Bool { entries.isEmpty }

    /// Number of corpus entries.
    var count: Int { entries.count }

    /// Saves a choice sequence that yielded new coverage.
    func add(_ choices: [ChoiceNode]) {
        // Cap corpus size to avoid unbounded memory growth.
        if entries.count >= 1_000 { entries.removeFirst() }
        entries.append(choices)
    }

    /// Returns a random corpus entry, or `nil` if the corpus is empty.
    func randomEntry() -> [ChoiceNode]? {
        guard !entries.isEmpty else { return nil }
        let idx = Int.random(in: 0..<entries.count)
        return entries[idx]
    }
}
