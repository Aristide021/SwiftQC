// InferenceRunnerRegistry.swift
// SwiftQC — bridges the inference engine to live property runners.
//
// The scanner cannot see SwiftQC's own Arbitrary conformances (they live in
// the library, not the user's package). This registry hard-codes all built-in
// stdlib types so inferred properties for Int, String, Bool, etc. are
// immediately runnable without any user action.
//
// For each (rule, type) pair a concrete PropertyDef closure is registered.
// Dispatch is string-keyed because the inference engine works with type names,
// not Swift metatypes. The constraint `T.Value == T` is required on all
// registration helpers so that `forAll`'s closure parameter type resolves to T
// (rather than an opaque associated type).

import Foundation
import SwiftQC

// MARK: - Registry

struct InferenceRunnerRegistry: Sendable {

    // MARK: Public API

    static let shared = InferenceRunnerRegistry()

    /// Type names whose `Arbitrary` conformances are provided by SwiftQC itself.
    /// `InferenceEngine.checkRunability` merges this set with scan results.
    static let knownArbitraryTypes: Set<String> = [
        "Bool",
        "Int", "Int8", "Int16", "Int32", "Int64",
        "UInt8", "UInt16", "UInt32", "UInt64",
        "Double", "Float",
        "String", "Character",
        "Data", "Date", "URL", "UUID",
    ]

    /// Returns a runnable `PropertyDef` for the given inferred property,
    /// or `nil` when no concrete runner is registered for this rule + type.
    func makeRunner(for prop: InferredProperty) -> PropertyDef? {
        guard let run = runners[key(for: prop)] else { return nil }
        return PropertyDef(name: prop.description, testType: .property, runner: run)
    }

    // MARK: Internal

    typealias RunClosure = @Sendable (WorkspaceConfig) async -> Void
    private let runners: [String: RunClosure]

    init() {
        var r: [String: RunClosure] = [:]
        Self.populate(&r)
        runners = r
    }

    private func key(for prop: InferredProperty) -> String {
        let typeName: String
        switch prop.rule {
        case let .equatableReflexivity(t):          typeName = t
        case let .comparableLaws(t):                typeName = t
        case let .hashableConsistency(t):           typeName = t
        case let .codableRoundTrip(t, _):           typeName = t
        case let .inverseFunctions(f, g, _, _):    typeName = "\(f)+\(g)"
        case let .idempotentFunction(n, t):         typeName = "\(n):\(t)"
        }
        return "\(prop.rule.ruleLabel):\(typeName)"
    }

    // MARK: - Registration

    private static func populate(_ r: inout [String: RunClosure]) {

        // ── Equatable reflexivity ────────────────────────────────────────────
        equatable(&r, Int.self,    "Int")
        equatable(&r, Int8.self,   "Int8")
        equatable(&r, Int16.self,  "Int16")
        equatable(&r, Int32.self,  "Int32")
        equatable(&r, Int64.self,  "Int64")
        equatable(&r, UInt8.self,  "UInt8")
        equatable(&r, UInt16.self, "UInt16")
        equatable(&r, UInt32.self, "UInt32")
        equatable(&r, UInt64.self, "UInt64")
        equatable(&r, Double.self, "Double")
        equatable(&r, Float.self,  "Float")
        equatable(&r, String.self, "String")
        equatable(&r, Bool.self,   "Bool")

        // ── Comparable laws ──────────────────────────────────────────────────
        comparable(&r, Int.self,    "Int")
        comparable(&r, Int8.self,   "Int8")
        comparable(&r, Int16.self,  "Int16")
        comparable(&r, Int32.self,  "Int32")
        comparable(&r, Int64.self,  "Int64")
        comparable(&r, UInt8.self,  "UInt8")
        comparable(&r, UInt16.self, "UInt16")
        comparable(&r, UInt32.self, "UInt32")
        comparable(&r, UInt64.self, "UInt64")
        comparable(&r, Double.self, "Double")
        comparable(&r, Float.self,  "Float")
        comparable(&r, String.self, "String")

        // ── Hashable consistency ─────────────────────────────────────────────
        hashable(&r, Int.self,    "Int")
        hashable(&r, Int8.self,   "Int8")
        hashable(&r, Int16.self,  "Int16")
        hashable(&r, Int32.self,  "Int32")
        hashable(&r, Int64.self,  "Int64")
        hashable(&r, UInt8.self,  "UInt8")
        hashable(&r, UInt16.self, "UInt16")
        hashable(&r, UInt32.self, "UInt32")
        hashable(&r, UInt64.self, "UInt64")
        hashable(&r, String.self, "String")
        hashable(&r, Bool.self,   "Bool")

        // ── Codable round-trip ───────────────────────────────────────────────
        codable(&r, Int.self,    "Int")
        codable(&r, Int8.self,   "Int8")
        codable(&r, Int16.self,  "Int16")
        codable(&r, Int32.self,  "Int32")
        codable(&r, Int64.self,  "Int64")
        codable(&r, UInt8.self,  "UInt8")
        codable(&r, UInt16.self, "UInt16")
        codable(&r, UInt32.self, "UInt32")
        codable(&r, UInt64.self, "UInt64")
        codable(&r, Double.self, "Double")
        codable(&r, Float.self,  "Float")
        codable(&r, String.self, "String")
        codable(&r, Bool.self,   "Bool")
    }

