//
//  ParallelRunner.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/16/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//

// File: Sources/SwiftQC/Parallel/ParallelRunner.swift

import Foundation // For NSLock

// MARK: - Early Exit Flag
// A lock-protected boolean flag shared across concurrent task closures.
// When one task hits a SUT error it sets this flag; other tasks check it
// before starting their expensive SUT call and bail immediately if set.
// NSLock is used instead of Synchronization.Atomic (macOS 15+) so the
// implementation stays compatible with the macOS 14 / iOS 17 deployment target.
// Lock acquisition overhead (~10 ns) is negligible versus the SUT call avoided.
// @unchecked Sendable is safe because all mutation is serialised through the lock.
private final class EarlyExitFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _isSet = false

    var isSet: Bool {
        lock.withLock { _isSet }
    }

    func set() {
        lock.withLock { _isSet = true }
    }
}

// DefaultableResponse protocol removed - now using ParallelModel.defaultResponse requirement

// MARK: - Top-Level Helper Actors

private actor Orchestrator<Model: ParallelModel> where
    Model.State: Sendable & Comparable,
    Model.CommandVar: Sendable,
    Model.ResponseVar: Sendable,
    Model.ReferenceType: Sendable
{
    private var modelStates: [Model.State]
    private var rng: Xoshiro
    private var commandLog: [(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)] = []
    // modelReferenceMap is for orchestrator's internal simulation during planning.
    private var modelReferenceMap: [Var<Model.ReferenceType>: Model.ReferenceType] = [:]
    private let initialThreads: Int

    init(threads: Int, initialSeed: UInt64) {
        self.initialThreads = threads
        self.modelStates = Array(repeating: Model.initialState, count: threads)
        self.rng = Xoshiro(seed: initialSeed)
    }

    // Not currently used externally, but could be if direct model inspection was needed.
    // func getModelResolverForPlanning() -> @Sendable (Var<Model.ReferenceType>) -> Model.ReferenceType { ... }
    
    // func updateModelReferenceMap(newRefs: [Var<Model.ReferenceType>: Model.ReferenceType]) { ... }

    func planOperations(totalOps: Int) -> [(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)] {
        var plannedOpsForSUT: [(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)] = []
        self.commandLog = [] // Reset for this planning pass
        self.modelStates = Array(repeating: Model.initialState, count: initialThreads) // Reset model states
        self.modelReferenceMap = [:] // Reset model ref map

        var opIdCounter = 0
        var generationAttempts = 0
        let maxGenerationAttempts = totalOps * 3 

        while opIdCounter < totalOps && generationAttempts < maxGenerationAttempts {
            generationAttempts += 1
            let virtualThreadId = opIdCounter % modelStates.count
            let symbolicCmd = Model.generateParallelCommand(modelStates).run(using: &rng)
            let stateBefore = modelStates[virtualThreadId]
            
            let fakeRunResult = Model.runFake(symbolicCmd, inState: stateBefore)

            switch fakeRunResult {
            case .right((let nextModelState, _ /* let modelResponse */ )): // modelResponse from runFake is not used in P1 planning
                plannedOpsForSUT.append((opId: opIdCounter, symbolic: symbolicCmd, virtualThreadId: virtualThreadId))
                self.commandLog.append((opId: opIdCounter, symbolic: symbolicCmd, virtualThreadId: virtualThreadId))
                modelStates[virtualThreadId] = nextModelState
                opIdCounter += 1
            case .left:
                continue
            }
        }
        if opIdCounter < totalOps {
            // Silently accept partial plans; the runner handles empty/short plans gracefully.
        }
        return plannedOpsForSUT
    }
    
    func getCommandLogForShrinking() -> [(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)] {
        return commandLog
    }

    func getInitialModelStates() -> [Model.State] {
        return Array(repeating: Model.initialState, count: initialThreads)
    }
}

private actor SUTReferenceManager<Model: ParallelModel> where Model.ReferenceType: Sendable {
    private var refMap: [Var<Model.ReferenceType>: Model.ReferenceType] = [:]

    func getResolver() -> @Sendable (Var<Model.ReferenceType>) throws -> Model.ReferenceType {
        let currentRefs = self.refMap
        return { symbolicVar in
            guard let concreteRef = currentRefs[symbolicVar] else {
                throw SwiftQCError.resolverFailed(varId: symbolicVar.id, availableIds: currentRefs.keys.map(\.id))
            }
            return concreteRef
        }
    }

    func store(newRefs: [Var<Model.ReferenceType>: Model.ReferenceType]) {
        refMap.merge(newRefs, uniquingKeysWith: { (current, _) in current })
    }
    
    func reset() {
        refMap = [:]
    }
}

