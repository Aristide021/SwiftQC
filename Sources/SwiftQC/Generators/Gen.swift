// Gen.swift
// Originally from pointfreeco/swift-gen (MIT License)
// https://github.com/pointfreeco/swift-gen
// Vendored and extended by SwiftQC — owned and maintained as part of this library.
//
// v2: _run now takes a ConjectureData so all draws are recorded for integrated shrinking.

/// A composable, transformable context for generating random values.
///
/// In v2, generators draw through `ConjectureData` rather than directly through
/// a `RandomNumberGenerator`. This makes every random choice visible to the
/// integrated shrinker, which replays modified choice sequences through the same
/// generator to find minimal counterexamples — even for dependent generators built
/// with `flatMap`.
public struct Gen<Value: Sendable>: Sendable {

    @usableFromInline
    internal let _run: @Sendable (ConjectureData) throws -> Value

    // MARK: - Init

    @inlinable
    public init(_ body: @escaping @Sendable (ConjectureData) throws -> Value) {
        self._run = body
    }

    // MARK: - Legacy bridge (no integrated shrinking)

    /// Creates a generator from a closure that uses a traditional `inout` RNG.
    ///
    /// Values drawn via legacy closures are **not** recorded as structured choice nodes,
    /// so they fall back to shrinker-based shrinking. Prefer the `ConjectureData`-based
    /// `init` for integrated shrinking.
    ///
    /// Use this as a migration path when updating custom generators to v2:
    /// ```swift
    /// // Old:
    /// Gen { rng in myType.random(using: &rng) }
    /// // Temporary bridge (no integrated shrinking):
    /// Gen.legacy { rng in myType.random(using: &rng) }
    /// // Preferred (integrated shrinking):
    /// Gen { data in try data.drawInt(in: myRange) }
    /// ```
    @inlinable
    public static func legacy(_ body: @escaping @Sendable (inout AnyRandomNumberGenerator) -> Value) -> Gen {
        Gen { data in try data.withLegacyRNG(body) }
    }

    // MARK: - Run (public API)

    /// Produces a random value using the provided random number generator,
    /// advancing its state by the draws made by this generator.
    @inlinable
    public func run<G: RandomNumberGenerator>(using rng: inout G) -> Value {
        var arng = rng as? AnyRandomNumberGenerator ?? AnyRandomNumberGenerator(rng)
        let data = ConjectureData.recording(rng: arng)
        guard let result = try? _run(data) else {
            preconditionFailure("Gen._run threw in recording mode — this indicates a bug in the generator body.")
        }
        if let finalArng = data.extractRNG() {
            arng = finalArng
        }
        if let typed = arng._rng as? G {
            rng = typed
        }
        return result
    }

    /// Produces a random value using the system random number generator.
    @inlinable
    public func run() -> Value {
        var rng = SystemRandomNumberGenerator()
        return run(using: &rng)
    }

    /// Throwing variant of `run(using:)` for recoverable error handling.
    ///
    /// Use this when you need to handle generator failures gracefully
    /// instead of trapping.
    @inlinable
    public func tryRun<G: RandomNumberGenerator>(using rng: inout G) throws -> Value {
        var arng = rng as? AnyRandomNumberGenerator ?? AnyRandomNumberGenerator(rng)
        let data = ConjectureData.recording(rng: arng)
        let result: Value
        do {
            result = try _run(data)
        } catch {
            throw SwiftQCError.generatorFailed(typeName: "\(Value.self)", detail: "\(error)")
        }
        if let finalArng = data.extractRNG() {
            arng = finalArng
        }
        if let typed = arng._rng as? G {
            rng = typed
        }
        return result
    }

    /// Throwing variant of `run()` for recoverable error handling.
    @inlinable
    public func tryRun() throws -> Value {
        var rng = SystemRandomNumberGenerator()
        return try tryRun(using: &rng)
    }

    // MARK: - Internal run (replay / shrinking support)

    /// Runs this generator against the provided `ConjectureData`, which may be in
    /// recording or replay mode. Throws `ConjectureData.StopTest` when replay is
    /// exhausted or a constraint is violated.
    @inlinable
    func runWith(_ data: ConjectureData) throws -> Value {
        try _run(data)
    }
}

// MARK: - Core combinators

