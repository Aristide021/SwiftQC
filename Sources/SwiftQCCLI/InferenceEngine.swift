// InferenceEngine.swift
// SwiftQC — applies conservative inference rules to a PackageScan.
//
// The rules are deliberately minimal. Each one fires only when the evidence
// is unambiguous: a direct protocol conformance, or a function pair whose
// names explicitly signal an inverse relationship. Fuzzy heuristics are
// deferred; a spurious inferred test that fails without reason destroys
// developer trust faster than ten correct ones build it.
//
// Rules implemented (Phase 1):
//   • Codable round-trip          — T: Codable (+ Equatable for full round-trip)
//   • Comparable laws             — T: Comparable (transitivity, totality, irreflexivity)
//   • Equatable reflexivity       — T: Equatable (not already covered above)
//   • Hashable consistency        — T: Hashable (equal values → equal hash)
//   • Named inverse pairs         — f: A→B, g: B→A where names signal the relationship
//   • Named idempotent functions  — f: T→T where name signals idempotency
//
// Rules deferred to a later phase:
//   • Precondition inference (requires runtime profiling)
//   • Monoid / Functor / Monad laws (require more protocol surface)
//   • Arbitrary-derivation for user-defined types (requires reflection or code gen)

// MARK: - Inferred property

struct InferredProperty: Sendable {

    // ── The inference rule that fired ────────────────────────────────────────

    enum Rule: Sendable {
        case codableRoundTrip(typeName: String, fullRoundTrip: Bool)
        case comparableLaws(typeName: String)
        case equatableReflexivity(typeName: String)
        case hashableConsistency(typeName: String)
        case inverseFunctions(f: String, g: String, inputType: String, outputType: String)
        case idempotentFunction(name: String, typeName: String)

        var ruleLabel: String {
            switch self {
            case .codableRoundTrip(_, let full): return full ? "Codable round-trip" : "Codable encode-stability"
            case .comparableLaws:     return "Comparable laws"
            case .equatableReflexivity: return "Equatable reflexivity"
            case .hashableConsistency:  return "Hashable consistency"
            case .inverseFunctions:     return "Inverse functions"
            case .idempotentFunction:   return "Idempotency"
            }
        }
    }

    // ── Runability ────────────────────────────────────────────────────────────

    /// Whether the property can be run without the user writing any generator code.
    /// False when the types involved don't have Arbitrary conformances in the scan.
    enum Runability: Sendable {
        case ready                  // all types have Arbitrary — can run now
        case needsGenerator([String]) // list of types that need Arbitrary conformances
    }

    let description: String
    let rule: Rule
    let typesInvolved: [String]
    let file: String               // source file where the evidence was found
    var runability: Runability = .needsGenerator([])  // populated by engine after arbitrary check
}

// MARK: - Engine

struct InferenceEngine: Sendable {

    func infer(from scan: PackageScan) -> [InferredProperty] {
        var results: [InferredProperty] = []
        results += codableRules(scan)
        results += comparableRules(scan)
        results += equatableRules(scan)
        results += hashableRules(scan)
        results += inverseRules(scan)
        results += idempotencyRules(scan)
        return results.map { checkRunability($0, scan: scan) }
    }

    // MARK: - Codable

    private func codableRules(_ scan: PackageScan) -> [InferredProperty] {
        scan.codableTypes.map { type_ in
            // Full round-trip (decode(encode(x)) == x) requires Equatable.
            // Without Equatable we test encode-stability: encode(x) == encode(x).
            let isEquatable = type_.conforms(to: "Equatable", in: scan)

            let desc = isEquatable
                ? "\(type_.name): decode(encode(x)) == x"
                : "\(type_.name): encode(x) == encode(x)  (add Equatable for full round-trip)"

            return InferredProperty(
                description: desc,
                rule: .codableRoundTrip(typeName: type_.name, fullRoundTrip: isEquatable),
                typesInvolved: [type_.name],
                file: type_.file
            )
        }
    }

    // MARK: - Comparable

    private func comparableRules(_ scan: PackageScan) -> [InferredProperty] {
        scan.comparableTypes.map { type_ in
            InferredProperty(
                description: "\(type_.name): Comparable — transitivity, totality, irreflexivity",
                rule: .comparableLaws(typeName: type_.name),
                typesInvolved: [type_.name],
                file: type_.file
            )
        }
    }

    // MARK: - Equatable (types not already covered by Comparable or Codable)