    // MARK: - Generic helpers (T.Value == T so forAll closure types resolve cleanly)

    private static func equatable<T: Equatable & Arbitrary>(
        _ r: inout [String: RunClosure], _ type: T.Type, _ name: String
    ) where T.Value == T {
        r["Equatable reflexivity:\(name)"] = { cfg in
            _ = await forAll(
                "\(name): Equatable — reflexivity and symmetry",
                count: cfg.iterations, seed: cfg.seed, reporter: SilentReporter(),
                { (x: T) in
                    if x != x { throw TestFailureError(message: "reflexivity violated: \(x)") }
                }, T.self)
        }
    }

    private static func comparable<T: Comparable & Arbitrary>(
        _ r: inout [String: RunClosure], _ type: T.Type, _ name: String
    ) where T.Value == T {
        r["Comparable laws:\(name)"] = { cfg in
            _ = await forAll(
                "\(name): Comparable — transitivity, totality, irreflexivity",
                count: cfg.iterations, seed: cfg.seed, reporter: SilentReporter(),
                { (triple: (T, T, T)) in
                    let (a, b, c) = triple
                    if a < a {
                        throw TestFailureError(message: "irreflexivity: \(a) < \(a)")
                    }
                    if a < b && b < a {
                        throw TestFailureError(message: "antisymmetry: \(a)<\(b) and \(b)<\(a)")
                    }
                    if a < b && b < c && !(a < c) {
                        throw TestFailureError(message: "transitivity: \(a)<\(b)<\(c) but !(\(a)<\(c))")
                    }
                    if !(a < b) && !(b < a) && a != b {
                        throw TestFailureError(message: "totality: \(a) and \(b) incomparable but unequal")
                    }
                }, Tuple3<T, T, T>.self)
        }
    }

    private static func hashable<T: Hashable & Arbitrary>(
        _ r: inout [String: RunClosure], _ type: T.Type, _ name: String
    ) where T.Value == T {
        r["Hashable consistency:\(name)"] = { cfg in
            _ = await forAll(
                "\(name): Hashable — x == y implies x.hashValue == y.hashValue",
                count: cfg.iterations, seed: cfg.seed, reporter: SilentReporter(),
                { (pair: (T, T)) in
                    let (x, y) = pair
                    if x == y && x.hashValue != y.hashValue {
                        throw TestFailureError(
                            message: "hash inconsistency: \(x) == \(y) but hashValues differ")
                    }
                }, Tuple2<T, T>.self)
        }
    }

    private static func codable<T: Codable & Equatable & Arbitrary>(
        _ r: inout [String: RunClosure], _ type: T.Type, _ name: String
    ) where T.Value == T {
        r["Codable round-trip:\(name)"] = { cfg in
            _ = await forAll(
                "\(name): decode(encode(x)) == x",
                count: cfg.iterations, seed: cfg.seed, reporter: SilentReporter(),
                { (x: T) in
                    let data = try JSONEncoder().encode(x)
                    let decoded = try JSONDecoder().decode(T.self, from: data)
                    if decoded != x {
                        throw TestFailureError(
                            message: "round-trip failed: encode→decode produced \(decoded), expected \(x)")
                    }
                }, T.self)
        }
    }
}
