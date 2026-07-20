// TestFrameworkHooks.swift
// SwiftQC — injectable hooks that let test framework adapters plug into PropertyRunner
// without creating a compile-time dependency on XCTest or swift-testing.
//
// Default implementations (plain Swift, no framework) live here.
// SwiftQCXCTest and SwiftQCTesting set these task-locals before calling forAll.

/// Wraps a shrink candidate run so that intermediate failures don't register as
/// test failures in the active test framework.
///
/// SwiftQCTesting sets this to a closure that calls `withKnownIssue(isIntermittent: true)`.
/// The default captures the error silently — correct for XCTest and plain Swift.
public enum ShrinkSuppressionHook {
    public typealias Suppressor = @Sendable (@escaping () async throws -> Void) async
        -> (result: Result<Void, Error>, hasSuppressedFailures: Bool)

    @TaskLocal public static var current: Suppressor? = nil
}

/// Provides a seed override from the active test framework trait (e.g. `.fixedSeed()`).
///
/// SwiftQCTesting sets this when a `FixedSeedTrait` is active so that `forAll`
/// uses the trait's seed without importing `Testing` in the core library.
public enum SeedOverrideHook {
    @TaskLocal public static var current: UInt64? = nil
}

/// Records the final minimal counterexample as a test failure in the active framework.
///
/// SwiftQCTesting sets this to call `Issue.record`.
/// SwiftQCXCTest sets this to call `XCTFail`.
/// The default (ConsoleReporter path) is a no-op — the reporter handles display.
public enum FailureRecordingHook {
    public typealias Recorder = @Sendable (Error, String, StaticString, UInt) -> Void

    @TaskLocal public static var current: Recorder? = nil
}
