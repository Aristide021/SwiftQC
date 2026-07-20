// PackageScanner.swift
// SwiftQC — walks a Swift package source tree and extracts typed declarations.
//
// No inference happens here. This is pure structured extraction:
//   • Struct / class / enum / actor declarations + their protocol conformances
//   • Extension conformances (extension Foo: Codable)
//   • Free functions and methods with full parameter and return-type signatures
//
// The inference engine (InferenceEngine.swift, coming next) consumes PackageScan
// and emits InferredProperty candidates for the workspace home screen.

import SwiftSyntax
import SwiftParser
import Foundation

// MARK: - Scanner

struct PackageScanner: Sendable {
    /// Root directory to scan. Defaults to the current working directory.
    let directory: URL

    init(directory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) {
        self.directory = directory
    }

    /// Synchronously walks the source tree and parses every `.swift` file.
    /// Safe to call from a `Task` or a `Task.detached`.
    func scan() -> PackageScan {
        let files = swiftFiles()
        let collector = DeclarationCollector()
        for file in files { collector.scanFile(file) }
        return PackageScan(
            types: collector.types,
            functions: collector.functions,
            extensionConformances: collector.extensionConformances,
            scannedFileCount: files.count
        )
    }

    // MARK: - File enumeration

    private func swiftFiles() -> [URL] {
        var result: [URL] = []
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        for case let url as URL in enumerator {
            guard url.pathExtension == "swift" else { continue }
            let path = url.path
            // Exclude build products, fetched dependencies, and test targets.
            // Test targets are excluded because we're looking for things to test,
            // not for existing test code.
            guard !path.contains("/.build/")     else { continue }
            guard !path.contains("/checkouts/")  else { continue }
            guard !path.contains("/Tests/")      else { continue }
            result.append(url)
        }

        return result.sorted { $0.path < $1.path }
    }
}

// MARK: - Visitor

/// SyntaxVisitor subclass that walks a parsed source file and accumulates
/// type declarations, extension conformances, and function signatures.
private final class DeclarationCollector: SyntaxVisitor {
    var types: [ScannedType] = []
    var functions: [ScannedFunction] = []
    var extensionConformances: [String: [String]] = [:]

    private var currentFile: String = ""
    /// Stack of enclosing type names, innermost last.
    /// Maintained by visit/visitPost pairs so nested types are qualified correctly.
    private var typeStack: [String] = []

    override init(viewMode: SyntaxTreeViewMode = .sourceAccurate) {
        super.init(viewMode: viewMode)
    }

    func scanFile(_ url: URL) {
        currentFile = url.lastPathComponent
        guard let source = try? String(contentsOf: url, encoding: .utf8) else { return }
        let tree = Parser.parse(source: source)
        walk(tree)
    }

    // MARK: - Type declarations

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        collectType(node.name.text, kind: .struct_, clause: node.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ node: StructDeclSyntax) { typeStack.removeLast() }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        collectType(node.name.text, kind: .class_, clause: node.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ node: ClassDeclSyntax) { typeStack.removeLast() }

    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        collectType(node.name.text, kind: .enum_, clause: node.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ node: EnumDeclSyntax) { typeStack.removeLast() }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        collectType(node.name.text, kind: .actor, clause: node.inheritanceClause)
        return .visitChildren
    }
    override func visitPost(_ node: ActorDeclSyntax) { typeStack.removeLast() }

    // MARK: - Extension conformances

    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        let typeName = node.extendedType.trimmedDescription
        let added = node.inheritanceClause?.inheritedTypes
            .map { $0.type.trimmedDescription } ?? []
        if !added.isEmpty {
            extensionConformances[typeName, default: []].append(contentsOf: added)
        }
        return .visitChildren
    }

    // MARK: - Function declarations

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        let params: [ScannedFunction.Parameter] = node.signature.parameterClause.parameters.map { p in
            let label: String? = p.firstName.tokenKind == .wildcard ? nil : p.firstName.text
            let name  = p.secondName?.text ?? p.firstName.text
            return ScannedFunction.Parameter(
                label:    label,
                name:     name,
                typeName: p.type.trimmedDescription
            )
        }

        let returnType = node.signature.returnClause?.type.trimmedDescription ?? "Void"

        let isStatic = node.modifiers.contains {
            $0.name.tokenKind == .keyword(.static)
            || $0.name.tokenKind == .keyword(.class)
        }

        functions.append(ScannedFunction(
            name:           node.name.text,
            parameters:     params,
            returnType:     returnType,
            isStatic:       isStatic,
            containingType: typeStack.last,
            file:           currentFile
        ))
        return .visitChildren
    }

    // MARK: - Helpers

    private func collectType(
        _ name: String,
        kind: ScannedType.Kind,
        clause: InheritanceClauseSyntax?
    ) {
        let conformances = clause?.inheritedTypes
            .map { $0.type.trimmedDescription } ?? []

        // Qualify with enclosing types if nested.
        let qualifiedName = (typeStack + [name]).joined(separator: ".")

        types.append(ScannedType(
            name:         qualifiedName,
            kind:         kind,
            conformances: conformances,
            file:         currentFile
        ))
        typeStack.append(name)
    }
}
