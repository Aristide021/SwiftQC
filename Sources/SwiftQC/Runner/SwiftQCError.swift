//
//  SwiftQCError.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/12/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//

/// A simple error type for use in property test closures.
///
/// When a property under test needs to signal failure with a custom message,
/// throw a `TestFailureError`:
/// ```swift
/// forAll("commutativity") { (a: Int, b: Int) in
///     if a + b != b + a { throw TestFailureError(message: "violated") }
/// }
/// ```
public struct TestFailureError: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }
    public init(message: String) { self.message = message }
}

/// Typed error hierarchy for SwiftQC framework internals.
public enum SwiftQCError: Error, Sendable, CustomStringConvertible {

    // MARK: - Resolver errors

    case resolverFailed(varId: Int, availableIds: [Int])

    // MARK: - Generator errors

    case generatorFailed(typeName: String, detail: String)

    // MARK: - Model–SUT comparison errors

    case modelSUTDivergence(command: String, modelResponse: String, sutResponse: String)

    case nilSUTResponse(command: String)

    // MARK: - Parallel-specific errors

    case modelInconsistency(opId: Int, command: String, detail: String)

    case parallelResolverError(opId: Int, command: String, detail: String)

    case parallelDivergence(opId: Int, command: String, modelResponse: String, sutResponse: String)

    case parallelNilSUTResponse(opId: Int, command: String)

    // MARK: - Internal

    case internalError(String)

    // MARK: - Computed helpers

    public var isModelInconsistency: Bool {
        if case .modelInconsistency = self { return true }
        return false
    }

    public var isDivergence: Bool {
        switch self {
        case .modelSUTDivergence, .parallelDivergence: return true
        default: return false
        }
    }

    // MARK: - CustomStringConvertible

    public var description: String {
        switch self {
        case .resolverFailed(let varId, let availableIds):
            return "Resolver Error: No concrete reference for symbolic Var \(varId). Available: \(availableIds)"
        case .generatorFailed(let typeName, let detail):
            return "Generator for \(typeName) threw in recording mode: \(detail)"
        case .modelSUTDivergence(let command, let modelResponse, let sutResponse):
            return "Model-SUT Response Divergence. Cmd: \(command), ModelResp: \(modelResponse), SUTResp: \(sutResponse)"
        case .nilSUTResponse(let command):
            return "Critical Runner Error: Actual SUT response is nil but no error was thrown by runReal. Cmd: \(command)"
        case .modelInconsistency(let opId, let command, let detail):
            return "Model Inconsistency: Planned op \(command) opId \(opId) failed model precondition during SUT phase. \(detail)"
        case .parallelResolverError(let opId, let command, let detail):
            return "Parallel Resolver Error during equivalence check: OpId \(opId), Cmd \(command). \(detail)"
        case .parallelDivergence(let opId, let command, let modelResponse, let sutResponse):
            return "Parallel Divergence: OpId \(opId), Cmd \(command), ModelResp \(modelResponse), SUTResp \(sutResponse)"
        case .parallelNilSUTResponse(let opId, let command):
            return "Parallel Critical: Nil SUT response without error for OpId \(opId), Cmd \(command)"
        case .internalError(let detail):
            return detail
        }
    }
}
