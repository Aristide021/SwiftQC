// Xoshiro.swift
// Originally from pointfreeco/swift-gen (MIT License)
// Vendored and extended by SwiftQC

/// A seedable xoshiro256** random number generator.
///
/// Use `init(seed:)` for reproducible sequences. The same seed always
/// produces the same sequence of values, making it suitable for
/// deterministic property-based test runs.
public struct Xoshiro: RandomNumberGenerator, Sendable {
    @usableFromInline
    var state: (UInt64, UInt64, UInt64, UInt64)

    /// Creates a generator with a random initial state.
    @inlinable
    public init() {
        self.state = zip(
            Gen<UInt64>.uint64(in: .min ... .max),
            Gen<UInt64>.uint64(in: .min ... .max),
            Gen<UInt64>.uint64(in: .min ... .max),
            Gen<UInt64>.uint64(in: .min ... .max)
        ).run()
    }

    /// Creates a generator with a fixed seed for reproducibility.
    @inlinable
    public init(seed: UInt64) {
        self.state = (seed, 18_446_744, 073_709, 551_615)
        for _ in 1...10 { _ = self.next() }  // perturb initial state
    }

    /// Creates a generator from a full internal state snapshot.
    ///
    /// Use with `currentState` to resume from an exact point in the sequence.
    @inlinable
    public init(state: (UInt64, UInt64, UInt64, UInt64)) {
        self.state = state
    }

    @inlinable
    public mutating func next() -> UInt64 {
        let x = self.state.1 &* 5
        let result = ((x &<< 7) | (x &>> 57)) &* 9
        let t = self.state.1 &<< 17
        self.state.2 ^= self.state.0
        self.state.3 ^= self.state.1
        self.state.1 ^= self.state.2
        self.state.0 ^= self.state.3
        self.state.2 ^= t
        self.state.3 = (self.state.3 &<< 45) | (self.state.3 &>> 19)
        return result
    }

    /// The current internal state. Use with `init(state:)` to snapshot and restore.
    public var currentState: (UInt64, UInt64, UInt64, UInt64) { state }
}
