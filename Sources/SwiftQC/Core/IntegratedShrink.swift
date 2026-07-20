// IntegratedShrink.swift
// SwiftQC — shortlex shrinking over choice sequences
//
// Analogous to Hypothesis's Shrinker class. Applies a series of passes over the
// recorded [ChoiceNode] sequence until no further reduction is possible.
//
// A candidate sequence is "valid" if:
//   1. Replaying it through the generator produces a value without throwing StopTest.
//   2. The property still fails on that value.
//
// The ordering is shortlex: shorter sequences first, then lexicographically smaller
// node indices. This matches Hypothesis's canonical notion of "simpler".

/// Shrinks a failing `[ChoiceNode]` sequence to a shortlex-minimal counterexample.
struct IntegratedShrinker<Value: Sendable> {
    typealias DrawRange = (start: Int, end: Int)
    struct ReplayObservation {
        let value: Value
        let draws: [DrawRange]
    }

    /// Re-runs the generator from a choice sequence.
    /// Returns `nil` if the sequence is invalid (StopTest was thrown).
    let replay: ([ChoiceNode]) -> ReplayObservation?

    /// Returns `true` if the property still fails on this value.
    let stillFails: (Value) async -> Bool

    /// Called each time a strictly smaller failing input is found. (step is 1-based)
    var onImproved: (@Sendable (Value, Int) async -> Void)?

    // MARK: - Entry point

    /// Runs all shrink passes until convergence.
    /// Returns the minimal failing node sequence found, along with the total shrink steps.
    func run(from initial: [ChoiceNode], initialDraws: [DrawRange] = []) async -> (nodes: [ChoiceNode], steps: Int) {
        var best = initial
        var bestDraws = initialDraws
        var step = 0
        if bestDraws.isEmpty, let observed = replay(initial) {
            bestDraws = observed.draws
        }

        var madeProgress = true
        while madeProgress {
            guard !Task.isCancelled else { break }
            madeProgress = false

            // Pass 1: delete contiguous chunks anywhere in the sequence.
            if let improved = await deletePass(from: best, draws: bestDraws) {
                best = improved.nodes
                bestDraws = improved.draws
                step += 1
                if let onImproved, let obs = replay(best) {
                    await onImproved(obs.value, step)
                }
                madeProgress = true
                continue
            }

            // Pass 2: zero out individual choices (replace with shrink target).
            if let improved = await zeroPass(from: best, draws: bestDraws) {
                best = improved.nodes
                bestDraws = improved.draws
                step += 1
                if let onImproved, let obs = replay(best) {
                    await onImproved(obs.value, step)
                }
                madeProgress = true
                continue
            }

            // Pass 3: binary search for the smallest valid index per choice.
            if let improved = await minimizePass(from: best) {
                best = improved.nodes
                bestDraws = improved.draws
                step += 1
                if let onImproved, let obs = replay(best) {
                    await onImproved(obs.value, step)
                }
                madeProgress = true
                continue
            }
        }

        return (best, step)
    }

    // MARK: - Pass 1: delete chunks

    private func deletePass(from nodes: [ChoiceNode], draws: [DrawRange]) async -> Accepted? {
        let n = nodes.count
        guard n > 0 else { return nil }

        // Prefer deleting entire recorded draw regions first (generator-directed).
        for range in normalizedDrawRanges(draws, limit: n).sorted(by: { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.lowerBound > rhs.lowerBound
        }) {
            var candidate = nodes
            candidate.removeSubrange(range)
            if let accepted = await accept(candidate) {
                return accepted
            }
        }

        // Try deleting chunks of size 1, 2, 4, 8, … starting from the end, then
        // sweep forward. This prioritises shorter sequences (first shortlex criterion).
        var chunkSize = 1
        while chunkSize <= n {
            // Sweep from the back so removing a chunk doesn't shift earlier indices.
            var start = n - chunkSize
            while start >= 0 {
                let end = start + chunkSize
                var candidate = nodes
                candidate.removeSubrange(start..<end)
                if let accepted = await accept(candidate) {
                    return accepted
                }
                if start == 0 { break }
                start -= 1
            }
            chunkSize *= 2
        }
        return nil
    }

    // MARK: - Pass 2: zero out

    private func zeroPass(from nodes: [ChoiceNode], draws: [DrawRange]) async -> Accepted? {
        var tried: Set<Int> = []

        // Prefer one candidate index per draw-region before sweeping raw node indices.
        for range in normalizedDrawRanges(draws, limit: nodes.count) {
            if let idx = nodes[range].indices.first(where: { i in
                !nodes[i].wasForced && nodes[i].index != 0
            }) {
                tried.insert(idx)
            }
        }

        for i in tried.sorted() {
            guard let zeroNode = nodes[i].withIndex(0) else { continue }
            var candidate = nodes
            candidate[i] = zeroNode
            if let accepted = await accept(candidate) { return accepted }
        }

        for i in nodes.indices {
            guard !tried.contains(i), !nodes[i].wasForced, nodes[i].index != 0 else { continue }
            guard let zeroNode = nodes[i].withIndex(0) else { continue }
            var candidate = nodes
            candidate[i] = zeroNode
            if let accepted = await accept(candidate) { return accepted }
        }
        return nil
    }

    // MARK: - Pass 3: binary search per choice

    private func minimizePass(from nodes: [ChoiceNode]) async -> Accepted? {
        var current = nodes
        var currentDraws: [DrawRange] = []
        var anyProgress = false

        for i in current.indices {
            guard !current[i].wasForced else { continue }
            let currentIdx = current[i].index
            guard currentIdx > 1 else { continue }  // 0 is already minimal, 1 is handled by zeroPass

            var lo: UInt64 = 1
            var hi: UInt64 = currentIdx - 1

            while lo <= hi {
                let mid = lo &+ (hi &- lo) / 2
                guard let candidate = current[i].withIndex(mid) else {
                    lo = mid &+ 1
                    continue
                }
                var attempt = current
                attempt[i] = candidate
                if let accepted = await accept(attempt) {
                    current = accepted.nodes
                    currentDraws = accepted.draws
                    anyProgress = true
                    hi = mid == 0 ? 0 : mid &- 1
                } else {
                    lo = mid &+ 1
                }
                if lo > hi { break }
            }
        }

        return anyProgress ? Accepted(nodes: current, draws: currentDraws) : nil
    }

    // MARK: - Validation helper

    /// Returns `nodes` if the property still fails when replayed, otherwise `nil`.
    private struct Accepted {
        let nodes: [ChoiceNode]
        let draws: [DrawRange]
    }

    private func accept(_ nodes: [ChoiceNode]) async -> Accepted? {
        guard let observed = replay(nodes) else { return nil }
        return await stillFails(observed.value) ? Accepted(nodes: nodes, draws: observed.draws) : nil
    }

    private func normalizedDrawRanges(_ draws: [DrawRange], limit: Int) -> [Range<Int>] {
        var seen: Set<String> = []
        var ranges: [Range<Int>] = []

        for draw in draws {
            let start = max(0, min(limit, draw.start))
            let end = max(0, min(limit, draw.end))
            guard start < end else { continue }
            let key = "\(start)-\(end)"
            guard seen.insert(key).inserted else { continue }
            ranges.append(start..<end)
        }
        return ranges
    }
}
