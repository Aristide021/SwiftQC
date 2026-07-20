//
//  PropertyRunner.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/12/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//

// Runs `operation` under whatever shrink-suppression the active test framework
// requires, using the injected hook or a plain error-capture fallback.
private func suppressShrinkFailures<T>(
    _ operation: @escaping () async throws -> T
) async -> (result: Result<T, Error>, hasSuppressedFailures: Bool) {
    if let suppressor = ShrinkSuppressionHook.current {
        // Framework hook (e.g. SwiftQCTesting wraps with withKnownIssue).
        // The hook returns (Result<Void,Error>, Bool) — we re-run to capture T.
        var captured: Result<T, Error> = .failure(SwiftQCError.internalError("suppressor did not execute"))
        let (_, suppressed) = await suppressor {
            do { captured = .success(try await operation()) }
            catch { captured = .failure(error) }
        }
        return (captured, suppressed)
    }
    // Default: plain error capture — correct for CLI and XCTest contexts.
    do {
        return (.success(try await operation()), false)
    } catch {
        return (.failure(error), true)
    }
}


// Extension for Result convenience
private extension Result {
    var isFailure: Bool {
        switch self {
        case .success: return false
        case .failure: return true
        }
    }
}

/// Runs a property-based test for a single `Arbitrary` input type.
///
/// SwiftQC's `forAll` function automatically:
/// 1. Generates random inputs of the specified `Input` type using its `Arbitrary` conformance.
/// 2. Runs the provided `property` closure with each input.
/// 3. If the property fails (throws an error), it attempts to shrink the failing input
///    to a minimal counterexample using the `Input` type's `shrinker`.
/// 4. Reports success or the minimal failure (integrating with Swift Testing when available).
///
/// - Parameters:
///   - description: A textual description of the property being tested.
///   - count: The number of successful test iterations to run. Defaults to 100.
///   - seed: An optional fixed seed for the random number generator. If `nil`, a random seed is used.
///           Providing a seed ensures reproducibility of test runs, especially failures.
///   - reporter: A `Reporter` instance to handle logging of test progress and results.
///               Defaults to `ConsoleReporter`.
///   - file: The file where the test is defined (automatically captured).
///   - line: The line where the test is defined (automatically captured).
///   - property: An async closure that takes a value of `Input.Value` and throws an error if the property fails.
///               The `Input.Value` must conform to `Sendable`.
///   - arbitraryType: The `Arbitrary` conforming type to use for generating inputs. Defaults to `Input.self`.
/// - Returns: A `TestResult` indicating whether the test succeeded or failed, including details
///            like the minimal counterexample and seed if falsified.
public func forAll<Input: Arbitrary>( // Arbitrary.Value is Sendable via protocol constraint
  _ description: String,
  count: Int = 100,
  seed: UInt64? = nil,
  reporter: Reporter = ConsoleReporter(),
  file: StaticString = #file,
  line: UInt = #line,
  _ property: @escaping (Input.Value) async throws -> Void,
  _ arbitraryType: Input.Type = Input.self
) async -> TestResult<Input.Value> {
    let effectiveSeed: UInt64
    if let providedSeed = seed {
        effectiveSeed = providedSeed
    } else {
        // Check for a trait-provided seed (injected via SeedOverrideHook by SwiftQCTesting).
        if let traitSeed = SeedOverrideHook.current {
            effectiveSeed = traitSeed
        } else {
            var localSystemRng = SystemRandomNumberGenerator()
            effectiveSeed = localSystemRng.next()
        }
    }
    var xoshiroRng = Xoshiro(seed: effectiveSeed)
    var collectedLabels: [Set<String>] = []
    let corpus = Corpus()
    let coverageEnabled = CoverageMap.isInstrumented
    let snapshotInterval = max(1, count / 10)

    RunObserver.emit(.started(description: description, planned: count, seed: effectiveSeed))

    for testIndex in 0..<count {
        if Task.isCancelled {
            reporter.reportSuccess(description: description, iterations: testIndex)
            return .succeeded(testsRun: testIndex)
        }

        // Input source: corpus replay (~20% when corpus is non-empty) or fresh random generation.
        let currentInput: Input.Value
        let capturedNodes: [ChoiceNode]
        let capturedDraws: [(start: Int, end: Int)]

        if coverageEnabled, !corpus.isEmpty, testIndex > 0,
           Int.random(in: 0..<5) == 0,
           let corpusEntry = corpus.randomEntry() {
            // Corpus-guided replay: re-run a previously interesting choice sequence.
            let replayData = ConjectureData.replaying(corpusEntry)
            if let replayedInput = try? Input.gen._run(replayData) {
                currentInput = replayedInput
                capturedNodes = replayData.nodes
                capturedDraws = replayData.draws
            } else {
                let data = ConjectureData.recording(rng: AnyRandomNumberGenerator(xoshiroRng))
                do {
                    currentInput = try Input.gen._run(data)
                } catch {
                    let genError = SwiftQCError.generatorFailed(typeName: "\(Input.self)", detail: "\(error)")
                    reporter.reportFailure(description: description, input: "(generator error)", error: genError, file: file, line: line)
                    FailureRecordingHook.current?(genError, genError.description, file, line)
                    return .succeeded(testsRun: testIndex)
                }
                if let arng = data.extractRNG(), let typed = arng._rng as? Xoshiro { xoshiroRng = typed }
                capturedNodes = data.nodes
                capturedDraws = data.draws
            }
        } else {
            let data = ConjectureData.recording(rng: AnyRandomNumberGenerator(xoshiroRng))
            do {
                currentInput = try Input.gen._run(data)
            } catch {
                let genError = SwiftQCError.generatorFailed(typeName: "\(Input.self)", detail: "\(error)")
                reporter.reportFailure(description: description, input: "(generator error)", error: genError, file: file, line: line)
                FailureRecordingHook.current?(genError, genError.description, file, line)
                return .succeeded(testsRun: testIndex)
            }
            // Propagate RNG state so successive calls advance the sequence.
            if let arng = data.extractRNG(), let typed = arng._rng as? Xoshiro { xoshiroRng = typed }
            capturedNodes = data.nodes
            capturedDraws = data.draws
        }

        // Snapshot edge count before running the property.
        let coverageSnap = CoverageMap.snapshot()

        // Inject a fresh label collector so collect()/classify() calls inside
        // the property are captured for this test case.
        let labelCollector = LabelCollector()
        do {
            try await LabelContext.$collector.withValue(labelCollector) {
                try await property(currentInput)
            }
            // Coverage guidance: save inputs that discover new edges.
            let newEdges = CoverageMap.newEdgeCount(since: coverageSnap)
            if coverageEnabled, newEdges > 0, !capturedNodes.isEmpty {
                corpus.add(capturedNodes)
                RunObserver.emit(.coverageGrew(iteration: testIndex, newEdges: newEdges))
                RunObserver.emit(.corpusEntrySaved(iteration: testIndex, corpusSize: corpus.count))
            }
            collectedLabels.append(labelCollector.labels)

            RunObserver.emit(.iteration(
                index: testIndex,
                edgesCovered: CoverageMap.totalEdges,
                corpusSize: corpus.count
            ))
            // Periodic distribution snapshot for live TUI display.
            if (testIndex + 1) % snapshotInterval == 0 {
                let snap = LabelDistribution.compute(from: collectedLabels, totalTestsRun: testIndex + 1)
                RunObserver.emit(.distributionSnapshot(iteration: testIndex, distribution: snap))
            }
        } catch let error {
            reporter.reportFailure(description: description, input: currentInput, error: error, file: file, line: line)
            RunObserver.emit(.shrinkStarted(inputDescription: String(describing: currentInput)))
            reporter.logMessage("Property '\(description)' failed on attempt \(testIndex + 1) with input: \(currentInput) (Seed: \(effectiveSeed))")
            reporter.logMessage("Error: \(error)")
            reporter.logMessage("Starting shrinking...")

            let shrinkResult: TestResult<Input.Value>
            if capturedNodes.isEmpty {
                // Legacy generator (no recorded choices): fall back to shrinker-based shrinking.
                shrinkResult = await legacyShrink(
                    initialValue: currentInput,
                    initialError: error,
                    shrinker: Input.shrinker,
                    property: property,
                    description: description,
                    seedForRun: effectiveSeed,
                    reporter: reporter,
                    file: file,
                    line: line
                )
            } else {
                // Integrated shrinking: replay modified choice sequences through the generator.
                shrinkResult = await integratedShrink(
                    initialNodes: capturedNodes,
                    initialDraws: capturedDraws,
                    initialValue: currentInput,
                    initialError: error,
                    gen: Input.gen,
                    property: property,
                    description: description,
                    seedForRun: effectiveSeed,
                    reporter: reporter,
                    file: file,
                    line: line
                )
            }
            return shrinkResult
        }
    }
    let distribution = LabelDistribution.compute(from: collectedLabels, totalTestsRun: count)
    reporter.reportDistribution(description: description, distribution: distribution)
    if coverageEnabled {
        reporter.reportCoverage(
            description: description,
            edgesCovered: CoverageMap.totalEdges,
            totalEdges: CoverageMap.totalGuards,
            corpusSize: corpus.count
        )
    }
    RunObserver.emit(.succeeded(
        iterations: count,
        distribution: distribution,
        edgesCovered: CoverageMap.totalEdges,
        totalGuards: CoverageMap.totalGuards,
        corpusSize: corpus.count
    ))
    reporter.reportSuccess(description: description, iterations: count)
    return .succeeded(testsRun: count)
}

