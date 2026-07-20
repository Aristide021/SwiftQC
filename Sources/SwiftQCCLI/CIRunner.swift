// CIRunner.swift
// SwiftQC — plain-text and JSON output for non-TTY / CI environments.
//
// Activated automatically when stdout is not a TTY, or via --no-tui.
// Scans the package for ready inferred properties, appends them to the
// authored defs, runs everything, prints results, exits 0 (all pass) or 1.

import Foundation
import SwiftQC

// MARK: - Per-property result

struct CIPropertyResult: Sendable {
    let name: String
    let seed: UInt64
    let elapsed: TimeInterval
    let status: Status

    enum Status: Sendable {
        case passed(iterations: Int)
        case failed(minimal: String, error: String, shrinks: Int, failedAt: Int)
        case cancelled
    }

    var passed: Bool { if case .passed = status { return true }; return false }
}

// MARK: - Runner

struct CIRunner: Sendable {
    let defs: [PropertyDef]
    let config: WorkspaceConfig
    let jsonOutput: Bool

    /// Runs all properties and returns a POSIX exit code (0 = all pass, 1 = any failure).
    func run() async -> Int {
        // Discover inferred property runners from the scanned package.
        let inferredDefs = await inferredPropertyDefs()
        let allDefs = defs + inferredDefs

        if allDefs.isEmpty {
            fputs("swiftqc: no properties to run.\n", stderr)
            return 0
        }

        if !jsonOutput { printHeader(total: allDefs.count, inferred: inferredDefs.count) }

        // Run each property in sequence, collecting results.
        var results: [CIPropertyResult] = []
        for (_, def) in allDefs.enumerated() {
                let result = await runSingle(def)
            results.append(result)
            if !jsonOutput { printResult(result) }
        }

        let passCount = results.filter { $0.passed }.count
        let failCount = results.count - passCount

        if jsonOutput {
            printJSON(results: results)
        } else {
            printSummary(passed: passCount, failed: failCount)
        }

        // Persist to SQLite.
        let persisted = results.map { r -> PersistedResult in
            switch r.status {
            case let .passed(iters):
                return PersistedResult(name: r.name, status: "passed", seed: r.seed,
                                       iterations: iters, elapsed: r.elapsed,
                                       minimal: nil, errorDesc: nil, shrinks: 0)
            case let .failed(minimal, error, shrinks, _):
                return PersistedResult(name: r.name, status: "failed", seed: r.seed,
                                       iterations: 0, elapsed: r.elapsed,
                                       minimal: minimal, errorDesc: error, shrinks: shrinks)
            case .cancelled:
                return PersistedResult(name: r.name, status: "cancelled", seed: r.seed,
                                       iterations: 0, elapsed: r.elapsed,
                                       minimal: nil, errorDesc: nil, shrinks: 0)
            }
        }
        RunDatabase.shared.recordRun(mode: "ci", results: persisted)

        return failCount > 0 ? 1 : 0
    }

    // MARK: - Package scan

    private func inferredPropertyDefs() async -> [PropertyDef] {
        guard let root = WorkspaceScanner.findPackageRoot() else { return [] }
        let scan = await Task.detached { WorkspaceScanner.run(at: root) }.value
        return scan.inferred.compactMap { prop -> PropertyDef? in
            guard case .ready = prop.runability else { return nil }
            return InferenceRunnerRegistry.shared.makeRunner(for: prop)
        }
    }

    // MARK: - Single property run

