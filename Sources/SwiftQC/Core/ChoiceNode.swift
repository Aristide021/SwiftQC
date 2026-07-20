// ChoiceNode.swift
// SwiftQC — Hypothesis-inspired choice-sequence architecture
//
// Every random draw a generator makes is recorded as a ChoiceNode.
// Shrinking modifies the sequence and replays it through the same generator,
// so all dependencies (e.g. "draw N, then draw N elements") resolve correctly.

/// A single recorded random draw made during property generation.
public struct ChoiceNode: Sendable, Equatable {

    // MARK: - Kind

    public enum Kind: Sendable, Equatable {
        /// A boolean draw.
        case bool(Bool)
        /// An integer draw in [min, max], expressed as a UInt64 offset from the lower bound.
        /// `shrinkTowards` is also expressed as an offset from the lower bound.
        case integer(UInt64, min: UInt64, max: UInt64, shrinkTowards: UInt64)
        /// A floating-point draw.
        case float(Double, min: Double, max: Double, shrinkTowards: Double)
        /// A string draw with explicit size bounds.
        case string(String, minSize: Int, maxSize: Int)
        /// An array-count draw with explicit bounds.
        case array(Int, minCount: Int, maxCount: Int)
    }

    public let kind: Kind

    /// When `true`, this draw must not be modified during shrinking.
    public let wasForced: Bool

    // MARK: - Init

    public init(kind: Kind, wasForced: Bool = false) {
        self.kind = kind
        self.wasForced = wasForced
    }

    // MARK: - Internal factories

    static func bool(_ value: Bool, forced: Bool = false) -> ChoiceNode {
        ChoiceNode(kind: .bool(value), wasForced: forced)
    }

    static func integer(
        _ offset: UInt64,
        min: UInt64 = 0,
        max: UInt64,
        shrinkTowards: UInt64 = 0,
        forced: Bool = false
    ) -> ChoiceNode {
        ChoiceNode(
            kind: .integer(offset, min: min, max: max, shrinkTowards: shrinkTowards),
            wasForced: forced
        )
    }

    static func float(
        _ value: Double,
        min: Double,
        max: Double,
        shrinkTowards: Double = 0.0,
        forced: Bool = false
    ) -> ChoiceNode {
        ChoiceNode(kind: .float(value, min: min, max: max, shrinkTowards: shrinkTowards), wasForced: forced)
    }

    static func string(
        _ value: String,
        minSize: Int,
        maxSize: Int,
        forced: Bool = false
    ) -> ChoiceNode {
        ChoiceNode(kind: .string(value, minSize: minSize, maxSize: maxSize), wasForced: forced)
    }

    static func array(
        _ count: Int,
        minCount: Int,
        maxCount: Int,
        forced: Bool = false
    ) -> ChoiceNode {
        ChoiceNode(kind: .array(count, minCount: minCount, maxCount: maxCount), wasForced: forced)
    }

    // MARK: - Shortlex index

    /// Lower index = simpler / more shrunk. Index 0 is always the target value.
    ///
    /// For integers, a zigzag encoding radiates outward from `shrinkTowards`:
    ///   index 0 → target, index 1 → target+1, index 2 → target-1, …
    public var index: UInt64 {
        switch kind {
        case .bool(let v):
            return v ? 1 : 0

        case .integer(let offset, _, _, let shrinkTowards):
            if offset == shrinkTowards { return 0 }
            if offset > shrinkTowards {
                return (offset - shrinkTowards) &* 2 &- 1  // odd: above target
            } else {
                return (shrinkTowards - offset) &* 2        // even (non-zero): below target
            }

        case .float(let value, _, _, let shrinkTowards):
            if value == shrinkTowards { return 0 }
            let d = abs(value - shrinkTowards)
            if d.isNaN || d.isInfinite { return UInt64.max }
            // Map distance to a UInt64 preserving ordering; not a perfect bijection but
            // sufficient to drive the binary-search shrink pass toward the target.
            let scaled = Swift.min(d * 1e15, Double(UInt64.max - 2))
            let side: UInt64 = value > shrinkTowards ? 1 : 2
            return UInt64(scaled) &* 2 &+ side

        case .string(let value, let minSize, _):
            return UInt64(max(0, value.count - minSize))

        case .array(let count, let minCount, _):
            return UInt64(max(0, count - minCount))
        }
    }

    // MARK: - Replacement

    /// Returns a node with the given shortlex index, or `nil` if the index maps to a
    /// value outside the recorded [min, max] constraint.
    func withIndex(_ newIndex: UInt64) -> ChoiceNode? {
        guard !wasForced else { return self }

        switch kind {
        case .bool:
            guard newIndex <= 1 else { return nil }
            return .bool(newIndex == 1)

        case .integer(_, let min, let max, let shrinkTowards):
            let newOffset: UInt64
            if newIndex == 0 {
                newOffset = shrinkTowards
            } else if newIndex % 2 == 1 {
                // Odd: above shrink target
                let delta = (newIndex + 1) / 2
                guard shrinkTowards <= UInt64.max - delta else { return nil }
                newOffset = shrinkTowards + delta
            } else {
                // Even (non-zero): below shrink target
                let delta = newIndex / 2
                guard shrinkTowards >= delta else { return nil }
                newOffset = shrinkTowards - delta
            }
            guard newOffset >= min, newOffset <= max else { return nil }
            return .integer(newOffset, min: min, max: max, shrinkTowards: shrinkTowards)

        case .float(_, let min, let max, let shrinkTowards):
            guard newIndex == 0 else { return nil }
            let clamped = Swift.max(min, Swift.min(max, shrinkTowards))
            return .float(clamped, min: min, max: max, shrinkTowards: shrinkTowards)

        case .string(let value, let minSize, let maxSize):
            guard newIndex <= UInt64(maxSize - minSize) else { return nil }
            let targetCount = minSize + Int(newIndex)
            let newValue = String(value.prefix(targetCount))
            return .string(newValue, minSize: minSize, maxSize: maxSize)

        case .array(_, let minCount, let maxCount):
            guard newIndex <= UInt64(maxCount - minCount) else { return nil }
            return .array(minCount + Int(newIndex), minCount: minCount, maxCount: maxCount)
        }
    }
}