// MARK: - Integrated shrinking (choice-sequence replay)

/// Shrinks a failing test case using Hypothesis-style choice-sequence replay.
///
/// The shrinker modifies the recorded `[ChoiceNode]` sequence and replays it through
/// the same generator. Dependencies (e.g. "draw N, then draw N elements") resolve
/// correctly because the generator re-executes with the modified prefix.
private func integratedShrink<V: Sendable>(
    initialNodes: [ChoiceNode],
    initialDraws: [(start: Int, end: Int)],
    initialValue: V,
    initialError: Error,
    gen: Gen<V>,
    property: @escaping (V) async throws -> Void,
    description: String,
    seedForRun: UInt64,
    reporter: Reporter,
    file: StaticString,
    line: UInt
) async -> TestResult<V> {
    var shrinker = IntegratedShrinker<V>(
        replay: { nodes in
            let data = ConjectureData.replaying(nodes)
            guard let value = try? gen._run(data) else { return nil }
            return .init(value: value, draws: data.draws)
        },
        stillFails: { value in
            let (result, _) = await suppressShrinkFailures { try await property(value) }
            if case .failure = result { return true }
            return false
        }
    )

    // Emit shrink progress events so the TUI shrink explorer and CI output stay informed.
    let initialDescription = String(describing: initialValue)
    shrinker.onImproved = { newValue, step in
        RunObserver.emit(.shrinkImproved(
            from: initialDescription,
            to: String(describing: newValue),
            step: step
        ))
    }

    let (minimalNodes, shrinksDone) = await shrinker.run(from: initialNodes, initialDraws: initialDraws)

    // Recover the minimal value from the minimal choice sequence.
    let minimalData = ConjectureData.replaying(minimalNodes)
    let minimalValue: V
    do {
        minimalValue = try gen._run(minimalData)
    } catch {
        minimalValue = initialValue
    }

    return await finalizeShrink(
        minimalValue: minimalValue,
        bestError: initialError,
        property: property,
        description: description,
        seedForRun: seedForRun,
        shrinksDone: shrinksDone,
        reporter: reporter,
        file: file,
        line: line
    )
}

