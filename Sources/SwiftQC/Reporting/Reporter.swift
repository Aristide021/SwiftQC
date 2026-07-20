//
//  Reporter.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/12/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//
import Foundation

public protocol Reporter {
    func reportSuccess(description: String, iterations: Int)
    func reportFailure(description: String, input: Any, error: Error, file: StaticString, line: UInt)
    func reportShrinkProgress(from: Any, to: Any)
    func reportFinalCounterexample(description: String, input: Any, error: Error, file: StaticString, line: UInt)
    func reportDistribution(description: String, distribution: LabelDistribution)
    func reportCoverage(description: String, edgesCovered: Int, totalEdges: Int, corpusSize: Int)
    /// Emits a debug/progress message. Override to route logs to a custom destination.
    func logMessage(_ message: String)
}

extension Reporter {
    public func reportDistribution(description: String, distribution: LabelDistribution) {}
    public func reportCoverage(description: String, edgesCovered: Int, totalEdges: Int, corpusSize: Int) {}
    public func logMessage(_ message: String) {}
}

// ConsoleReporter remains the same
public struct ConsoleReporter: Reporter {
    public init() {} // Add a public initializer
    
    public func reportSuccess(description: String, iterations: Int) {
        print("✅ Property '\(description)' succeeded after \(iterations) iterations.")
    }
    
    public func reportFailure(description: String, input: Any, error: Error, file: StaticString, line: UInt) {
        // This initial failure report might be noisy if shrinking occurs.
        // Consider if this specific call is still needed for ConsoleReporter,
        // or if only the final counterexample is the primary console output for failures.
        // For now, keeping it as it might be useful for immediate feedback before shrinking.
        print("⚠️ Property '\(description)' failed with input '\(input)' at \(file):\(line). Error: \(error). Shrinking...")
    }
    
    public func reportShrinkProgress(from: Any, to: Any) {
        // Optional: Print shrinking progress for console
        // print("   Shrinking: \(from) -> \(to)")
    }
    
    public func reportFinalCounterexample(description: String, input: Any, error: Error, file: StaticString, line: UInt) {
         print("🔥 Minimal counterexample for property '\(description)' found with input '\(input)' at \(file):\(line). Error: \(error)")
    }

    public func reportDistribution(description: String, distribution: LabelDistribution) {
        guard !distribution.isEmpty else { return }
        print("Distribution for '\(description)' (\(distribution.totalTestsRun) tests):")
        for entry in distribution.entries {
            print(String(format: "  %5.1f%%  %@", entry.percentage, entry.label))
        }
    }

    public func reportCoverage(description: String, edgesCovered: Int, totalEdges: Int, corpusSize: Int) {
        let pct = totalEdges > 0 ? String(format: "%.1f%%", Double(edgesCovered) / Double(totalEdges) * 100) : "n/a"
        print("Coverage for '\(description)': \(edgesCovered)/\(totalEdges) edges (\(pct)), corpus: \(corpusSize) interesting inputs")
    }

    public func logMessage(_ message: String) {
        print(message)
    }
}

// XCTestReporter has moved to the SwiftQCXCTest module.
// Import SwiftQCXCTest to use it in XCTest-based test targets.