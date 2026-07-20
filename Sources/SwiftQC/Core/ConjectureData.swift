// ConjectureData.swift
// SwiftQC — records and replays choice sequences
//
// Analogous to Hypothesis's ConjectureData class. In recording mode every draw
// appends a ChoiceNode; in replay mode every draw validates and returns a
// pre-recorded value. StopTest is thrown whenever a replay cannot satisfy the
// generator's constraints, signalling that the candidate sequence is invalid.

/// Drives property generation and records all random draws as a `ChoiceNode` sequence.
///
/// `@unchecked Sendable` safety: each instance is created fresh per test iteration
/// and accessed exclusively by a single task. No concurrent access occurs.
public final class ConjectureData: @unchecked Sendable {

    // MARK: - Internal error

    /// Thrown during replay when the choice sequence is invalid for the current generator.
    struct StopTest: Error {}

    // MARK: - Storage

    private enum Source {
        case recording(rng: AnyRandomNumberGenerator)
        case replaying(nodes: [ChoiceNode], position: Int)
    }

    private var source: Source

    /// All nodes recorded or replayed so far, in draw order.
    public private(set) var nodes: [ChoiceNode] = []
    /// Draw boundaries in node-index space: each tuple marks `[start, end)`.
    public private(set) var draws: [(start: Int, end: Int)] = []
    /// Stack of currently open draws (supports nested draw scopes).
    private var drawStack: [Int] = []

    // MARK: - Factories

    /// Creates a data object in recording mode using the given RNG.
    public static func recording(rng: AnyRandomNumberGenerator) -> ConjectureData {
        ConjectureData(source: .recording(rng: rng))
    }

    /// Creates a data object that will replay the given prefix of nodes.
    public static func replaying(_ prefix: [ChoiceNode]) -> ConjectureData {
        ConjectureData(source: .replaying(nodes: prefix, position: 0))
    }

    private init(source: Source) { self.source = source }

    // MARK: - Draw tracking

    /// Starts a draw scope at the current node index.
    @discardableResult
    public func startDraw() -> Int {
        let start = nodes.count
        drawStack.append(start)
        return start
    }

    /// Ends the most recently started draw scope.
    public func endDraw() {
        let start = drawStack.removeLast()
        draws.append((start: start, end: nodes.count))
    }

    private func withDraw<T>(_ body: () throws -> T) throws -> T {
        startDraw()
        defer { endDraw() }
        return try body()
    }

    // MARK: - RNG extraction (recording mode only)

    /// Returns the current RNG state (recording mode only, nil otherwise).
    @usableFromInline
    func extractRNG() -> AnyRandomNumberGenerator? {
        if case .recording(let rng) = source { return rng }
        return nil
    }

    // MARK: - Bool draw

    /// Draws a random boolean.
    public func drawBool() throws -> Bool {
        try withDraw {
            switch source {
            case .recording(var rng):
                let value = Bool.random(using: &rng)
                source = .recording(rng: rng)
                let node = ChoiceNode.bool(value)
                nodes.append(node)
                return value

            case .replaying(let prefix, let pos):
                guard pos < prefix.count else { throw StopTest() }
                let node = prefix[pos]
                guard case .bool(let value) = node.kind else { throw StopTest() }
                source = .replaying(nodes: prefix, position: pos + 1)
                nodes.append(node)
                return value
            }
        }
    }

    // MARK: - UInt64 draw (primitive)

    /// Draws a UInt64 in [0, max], shrinking towards `shrinkTowards` (default 0).
    ///
    /// `max` represents the *count* minus one, i.e., the range is `lowerBound...(lowerBound + max)`.
    /// All integer draws are built on top of this primitive.
    public func drawUInt64(max: UInt64, shrinkTowards: UInt64 = 0) throws -> UInt64 {
        try withDraw {
            try drawUInt64Impl(max: max, shrinkTowards: shrinkTowards)
        }
    }

    private func drawUInt64Impl(max: UInt64, shrinkTowards: UInt64 = 0) throws -> UInt64 {
        switch source {
        case .recording(var rng):
            let value = max == UInt64.max ? rng.next() : UInt64.random(in: 0...max, using: &rng)
            source = .recording(rng: rng)
            let node = ChoiceNode.integer(value, max: max, shrinkTowards: shrinkTowards)
            nodes.append(node)
            return value

        case .replaying(let prefix, let pos):
            guard pos < prefix.count else { throw StopTest() }
            let node = prefix[pos]
            guard case .integer(let offset, _, let storedMax, _) = node.kind,
                  storedMax == max,
                  offset <= max else { throw StopTest() }
            source = .replaying(nodes: prefix, position: pos + 1)
            nodes.append(node)
            return offset
        }
    }