// MARK: - Legacy shrinking (shrinker-based fallback)

private func legacyShrink<V: Sendable>(
    initialValue: V,
    initialError: Error,
    shrinker: any Shrinker<V>,
    property: @escaping (V) async throws -> Void,
    description: String,
    seedForRun: UInt64,
    reporter: Reporter,
    file: StaticString,
    line: UInt
) async -> TestResult<V> {
    var best = initialValue
    var bestError: Error = initialError
    var shrinksDone = 0

    reporter.logMessage("Shrinking '\(description)': initial failing value \(best)")
    var madeProgress = true
    while madeProgress {
        guard !Task.isCancelled else { break }
        madeProgress = false
        let candidates = shrinker.shrink(best)
        if candidates.isEmpty { break }
        for candidate in candidates {
            reporter.reportShrinkProgress(from: best, to: candidate)
            let (result, _) = await suppressShrinkFailures { try await property(candidate) }
            if case .failure(let err) = result {
                let prev = best
                bestError = err
                best = candidate
                shrinksDone += 1
                madeProgress = true
                RunObserver.emit(.shrinkImproved(
                    from: String(describing: prev),
                    to: String(describing: best),
                    step: shrinksDone
                ))
                break
            }
        }
    }

    return await finalizeShrink(
        minimalValue: best,
        bestError: bestError,
        property: property,
        description: description,
        seedForRun: seedForRun,
        shrinksDone: shrinksDone,
        reporter: reporter,
        file: file,
        line: line
    )
}

