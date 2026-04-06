#if canImport(Testing)
import Testing

/// A trait that pins a property-based test to a fixed RNG seed.
///
/// Apply to a `@Test` function or `@Suite` to make every `forAll` call
/// inside use the specified seed, enabling deterministic reproduction of
/// failures.
///
/// ```swift
/// @Test(.fixedSeed(12345))
/// func myProperty() async {
///     await forAll("some property") { (n: Int) in … }
/// }
/// ```
///
/// - Note: Seed propagation via `TestScoping` requires Swift 6.3 / Xcode 26 or later.
///   On earlier toolchains the trait compiles but does not inject the seed automatically;
///   pass the seed explicitly via `forAll(_:seed:)` instead.
// TestScoping was introduced in Swift Testing as shipped with Swift 6.3 (Xcode 26).
// On Linux with Swift 6.0/6.1 the protocol does not exist yet.
#if compiler(>=6.2)
public struct FixedSeedTrait: TestTrait, SuiteTrait, TestScoping {
    /// The current fixed seed provided by the trait, if any.
    @TaskLocal
    public static var currentSeed: UInt64?

    /// The seed value to use.
    public let seed: UInt64

    public init(seed: UInt64) {
        self.seed = seed
    }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        try await Self.$currentSeed.withValue(seed) {
            try await function()
        }
    }
}
#else
public struct FixedSeedTrait: TestTrait, SuiteTrait {
    /// The current fixed seed provided by the trait, if any.
    @TaskLocal
    public static var currentSeed: UInt64?

    /// The seed value to use.
    public let seed: UInt64

    public init(seed: UInt64) {
        self.seed = seed
    }
}
#endif

extension Trait where Self == FixedSeedTrait {
    /// Provides a fixed seed for a property-based test.
    ///
    /// - Parameter seed: The seed value to use for reproduction.
    public static func fixedSeed(_ seed: UInt64) -> Self {
        FixedSeedTrait(seed: seed)
    }
}

#endif
