// XCTestReporter.swift
// SwiftQCXCTest — XCTest integration for SwiftQC.
//
// Import this module in XCTest-based test targets:
//
//   import SwiftQC
//   import SwiftQCXCTest
//
// Then set up SwiftQC to use XCTest for failure recording before calling forAll:
//
//   func testMyProperty() async {
//       await withXCTestReporting {
//           _ = await forAll("my property") { (n: Int) in ... }
//       }
//   }
//
// withXCTestReporting injects XCTFail via FailureRecordingHook so that SwiftQC's
// minimal counterexamples surface as XCTest failures at the correct source location.

import XCTest
import SwiftQC

/// A `Reporter` that reports the minimal counterexample via `XCTFail`.
///
/// Use this as the `reporter:` argument to `forAll` when running inside XCTest
/// and you want failures to appear in the Xcode test navigator:
///
/// ```swift
/// _ = await forAll("my property", reporter: XCTestReporter()) { (n: Int) in
///     // ...
/// }
/// ```
///
/// Alternatively, use `withXCTestReporting { }` to apply it globally to a block.
public struct XCTestReporter: Reporter {
    public init() {}

    public func reportSuccess(description: String, iterations: Int) {}
    public func reportFailure(description: String, input: Any, error: Error,
                              file: StaticString, line: UInt) {}
    public func reportShrinkProgress(from: Any, to: Any) {}

    public func reportFinalCounterexample(description: String, input: Any, error: Error,
                                          file: StaticString, line: UInt) {
        XCTFail("""
        Property '\(description)' falsified.
        Minimal counterexample: \(input)
        Error: \(error)
        """, file: file, line: line)
    }
}

/// Runs `body` with XCTest failure recording injected into `PropertyRunner`.
///
/// Within the block, any `forAll` property that falsifies will call `XCTFail`
/// at the original call site's source location.
public func withXCTestReporting(_ body: () async throws -> Void) async rethrows {
    let recorder: FailureRecordingHook.Recorder = { error, message, file, line in
        XCTFail(message, file: file, line: line)
    }
    try await FailureRecordingHook.$current.withValue(recorder, operation: body)
}