    private func equatableRules(_ scan: PackageScan) -> [InferredProperty] {
        let alreadyCovered = Set(
            scan.codableTypes.map { $0.name } +
            scan.comparableTypes.map { $0.name }
        )
        return scan.types
            .filter { type_ in
                !alreadyCovered.contains(type_.name)
                && type_.conforms(to: "Equatable", in: scan)
            }
            .map { type_ in
                InferredProperty(
                    description: "\(type_.name): Equatable — reflexivity and symmetry",
                    rule: .equatableReflexivity(typeName: type_.name),
                    typesInvolved: [type_.name],
                    file: type_.file
                )
            }
    }

    // MARK: - Hashable

    private func hashableRules(_ scan: PackageScan) -> [InferredProperty] {
        scan.hashableTypes.map { type_ in
            InferredProperty(
                description: "\(type_.name): Hashable — x == y implies x.hashValue == y.hashValue",
                rule: .hashableConsistency(typeName: type_.name),
                typesInvolved: [type_.name],
                file: type_.file
            )
        }
    }

    // MARK: - Inverse function pairs

    /// Known inverse name patterns. Both directions are checked.
    private static let inversePatterns: [(String, String)] = [
        ("encode",       "decode"),
        ("serialize",    "deserialize"),
        ("compress",     "decompress"),
        ("encrypt",      "decrypt"),
        ("pack",         "unpack"),
        ("marshal",      "unmarshal"),
        ("wrap",         "unwrap"),
        ("parse",        "format"),
        ("deflate",      "inflate"),
        ("zip",          "unzip"),
    ]

    private func inverseRules(_ scan: PackageScan) -> [InferredProperty] {
        scan.inversePairs.compactMap { (a, b) in
            let aL = a.name.lowercased()
            let bL = b.name.lowercased()

            let matched = Self.inversePatterns.contains { (left, right) in
                (aL.contains(left) && bL.contains(right))
                || (aL.contains(right) && bL.contains(left))
            }
            guard matched else { return nil }

            // Canonicalize so encode/decode always appears as encode↔decode.
            let inputType  = a.parameters[0].typeName
            let outputType = a.returnType

            return InferredProperty(
                description: "\(a.name) ↔ \(b.name): \(b.name)(\(a.name)(x)) == x",
                rule: .inverseFunctions(f: a.name, g: b.name,
                                        inputType: inputType, outputType: outputType),
                typesInvolved: [inputType, outputType],
                file: a.file
            )
        }
    }

    // MARK: - Idempotent functions

    private static let idempotentKeywords = [
        "sort", "sorted", "normalize", "normalized",
        "trim", "trimmed", "strip", "stripped",
        "compact", "compacted",
        "deduplicate", "deduplicated", "unique", "uniqued",
        "lowercase", "lowercased", "uppercase", "uppercased",
        "canonicalize", "canonicalized", "canonical",
        "flatten", "flattened",
        "simplify", "simplified",
        "minify", "minified",
    ]

    private func idempotencyRules(_ scan: PackageScan) -> [InferredProperty] {
        scan.idempotencyCandidates.compactMap { fn in
            let lower = fn.name.lowercased()
            guard Self.idempotentKeywords.contains(where: { lower.contains($0) }) else { return nil }

            let typeName = fn.parameters[0].typeName
            return InferredProperty(
                description: "\(fn.name): idempotent — \(fn.name)(\(fn.name)(x)) == \(fn.name)(x)",
                rule: .idempotentFunction(name: fn.name, typeName: typeName),
                typesInvolved: [typeName],
                file: fn.file
            )
        }
    }

    // MARK: - Runability check

    /// Tags each property with whether it can be run immediately (all types
    /// have Arbitrary conformances visible in the scan) or needs generator code.
    private func checkRunability(_ prop: InferredProperty, scan: PackageScan) -> InferredProperty {
        // Build the set of types that have Arbitrary conformances.
        let arbitraryTypes: Set<String> = {
            // Start with SwiftQC's built-in stdlib conformances — the scanner
            // only walks the user's package, so it won't see these.
            var types = InferenceRunnerRegistry.knownArbitraryTypes
            // Extension-site conformances (the common case for standard types).
            for (typeName, protos) in scan.extensionConformances {
                if protos.contains("Arbitrary") { types.insert(typeName) }
            }
            // Declaration-site conformances (rare but possible).
            for t in scan.types where t.conformances.contains("Arbitrary") {
                types.insert(t.name)
            }
            return types
        }()

        let missing = prop.typesInvolved.filter { !arbitraryTypes.contains($0) }
        var updated = prop
        updated.runability = missing.isEmpty ? .ready : .needsGenerator(missing)
        return updated
    }
}