// MARK: - Shared finalization

private func finalizeShrink<V: Sendable>(
    minimalValue: V,
    bestError: Error,
    property: @escaping (V) async throws -> Void,
    description: String,
    seedForRun: UInt64,
    shrinksDone: Int,
    reporter: Reporter,
    file: StaticString,
    line: UInt
) async -> TestResult<V> {
    reporter.logMessage("Shrinking '\(description)': finished. Minimal failing input: \(minimalValue)")

    let finalError: Error
    var unexpectedlyPassed = false
    do {
        try await property(minimalValue)
        finalError = bestError
        unexpectedlyPassed = true
    } catch let err {
        finalError = err
    }

    reporter.reportFinalCounterexample(description: description, input: minimalValue, error: finalError, file: file, line: line)
    RunObserver.emit(.falsified(
        inputDescription: String(describing: minimalValue),
        errorDescription: String(describing: finalError),
        shrinks: shrinksDone,
        seed: seedForRun
    ))

    // Delegate framework-specific failure recording to the injected hook.
    // SwiftQCTesting sets this to Issue.record; SwiftQCXCTest sets it to XCTFail.
    // When nil (CLI, ConsoleReporter), the reporter above is the only output.
    if let record = FailureRecordingHook.current {
        let message = unexpectedlyPassed
            ? "Minimal candidate unexpectedly passed. Input: \(minimalValue). Seed: \(seedForRun)"
            : "Minimal counterexample: \(minimalValue). Seed: \(seedForRun)."
        record(unexpectedlyPassed ? bestError : finalError, message, file, line)
    }

    return .falsified(value: minimalValue, error: finalError, shrinks: shrinksDone, seed: seedForRun)
}

/// Runs a property-based test with type inference from the closure parameter.
///
/// This ergonomic overload infers the `Arbitrary` type from the closure parameter type,
/// eliminating the need to explicitly specify the type in most cases.
///
/// - Parameters:
///   - description: A textual description of the property being tested.
///   - count: The number of successful test iterations to run. Defaults to 100.
///   - seed: An optional fixed seed for the random number generator for reproducibility.
///   - reporter: A `Reporter` instance. Defaults to `ConsoleReporter`.
///   - file: The file where the test is defined (automatically captured).
///   - line: The line where the test is defined (automatically captured).
///   - property: An async closure that takes a value and throws an error if the property fails.
///               The parameter type must conform to `Arbitrary` and `Sendable`.
/// - Returns: A `TestResult` indicating whether the test succeeded or failed.
@_disfavoredOverload
public func forAll<T>(
  _ description: String,
  count: Int = 100,
  seed: UInt64? = nil,
  reporter: Reporter = ConsoleReporter(),
  file: StaticString = #file,
  line: UInt = #line,
  _ property: @escaping (T) async throws -> Void
) async -> TestResult<T> where T: Arbitrary, T.Value == T {
    return await forAll(
        description,
        count: count,
        seed: seed,
        reporter: reporter,
        file: file,
        line: line,
        property,
        T.self
    )
}

/// Runs a property-based test for two `Arbitrary` input types.
///
/// This overload provides an ergonomic way to test properties involving two inputs.
/// It internally uses the base `forAll` with a `Tuple2<A, B>` arbitrary type.
///
/// - Parameters:
///   - description: A textual description of the property being tested.
///   - count: The number of successful test iterations to run. Defaults to 100.
///   - seed: An optional fixed seed for the random number generator for reproducibility.
///   - reporter: A `Reporter` instance. Defaults to `ConsoleReporter`.
///   - file: The file where the test is defined (automatically captured).
///   - line: The line where the test is defined (automatically captured).
///   - typeA: The first `Arbitrary` type. Defaults to `A.self`.
///   - typeB: The second `Arbitrary` type. Defaults to `B.self`.
///   - property: An async closure that takes values of `A.Value` and `B.Value` and throws an error if the property fails.
/// - Returns: A `TestResult` indicating success or failure for the tuple `(A.Value, B.Value)`.
public func forAll<A: Arbitrary, B: Arbitrary>(
    _ description: String,
    count: Int = 100,
    seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(),
    file: StaticString = #file,
    line: UInt = #line,
    types typeA: A.Type = A.self,
    _ typeB: B.Type = B.self,
    _ property: @escaping (A.Value, B.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value)> {
    let result: TestResult<Tuple2<A, B>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (generatedTuple: Tuple2<A, B>.Value) async throws in
            try await property(generatedTuple.0, generatedTuple.1)
        },
        Tuple2<A, B>.self
    )
    return result
}