    private func runSingle(_ def: PropertyDef) async -> CIPropertyResult {
        let start = Date()
        let (stream, cont) = AsyncStream<RunEvent>.makeStream()

        // Collect all events inside the Task and return them as a value to avoid
        // Swift 6 data-race diagnostics on the outer mutable locals.
        let collector = Task<(UInt64, Int, CIPropertyResult.Status), Never> {
            var s: UInt64 = 0
            var iters: Int = 0
            var st: CIPropertyResult.Status = .cancelled
            for await event in stream {
                switch event {
                case let .started(_, _, seed):    s = seed
                case let .iteration(idx, _, _):   iters = idx
                case let .succeeded(n, _, _, _, _):
                    iters = n
                    st = .passed(iterations: n)
                case let .falsified(input, error, shrinks, seed):
                    s = seed
                    st = .failed(minimal: input, error: error,
                                 shrinks: shrinks, failedAt: iters + 1)
                default: break
                }
            }
            return (s, iters, st)
        }

        await RunObserver.$continuation.withValue(cont) {
            await def.runner(config)
        }
        cont.finish()
        let (seed, _, status) = await collector.value

        return CIPropertyResult(name: def.name, seed: seed,
                                elapsed: Date().timeIntervalSince(start), status: status)
    }

    // MARK: - Plain text output

    private func printHeader(total: Int, inferred: Int) {
        let seedStr = config.seed.map { "seed \($0)" } ?? "seed auto"
        let propStr = "\(total) \(total == 1 ? "property" : "properties")"
        let infStr  = inferred > 0 ? "  (\(inferred) inferred)" : ""
        print("")
        print("◈ SwiftQC  \(propStr)\(infStr)  \(config.iterations) iterations  \(seedStr)")
        print("")
    }

    private func printResult(_ r: CIPropertyResult) {
        let elapsedStr = String(format: "%.2fs", r.elapsed)
        switch r.status {
        case let .passed(iters):
            let iStr = "\(iters) iters"
            print("  ✓  \(padded(r.name, to: 52))  \(padded(iStr, to: 10))  \(elapsedStr)")
        case let .failed(minimal, error, shrinks, failedAt):
            print("  ✗  \(r.name)")
            print("       falsified at iteration \(failedAt)  (\(shrinks) shrinks)  \(elapsedStr)")
            print("       minimal:    \(minimal)")
            print("       error:      \(error)")
            print("       seed:       \(r.seed)")
            print("       reproduce:  swiftqc run --seed \(r.seed)")
        case .cancelled:
            print("  ─  \(r.name)  cancelled")
        }
    }

    private func printSummary(passed: Int, failed: Int) {
        let total = passed + failed
        print("")
        print(String(repeating: "─", count: 60))
        if failed == 0 {
            print("  \(passed)/\(total) passed  →  exit 0")
        } else {
            print("  \(passed) passed  \(failed) failed  →  exit 1")
        }
        print("")
    }

    // MARK: - JSON output

    private func printJSON(results: [CIPropertyResult]) {
        var props: [[String: Any]] = []
        for r in results {
            var obj: [String: Any] = [
                "name": r.name,
                "seed": r.seed,
                "elapsed": r.elapsed,
            ]
            switch r.status {
            case let .passed(iters):
                obj["status"] = "passed"
                obj["iterations"] = iters
            case let .failed(minimal, error, shrinks, failedAt):
                obj["status"] = "failed"
                obj["failedAt"] = failedAt
                obj["minimal"] = minimal
                obj["error"] = error
                obj["shrinks"] = shrinks
            case .cancelled:
                obj["status"] = "cancelled"
            }
            props.append(obj)
        }

        let passed = results.filter { $0.passed }.count
        let doc: [String: Any] = [
            "swiftqc": "2.0.0",
            "config": ["iterations": config.iterations,
                       "seed": config.seed as Any],
            "properties": props,
            "summary": [
                "total": results.count,
                "passed": passed,
                "failed": results.count - passed,
            ],
        ]

        if let data = try? JSONSerialization.data(withJSONObject: doc,
                                                   options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }

    // MARK: - Formatting helpers

    private func padded(_ s: String, to width: Int) -> String {
        let t = truncated(s, to: width)
        return t + String(repeating: " ", count: max(0, width - t.count))
    }

    private func truncated(_ s: String, to width: Int) -> String {
        guard s.count > width else { return s }
        return String(s.prefix(width - 1)) + "…"
    }
}
