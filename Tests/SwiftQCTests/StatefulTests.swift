//
//  StatefulTests.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/12/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//
import XCTest
@testable import SwiftQC // Use @testable to access internal types like stateful runner

// MARK: - Example StateModel: Counter (Copied and adapted from our discussion)

// --- The System Under Test (SUT) ---
// For testing, we need a way to reset the SUT's state between test runs or sequences.
// A class is suitable for this.
@MainActor
class RealCounterSUT {
    private var count: Int = 0

    func increment() {
        count += 1
    }

    func getValue() -> Int {
        return count
    }

    func reset() {
        count = 0
    }
    init() {}
}

@MainActor
class BuggyRealCounterSUT: RealCounterSUT {
    private var callCount = 0

    override func getValue() -> Int {
        let realValue = super.getValue()
        callCount += 1
        if realValue > 2 && callCount % 3 == 0 {
            return realValue + 5
        }
        return realValue
    }
}

// --- CounterModel Conformance ---
struct CounterModel: StateModel {
    typealias State = Int
    typealias ReferenceType = NoReference
    typealias CommandVar = CounterCommand
    typealias ResponseVar = CounterResponse
    typealias CommandConcrete = CounterCommand
    typealias ResponseConcrete = CounterResponse
    typealias SUT = RealCounterSUT

    static let initialState: State = 0

    // Ensure argument labels match the protocol: generateCommand(_ state: State)
    static func generateCommand(_ state: State) -> Gen<CommandVar> {
        return Gen.frequency(
            (7, Gen.always(.increment)),
            (3, Gen.always(.getValue))
        )
    }

    // Ensure labels match: shrinkCommand(_ cmd: CommandVar, inState state: State)
    static func shrinkCommand(_ cmd: CommandVar, inState state: State) -> [CommandVar] {
        return []
    }

    // Ensure labels match: runFake(_ cmd: CommandVar, inState state: State)
    static func runFake(_ cmd: CommandVar, inState state: State) -> Either<PreconditionFailure, (State, ResponseVar)> {
        switch cmd {
        case .increment:
            return .right((state + 1, .ackIncrement))
        case .getValue:
            return .right((state, .value(state)))
        }
    }

    static func runReal(_ cmd: CommandConcrete, sut: RealCounterSUT) -> CommandMonad<ResponseConcrete> {
        return {
            switch cmd {
            case .increment:
                await sut.increment()
                return .ackIncrement
            case .getValue:
                let val = await sut.getValue()
                return .value(val)
            }
        }
    }

    // Ensure labels match: concretizeCommand(_ symbolicCmd: CommandVar, resolver: ResolverType)
    static func concretizeCommand(_ symbolicCmd: CommandVar, resolver: @Sendable (Var<ReferenceType>) throws -> ReferenceType) throws -> CommandConcrete {
        return symbolicCmd
    }

    // Ensure labels match: areResponsesEquivalent(symbolicResponse: ResponseVar, concreteResponse: ResponseConcrete, resolver: ResolverType)
    static func areResponsesEquivalent(symbolicResponse: ResponseVar, concreteResponse: ResponseConcrete, resolver: @Sendable (Var<ReferenceType>) throws -> ReferenceType) throws -> Bool {
        return symbolicResponse == concreteResponse
    }
    
    // Ensure monitoring matches protocol
    static func monitoring<PropValue: Sendable>(from: (oldState: State, newState: State), command: CommandConcrete, response: ResponseConcrete, property: Property<PropValue>) -> Property<PropValue> {
        return property
    }
}

// --- BuggyCounterModel Conformance ---
struct BuggyCounterModel: StateModel {
    typealias State = Int
    typealias ReferenceType = NoReference
    typealias CommandVar = CounterCommand
    typealias ResponseVar = CounterResponse
    typealias CommandConcrete = CounterCommand
    typealias ResponseConcrete = CounterResponse
    typealias SUT = BuggyRealCounterSUT

    static let initialState: State = 0

    static func generateCommand(_ state: State) -> Gen<CommandVar> {
        return CounterModel.generateCommand(state)
    }

    // Implement with correct labels matching the protocol
    static func shrinkCommand(_ cmd: CommandVar, inState state: State) -> [CommandVar] {
        return CounterModel.shrinkCommand(cmd, inState: state)
    }