extension Gen {
    /// Produces a generator that always returns the same constant value.
    @inlinable
    public static func always(_ value: Value) -> Gen {
        Gen { _ in value }
    }

    /// Transforms generated values by applying a function.
    @inlinable
    public func map<NewValue: Sendable>(_ transform: @escaping @Sendable (Value) -> NewValue) -> Gen<NewValue> {
        Gen<NewValue> { data in try transform(self._run(data)) }
    }

    /// Transforms generated values into a new generator and runs it.
    @inlinable
    public func flatMap<NewValue: Sendable>(_ transform: @escaping @Sendable (Value) -> Gen<NewValue>) -> Gen<NewValue> {
        Gen<NewValue> { data in
            let value = try self._run(data)
            return try transform(value)._run(data)
        }
    }

    /// Returns a generator of the non-nil results of calling the given transformation.
    ///
    /// - Warning: If the transformation never returns a non-nil value this will loop forever.
    ///   Only use when the predicate succeeds with reasonable probability.
    @inlinable
    public func compactMap<NewValue: Sendable>(_ transform: @escaping @Sendable (Value) -> NewValue?) -> Gen<NewValue> {
        Gen<NewValue> { data in
            while true {
                if let value = transform(try self._run(data)) { return value }
            }
        }
    }

    /// Produces a generator of values matching the predicate.
    ///
    /// - Warning: If the predicate never succeeds this will loop forever.
    @inlinable
    public func filter(_ predicate: @escaping @Sendable (Value) -> Bool) -> Gen<Value> {
        compactMap { predicate($0) ? $0 : nil }
    }

    /// Randomly selects one generator from a weighted distribution (variadic).
    @inlinable
    public static func frequency(_ distribution: (Int, Gen)...) -> Gen {
        frequency(distribution)
    }

    /// Randomly selects one generator from a weighted distribution (array).
    @inlinable
    public static func frequency(_ distribution: [(Int, Gen)]) -> Gen {
        let generators = distribution.flatMap { Array(repeating: $1, count: $0) }
        let uMax = UInt64(generators.count - 1)
        return Gen { data in
            let idx = Int(try data.drawUInt64(max: uMax))
            return try generators[idx]._run(data)
        }
    }
}

// MARK: - Numeric generators

extension Gen where Value == Int {
    @inlinable
    public static func int(in range: ClosedRange<Int>) -> Gen {
        Gen { data in try data.drawInt(in: range) }
    }
}

extension Gen where Value == Int8 {
    @inlinable
    public static func int8(in range: ClosedRange<Int8>) -> Gen {
        Gen { data in try data.drawInt8(in: range) }
    }
}

extension Gen where Value == Int16 {
    @inlinable
    public static func int16(in range: ClosedRange<Int16>) -> Gen {
        Gen { data in try data.drawInt16(in: range) }
    }
}

extension Gen where Value == Int32 {
    @inlinable
    public static func int32(in range: ClosedRange<Int32>) -> Gen {
        Gen { data in try data.drawInt32(in: range) }
    }
}

extension Gen where Value == Int64 {
    @inlinable
    public static func int64(in range: ClosedRange<Int64>) -> Gen {
        Gen { data in try data.drawInt64(in: range) }
    }
}

extension Gen where Value == UInt {
    @inlinable
    public static func uint(in range: ClosedRange<UInt>) -> Gen {
        Gen { data in try data.drawUInt(in: range) }
    }
}

extension Gen where Value == UInt8 {
    @inlinable
    public static func uint8(in range: ClosedRange<UInt8>) -> Gen {
        Gen { data in try data.drawUInt8(in: range) }
    }
}

extension Gen where Value == UInt16 {
    @inlinable
    public static func uint16(in range: ClosedRange<UInt16>) -> Gen {
        Gen { data in try data.drawUInt16(in: range) }
    }
}

extension Gen where Value == UInt32 {
    @inlinable
    public static func uint32(in range: ClosedRange<UInt32>) -> Gen {
        Gen { data in try data.drawUInt32(in: range) }
    }
}

extension Gen where Value == UInt64 {
    @inlinable
    public static func uint64(in range: ClosedRange<UInt64>) -> Gen {
        Gen { data in try data.drawUInt64(in: range) }
    }
}

extension Gen where Value == Double {
    @inlinable
    public static func double(in range: ClosedRange<Double>) -> Gen {
        Gen { data in try data.drawDouble(in: range) }
    }
}

