// Gen.swift
// Originally from pointfreeco/swift-gen (MIT License)
// https://github.com/pointfreeco/swift-gen
// Vendored and extended by SwiftQC — owned and maintained as part of this library.

/// A composable, transformable context for generating random values.
public struct Gen<Value: Sendable>: @unchecked Sendable {
    @usableFromInline
    internal var _run: @Sendable (inout AnyRandomNumberGenerator) -> Value

    @inlinable
    public init(run: @escaping @Sendable (inout AnyRandomNumberGenerator) -> Value) {
        self._run = run
    }

    /// Returns a random value using the provided random number generator.
    @inlinable
    public func run<G: RandomNumberGenerator>(using rng: inout G) -> Value {
        if var arng = rng as? AnyRandomNumberGenerator {
            defer { rng = arng as! G }
            return self._run(&arng)
        }
        var arng = AnyRandomNumberGenerator(rng)
        defer { rng = arng._rng as! G }
        return self._run(&arng)
    }

    /// Returns a random value using the system random number generator.
    @inlinable
    public func run() -> Value {
        var rng = SystemRandomNumberGenerator()
        return self.run(using: &rng)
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
        Gen<NewValue> { rng in transform(self._run(&rng)) }
    }

    /// Transforms generated values into a new generator and runs it.
    @inlinable
    public func flatMap<NewValue: Sendable>(_ transform: @escaping @Sendable (Value) -> Gen<NewValue>) -> Gen<NewValue> {
        Gen<NewValue> { rng in transform(self._run(&rng))._run(&rng) }
    }