    static func runFake(_ cmd: CommandVar, inState state: State) -> Either<PreconditionFailure, (State, ResponseVar)> {
        return CounterModel.runFake(cmd, inState: state)
    }

    static func concretizeCommand(_ symbolicCmd: CommandVar, resolver: @Sendable (Var<NoReference>) throws -> NoReference) throws -> CommandConcrete {
        return try CounterModel.concretizeCommand(symbolicCmd, resolver: resolver)
    }

    static func areResponsesEquivalent(symbolicResponse: ResponseVar, concreteResponse: ResponseConcrete, resolver: @Sendable (Var<NoReference>) throws -> NoReference) throws -> Bool {
        return try CounterModel.areResponsesEquivalent(symbolicResponse: symbolicResponse, concreteResponse: concreteResponse, resolver: resolver)
    }

    static func monitoring<PropValue: Sendable>(from: (oldState: State, newState: State), command: CommandConcrete, response: ResponseConcrete, property: Property<PropValue>) -> Property<PropValue> {
        return CounterModel.monitoring(from: from, command: command, response: response, property: property)
    }

    static func runReal(_ cmd: CommandConcrete, sut: BuggyRealCounterSUT) -> CommandMonad<ResponseConcrete> {
        return {
            switch cmd {
            case .increment:
                await sut.increment()
                return .ackIncrement
            case .getValue:
                let val = await sut.getValue()
                return .value(val)
            }
        }
    }
}

// MARK: - Stateful Test Cases
@MainActor // Run tests on main actor to simplify SUT access if not fully Sendable
class StatefulTests: XCTestCase {

    // We need to adapt the runner or how runReal is called to handle the SUT.
    // Option 1: Runner manages SUT (more complex for runner).
    // Option 2: StateModel's runReal uses a shared/static SUT (bad for isolation, but simpler for first test).
    // Option 3: The `stateful` function itself takes an SUT factory.

    // For the very first test, let's use a slightly modified `stateful` call
    // or acknowledge that `runReal` in the model might need to access a test-scoped SUT.
    // The provided `stateful` runner doesn't have a direct way to pass SUT context to `Model.runReal`.

    // Let's assume for this first test that `Model.runReal` will be adapted slightly
    // or we use a shared instance for the SUT within the test method scope.
    // We will need to modify the stateful runner to accommodate this.

    // --- Test with a well-behaved counter ---
    func testCounterModel_BehavesCorrectly() async {
        let result: TestResult<CommandSequence<CounterModel>> = await SwiftQC.stateful(
            "Counter Model Correct Behavior",
            sutFactory: { await RealCounterSUT() }, // MODIFIED: Added await back
            maxCommandsInSequence: 30,
            numberOfSequences: 10
        )

        switch result {
        case .succeeded(let testsRun):
            XCTAssertGreaterThanOrEqual(testsRun, 0)
        case .falsified(let sequence, let error, _, let seed):
            var failureLog = "Counter stateful test failed. Seed: \(seed ?? 0).\nError: \(error)\nSequence:\n"
            for step in sequence.steps {
                failureLog += "  Cmd: \(step.symbolicCommand), ModelResp: \(String(describing: step.modelResponse)), SUTResp: \(String(describing: step.actualResponse)), ModelAfter: \(step.stateAfter)\n"
            }
            XCTFail(failureLog)
        }
    }

    // --- Test with a deliberately buggy counter SUT ---
    func testBuggyCounterModel_DetectsDivergence() async {
        let result: TestResult<CommandSequence<BuggyCounterModel>> = await SwiftQC.stateful(
            "Buggy Counter Model Divergence Test",
            sutFactory: { await BuggyRealCounterSUT() }, // MODIFIED: Added await back
            maxCommandsInSequence: 50,
            numberOfSequences: 20
        )

        switch result {
        case .succeeded(_):
            XCTFail("Buggy counter model test should have failed, but it succeeded.")
        case .falsified(_, let error, _, _):
            XCTAssertTrue(error is SwiftQCError, "Expected a SwiftQCError for divergence. Got: \(type(of: error))")
            if let qcError = error as? SwiftQCError {
                XCTAssertTrue(qcError.isDivergence, "Error should indicate divergence. Got: \(qcError)")
            }
        }
    }
}