    // MARK: - Signed Int draw

    /// Draws an `Int` in `range`, shrinking towards 0 (clamped to `range`).
    public func drawInt(in range: ClosedRange<Int>, shrinkTowards target: Int = 0) throws -> Int {
        try withDraw {
            let lo = range.lowerBound
            let hi = range.upperBound
            let clampedTarget = Swift.max(lo, Swift.min(hi, target))

            // Encode to [0, uMax] using wrapping subtraction so Int.min...Int.max works.
            let uMax = UInt64(bitPattern: Int64(bitPattern: UInt64(bitPattern: Int64(hi)) &- UInt64(bitPattern: Int64(lo))))
            let uShrink = UInt64(bitPattern: Int64(bitPattern: UInt64(bitPattern: Int64(clampedTarget)) &- UInt64(bitPattern: Int64(lo))))

            let uOffset = try drawUInt64Impl(max: uMax, shrinkTowards: uShrink)

            // Decode: lo + uOffset (wrapping, handles all signed ranges)
            return Int(truncatingIfNeeded: UInt64(bitPattern: Int64(lo)) &+ uOffset)
        }
    }

    // MARK: - Fixed-width integer draws

    /// Draws a `UInt8` in `range`.
    public func drawUInt8(in range: ClosedRange<UInt8>) throws -> UInt8 {
        let v = try drawUInt64(max: UInt64(range.upperBound) - UInt64(range.lowerBound))
        return range.lowerBound + UInt8(v)
    }

    /// Draws a `UInt16` in `range`.
    public func drawUInt16(in range: ClosedRange<UInt16>) throws -> UInt16 {
        let v = try drawUInt64(max: UInt64(range.upperBound) - UInt64(range.lowerBound))
        return range.lowerBound + UInt16(v)
    }

    /// Draws a `UInt32` in `range`.
    public func drawUInt32(in range: ClosedRange<UInt32>) throws -> UInt32 {
        let v = try drawUInt64(max: UInt64(range.upperBound) - UInt64(range.lowerBound))
        return range.lowerBound + UInt32(v)
    }

    /// Draws a `UInt` in `range`.
    public func drawUInt(in range: ClosedRange<UInt>) throws -> UInt {
        let v = try drawUInt64(max: UInt64(range.upperBound) - UInt64(range.lowerBound))
        return range.lowerBound + UInt(v)
    }

    /// Draws a full-range `UInt64` in `range`.
    public func drawUInt64(in range: ClosedRange<UInt64>) throws -> UInt64 {
        let v = try drawUInt64(max: range.upperBound - range.lowerBound)
        return range.lowerBound + v
    }

    // MARK: - Signed fixed-width integer draws

    private func drawSigned<T: FixedWidthInteger>(_ range: ClosedRange<T>, shrinkTowards target: T) throws -> T {
        let lo = Int64(range.lowerBound)
        let hi = Int64(range.upperBound)
        let ct = Int64(Swift.max(range.lowerBound, Swift.min(range.upperBound, target)))
        let uMax = UInt64(bitPattern: hi &- lo)
        let uShrink = UInt64(bitPattern: ct &- lo)
        let uOffset = try drawUInt64(max: uMax, shrinkTowards: uShrink)
        return T(Int64(bitPattern: UInt64(bitPattern: lo) &+ uOffset))
    }

    /// Draws an `Int8` in `range`.
    public func drawInt8(in range: ClosedRange<Int8>) throws -> Int8 {
        try drawSigned(range, shrinkTowards: 0)
    }

    /// Draws an `Int16` in `range`.
    public func drawInt16(in range: ClosedRange<Int16>) throws -> Int16 {
        try drawSigned(range, shrinkTowards: 0)
    }

    /// Draws an `Int32` in `range`.
    public func drawInt32(in range: ClosedRange<Int32>) throws -> Int32 {
        try drawSigned(range, shrinkTowards: 0)
    }

    /// Draws an `Int64` in `range`.
    public func drawInt64(in range: ClosedRange<Int64>) throws -> Int64 {
        let lo = range.lowerBound
        let hi = range.upperBound
        let ct = Swift.max(lo, Swift.min(hi, Int64(0)))
        let uMax = UInt64(bitPattern: hi &- lo)
        let uShrink = UInt64(bitPattern: ct &- lo)
        let uOffset = try drawUInt64(max: uMax, shrinkTowards: uShrink)
        return Int64(bitPattern: UInt64(bitPattern: lo) &+ uOffset)
    }