    /// Returns a generator of the non-nil results of calling the given transformation.
    ///
    /// - Warning: If the transformation never returns a non-nil value this will loop forever.
    ///   Only use when the predicate succeeds with reasonable probability.
    @inlinable
    public func compactMap<NewValue: Sendable>(_ transform: @escaping @Sendable (Value) -> NewValue?) -> Gen<NewValue> {
        Gen<NewValue> { rng in
            while true {
                if let value = transform(self._run(&rng)) { return value }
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
        return Gen { rng in
            Gen<Int>.int(in: 0...generators.count - 1)
                .flatMap { idx in generators[idx] }
                .run(using: &rng)
        }
    }
}

// MARK: - Numeric generators

extension Gen where Value: FixedWidthInteger {
    @inlinable
    public static func int(in range: ClosedRange<Value>) -> Gen {
        Gen { rng in Value.random(in: range, using: &rng) }
    }
}

extension Gen where Value: BinaryFloatingPoint, Value.RawSignificand: FixedWidthInteger {
    @inlinable
    public static func float(in range: ClosedRange<Value>) -> Gen {
        Gen { rng in Value.random(in: range, using: &rng) }
    }
}

extension Gen where Value == Int    { @inlinable public static func int(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == Int8   { @inlinable public static func int8(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == Int16  { @inlinable public static func int16(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == Int32  { @inlinable public static func int32(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == Int64  { @inlinable public static func int64(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == UInt   { @inlinable public static func uint(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == UInt8  { @inlinable public static func uint8(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == UInt16 { @inlinable public static func uint16(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == UInt32 { @inlinable public static func uint32(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == UInt64 { @inlinable public static func uint64(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == Double { @inlinable public static func double(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }
extension Gen where Value == Float  { @inlinable public static func float32(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } } }

#if !(os(Windows) || os(Android)) && (arch(i386) || arch(x86_64))
extension Gen where Value == Float80 {
    @inlinable public static func float80(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } }
}
#endif

#if canImport(CoreGraphics)
import CoreGraphics
extension Gen where Value == CGFloat {
    @inlinable public static func cgFloat(in range: ClosedRange<Value>) -> Gen { Gen { rng in .random(in: range, using: &rng) } }
}
#endif

// MARK: - Boolean

extension Gen where Value == Bool {
    public static let bool = Gen { rng in Bool.random(using: &rng) }
}

// MARK: - Collection generators

extension Gen {
    /// Produces a random element from a collection (nil if empty).
    @inlinable
    public static func element<C>(of collection: C) -> Gen where C: Collection & Sendable, Value == C.Element?, C.Element: Sendable {
        Gen { rng in collection.randomElement(using: &rng) }
    }

    /// Produces a shuffled array from a collection.
    @inlinable
    public static func shuffled<C>(_ collection: C) -> Gen where C: Collection & Sendable, Value == [C.Element], C.Element: Sendable {
        Gen { rng in collection.shuffled(using: &rng) }
    }
}

extension Gen where Value: Collection & Sendable, Value.Element: Sendable {
    @inlinable public var element: Gen<Value.Element?> { flatMap(Gen<Value.Element?>.element) }
    @inlinable public var shuffled: Gen<[Value.Element]> { flatMap(Gen<[Value.Element]>.shuffled) }
}

extension Gen where Value: CaseIterable & Sendable, Value.AllCases: Sendable {
    @inlinable
    public static var allCases: Gen<Value> {
        Gen<Value.AllCases>.always(Value.allCases).element.map { $0! }
    }
}

// MARK: - Array / Collection / Set / Dictionary generators

extension Gen {
    /// Produces arrays with count drawn from the given generator.
    @inlinable
    public func array(of count: Gen<Int>) -> Gen<[Value]> {
        count.flatMap { n in
            guard n > 0 else { return .always([]) }
            return Gen<[Value]> { rng in
                var array: [Value] = []
                array.reserveCapacity(n)
                for _ in 0..<n { array.append(self._run(&rng)) }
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
            return Gen<C> { rng in
                var c = C()
                c.reserveCapacity(n)
                for _ in 1...n { c.append(self._run(&rng)) }
                return c
            }
        }
    }

    /// Produces dictionaries of at most `count` key-value pairs.
    @inlinable
    public func dictionary<K, V>(ofAtMost count: Gen<Int>) -> Gen<[K: V]> where Value == (K, V) {
        count.flatMap { n in
            guard n > 0 else { return .always([:]) }
            return Gen<[K: V]> { rng in
                var d: [K: V] = [:]
                d.reserveCapacity(n)
                for _ in 1...n { let (k, v) = self._run(&rng); d[k] = v }
                return d
            }
        }
    }

    /// Produces `SetAlgebra` sets with at most `count` elements.
    @inlinable
    public func set<S>(ofAtMost count: Gen<Int>) -> Gen<S> where S: SetAlgebra, S.Element == Value {
        count.flatMap { n in
            guard n > 0 else { return .always(S()) }
            return Gen<S> { rng in
                var s = S()
                for _ in 1...n { s.insert(self._run(&rng)) }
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
            return Gen<Set<Value>> { rng in
                var s: Set<Value> = []
                for _ in 1...n { s.insert(self._run(&rng)) }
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
            .map { UnicodeScalar($0)! }
    }
}

extension Gen where Value == Character {
    @inlinable
    public static func character(in range: ClosedRange<Value>) -> Gen {
        Gen<UnicodeScalar>
            .unicodeScalar(in: range.lowerBound.unicodeScalars.first!...range.upperBound.unicodeScalars.last!)
            .map(Character.init)
    }

    public static let number          = Gen.character(in: "0"..."9")
    public static let uppercaseLetter = Gen.character(in: "A"..."Z")
    public static let lowercaseLetter = Gen.character(in: "a"..."z")
    public static let letter          = Gen<Character?>.element(of: Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") as [Character]).map { $0! }
    public static let letterOrNumber  = Gen<Character?>.element(of: Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") as [Character]).map { $0! }
    public static let ascii           = Gen<UInt32>.int(in: 0...127).map { UnicodeScalar($0)! }
    public static let latin1          = Gen<UInt32>.int(in: 0...255).map { UnicodeScalar($0)! }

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
        let gens = Array(self)  // materialize to avoid capturing non-Sendable Sequence self
        return Gen<[B]> { rng in gens.map { transform($0.run(using: &rng)) } }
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