// MARK: - Main Parallel Runner Function

/// Runs a parallel property-based test against a concurrent system under test.
///
/// Commands are planned using the model's initial state per virtual thread, then dispatched
/// concurrently to the real SUT. After execution, each SUT response is compared against the
/// model's prediction using `Model.areResponsesEquivalent`.
///
/// - Note: **Simplified divergence model.** This runner does *not* implement true
///   linearizability checking. It compares each SUT response against what the model predicts
///   starting from the *initial* state for that virtual thread — not from the true
///   concurrently-interleaved state that actually occurred. As a result,
///   `areResponsesEquivalent` must account for valid concurrent interleavings (e.g., by
///   accepting a range of responses rather than a single expected value). Verifying that
///   *some* valid sequential ordering of the concurrent commands explains all observed
///   responses — true linearizability — is a significantly harder algorithm and is not
///   implemented in this release.
public func parallel<Model: ParallelModel & Sendable, SUT_Runner>(
    _ propertyName: String,
    threads: Int = 2,
    forks: Int = 10,
    seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(),
    file: StaticString = #file,
    line: UInt = #line,
    modelType: Model.Type,
    sutFactory: @escaping @Sendable () async -> SUT_Runner,
    _ property: @escaping (ParallelExecutionResult<Model>) async throws -> Void
) async -> TestResult<ParallelExecutionResult<Model>>
    where Model.State: Sendable & Comparable,
          Model.CommandVar: Sendable,
          Model.ResponseVar: Sendable,
          Model.CommandConcrete: Sendable,
          Model.ResponseConcrete: Sendable,
          Model.ReferenceType: Sendable,
          SUT_Runner: Sendable,
          Model.SUT == SUT_Runner
{
    let effectiveSeed: UInt64
    if let providedSeed = seed {
        effectiveSeed = providedSeed
    } else {
        var localRng = SystemRandomNumberGenerator() // Create a mutable instance
        effectiveSeed = localRng.next()             // Call next() on the mutable instance
    }

    // Test initialization - could be logged via reporter if needed

    let orchestrator = Orchestrator<Model>(threads: threads, initialSeed: effectiveSeed)
    let sutRefManager = SUTReferenceManager<Model>()
    let factoryToPass: @Sendable () async -> SUT_Runner = sutFactory

    let initialCommandPlan = await orchestrator.planOperations(totalOps: forks)
    
    // Command plan validation - empty plans will be handled by property execution

    var executionResultAfterRunner = await executeParallelRunInternal(
        commandPlan: initialCommandPlan,
        modelType: Model.self,
        passedSutFactory: factoryToPass,
        sutRefManager: sutRefManager,
        orchestrator: orchestrator,
        threads: threads
    )

    let errorDetectedByRunner = executionResultAfterRunner.overallError // Capture the error from the runner
    var finalErrorToReport: Error? = errorDetectedByRunner // Initialize with runner's error

    if errorDetectedByRunner == nil { // Only run the property if no error was detected
        do {
            try await property(executionResultAfterRunner)
            // Property executed successfully
        } catch {
            finalErrorToReport = error // Update to the error from the property
            executionResultAfterRunner.overallError = error // Update the result struct
        }
    }

    if let actualFailureError = finalErrorToReport {
        // Handle shrinking logic
        reporter.reportFailure(description: propertyName, input: initialCommandPlan, error: actualFailureError, file: file, line: line)
        
        let commandLog = await orchestrator.getCommandLogForShrinking()
        let shrinkCandidates = generateParallelShrinkCandidates(for: commandLog, modelType: Model.self)
        
        var shrinkCount = 0
        var minimalPlan = commandLog
        var minimalResult = executionResultAfterRunner
        var minimalError = actualFailureError
        
        for candidate in shrinkCandidates {
            guard !Task.isCancelled else { break }
            // Reset SUT reference manager for each shrinking attempt
            await sutRefManager.reset()
            
            let candidateResult = await executeParallelRunInternal(
                commandPlan: candidate,
                modelType: Model.self,
                passedSutFactory: factoryToPass,
                sutRefManager: sutRefManager,
                orchestrator: orchestrator,
                threads: threads
            )
            
            var candidateError: Error? = candidateResult.overallError
            
            // Test property on candidate if no runner error
            if candidateError == nil {
                do {
                    try await property(candidateResult)
                } catch {
                    candidateError = error
                }
            }
            
            // If candidate also fails, it's a smaller counterexample
            if let candidateFailureError = candidateError {
                reporter.reportShrinkProgress(from: minimalPlan, to: candidate)
                minimalPlan = candidate
                // Propagate the failure error into the result so callers see a consistent overallError
                var updatedResult = candidateResult
                updatedResult.overallError = candidateFailureError
                minimalResult = updatedResult
                minimalError = candidateFailureError
                shrinkCount += 1
            }
        }
        
        // Report final minimal counterexample
        reporter.reportFinalCounterexample(description: propertyName, input: minimalPlan, error: minimalError, file: file, line: line)
        
        let failureComment = "Minimal failing parallel command sequence for '\(propertyName)' (length \(minimalPlan.count)). Seed: \(effectiveSeed)."
        FailureRecordingHook.current?(minimalError, failureComment, file, line)
        
        return .falsified(value: minimalResult, error: minimalError, shrinks: shrinkCount, seed: effectiveSeed)
    } else {
        // No errors from runner or property.
        reporter.reportSuccess(description: propertyName, iterations: forks)
        return .succeeded(testsRun: forks)
    }
}

