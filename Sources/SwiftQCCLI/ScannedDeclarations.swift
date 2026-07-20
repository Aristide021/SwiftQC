// ScannedDeclarations.swift
// SwiftQC — structured output from the package scanner.
//
// These types are pure data: no SwiftSyntax imports, no closures.
// They flow from the scanner into the inference engine and then into
// the workspace home screen as "here's what your code looks like testable."

// MARK: - Scanned type

struct ScannedType: Sendable {
    enum Kind: String, Sendable {
        case struct_ = "struct"
        case class_  = "class"
        case enum_   = "enum"
        case actor   = "actor"
    }

    let name: String          // may be qualified: "Outer.Inner"
    let kind: Kind
    let conformances: [String] // protocol names from declaration site
    let file: String           // filename only (not full path)

    // Convenience — checks own conformances and extension conformances merged by PackageScan.
    func conforms(to protocol_: String, in scan: PackageScan) -> Bool {
        if conformances.contains(protocol_) { return true }
        return scan.extensionConformances[name]?.contains(protocol_) ?? false
    }

    var isCodable: Bool {
        conformances.contains("Codable")
        || conformances.contains("Encodable")
        || conformances.contains("Decodable")
    }

    var isComparable:  Bool { conformances.contains("Comparable") }
    var isEquatable:   Bool { conformances.contains("Equatable") || isCodable || isComparable }
    var isHashable:    Bool { conformances.contains("Hashable") }
}

// MARK: - Scanned function

struct ScannedFunction: Sendable {
    struct Parameter: Sendable {
        let label: String?    // nil means _ (no external label)
        let name: String      // internal name
        let typeName: String  // textual type, e.g. "[Int]", "String?"
    }

    let name: String
    let parameters: [Parameter]
    let returnType: String          // "Void" when absent
    let isStatic: Bool
    let containingType: String?     // nil = free function
    let file: String
}

// MARK: - Package scan result

struct PackageScan: Sendable {
    let types: [ScannedType]
    let functions: [ScannedFunction]
    /// Conformances added via `extension Foo: Proto`. Keyed by the textual
    /// extended type name (e.g. "Foo", "Foundation.Date").
    let extensionConformances: [String: [String]]
    let scannedFileCount: Int

    // MARK: - Derived views (used by inference engine)

    var codableTypes: [ScannedType] {
        types.filter { $0.conforms(to: "Codable", in: self)
                    || $0.conforms(to: "Encodable", in: self)
                    || $0.conforms(to: "Decodable", in: self) }
    }

    var comparableTypes: [ScannedType] {
        types.filter { $0.conforms(to: "Comparable", in: self) }
    }

    var hashableTypes: [ScannedType] {
        types.filter { $0.conforms(to: "Hashable", in: self) }
    }

    /// Free and static functions that take a single argument and return the same type.
    /// These are candidates for idempotency: f(f(x)) == f(x).
    var idempotencyCandidates: [ScannedFunction] {
        functions.filter { fn in
            fn.parameters.count == 1
            && fn.parameters[0].typeName == fn.returnType
        }
    }

    /// Pairs of functions that look like inverses: f: A→B and g: B→A.
    /// Conservative: only considers free functions and static methods.
    var inversePairs: [(ScannedFunction, ScannedFunction)] {
        let fns = functions.filter { $0.parameters.count == 1 && $0.returnType != "Void" }
        var pairs: [(ScannedFunction, ScannedFunction)] = []
        for i in fns.indices {
            for j in (i + 1)..<fns.count {
                let a = fns[i], b = fns[j]
                let aIn = a.parameters[0].typeName, aOut = a.returnType
                let bIn = b.parameters[0].typeName, bOut = b.returnType
                if aIn == bOut && aOut == bIn { pairs.append((a, b)) }
            }
        }
        return pairs
    }
}