/// Runs a property-based test for three `Arbitrary` input types.
///
/// This overload provides an ergonomic way to test properties involving three inputs.
/// It internally uses the base `forAll` with a `Tuple3<A, B, C>` arbitrary type.
///
/// - Parameters: (Similar to the 2-parameter version, extending to C)
///   - description: Property description.
///   - count: Iteration count.
///   - seed: Optional seed.
///   - reporter: Reporter instance.
///   - file: Source file.
///   - line: Source line.
///   - typeA: The first `Arbitrary` type.
///   - typeB: The second `Arbitrary` type.
///   - typeC: The third `Arbitrary` type.
///   - property: An async closure taking `(A.Value, B.Value, C.Value)`.
/// - Returns: A `TestResult` for the tuple `(A.Value, B.Value, C.Value)`.
public func forAll<A: Arbitrary, B: Arbitrary, C: Arbitrary>(
    _ description: String,
    count: Int = 100,
    seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(),
    file: StaticString = #file,
    line: UInt = #line,
    types typeA: A.Type = A.self,
    _ typeB: B.Type = B.self,
    _ typeC: C.Type = C.self,
    _ property: @escaping (A.Value, B.Value, C.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value, C.Value)> {
    let result: TestResult<Tuple3<A, B, C>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (generatedTuple: Tuple3<A, B, C>.Value) async throws in
            try await property(generatedTuple.0, generatedTuple.1, generatedTuple.2)
        },
        Tuple3<A, B, C>.self
    )
    return result
}

/// Runs a property-based test for four `Arbitrary` input types.
///
/// This overload provides an ergonomic way to test properties involving four inputs.
/// It internally uses the base `forAll` with a `Tuple4<A, B, C, D>` arbitrary type.
///
/// - Parameters: (Similar to the 3-parameter version, extending to D)
///   - description: Property description.
///   - count: Iteration count.
///   - seed: Optional seed.
///   - reporter: Reporter instance.
///   - file: Source file.
///   - line: Source line.
///   - typeA: The first `Arbitrary` type.
///   - typeB: The second `Arbitrary` type.
///   - typeC: The third `Arbitrary` type.
///   - typeD: The fourth `Arbitrary` type.
///   - property: An async closure taking `(A.Value, B.Value, C.Value, D.Value)`.
/// - Returns: A `TestResult` for the tuple `(A.Value, B.Value, C.Value, D.Value)`.
public func forAll<A: Arbitrary, B: Arbitrary, C: Arbitrary, D: Arbitrary>(
    _ description: String,
    count: Int = 100,
    seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(),
    file: StaticString = #file,
    line: UInt = #line,
    _ typeA: A.Type = A.self, _ typeB: B.Type = B.self, _ typeC: C.Type = C.self, _ typeD: D.Type = D.self,
    _ property: @escaping (A.Value, B.Value, C.Value, D.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value, C.Value, D.Value)> {
    let result: TestResult<Tuple4<A, B, C, D>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (tuple: Tuple4<A, B, C, D>.Value) async throws in try await property(tuple.0, tuple.1, tuple.2, tuple.3) },
        Tuple4<A, B, C, D>.self
    )
    return result
}