// Helper for generating shrink candidates for parallel command plans
private func generateParallelShrinkCandidates<Model: ParallelModel & Sendable>(
    for commandPlan: [(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)],
    modelType: Model.Type
) -> [[(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)]] {
    var candidates: [[(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)]] = []
    guard !commandPlan.isEmpty else { return [] }

    candidates.append([]) // Always offer empty

    for i in commandPlan.indices {
        var shrunkPlan = commandPlan
        shrunkPlan.remove(at: i)
        if !shrunkPlan.isEmpty {
            candidates.append(shrunkPlan)
        }
    }

    // Strategy 2: Shrink individual commands using Model.shrinkParallelCommand.
    // Simulate model states to provide context for shrinking each command.
    let maxThread = commandPlan.map(\.virtualThreadId).max() ?? 0
    var threadStates = Array(repeating: Model.initialState, count: maxThread + 1)
    for (index, op) in commandPlan.enumerated() {
        let stateSnapshot = threadStates
        let shrunkCmds = Model.shrinkParallelCommand(stateSnapshot, op.symbolic)
        for shrunkCmd in shrunkCmds {
            var candidate = commandPlan
            candidate[index] = (op.opId, shrunkCmd, op.virtualThreadId)
            candidates.append(candidate)
        }
        if case .right((let nextState, _)) = Model.runFake(op.symbolic, inState: threadStates[op.virtualThreadId]) {
            threadStates[op.virtualThreadId] = nextState
        }
    }

    // Sort by length and then by opId sequence to ensure deterministic order of candidates for testing
    return candidates.sorted {
        if $0.count != $1.count {
            return $0.count < $1.count
        }
        return ($0.map(\.opId).lexicographicallyPrecedes($1.map(\.opId)))
    }
}

