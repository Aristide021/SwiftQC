// RunDatabase.swift
// SwiftQC — SQLite persistence for run history and pinned seeds.
//
// Uses SQLite3 directly (no external dependency).
// Database: ~/.swiftqc/swiftqc.db
//
// Schema (v1):
//   runs            — one row per invocation (workspace or CI)
//   property_results— one row per property per run
//   pinned_seeds    — user-pinned seeds keyed by property name

import Foundation
import SQLite3

// MARK: - Value types

struct LastResult: Sendable {
    enum Status: String, Sendable { case passed, failed, cancelled }
    let status: Status
    let seed: UInt64
    let iterations: Int
    let elapsed: TimeInterval
    let date: Date
    let minimal: String?     // only when failed
    let errorDesc: String?   // only when failed
}

struct RunSummary: Sendable {
    let id: Int64
    let date: Date
    let mode: String         // "workspace" | "ci"
    let total: Int
    let passed: Int
    let failed: Int
}

struct PersistedResult: Sendable {
    let name: String
    let status: String       // "passed" | "failed" | "cancelled"
    let seed: UInt64
    let iterations: Int
    let elapsed: TimeInterval
    let minimal: String?
    let errorDesc: String?
    let shrinks: Int
}

// MARK: - Database

final class RunDatabase: @unchecked Sendable {

    static let shared = RunDatabase()

    private var db: OpaquePointer?