extension Gen where Value == Float {
    @inlinable
    public static func float32(in range: ClosedRange<Float>) -> Gen {
        Gen { data in try data.drawFloat(in: range) }
    }
}

extension Gen where Value: BinaryFloatingPoint, Value.RawSignificand: FixedWidthInteger {
    @inlinable
    public static func float(in range: ClosedRange<Value>) -> Gen {
        Gen { data in
            let d = try data.drawDouble(in: Double(range.lowerBound)...Double(range.upperBound))
            return Value(d)
        }
    }
}

extension Gen where Value: FixedWidthInteger {
    @inlinable
    public static func int(in range: ClosedRange<Value>) -> Gen {
        Gen { data in
            // Fallback for exotic FixedWidthInteger types: use legacy RNG path.
            try data.withLegacyRNG { rng in Value.random(in: range, using: &rng) }
        }
    }
}

#if !(os(Windows) || os(Android)) && (arch(i386) || arch(x86_64))
extension Gen where Value == Float80 {
    @inlinable public static func float80(in range: ClosedRange<Value>) -> Gen {
        Gen { data in try data.withLegacyRNG { rng in .random(in: range, using: &rng) } }
    }
}
#endif

#if canImport(CoreGraphics)
import CoreGraphics
extension Gen where Value == CGFloat {
    @inlinable public static func cgFloat(in range: ClosedRange<CGFloat>) -> Gen {
        Gen { data in
            let d = try data.drawDouble(in: Double(range.lowerBound)...Double(range.upperBound))
            return CGFloat(d)
        }
    }
}
#endif

// MARK: - Boolean

extension Gen where Value == Bool {
    public static let bool = Gen { data in try data.drawBool() }
}

// MARK: - Collection generators

extension Gen {
    /// Produces a random element from a collection (nil if empty).
    @inlinable
    public static func element<C>(of collection: C) -> Gen
    where C: Collection & Sendable, Value == C.Element?, C.Element: Sendable {
        Gen { data in
            guard !collection.isEmpty else { return nil }
            let idx = Int(try data.drawUInt64(max: UInt64(collection.count - 1)))
            return collection[collection.index(collection.startIndex, offsetBy: idx)]
        }
    }

    /// Produces a shuffled array from a collection.
    @inlinable
    public static func shuffled<C>(_ collection: C) -> Gen
    where C: Collection & Sendable, Value == [C.Element], C.Element: Sendable {
        Gen { data in try data.withLegacyRNG { rng in collection.shuffled(using: &rng) } }
    }
}

extension Gen where Value: Collection & Sendable, Value.Element: Sendable {
    @inlinable public var element: Gen<Value.Element?> { flatMap(Gen<Value.Element?>.element) }
    @inlinable public var shuffled: Gen<[Value.Element]> { flatMap(Gen<[Value.Element]>.shuffled) }
}

extension Gen where Value: CaseIterable & Sendable, Value.AllCases: Sendable {
    @inlinable
    public static var allCases: Gen<Value> {
        Gen<Value.AllCases>.always(Value.allCases).element.compactMap { $0 }
    }
}

// MARK: - Array / Collection / Set / Dictionary generators

extension Gen {
    /// Produces arrays with count drawn from the given generator.
    @inlinable
    public func array(of count: Gen<Int>) -> Gen<[Value]> {
        count.flatMap { n in
            guard n > 0 else { return .always([]) }
            return Gen<[Value]> { data in
                var array: [Value] = []
                array.reserveCapacity(n)
                for _ in 0..<n { array.append(try self._run(data)) }
                return array
            }
        }
    }

    /// Produces `RangeReplaceableCollection`s with count drawn from the given generator.
    @inlinable
    public func collection<C>(of count: Gen<Int>) -> Gen<C>
    where C: RangeReplaceableCollection, C.Element == Value {
        count.flatMap { n in
            guard n > 0 else { return .always(C()) }
            return Gen<C> { data in
                var c = C()
                c.reserveCapacity(n)
                for _ in 1...n { c.append(try self._run(data)) }
                return c
            }
        }
    }