// MARK: - Internal Execution Helper
private func executeParallelRunInternal<Model: ParallelModel & Sendable, SUT_Runner>(
    commandPlan: [(opId: Int, symbolic: Model.CommandVar, virtualThreadId: Int)],
    modelType: Model.Type,
    passedSutFactory: @Sendable () async -> SUT_Runner,
    sutRefManager: SUTReferenceManager<Model>,
    orchestrator: Orchestrator<Model>,
    threads: Int
) async -> ParallelExecutionResult<Model>
    where Model.State: Sendable & Comparable,
          Model.CommandVar: Sendable,
          Model.ResponseVar: Sendable,
          Model.CommandConcrete: Sendable,
          Model.ResponseConcrete: Sendable,
          Model.ReferenceType: Sendable,
          SUT_Runner: Sendable,
          Model.SUT == SUT_Runner
{
    let initialModelStatesForRun = await orchestrator.getInitialModelStates()

    guard !Task.isCancelled else {
        return ParallelExecutionResult<Model>(
            initialModelStates: initialModelStatesForRun,
            events: [],
            finalModelStates: initialModelStatesForRun,
            overallError: nil
        )
    }

    let sut = await passedSutFactory()

    var eventHistory: [ParallelEvent<Model>] = []
    var overallErrorInternal: Error? = nil

    let _modelType: Model.Type = Model.self
    // Shared atomic flag: the first task to hit a SUT error sets this, causing
    // all other tasks that haven't yet started their expensive SUT call to bail
    // immediately — no actor hop required, no suspension point needed.
    let earlyExitFlag = EarlyExitFlag()

    await withTaskGroup(of: ParallelEvent<Model>.self) { group in
        for plannedOp in commandPlan {
            let opId = plannedOp.opId
            let symbolicCmd = plannedOp.symbolic
            let virtualThreadIdForModel = plannedOp.virtualThreadId

            group.addTask {
                let taskLocalModelState = initialModelStatesForRun[virtualThreadIdForModel]
                let taskLocalModelRefMap: [Var<Model.ReferenceType>: Model.ReferenceType] = [:]

                let taskLocalModelResolver: @Sendable (Var<Model.ReferenceType>) throws -> Model.ReferenceType = { vSym in
                     guard let cRef = taskLocalModelRefMap[vSym] else {
                        throw SwiftQCError.resolverFailed(varId: vSym.id, availableIds: taskLocalModelRefMap.keys.map(\.id))
                     }
                     return cRef
                }

                let modelStateBeforeOp = taskLocalModelState
                let fakeRunResult = _modelType.runFake(symbolicCmd, inState: modelStateBeforeOp)

                let modelResponseOp: Model.ResponseVar
                let modelStateAfterOp: Model.State

                switch fakeRunResult {
                case .right((let nextState, let response)):
                    modelStateAfterOp = nextState
                    modelResponseOp = response
                case .left(let precondFailure):
                    let err = SwiftQCError.modelInconsistency(opId: opId, command: "\(symbolicCmd)", detail: "\(precondFailure)")
                    let dummyConcreteCmd = try? _modelType.concretizeCommand(symbolicCmd, resolver: taskLocalModelResolver)
                    let dummyModelResponse = _modelType.defaultResponse(for: symbolicCmd, state: modelStateBeforeOp)
                    return ParallelEvent(opId: opId, virtualThreadId: virtualThreadIdForModel, symbolicCommand: symbolicCmd,
                                         concreteCommand: dummyConcreteCmd, modelResponse: dummyModelResponse,
                                         actualResponse: nil, modelStateBefore: modelStateBeforeOp,
                                         modelStateAfter: modelStateBeforeOp, sutError: err)
                }

                let sutOpResolver = await sutRefManager.getResolver()
                let concreteCommand: Model.CommandConcrete
                do {
                    concreteCommand = try _modelType.concretizeCommand(symbolicCmd, resolver: sutOpResolver)
                } catch {
                    earlyExitFlag.set()
                    return ParallelEvent(
                        opId: opId, virtualThreadId: virtualThreadIdForModel, symbolicCommand: symbolicCmd,
                        concreteCommand: nil, modelResponse: _modelType.defaultResponse(for: symbolicCmd, state: modelStateBeforeOp),
                        actualResponse: nil, modelStateBefore: modelStateBeforeOp,
                        modelStateAfter: modelStateAfterOp, sutError: error
                    )
                }

                // Fast early-exit: if another task already found a SUT error, skip the
                // expensive SUT call entirely. Return a placeholder event so the task group
                // can drain cleanly; these events are filtered out in error-detection passes.
                guard !earlyExitFlag.isSet else {
                    let dummyModelResponse = _modelType.defaultResponse(for: symbolicCmd, state: modelStateBeforeOp)
                    return ParallelEvent(
                        opId: opId, virtualThreadId: virtualThreadIdForModel, symbolicCommand: symbolicCmd,
                        concreteCommand: concreteCommand, modelResponse: dummyModelResponse,
                        actualResponse: nil, modelStateBefore: modelStateBeforeOp,
                        modelStateAfter: modelStateAfterOp, sutError: CancellationError()
                    )
                }

                var actualSutResponse: Model.ResponseConcrete? = nil
                var sutError: Error? = nil
                do {
                    let monad = _modelType.runReal(concreteCommand, sut: sut)
                    let ioAction = _modelType.runCommandMonad(monad)
                    actualSutResponse = try await ioAction.run()

                    if let resp = actualSutResponse {
                        let newSutRefs = _modelType.extractNewReferences(responseVar: modelResponseOp, responseConcrete: resp)
                        await sutRefManager.store(newRefs: newSutRefs)
                    }
                } catch {
                    // Signal all other tasks to skip their SUT calls
                    earlyExitFlag.set()
                    sutError = error
                }

                return ParallelEvent(
                    opId: opId, virtualThreadId: virtualThreadIdForModel, symbolicCommand: symbolicCmd,
                    concreteCommand: concreteCommand, modelResponse: modelResponseOp,
                    actualResponse: actualSutResponse, modelStateBefore: modelStateBeforeOp,
                    modelStateAfter: modelStateAfterOp,
                    sutError: sutError
                )
            }
        }

        var collectedEvents: [ParallelEvent<Model>] = []
        for await event in group {
            collectedEvents.append(event)
        }
        eventHistory = collectedEvents.sorted(by: { $0.opId < $1.opId })
    }

    var finalSimulatedModelStates = await orchestrator.getInitialModelStates() // Start from initial states

    for event in eventHistory {
        let shouldSkipModelUpdate = event.sutError != nil &&
                                   !((event.sutError as? SwiftQCError)?.isModelInconsistency ?? false)

        if !shouldSkipModelUpdate {
            let modelStateForThisCmdInFinalSim = finalSimulatedModelStates[event.virtualThreadId]
            if case .right((let nextState, let modelRespForFinalSim)) = Model.runFake(event.symbolicCommand, inState: modelStateForThisCmdInFinalSim) {
                finalSimulatedModelStates[event.virtualThreadId] = nextState // Mutate here
                // Handle references if needed
                if let actualResp = event.actualResponse {
                    let _ = Model.extractNewReferences(responseVar: modelRespForFinalSim, responseConcrete: actualResp) // Changed to _
                }
            }
        }
    }

    // --- Determine overallErrorInternal ---
    overallErrorInternal = nil // Reset before checking

    // Pass 1: Check for actual SUT runtime errors from events.
    // CancellationError events are early-exit placeholders from tasks that were
    // skipped via the atomic flag — they are not real failures and must be ignored.
    for event in eventHistory {
        if let sutErr = event.sutError {
            if sutErr is CancellationError { continue }
            if let qcErr = sutErr as? SwiftQCError, qcErr.isModelInconsistency {
                continue
            }
            overallErrorInternal = sutErr
            break
        }
    }

    // Pass 2: If no direct SUT runtime error, check for divergence or critical nil responses
    if overallErrorInternal == nil {
        for event in eventHistory where event.sutError == nil {
            // Only evaluate events that didn't have a SUT error reported (as that would have been caught above)
            if let actualResp = event.actualResponse {
                let sutResolverForEquivalence = await sutRefManager.getResolver()
                let equivalent: Bool
                do {
                    equivalent = try Model.areResponsesEquivalent(symbolicResponse: event.modelResponse, concreteResponse: actualResp, resolver: sutResolverForEquivalence)
                } catch {
                    overallErrorInternal = SwiftQCError.parallelResolverError(opId: event.opId, command: String(describing: event.concreteCommand), detail: "\(error)")
                    break
                }
                if !equivalent {
                    overallErrorInternal = SwiftQCError.parallelDivergence(opId: event.opId, command: String(describing: event.concreteCommand), modelResponse: "\(event.modelResponse)", sutResponse: "\(actualResp)")
                    break
                }
            } else {
                overallErrorInternal = SwiftQCError.parallelNilSUTResponse(opId: event.opId, command: String(describing: event.concreteCommand))
                break
            }
        }
    }
    
    // If overallErrorInternal is still a "Model Inconsistency" error, that's fine, it means no other SUT errors or divergences occurred.
    // If it's nil, it means no errors of any kind occurred.

    return ParallelExecutionResult<Model>(
        initialModelStates: await orchestrator.getInitialModelStates(),
        events: eventHistory,
        finalModelStates: finalSimulatedModelStates, // Now correctly reflects simulated final states
        overallError: overallErrorInternal
    )
}

fileprivate extension Array {
    func removingDuplicates<T: Hashable>(by keyForValue: (Element) throws -> T) rethrows -> [Element] {
        var seen = Set<T>()
        return try filter { seen.insert(try keyForValue($0)).inserted }
    }
}