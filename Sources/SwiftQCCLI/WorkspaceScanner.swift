// WorkspaceScanner.swift
// SwiftQC — locates the package root and runs scan + inference in a background Task.

import Foundation

enum WorkspaceScanner {

    // MARK: - Package root discovery

    /// Walks up from `start` looking for Package.swift.
    /// Returns nil if no Swift package is found within 10 ancestor directories.
    static func findPackageRoot(
        from start: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) -> URL? {
        var dir = start.standardizedFileURL
        let fm  = FileManager.default
        for _ in 0..<10 {
            if fm.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                return dir
            }
            let parent = dir.deletingLastPathComponent()
            guard parent.path != dir.path else { break }
            dir = parent
        }
        return nil
    }

    // MARK: - Scan + inference (synchronous, call inside Task.detached)

    static func run(at directory: URL) -> (scan: PackageScan, inferred: [InferredProperty]) {
        let scan     = PackageScanner(directory: directory).scan()
        let inferred = InferenceEngine().infer(from: scan)
        return (scan, inferred)
    }
}