    // MARK: - Float draw

    /// Draws a `Double` in `range`, shrinking towards 0.0 (clamped to `range`).
    public func drawDouble(in range: ClosedRange<Double>, shrinkTowards target: Double = 0.0) throws -> Double {
        try withDraw {
            let clampedTarget = Swift.max(range.lowerBound, Swift.min(range.upperBound, target))

            switch source {
            case .recording(var rng):
                let value = Double.random(in: range, using: &rng)
                source = .recording(rng: rng)
                let node = ChoiceNode.float(value, min: range.lowerBound, max: range.upperBound, shrinkTowards: clampedTarget)
                nodes.append(node)
                return value

            case .replaying(let prefix, let pos):
                guard pos < prefix.count else { throw StopTest() }
                let node = prefix[pos]
                guard case .float(let value, let min, let max, _) = node.kind,
                      min == range.lowerBound, max == range.upperBound,
                      value >= range.lowerBound, value <= range.upperBound else { throw StopTest() }
                source = .replaying(nodes: prefix, position: pos + 1)
                nodes.append(node)
                return value
            }
        }
    }

    /// Draws a `Float` in `range`.
    public func drawFloat(in range: ClosedRange<Float>) throws -> Float {
        let d = try drawDouble(in: Double(range.lowerBound)...Double(range.upperBound))
        return Float(d)
    }

    // MARK: - Native IR string/array draws

    /// Draws an alphanumeric string with explicit size bounds as a single IR node.
    public func drawString(minSize: Int = 0, maxSize: Int = 100) throws -> String {
        precondition(minSize >= 0 && minSize <= maxSize, "drawString requires 0 <= minSize <= maxSize")

        return try withDraw {
            switch source {
            case .recording(var rng):
                let length = Int.random(in: minSize...maxSize, using: &rng)
                let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
                let value = String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
                source = .recording(rng: rng)
                let node = ChoiceNode.string(value, minSize: minSize, maxSize: maxSize)
                nodes.append(node)
                return value

            case .replaying(let prefix, let pos):
                guard pos < prefix.count else { throw StopTest() }
                let node = prefix[pos]
                guard case .string(let value, let nodeMin, let nodeMax) = node.kind,
                      nodeMin == minSize, nodeMax == maxSize,
                      value.count >= minSize, value.count <= maxSize else { throw StopTest() }
                source = .replaying(nodes: prefix, position: pos + 1)
                nodes.append(node)
                return value
            }
        }
    }

    /// Draws an array length as a single IR node.
    public func drawArrayCount(minCount: Int = 0, maxCount: Int = 100) throws -> Int {
        precondition(minCount >= 0 && minCount <= maxCount, "drawArrayCount requires 0 <= minCount <= maxCount")

        return try withDraw {
            switch source {
            case .recording(var rng):
                let count = Int.random(in: minCount...maxCount, using: &rng)
                source = .recording(rng: rng)
                let node = ChoiceNode.array(count, minCount: minCount, maxCount: maxCount)
                nodes.append(node)
                return count

            case .replaying(let prefix, let pos):
                guard pos < prefix.count else { throw StopTest() }
                let node = prefix[pos]
                guard case .array(let count, let nodeMin, let nodeMax) = node.kind,
                      nodeMin == minCount, nodeMax == maxCount,
                      count >= minCount, count <= maxCount else { throw StopTest() }
                source = .replaying(nodes: prefix, position: pos + 1)
                nodes.append(node)
                return count
            }
        }
    }

    /// Draws an array by first drawing its count as one IR node, then drawing elements.
    public func drawArray<Element>(
        of drawElement: () throws -> Element,
        minCount: Int = 0,
        maxCount: Int = 100
    ) throws -> [Element] {
        let count = try drawArrayCount(minCount: minCount, maxCount: maxCount)
        var result: [Element] = []
        result.reserveCapacity(count)
        for _ in 0..<count {
            result.append(try drawElement())
        }
        return result
    }

    // MARK: - Legacy bridge

    /// Runs a closure that uses an `inout AnyRandomNumberGenerator` directly.
    ///
    /// Values drawn through this bridge are NOT recorded as structured nodes, so they
    /// fall back to shrinker-based shrinking. Only valid in recording mode.
    public func withLegacyRNG<T>(_ body: (inout AnyRandomNumberGenerator) -> T) throws -> T {
        switch source {
        case .recording(var rng):
            let result = body(&rng)
            source = .recording(rng: rng)
            return result
        case .replaying:
            throw StopTest()
        }
    }
}
