import ArgumentParser
import SwiftQC
import Foundation

// MARK: - Root command

@main
struct SwiftQCCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "swiftqc",
        abstract: "Property-based testing for Swift",
        version: "2.0.0",
        subcommands: [Run.self, List.self, Scan.self],
        defaultSubcommand: Run.self
    )
}

// MARK: - swiftqc run (default)

extension SwiftQCCLI {
    struct Run: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "run",
            abstract: "Run property-based tests (TUI when interactive, CI mode otherwise)"
        )

        @Option(name: .shortAndLong, help: "Number of test iterations")
        var count: Int = 100

        @Option(name: .shortAndLong, help: "Fixed seed for reproducibility")
        var seed: UInt64?

        @Flag(name: .long, help: "Disable the live TUI (plain text output)")
        var noTUI: Bool = false

        @Flag(name: .long, help: "Emit JSON instead of plain text (implies --no-tui)")
        var json: Bool = false

        func run() async throws {
            let isTTY = isatty(STDOUT_FILENO) != 0 && isatty(STDIN_FILENO) != 0
            if !json && !noTUI && isTTY {
                await runWithTUI()
            } else {
                let exitCode = await runCI()
                throw ExitCode(exitCode)
            }
        }

        // MARK: TUI (interactive workspace)

        private func runWithTUI() async {
            await runInteractiveTUI(defs: Self.builtInDefs(),
                                     countOverride: count != 100 ? count : nil,
                                     seedOverride: seed)
        }

        // MARK: CI / plain mode

        private func runCI() async -> Int32 {
            var cfg = WorkspaceConfig.load()
            cfg.iterations = count
            if let s = seed { cfg.seed = s; cfg.lastFixedSeed = s }
            let runner = CIRunner(defs: Self.builtInDefs(), config: cfg, jsonOutput: json)
            return Int32(await runner.run())
        }

        // MARK: Built-in property definitions

        static func builtInDefs() -> [PropertyDef] {
            [
                PropertyDef(name: "Integer addition is commutative", testType: .property) { config in
                    _ = await forAll("Integer addition is commutative",
                        count: config.iterations, seed: config.seed, reporter: SilentReporter(),
                        types: Int.self, Int.self) { (a: Int, b: Int) in
                        if a &+ b != b &+ a {
                            throw TestFailureError(message: "commutativity violated: \(a) + \(b)")
                        }
                    }
                },
                PropertyDef(name: "String concatenation length", testType: .property) { config in
                    _ = await forAll("String concatenation length",
                        count: config.iterations, seed: config.seed, reporter: SilentReporter(),
                        types: String.self, String.self) { (s1: String, s2: String) in
                        let c = s1 + s2
                        if c.count != s1.count + s2.count {
                            throw TestFailureError(message: "length \(c.count) ≠ \(s1.count) + \(s2.count)")
                        }
                    }
                },
                PropertyDef(name: "Array double-reverse is identity", testType: .property) { config in
                    _ = await forAll("Array double-reverse is identity",
                        count: config.iterations, seed: config.seed, reporter: SilentReporter(),
                        { (arr: [Int]) in
                            if Array(arr.reversed().reversed()) != arr {
                                throw TestFailureError(message: "double-reverse changed \(arr)")
                            }
                        },
                        [Int].self)
                },
                PropertyDef(name: "Sort is idempotent", testType: .property) { config in
                    _ = await forAll("Sort is idempotent",
                        count: config.iterations, seed: config.seed, reporter: SilentReporter(),
                        { (arr: [Int]) in
                            let sorted = arr.sorted()
                            if sorted.sorted() != sorted {
                                throw TestFailureError(message: "sort not idempotent on \(arr)")
                            }
                        },
                        [Int].self)
                },
            ]
        }
    }
}

// MARK: - swiftqc list

extension SwiftQCCLI {
    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List properties that would be run (dry run)"
        )

        func run() async throws {
            print("Properties:")
            for (i, name) in Run.builtInDefs().map({ $0.name }).enumerated() {
                print("  \(i + 1).  \(name)")
            }
        }
    }
}

// MARK: - swiftqc scan

extension SwiftQCCLI {
    struct Scan: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "scan",
            abstract: "Scan a Swift package and report what SwiftQC can infer"
        )

        @Argument(help: "Directory to scan (default: current directory)")
        var path: String = "."

        func run() async throws {
            let dir = URL(fileURLWithPath: path).standardizedFileURL
            print("Scanning \(dir.path)…\n")

            let scan = await Task.detached { PackageScanner(directory: dir).scan() }.value
            let inferred = InferenceEngine().infer(from: scan)

            // ── Raw scan summary ───────────────────────────────────────────
            print("  files      \(scan.scannedFileCount)")
            print("  types      \(scan.types.count)")
            print("  functions  \(scan.functions.count)")
            print("")

            // ── Inferred properties ────────────────────────────────────────
            if inferred.isEmpty {
                print("No properties inferred.")
                print("")
                print("Tip: add Codable, Comparable, or Equatable conformances to your types,")
                print("     or name encode/decode function pairs for automatic detection.")
            } else {
                let ready   = inferred.filter { if case .ready = $0.runability { return true }; return false }
                let pending = inferred.filter { if case .needsGenerator = $0.runability { return true }; return false }

                print("Inferred properties (\(inferred.count))")
                print(String(repeating: "─", count: 60))

                for prop in inferred {
                    let marker: String
                    let note: String
                    switch prop.runability {
                    case .ready:
                        marker = "◈"  // ready to run
                        note = ""
                    case .needsGenerator(let types):
                        marker = "○"  // needs generator
                        note = "  needs Arbitrary: \(types.joined(separator: ", "))"
                    }
                    print("  \(marker)  \(prop.description)\(note)")
                    print("     rule: \(prop.rule.ruleLabel)   file: \(prop.file)")
                    print("")
                }

                print(String(repeating: "─", count: 60))
                print("  ◈ ready to run:     \(ready.count)")
                print("  ○ needs generator:  \(pending.count)")
                print("")

                if !pending.isEmpty {
                    print("To make pending properties runnable, add Arbitrary conformances.")
                    print("Run `swiftqc` (no args) to explore them interactively in the workspace.")
                }
            }
        }
    }
}

// MARK: - Silent reporter (TUI owns the display; also used by InferenceRunnerRegistry)

struct SilentReporter: Reporter {
    func reportSuccess(description: String, iterations: Int) {}
    func reportFailure(description: String, input: Any, error: Error, file: StaticString, line: UInt) {}
    func reportShrinkProgress(from: Any, to: Any) {}
    func reportFinalCounterexample(description: String, input: Any, error: Error, file: StaticString, line: UInt) {}
}