    /// Produces dictionaries of at most `count` key-value pairs.
    @inlinable
    public func dictionary<K, V>(ofAtMost count: Gen<Int>) -> Gen<[K: V]> where Value == (K, V) {
        count.flatMap { n in
            guard n > 0 else { return .always([:]) }
            return Gen<[K: V]> { data in
                var d: [K: V] = [:]
                d.reserveCapacity(n)
                for _ in 1...n { let (k, v) = try self._run(data); d[k] = v }
                return d
            }
        }
    }

    /// Produces `SetAlgebra` sets with at most `count` elements.
    @inlinable
    public func set<S>(ofAtMost count: Gen<Int>) -> Gen<S> where S: SetAlgebra, S.Element == Value {
        count.flatMap { n in
            guard n > 0 else { return .always(S()) }
            return Gen<S> { data in
                var s = S()
                for _ in 1...n { s.insert(try self._run(data)) }
                return s
            }
        }
    }

    /// Produces an optional value (nil ~25% of the time).
    @inlinable
    public var optional: Gen<Value?> {
        Gen<Value?>.frequency(
            (1, Gen<Value?>.always(Value?.none)),
            (3, map(Value?.some))
        )
    }

    /// Wraps values in `Result`, producing `.failure` ~25% of the time.
    @inlinable
    public func asResult<Failure: Sendable>(withFailure gen: Gen<Failure>) -> Gen<Result<Value, Failure>> {
        Gen<Result<Value, Failure>>.frequency(
            (1, gen.map(Result.failure)),
            (3, map(Result.success))
        )
    }
}

extension Gen where Value: Hashable {
    /// Produces `Set<Value>` with at most `count` elements.
    @inlinable
    public func set(ofAtMost count: Gen<Int>) -> Gen<Set<Value>> {
        count.flatMap { n in
            guard n > 0 else { return .always([]) }
            return Gen<Set<Value>> { data in
                var s: Set<Value> = []
                for _ in 1...n { s.insert(try self._run(data)) }
                return s
            }
        }
    }
}

// MARK: - Unicode / Character / String generators

extension Gen where Value == UnicodeScalar {
    @inlinable
    public static func unicodeScalar(in range: ClosedRange<Value>) -> Gen {
        Gen<UInt32>.int(in: range.lowerBound.value...range.upperBound.value)
            .compactMap { UnicodeScalar($0) }
    }
}

extension Gen where Value == Character {
    @inlinable
    public static func character(in range: ClosedRange<Value>) -> Gen {
        guard let lower = range.lowerBound.unicodeScalars.first,
              let upper = range.upperBound.unicodeScalars.last else {
            preconditionFailure("Character range bounds must have at least one unicode scalar")
        }
        return Gen<UnicodeScalar>
            .unicodeScalar(in: lower...upper)
            .map(Character.init)
    }

    public static let number          = Gen.character(in: "0"..."9")
    public static let uppercaseLetter = Gen.character(in: "A"..."Z")
    public static let lowercaseLetter = Gen.character(in: "a"..."z")
    public static let letter          = Gen<Character?>.element(of: Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") as [Character]).compactMap { $0 }
    public static let letterOrNumber  = Gen<Character?>.element(of: Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") as [Character]).compactMap { $0 }
    public static let ascii           = Gen<UInt32>.int(in: 0...127).compactMap { UnicodeScalar($0) }.map(Character.init)
    public static let latin1          = Gen<UInt32>.int(in: 0...255).compactMap { UnicodeScalar($0) }.map(Character.init)

    /// Produces strings by joining this generator's characters.
    @inlinable
    public func string(of count: Gen<Int>) -> Gen<String> {
        map(String.init).array(of: count).map { $0.joined() }
    }
}

// MARK: - Sequence utilities

extension Sequence {
    /// Applies a transform to each generator and returns a generator of arrays.
    @inlinable
    public func traverse<A: Sendable, B: Sendable>(_ transform: @escaping @Sendable (A) -> B) -> Gen<[B]> where Element == Gen<A> {
        let gens = Array(self)
        return Gen<[B]> { data in try gens.map { try transform($0._run(data)) } }
    }

    /// Converts a sequence of generators into a generator of arrays.
    @inlinable
    public func sequence<A: Sendable>() -> Gen<[A]> where Element == Gen<A> {
        traverse { $0 }
    }
}

// MARK: - Convenience alias

/// `constant` is an alias for `Gen.always` — familiar QuickCheck-style spelling.
@inlinable
public func constant<Value: Sendable>(_ value: Value) -> Gen<Value> {
    .always(value)
}