/// Runs a property-based test for five `Arbitrary` input types.
///
/// This overload provides an ergonomic way to test properties involving five inputs.
/// It internally uses the base `forAll` with a `Tuple5<A, B, C, D, E>` arbitrary type.
///
/// - Parameters: (Similar to the 4-parameter version, extending to E)
///   - description: Property description.
///   - count: Iteration count.
///   - seed: Optional seed.
///   - reporter: Reporter instance.
///   - file: Source file.
///   - line: Source line.
///   - typeA: The first `Arbitrary` type.
///   - typeB: The second `Arbitrary` type.
///   - typeC: The third `Arbitrary` type.
///   - typeD: The fourth `Arbitrary` type.
///   - typeE: The fifth `Arbitrary` type.
///   - property: An async closure taking `(A.Value, B.Value, C.Value, D.Value, E.Value)`.
/// - Returns: A `TestResult` for the tuple `(A.Value, B.Value, C.Value, D.Value, E.Value)`.
public func forAll<A: Arbitrary, B: Arbitrary, C: Arbitrary, D: Arbitrary, E: Arbitrary>(
    _ description: String,
    count: Int = 100,
    seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(),
    file: StaticString = #file,
    line: UInt = #line,
    _ typeA: A.Type = A.self, _ typeB: B.Type = B.self, _ typeC: C.Type = C.self, _ typeD: D.Type = D.self, _ typeE: E.Type = E.self,
    _ property: @escaping (A.Value, B.Value, C.Value, D.Value, E.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value, C.Value, D.Value, E.Value)> {
    let result: TestResult<Tuple5<A, B, C, D, E>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (tuple: Tuple5<A, B, C, D, E>.Value) async throws in try await property(tuple.0, tuple.1, tuple.2, tuple.3, tuple.4) },
        Tuple5<A, B, C, D, E>.self
    )
    return result
}

// MARK: - forAll overloads for 6–9 input types

public func forAll<A: Arbitrary, B: Arbitrary, C: Arbitrary, D: Arbitrary, E: Arbitrary, F: Arbitrary>(
    _ description: String, count: Int = 100, seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(), file: StaticString = #file, line: UInt = #line,
    _ tA: A.Type = A.self, _ tB: B.Type = B.self, _ tC: C.Type = C.self,
    _ tD: D.Type = D.self, _ tE: E.Type = E.self, _ tF: F.Type = F.self,
    _ property: @escaping (A.Value, B.Value, C.Value, D.Value, E.Value, F.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value, C.Value, D.Value, E.Value, F.Value)> {
    let result: TestResult<Tuple6<A, B, C, D, E, F>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (t: Tuple6<A, B, C, D, E, F>.Value) async throws in try await property(t.0, t.1, t.2, t.3, t.4, t.5) },
        Tuple6<A, B, C, D, E, F>.self
    )
    return result
}

public func forAll<A: Arbitrary, B: Arbitrary, C: Arbitrary, D: Arbitrary, E: Arbitrary, F: Arbitrary, G: Arbitrary>(
    _ description: String, count: Int = 100, seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(), file: StaticString = #file, line: UInt = #line,
    _ tA: A.Type = A.self, _ tB: B.Type = B.self, _ tC: C.Type = C.self,
    _ tD: D.Type = D.self, _ tE: E.Type = E.self, _ tF: F.Type = F.self, _ tG: G.Type = G.self,
    _ property: @escaping (A.Value, B.Value, C.Value, D.Value, E.Value, F.Value, G.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value, C.Value, D.Value, E.Value, F.Value, G.Value)> {
    let result: TestResult<Tuple7<A, B, C, D, E, F, G>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (t: Tuple7<A, B, C, D, E, F, G>.Value) async throws in try await property(t.0, t.1, t.2, t.3, t.4, t.5, t.6) },
        Tuple7<A, B, C, D, E, F, G>.self
    )
    return result
}

public func forAll<A: Arbitrary, B: Arbitrary, C: Arbitrary, D: Arbitrary, E: Arbitrary, F: Arbitrary, G: Arbitrary, H: Arbitrary>(
    _ description: String, count: Int = 100, seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(), file: StaticString = #file, line: UInt = #line,
    _ tA: A.Type = A.self, _ tB: B.Type = B.self, _ tC: C.Type = C.self,
    _ tD: D.Type = D.self, _ tE: E.Type = E.self, _ tF: F.Type = F.self,
    _ tG: G.Type = G.self, _ tH: H.Type = H.self,
    _ property: @escaping (A.Value, B.Value, C.Value, D.Value, E.Value, F.Value, G.Value, H.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value, C.Value, D.Value, E.Value, F.Value, G.Value, H.Value)> {
    let result: TestResult<Tuple8<A, B, C, D, E, F, G, H>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (t: Tuple8<A, B, C, D, E, F, G, H>.Value) async throws in try await property(t.0, t.1, t.2, t.3, t.4, t.5, t.6, t.7) },
        Tuple8<A, B, C, D, E, F, G, H>.self
    )
    return result
}

