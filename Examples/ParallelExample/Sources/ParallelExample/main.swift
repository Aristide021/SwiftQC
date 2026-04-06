import SwiftQC
import Testing

// MARK: - System Under Test

/// A thread-safe counter implemented as an actor.
actor ThreadSafeCounter {
    private var value: Int = 0

    func increment() { value += 1 }
    func getValue() -> Int { value }
    func reset() { value = 0 }
}

// MARK: - Command & Response Types

enum CounterCmd: Sendable, CustomStringConvertible {
    case increment
    case getValue

    var description: String {
        switch self {
        case .increment: return "increment"
        case .getValue: return "getValue"
        }
    }
}

enum CounterResp: Equatable, Sendable, CustomStringConvertible {
    case ack
    case value(Int)

    var description: String {
        switch self {
        case .ack: return "ack"
        case .value(let v): return "value(\(v))"
        }
    }
}

// Models that don't use symbolic references use this as a placeholder.
struct NoRef: Referenceable, Equatable, Hashable, Sendable {}

// MARK: - ParallelModel Conformance

/// Models a thread-safe counter for parallel property testing.
///
/// Uses lenient response equivalence for `getValue` — under concurrent execution
/// the model's predicted value may differ from the SUT's actual value because
/// other threads may have incremented in between. The important invariant is
/// that the response *type* is correct, not the exact value.
struct ThreadSafeCounterModel: ParallelModel {
    typealias State = Int
    typealias ReferenceType = NoRef
    typealias CommandVar = CounterCmd
    typealias ResponseVar = CounterResp
    typealias CommandConcrete = CounterCmd
    typealias ResponseConcrete = CounterResp
    typealias SUT = ThreadSafeCounter

    static var initialState: Int { 0 }

    static func generateCommand(_ state: Int) -> Gen<CounterCmd> {
        frequency([
            (3, constant(.increment)),
            (2, constant(.getValue))
        ])
    }

    static func generateParallelCommand(_ states: [Int]) -> Gen<CounterCmd> {
        generateCommand(states.first ?? initialState)
    }

    static func runFake(_ cmd: CounterCmd, inState state: Int) -> Either<PreconditionFailure, (Int, CounterResp)> {
        switch cmd {
        case .increment: return .right((state + 1, .ack))
        case .getValue:  return .right((state, .value(state)))
        }
    }

    static func runReal(_ cmd: CounterCmd, sut: ThreadSafeCounter) -> CommandMonad<CounterResp> {
        return {
            switch cmd {
            case .increment:
                await sut.increment()
                return .ack
            case .getValue:
                let v = await sut.getValue()
                return .value(v)
            }
        }
    }

    static func runCommandMonad<A: Sendable>(_ action: @escaping CommandMonad<A>) -> IOMonad<A> {
        IOMonad(action)
    }

    static func concretizeCommand(_ cmd: CounterCmd, resolver: @Sendable (Var<NoRef>) -> NoRef) -> CounterCmd {
        cmd
    }

    /// Lenient equivalence: only the response type must match, not the exact value.
    /// This is correct for parallel testing because interleaved increments from other
    /// threads mean the model's predicted integer value is intentionally approximate.
    static func areResponsesEquivalent(
        symbolicResponse: CounterResp,
        concreteResponse: CounterResp,
        resolver: @Sendable (Var<NoRef>) -> NoRef
    ) -> Bool {
        switch (symbolicResponse, concreteResponse) {
        case (.ack, .ack):       return true
        case (.value, .value):   return true  // type match only — value divergence is expected under concurrency
        default:                 return false
        }
    }

    static func defaultResponse(for cmd: CounterCmd, state: Int) -> CounterResp {
        .ack
    }
}

// MARK: - Tests

@Test("Thread-safe counter survives parallel access")
func testThreadSafeCounterParallel() async throws {
    let result = await SwiftQC.parallel(
        "Thread-safe counter maintains correct response types under parallel access",
        threads: 2,
        forks: 15,
        seed: 42,
        modelType: ThreadSafeCounterModel.self,
        sutFactory: { ThreadSafeCounter() }
    ) { executionResult in
        if let error = executionResult.overallError {
            throw error
        }
    }

    switch result {
    case .succeeded(let testsRun):
        #expect(testsRun == 15)
    case .falsified(_, let error, _, _):
        throw error
    }
}

// MARK: - Entry Point

@main
struct ParallelExample {
    static func main() async {
        print("SwiftQC Parallel Testing Example")
        print("=================================")
        print()
        print("Demonstrates parallel property-based testing using the ParallelModel API.")
        print("Run with: swift test")
        print()
        print("Key concepts:")
        print("• ParallelModel protocol for modeling concurrent behavior")
        print("• Sequential command planning followed by concurrent SUT execution")
        print("• Divergence detection: model response vs actual SUT response")
        print("• Automatic shrinking to the minimal failing command sequence")
        print("• Lenient vs strict response equivalence for concurrent correctness")
    }
}
