// AnyRandomNumberGenerator.swift
// Originally from pointfreeco/swift-gen (MIT License)
// Vendored and extended by SwiftQC

/// A type-erased random number generator.
public struct AnyRandomNumberGenerator: RandomNumberGenerator, @unchecked Sendable {
    @usableFromInline
    internal var _rng: any RandomNumberGenerator

    @inlinable
    public init(_ rng: any RandomNumberGenerator) {
        self._rng = rng
    }

    @inlinable
    public mutating func next() -> UInt64 {
        self._rng.next()
    }
}
