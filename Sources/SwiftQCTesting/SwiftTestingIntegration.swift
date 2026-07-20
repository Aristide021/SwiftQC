// SwiftTestingIntegration.swift
// SwiftQCTesting — swift-testing integration for SwiftQC.
//
// Import this module in swift-testing test targets:
//
//   import SwiftQC
//   import SwiftQCTesting
//
// Then use withSwiftTestingReporting to ensure that:
//  1. Intermediate shrink candidates do not register as test failures.
//  2. The minimal counterexample is recorded via Issue.record at the right location.
//
//   @Test func myProperty() async {
//       await withSwiftTestingReporting {
//           _ = await forAll("my property") { (n: Int) in ... }
//       }
//   }

import Testing
import SwiftQC

/// Runs `body` with swift-testing failure recording and shrink suppression
/// injected into `PropertyRunner`.
///
/// - Shrink candidates are wrapped in `withKnownIssue(isIntermittent: true)` so
///   intermediate failures don't appear in the test report.
/// - The minimal counterexample is recorded via `Issue.record` at the call site.
public func withSwiftTestingReporting(_ body: () async throws -> Void) async rethrows {
    let suppressor: ShrinkSuppressionHook.Suppressor = { operation in
        var captured: Result<Void, Error> = .success(())
        var hasSuppressed = false
        await withKnownIssue(isIntermittent: true) {
            do { try await operation() }
            catch {
                captured = .failure(error)
                hasSuppressed = true
            }
        }
        return (captured, hasSuppressed)
    }

    let recorder: FailureRecordingHook.Recorder = { error, message, file, line in
        Issue.record(
            error,
            Comment(rawValue: message),
            sourceLocation: SourceLocation(
                fileID: String(describing: file),
                filePath: String(describing: file),
                line: Int(line),
                column: 0
            )
        )
    }

    try await ShrinkSuppressionHook.$current.withValue(suppressor) {
        try await FailureRecordingHook.$current.withValue(recorder, operation: body)
    }
}
