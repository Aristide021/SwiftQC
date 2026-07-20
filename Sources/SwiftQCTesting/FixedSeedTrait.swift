// FixedSeedTrait.swift
// SwiftQCTesting — fixed-seed trait for swift-testing.
//
// Moved from SwiftQC core to break the Testing framework dependency in the
// standalone CLI binary. Import SwiftQCTesting to use .fixedSeed() in
// @Test functions.

import Testing
import SwiftQC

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
// TestScoping was introduced in Swift Testing shipped with Swift 6.3 / Xcode 26.
#if compiler(>=6.2)
public struct FixedSeedTrait: TestTrait, SuiteTrait, TestScoping {
    public let seed: UInt64

    public init(seed: UInt64) {
        self.seed = seed
    }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        // Inject via SeedOverrideHook so PropertyRunner picks it up without
        // importing Testing directly.
        try await SeedOverrideHook.$current.withValue(seed) {
            try await function()
        }
    }
}
#else
public struct FixedSeedTrait: TestTrait, SuiteTrait {
    public let seed: UInt64
    public init(seed: UInt64) { self.seed = seed }
}
#endif

extension Trait where Self == FixedSeedTrait {
    /// Provides a fixed seed for a property-based test.
    public static func fixedSeed(_ seed: UInt64) -> Self {
        FixedSeedTrait(seed: seed)
    }
}