public func forAll<A: Arbitrary, B: Arbitrary, C: Arbitrary, D: Arbitrary, E: Arbitrary, F: Arbitrary, G: Arbitrary, H: Arbitrary, I: Arbitrary>(
    _ description: String, count: Int = 100, seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(), file: StaticString = #file, line: UInt = #line,
    _ tA: A.Type = A.self, _ tB: B.Type = B.self, _ tC: C.Type = C.self,
    _ tD: D.Type = D.self, _ tE: E.Type = E.self, _ tF: F.Type = F.self,
    _ tG: G.Type = G.self, _ tH: H.Type = H.self, _ tI: I.Type = I.self,
    _ property: @escaping (A.Value, B.Value, C.Value, D.Value, E.Value, F.Value, G.Value, H.Value, I.Value) async throws -> Void
) async -> TestResult<(A.Value, B.Value, C.Value, D.Value, E.Value, F.Value, G.Value, H.Value, I.Value)> {
    let result: TestResult<Tuple9<A, B, C, D, E, F, G, H, I>.Value> = await forAll(
        description, count: count, seed: seed, reporter: reporter, file: file, line: line,
        { (t: Tuple9<A, B, C, D, E, F, G, H, I>.Value) async throws in try await property(t.0, t.1, t.2, t.3, t.4, t.5, t.6, t.7, t.8) },
        Tuple9<A, B, C, D, E, F, G, H, I>.self
    )
    return result
}

// MARK: - Specialized Dictionary Overload

/// Runs a property-based test for `Dictionary` inputs where keys and values conform to `Arbitrary`.
///
/// This overload provides an ergonomic way to test properties involving dictionaries.
/// It requires the `Key` type's associated `Value` (`K_DictArbitrary.Value`) to be `Hashable`.
/// It internally uses the base `forAll` with an `ArbitraryDictionary<K_DictArbitrary, V_DictArbitrary>` wrapper type.
///
/// - Parameters:
///   - description: A textual description of the property being tested.
///   - count: The number of successful test iterations to run. Defaults to 100.
///   - seed: An optional fixed seed for the random number generator for reproducibility.
///   - reporter: A `Reporter` instance. Defaults to `ConsoleReporter`.
///   - file: The file where the test is defined (automatically captured).
///   - line: The line where the test is defined (automatically captured).
///   - keyType: The `Arbitrary` type for the dictionary keys. Defaults to `K_DictArbitrary.self`.
///   - valueType: The `Arbitrary` type for the dictionary values. Defaults to `V_DictArbitrary.self`.
///   - forDictionary: A dummy parameter to help the compiler distinguish this overload. Defaults to `true`.
///                    You should typically ignore this parameter.
///   - property: An async closure that takes a `Dictionary<K_DictArbitrary.Value, V_DictArbitrary.Value>`
///               and throws an error if the property fails.
/// - Returns: A `TestResult` indicating success or failure for the `Dictionary`.
/// - Note: Requires `K_DictArbitrary.Value: Hashable`.
public func forAll<K_DictArbitrary: Arbitrary, V_DictArbitrary: Arbitrary>(
    _ description: String,
    count: Int = 100,
    seed: UInt64? = nil,
    reporter: Reporter = ConsoleReporter(),
    file: StaticString = #file,
    line: UInt = #line,
    _ keyType: K_DictArbitrary.Type = K_DictArbitrary.self,
    _ valueType: V_DictArbitrary.Type = V_DictArbitrary.self,
    forDictionary: Bool = true, // Dummy parameter for disambiguation
    _ property: @escaping (Dictionary<K_DictArbitrary.Value, V_DictArbitrary.Value>) async throws -> Void
) async -> TestResult<Dictionary<K_DictArbitrary.Value, V_DictArbitrary.Value>> // Expected return type
    where K_DictArbitrary.Value: Hashable
{
    assert(forDictionary, "This overload is for dictionaries.")

    let dictionaryArbitraryProvider = ArbitraryDictionary<K_DictArbitrary, V_DictArbitrary>.self

    return await forAll(
        description,
        count: count,
        seed: seed,
        reporter: reporter,
        file: file,
        line: line,
        property,
        dictionaryArbitraryProvider
    )
}