    private static let dbURL: URL = {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".swiftqc/swiftqc.db")
    }()

    private static let SQLITE_TRANSIENT =
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private init() {
        let dir = Self.dbURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard sqlite3_open_v2(
            Self.dbURL.path, &db,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) == SQLITE_OK else { db = nil; return }
        migrate()
    }

    deinit { sqlite3_close(db) }

    // MARK: - Schema

    private func migrate() {
        exec("""
            CREATE TABLE IF NOT EXISTS runs (
                id         INTEGER PRIMARY KEY AUTOINCREMENT,
                started_at INTEGER NOT NULL,
                mode       TEXT    NOT NULL,
                total      INTEGER NOT NULL,
                passed     INTEGER NOT NULL,
                failed     INTEGER NOT NULL
            );
            """)
        exec("""
            CREATE TABLE IF NOT EXISTS property_results (
                id         INTEGER PRIMARY KEY AUTOINCREMENT,
                run_id     INTEGER NOT NULL REFERENCES runs(id),
                name       TEXT    NOT NULL,
                status     TEXT    NOT NULL,
                seed       INTEGER NOT NULL,
                iterations INTEGER NOT NULL,
                elapsed    REAL    NOT NULL,
                minimal    TEXT,
                error_desc TEXT,
                shrinks    INTEGER NOT NULL DEFAULT 0
            );
            """)
        exec("""
            CREATE INDEX IF NOT EXISTS idx_pr_name
            ON property_results(name, id DESC);
            """)
        exec("""
            CREATE TABLE IF NOT EXISTS pinned_seeds (
                property_name TEXT PRIMARY KEY,
                seed          INTEGER NOT NULL,
                pinned_at     INTEGER NOT NULL,
                note          TEXT
            );
            """)
    }

    // MARK: - Write

    /// Records a complete run (workspace or CI) with all per-property results.
    func recordRun(mode: String, results: [PersistedResult]) {
        guard let db = db, !results.isEmpty else { return }

        let now   = Int64(Date().timeIntervalSince1970)
        let total = results.count
        let passed = results.filter { $0.status == "passed" }.count
        let failed = total - passed

        // Insert the run record.
        let runSQL = """
            INSERT INTO runs (started_at, mode, total, passed, failed)
            VALUES (?, ?, ?, ?, ?);
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, runSQL, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_int64(stmt, 1, now)
        bind(stmt, 2, text: mode)
        sqlite3_bind_int(stmt, 3, Int32(total))
        sqlite3_bind_int(stmt, 4, Int32(passed))
        sqlite3_bind_int(stmt, 5, Int32(failed))
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)

        let runId = sqlite3_last_insert_rowid(db)

        // Insert each property result.
        let propSQL = """
            INSERT INTO property_results
                (run_id, name, status, seed, iterations, elapsed, minimal, error_desc, shrinks)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        for r in results {
            guard sqlite3_prepare_v2(db, propSQL, -1, &stmt, nil) == SQLITE_OK else { continue }
            sqlite3_bind_int64(stmt, 1, runId)
            bind(stmt, 2, text: r.name)
            bind(stmt, 3, text: r.status)
            sqlite3_bind_int64(stmt, 4, Int64(bitPattern: r.seed))
            sqlite3_bind_int(stmt, 5, Int32(r.iterations))
            sqlite3_bind_double(stmt, 6, r.elapsed)
            bind(stmt, 7, text: r.minimal)
            bind(stmt, 8, text: r.errorDesc)
            sqlite3_bind_int(stmt, 9, Int32(r.shrinks))
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    // MARK: - Read

    /// Most recent result for a given property name, or nil if never run.
    func lastResult(for name: String) -> LastResult? {
        guard let db = db else { return nil }
        let sql = """
            SELECT pr.status, pr.seed, pr.iterations, pr.elapsed,
                   r.started_at, pr.minimal, pr.error_desc
            FROM property_results pr
            JOIN runs r ON r.id = pr.run_id
            WHERE pr.name = ?
            ORDER BY pr.id DESC
            LIMIT 1;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, text: name)

        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let statusStr = text(stmt, 0) ?? "cancelled"
        let status    = LastResult.Status(rawValue: statusStr) ?? .cancelled
        let seed      = UInt64(bitPattern: sqlite3_column_int64(stmt, 1))
        let iters     = Int(sqlite3_column_int(stmt, 2))
        let elapsed   = sqlite3_column_double(stmt, 3)
        let ts        = TimeInterval(sqlite3_column_int64(stmt, 4))
        let minimal   = text(stmt, 5)
        let errorDesc = text(stmt, 6)

        return LastResult(status: status, seed: seed, iterations: iters,
                          elapsed: elapsed, date: Date(timeIntervalSince1970: ts),
                          minimal: minimal, errorDesc: errorDesc)
    }

    /// Loads the most recent result for every property in `names` in one query.
    func lastResults(for names: [String]) -> [String: LastResult] {
        guard !names.isEmpty else { return [:] }
        // Fetch individually — fast enough for dozens of properties.
        var out: [String: LastResult] = [:]
        for name in names {
            if let r = lastResult(for: name) { out[name] = r }
        }
        return out
    }

    /// Recent run summaries for a history view.
    func recentRuns(limit: Int = 20) -> [RunSummary] {
        guard let db = db else { return [] }
        let sql = """
            SELECT id, started_at, mode, total, passed, failed
            FROM runs
            ORDER BY id DESC
            LIMIT ?;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var results: [RunSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id     = sqlite3_column_int64(stmt, 0)
            let ts     = TimeInterval(sqlite3_column_int64(stmt, 1))
            let mode   = text(stmt, 2) ?? "?"
            let total  = Int(sqlite3_column_int(stmt, 3))
            let passed = Int(sqlite3_column_int(stmt, 4))
            let failed = Int(sqlite3_column_int(stmt, 5))
            results.append(RunSummary(id: id, date: Date(timeIntervalSince1970: ts),
                                      mode: mode, total: total, passed: passed, failed: failed))
        }
        return results
    }

    /// All property results for a specific run, ordered by insertion.
    func resultsForRun(_ runId: Int64) -> [PersistedResult] {
        guard let db = db else { return [] }
        let sql = """
            SELECT name, status, seed, iterations, elapsed, minimal, error_desc, shrinks
            FROM property_results
            WHERE run_id = ?
            ORDER BY id ASC;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, runId)

        var results: [PersistedResult] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let name      = text(stmt, 0) ?? ""
            let status    = text(stmt, 1) ?? "cancelled"
            let seed      = UInt64(bitPattern: sqlite3_column_int64(stmt, 2))
            let iters     = Int(sqlite3_column_int(stmt, 3))
            let elapsed   = sqlite3_column_double(stmt, 4)
            let minimal   = text(stmt, 5)
            let errorDesc = text(stmt, 6)
            let shrinks   = Int(sqlite3_column_int(stmt, 7))
            results.append(PersistedResult(name: name, status: status, seed: seed,
                                            iterations: iters, elapsed: elapsed,
                                            minimal: minimal, errorDesc: errorDesc, shrinks: shrinks))
        }
        return results
    }

    // MARK: - Pinned seeds

    func pinSeed(_ seed: UInt64, for propertyName: String, note: String? = nil) {
        guard let db = db else { return }
        let sql = """
            INSERT INTO pinned_seeds (property_name, seed, pinned_at, note)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(property_name) DO UPDATE SET seed = excluded.seed,
                pinned_at = excluded.pinned_at, note = excluded.note;
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        bind(stmt, 1, text: propertyName)
        sqlite3_bind_int64(stmt, 2, Int64(bitPattern: seed))
        sqlite3_bind_int64(stmt, 3, Int64(Date().timeIntervalSince1970))
        bind(stmt, 4, text: note)
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
    }

    func pinnedSeed(for propertyName: String) -> UInt64? {
        guard let db = db else { return nil }
        let sql = "SELECT seed FROM pinned_seeds WHERE property_name = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, text: propertyName)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return UInt64(bitPattern: sqlite3_column_int64(stmt, 0))
    }

    // MARK: - SQLite helpers

    private func exec(_ sql: String) {
        guard let db = db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func bind(_ stmt: OpaquePointer?, _ index: Int32, text: String?) {
        if let t = text {
            t.withCString { ptr in
                _ = sqlite3_bind_text(stmt, index, ptr, -1, Self.SQLITE_TRANSIENT)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func text(_ stmt: OpaquePointer?, _ col: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: cStr)
    }
}

// MARK: - Convenience: relative time string

extension LastResult {
    /// "2h ago", "just now", "3d ago"
    var relativeTime: String {
        let seconds = Date().timeIntervalSince(date)
        switch seconds {
        case ..<60:           return "just now"
        case ..<3_600:        return "\(Int(seconds / 60))m ago"
        case ..<86_400:       return "\(Int(seconds / 3_600))h ago"
        default:              return "\(Int(seconds / 86_400))d ago"
        }
    }
}
