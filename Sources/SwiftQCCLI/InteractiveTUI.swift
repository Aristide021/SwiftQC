// InteractiveTUI.swift
// SwiftQC — workspace TUI (Phase 1).
//
// Architecture:
//   • Persistent workspace — never exits to shell except on deliberate q/esc-from-home
//   • Elm loop: consume action → update model → rate-limited render (30 ms cap)
//   • Five screens: home, run, shrinkExplorer, distribution, config
//   • Escape always goes back, never to shell (except from home screen)

import Foundation
import SwiftQC

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - ANSI palette

private enum C {
    // Basic
    static let reset     = "\u{1B}[0m"
    static let bold      = "\u{1B}[1m"
    static let dim       = "\u{1B}[2m"
    static let italic    = "\u{1B}[3m"
    static let underline = "\u{1B}[4m"
    // Foreground colours
    static let white     = "\u{1B}[97m"
    static let gray      = "\u{1B}[37m"
    static let cyan      = "\u{1B}[36m"
    static let green     = "\u{1B}[32m"
    static let red       = "\u{1B}[31m"
    static let yellow    = "\u{1B}[33m"
    static let orange    = "\u{1B}[38;5;208m"
    // Cursor / screen
    static func move(_ row: Int, _ col: Int) -> String { "\u{1B}[\(row);\(col)H" }
    static func clearScreen() -> String { "\u{1B}[2J" }
    static func clearLine()   -> String { "\u{1B}[2K" }
    static func clearBelow()  -> String { "\u{1B}[J" }
    // Compound styles
    static let brand  = bold + cyan
    static let muted  = dim
    static let accent = cyan
    static let ok     = green
    static let fail   = red
    static let warn   = yellow
}

// MARK: - Box-drawing

private enum Box {
    static let h  = "─"; static let v  = "│"
    static let tl = "┌"; static let tr = "┐"
    static let bl = "└"; static let br = "┘"
    static let lj = "├"; static let rj = "┤"
}

// MARK: - Public entry point

func runInteractiveTUI(defs: [PropertyDef], countOverride: Int? = nil, seedOverride: UInt64? = nil) async {
    await Terminal.withRawMode {
        await _workspaceLoop(defs: defs, countOverride: countOverride, seedOverride: seedOverride)
    }
}

// MARK: - Workspace Elm loop

private func _workspaceLoop(defs: [PropertyDef], countOverride: Int? = nil, seedOverride: UInt64? = nil) async {
    var config   = WorkspaceConfig.load()
    if let c = countOverride { config.iterations = c }
    if let s = seedOverride  { config.seed = s; config.lastFixedSeed = s }
    var model    = WorkspaceModel(defs: defs, config: config)
    // Pre-load last DB results for authored properties.
    model.lastDBResults = RunDatabase.shared.lastResults(for: defs.map { $0.name })
    let renderer = WorkspaceRenderer()
    let holder   = RunTaskHolder()

    renderer.render(model)

    let (actionStream, actionCont) = AsyncStream<WorkspaceAction>.makeStream()

    // Start background package scan immediately
    Task.detached {
        actionCont.yield(.scanStarted)
        if let root = WorkspaceScanner.findPackageRoot() {
            let result = WorkspaceScanner.run(at: root)
            // Validate: downgrade "ready" to "needsGenerator" if no runner is registered.
            var inferred = result.inferred
            for i in inferred.indices {
                if case .ready = inferred[i].runability,
                   InferenceRunnerRegistry.shared.makeRunner(for: inferred[i]) == nil {
                    inferred[i].runability = .needsGenerator(inferred[i].typesInvolved)
                }
            }
            actionCont.yield(.scanCompleted(root, result.scan, inferred))
        } else {
            actionCont.yield(.scanFailed("No Package.swift found"))
        }
    }

    let keyTask = Task {
        for await key in Terminal.keyStream() {
            actionCont.yield(.keyEvent(key))
        }
    }

    var lastRender = Date.distantPast
    let renderInterval: TimeInterval = 0.030

    for await action in actionStream {
        // Context-sensitive key dispatch
        var action = action
        if case let .keyEvent(key) = action {
            if model.configInputState != nil, case .config = model.screen {
                switch key {
                case .char(let ch) where ch.isNumber:
                    action = .configCharInput(ch)
                case .backspace:
                    action = .configInputBackspace
                case .enter:
                    action = .configConfirmInput
                case .escape:
                    action = .configCancelInput
                case .up:
                    model.configInputState = nil
                    action = .moveUp
                case .down:
                    model.configInputState = nil
                    action = .moveDown
                default:
                    continue
                }
            } else {
                guard let mapped = keyToAction(key) else { continue }
                action = mapped
            }
        }

        // Stop run — needs holder reference, handled before workspaceUpdate
        if case .stopRun = action {
            holder.cancel()
            workspaceUpdate(model: &model, action: .runCancelled)
            renderer.render(model)
            continue
        }

        // Export confirm — needs file I/O, handled before workspaceUpdate
        if case .exportConfirm = action,
           case let .export(candidates, _, framework, outputPath) = model.screen {
            let included = candidates.filter { $0.included }
            if !included.isEmpty {
                let code = CodeGenerator.generate(candidates: included, framework: framework)
                let url  = URL(fileURLWithPath: outputPath)
                do {
                    try FileManager.default.createDirectory(
                        at: url.deletingLastPathComponent(),
                        withIntermediateDirectories: true)
                    try code.write(to: url, atomically: true, encoding: .utf8)
                } catch {
                    model.exportError = "Write failed: \(error.localizedDescription)"
                    renderer.render(model)
                    continue
                }
            }
            model.exportError = nil
            model.screen = .home
            renderer.render(model)
            continue
        }

        // openHistory — load runs + detail from DB, skip workspaceUpdate
        if case .openHistory = action, case .home = model.screen {
            let runs   = RunDatabase.shared.recentRuns(limit: 50)
            let detail = runs.first.map { RunDatabase.shared.resultsForRun($0.id) } ?? []
            model.screen = .history(runs: runs, cursor: 0, detail: detail)
            renderer.render(model)
            continue
        }

        // moveUp / moveDown on history — reload detail, skip workspaceUpdate
        if case .moveUp = action, case let .history(runs, cursor, _) = model.screen {
            let newCursor = max(0, cursor - 1)
            let detail    = runs[safe: newCursor].map { RunDatabase.shared.resultsForRun($0.id) } ?? []
            model.screen  = .history(runs: runs, cursor: newCursor, detail: detail)
            renderer.render(model)
            continue
        }
        if case .moveDown = action, case let .history(runs, cursor, _) = model.screen {
            let newCursor = min(runs.count - 1, cursor + 1)
            let detail    = runs[safe: newCursor].map { RunDatabase.shared.resultsForRun($0.id) } ?? []
            model.screen  = .history(runs: runs, cursor: newCursor, detail: detail)
            renderer.render(model)
            continue
        }

        // Persist workspace run results before workspaceUpdate clears runModel.
        // Also clear the RunTaskHolder so subsequent runs aren't blocked.
        if case .runCompleted = action {
            holder.cancel()
        }
        if case .runCompleted = action, let rm = model.runModel {
            let persisted = rm.properties.compactMap { prop -> PersistedResult? in
                switch prop.status {
                case let .succeeded(iters, _, _, _):
                    return PersistedResult(name: prop.description, status: "passed",
                                           seed: prop.seed, iterations: iters,
                                           elapsed: prop.elapsed ?? 0,
                                           minimal: nil, errorDesc: nil, shrinks: 0)
                case let .falsified(input, error, shrinks, seed):
                    return PersistedResult(name: prop.description, status: "failed",
                                           seed: seed, iterations: 0,
                                           elapsed: prop.elapsed ?? 0,
                                           minimal: input, errorDesc: error, shrinks: shrinks)
                default: return nil
                }
            }
            if !persisted.isEmpty {
                RunDatabase.shared.recordRun(mode: "workspace", results: persisted)
            }
            let allNames = defs.map { $0.name } + model.inferredProperties.map { $0.description }
            model.lastDBResults = RunDatabase.shared.lastResults(for: allNames)
        }

        // After scan completes, load DB history for inferred properties.
        if case let .scanCompleted(_, _, inferred) = action {
            let inferredNames = inferred.map { $0.description }
            let fresh = RunDatabase.shared.lastResults(for: inferredNames)
            for (k, v) in fresh { model.lastDBResults[k] = v }
        }

        // Remap tab and enter on export screen
        if case .export = model.screen {
            if case .switchPanel = action { action = .exportToggleFramework }
            if case .select      = action { action = .exportConfirm }
        }

        // Remap enter on home action bar → the corresponding action
        if case .select = action, case .home = model.screen, model.isInActionBar {
            let actionIdx = model.homeActionIndex
            let labels    = model.homeActionLabels
            if let label = labels[safe: actionIdx] {
                switch label {
                case "Run All":  action = .runAll
                case "History":
                    let runs   = RunDatabase.shared.recentRuns(limit: 50)
                    let detail = runs.first.map { RunDatabase.shared.resultsForRun($0.id) } ?? []
                    model.screen = .history(runs: runs, cursor: 0, detail: detail)
                    renderer.render(model)
                    continue
                case "Config":   action = .openConfig
                case "Export":   action = .openExport
                default: break
                }
            }
        }

        let prevScreen = model.screen
        let shouldQuit = workspaceUpdate(model: &model, action: action)

        // Detect transition into run screen → start task
        let wasRun: Bool
        if case .run = prevScreen { wasRun = true } else { wasRun = false }
        let isRun: Bool
        if case .run = model.screen { isRun = true } else { isRun = false }

        if !wasRun && isRun && !holder.isRunning {
            let runAll: Bool
            if case .runAll = action { runAll = true } else { runAll = false }
            let idx = model.homeSelection
            let cfg = model.config

            // Build the list of defs to run: authored + inferred as needed.
            let defsToRun: [PropertyDef]
            if runAll {
                let readyInferred = model.inferredProperties.compactMap { prop -> PropertyDef? in
                    guard case .ready = prop.runability else { return nil }
                    return InferenceRunnerRegistry.shared.makeRunner(for: prop)
                }
                defsToRun = defs + readyInferred
            } else if idx < defs.count {
                defsToRun = defs[safe: idx].map { [$0] } ?? []
            } else {
                // Selected item is an inferred property.
                let inferredIdx = idx - defs.count
                let maybeDef = model.inferredProperties[safe: inferredIdx]
                    .flatMap { InferenceRunnerRegistry.shared.makeRunner(for: $0) }
                defsToRun = maybeDef.map { [$0] } ?? []
            }

            // If nothing to run (e.g. no runner registered for this inferred property),
            // abort the transition to the run screen.
            if defsToRun.isEmpty {
                model.runModel = nil
                model.screen = .home
                renderer.render(model)
                // Don't start a task — fall through to the render/quit logic below.
            }

            // Override the TUIModel with the exact count of defs being run.
            guard !defsToRun.isEmpty else { continue }
            model.runModel = TUIModel(propertyCount: defsToRun.count)

            let (runStream, runCont) = AsyncStream<RunEvent>.makeStream()

            Task {
                for await event in runStream { actionCont.yield(.runEvent(event)) }
                actionCont.yield(.runCompleted)
            }

            let task = Task {
                defer { runCont.finish() }
                await RunObserver.$continuation.withValue(runCont) {
                    for def in defsToRun {
                        guard !Task.isCancelled else { break }
                        await def.runner(cfg)
                    }
                }
            }
            holder.store(task)
        }

        let urgent = isUrgentAction(action)
        let now = Date()
        if urgent || now.timeIntervalSince(lastRender) >= renderInterval {
            renderer.render(model)
            lastRender = now
        }

        if shouldQuit { break }
    }

    keyTask.cancel()
    holder.cancel()
}

private func isUrgentAction(_ action: WorkspaceAction) -> Bool {
    switch action {
    case .moveUp, .moveDown, .select, .back, .quit,
         .runSelected, .runAll, .stopRun, .switchPanel,
         .openConfig, .openShrinkExplorer, .openDistribution,
         .runCompleted, .runCancelled, .incrementConfig, .decrementConfig,
         .scanStarted, .scanCompleted, .scanFailed,
         .openExport, .exportToggleCandidate, .exportToggleFramework, .exportConfirm,
         .openHistory,
         .keyEvent, .configCharInput, .configInputBackspace,
         .configConfirmInput, .configCancelInput:
        return true
    case .runEvent(let e):
        switch e {
        case .started, .shrinkStarted, .shrinkImproved, .succeeded, .falsified,
             .distributionSnapshot: return true
        default: return false
        }
    }
}

// MARK: - Key → Action

private func keyToAction(_ key: KeyEvent) -> WorkspaceAction? {
    switch key {
    case .up:                          return .moveUp
    case .down:                        return .moveDown
    case .left:                        return .decrementConfig
    case .right:                       return .incrementConfig
    case .enter:                       return .select
    case .escape:                      return .back
    case .tab:                         return .switchPanel   // remapped to exportToggleFramework in loop
    case .char("q"), .ctrl(3):        return .quit
    case .char("r"):                   return .runSelected
    case .char("R"):                   return .runAll
    case .char("s"):                   return .stopRun
    case .char("g"):                   return .openConfig
    case .char("d"):                   return .openDistribution
    case .char("x"):                   return .openShrinkExplorer
    case .char("e"):                   return .openExport
    case .char("h"):                   return .openHistory
    case .char(" "):                   return .exportToggleCandidate
    default:                           return nil
    }
}

// MARK: - Workspace renderer

private final class WorkspaceRenderer {

    func render(_ model: WorkspaceModel) {
        let raw = Terminal.size
        let cols = max(40, raw.cols)
        let rows = max(10, raw.rows)
        // Position cursor at top-left without clearing (overwrite in place for speed).
        var out = C.move(1, 1)
        switch model.screen {
        case .home:
            out += renderHome(model: model, cols: cols, rows: rows)
        case .run:
            out += renderRun(model: model, cols: cols, rows: rows)
        case let .shrinkExplorer(steps, name, selection):
            out += renderShrinkExplorer(steps: steps, propertyName: name,
                                         selection: selection, cols: cols, rows: rows)
        case let .distribution(name, dist):
            out += renderDistribution(propertyName: name, dist: dist, cols: cols, rows: rows)
        case .config:
            out += renderConfig(model: model, cols: cols, rows: rows)
        case let .export(candidates, cursor, framework, outputPath):
            out += renderExport(candidates: candidates, cursor: cursor,
                                framework: framework, outputPath: outputPath,
                                cols: cols, rows: rows,
                                exportError: model.exportError)
        case let .history(runs, cursor, detail):
            out += renderHistory(runs: runs, cursor: cursor, detail: detail, cols: cols, rows: rows)
        }
        // Erase any stale content below the last written row (avoids full clearScreen flash).
        out += C.clearBelow()
        print(out, terminator: "")
        fflush(stdout)
    }

    // MARK: - Home screen

    private func renderHome(model: WorkspaceModel, cols: Int, rows: Int) -> String {
        var out = ""
        let version = "v2.0.0"

        // Row 1: brand + version + scan status
        let brandStr  = "  \(C.brand)◈ SwiftQC\(C.reset)"
        let scanBadge: String
        switch model.scanState {
        case .pending:                   scanBadge = ""
        case .scanning:                  scanBadge = "\(C.muted)↻ scanning…\(C.reset)  "
        case let .done(scan, inferred):
            let ready = inferred.filter { if case .ready = $0.runability { return true }; return false }.count
            scanBadge = "\(C.muted)\(scan.types.count) types · \(inferred.count) inferred"
                      + (ready > 0 ? " · \(C.ok)\(ready) ready\(C.reset)" : "")
                      + "\(C.reset)  "
        case .failed:                    scanBadge = "\(C.warn)scan failed\(C.reset)  "
        }
        let verStr = "\(C.muted)\(version)\(C.reset)  "
        let headerRight = scanBadge.isEmpty ? verStr : scanBadge
        out += C.move(1, 1) + paddedRow(left: brandStr, center: "", right: headerRight, cols: cols)

        let inner  = cols - 4
        var currentRow = 3

        // ── Authored properties box ────────────────────────────────────────────
        let authoredCount = model.propertyNames.count
        // Cap to available height: reserve header(1), box chrome(4), footer(2).
        let maxAuthoredVisible = max(1, rows - 10)
        let authoredRows  = min(max(1, authoredCount), maxAuthoredVisible)
        out += C.move(currentRow, 3) + C.muted + Box.tl + titleStr(" Properties ", total: inner) + Box.tr + C.reset
        currentRow += 1
        out += C.move(currentRow, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        currentRow += 1

        for i in 0..<authoredRows {
            if i < authoredCount {
                let content = authoredHomeRow(model: model, index: i, innerWidth: inner)
                out += C.move(currentRow, 3) + C.muted + Box.v + C.reset + content + C.muted + Box.v + C.reset
            } else {
                out += C.move(currentRow, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
            }
            currentRow += 1
        }

        out += C.move(currentRow, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        currentRow += 1
        out += C.move(currentRow, 3) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset
        currentRow += 1

        // ── Inferred properties box (only when scan is done) ───────────────────
        let inferred = model.inferredProperties
        let actionLabels = model.homeActionLabels
        // Reserve: 1 gap + 4 inferred chrome + action items + 1 footer.
        let actionReserve = actionLabels.count + 2  // gap + items + footer
        let roomForInferredItems = rows - currentRow - 4 - actionReserve
        if !inferred.isEmpty && roomForInferredItems >= 1 {
            currentRow += 1  // gap above box

            let visibleCount = min(inferred.count, roomForInferredItems)

            // Scroll offset: keep cursor visible within the window.
            let selectedInferred = model.homeSelection - authoredCount
            let scrollOffset: Int
            if selectedInferred < 0 || selectedInferred >= inferred.count {
                scrollOffset = 0  // cursor is not on an inferred item
            } else {
                scrollOffset = max(0, min(selectedInferred - visibleCount + 1,
                                          inferred.count - visibleCount))
            }
            let hiddenCount = inferred.count - visibleCount

            let inferredTitle = hiddenCount > 0
                ? " Inferred (\(scrollOffset + 1)–\(scrollOffset + visibleCount) of \(inferred.count)) "
                : " Inferred "
            out += C.move(currentRow, 3) + C.muted + Box.tl + titleStr(inferredTitle, total: inner) + Box.tr + C.reset
            currentRow += 1
            out += C.move(currentRow, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
            currentRow += 1

            for i in 0..<visibleCount {
                let inferredIdx = scrollOffset + i
                let globalIdx   = authoredCount + inferredIdx
                let prop        = inferred[inferredIdx]
                let content = inferredHomeRow(
                    prop: prop, globalIndex: globalIdx,
                    isSelected: model.homeSelection == globalIdx, innerWidth: inner,
                    sessionResult: model.inferredResults[prop.description],
                    dbResult: model.lastDBResults[prop.description]
                )
                out += C.move(currentRow, 3) + C.muted + Box.v + C.reset + content + C.muted + Box.v + C.reset
                currentRow += 1
            }

            out += C.move(currentRow, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
            currentRow += 1
            out += C.move(currentRow, 3) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset
            currentRow += 1
        } else if case .scanning = model.scanState {
            currentRow += 1
            let hint = "  \(C.muted)↻  Scanning package for testable types…\(C.reset)"
            out += C.move(currentRow, 3) + hint
        }

        // ── Action items (vertical, each selectable) ──────────────────────────
        currentRow += 1  // gap above actions
        for (i, label) in actionLabels.enumerated() {
            let globalIdx = model.totalHomeItems + i
            let isSel     = model.homeSelection == globalIdx
            let cursor    = isSel ? "\(C.accent)▸\(C.reset)" : " "
            let text      = isSel ? "\(C.bold)\(label)\(C.reset)" : "\(C.muted)\(label)\(C.reset)"
            out += C.move(currentRow, 5) + C.clearLine() + "\(cursor) \(text)"
            currentRow += 1
        }

        // Footer
        let footerParts = [
            "\(C.bold)↑↓\(C.reset) \(C.muted)navigate\(C.reset)",
            "\(C.bold)enter\(C.reset) \(C.muted)select\(C.reset)",
            "\(C.bold)esc\(C.reset) \(C.muted)back\(C.reset)",
            "\(C.bold)q\(C.reset) \(C.muted)quit\(C.reset)",
        ]
        let footer = "  " + footerParts.joined(separator: "    ")
        out += C.move(rows, 1) + C.clearLine() + footer
        return out
    }

    private func authoredHomeRow(model: WorkspaceModel, index: Int, innerWidth: Int) -> String {
        let isSelected  = index == model.homeSelection
        let name        = model.propertyNames[index]
        let typeLabel   = model.propertyTypes[safe: index].map { $0.rawValue } ?? "prop"
        let result      = model.results[safe: index] ?? nil

        // Status symbol + color
        let symColor: String
        let sym: String
        if let r = result {
            switch r.outcome {
            case .passed:    symColor = C.ok;   sym = "✓"
            case .failed:    symColor = C.fail; sym = "✗"
            case .cancelled: symColor = C.muted; sym = "─"
            }
        } else {
            symColor = C.muted; sym = "─"
        }

        let cursor = isSelected ? "\(symColor)›\(C.reset)" : " "

        // Right-side summary: prefer current session result, fall back to DB history.
        var summary = ""
        if let r = result {
            switch r.outcome {
            case let .passed(iters, elapsed, _):
                let numStr = formatNum(iters)
                let durStr = formatDuration(Int(elapsed))
                summary = "\(C.ok)✓\(C.reset)  \(C.muted)\(numStr)  \(durStr)\(C.reset)"
            case let .failed(_, _, shrinks, _):
                summary = "\(C.fail)✗  \(shrinks) shrinks\(C.reset)"
            case .cancelled:
                summary = "\(C.muted)─\(C.reset)"
            }
        } else if let db = model.lastDBResults[name] {
            switch db.status {
            case .passed:    summary = "\(C.muted)✓ \(db.relativeTime)\(C.reset)"
            case .failed:    summary = "\(C.muted)✗ \(db.relativeTime)\(C.reset)"
            case .cancelled: summary = "\(C.muted)─ \(db.relativeTime)\(C.reset)"
            }
        }

        // Layout: cursor(1) + sym(1) + space(1) + type(4) + space(1) + name + ... + summary
        let summaryLen  = visLen(summary)
        let prefixLen   = 4  // cursor + sym + space + type padding
        let typeStr     = "\(C.muted)\(typeLabel)\(C.reset)"
        let typeLen     = visLen(typeStr)
        let gapBetween  = 1
        let nameAlloc   = max(4, innerWidth - prefixLen - typeLen - gapBetween - summaryLen - 3)
        let nameStr     = truncate(name, to: nameAlloc)
        let namePad     = nameStr + blank(max(0, nameAlloc - visLen(nameStr)))
        let row         = "\(cursor)\(symColor)\(sym)\(C.reset) \(typeStr) \(namePad)   \(summary)"

        if isSelected {
            return " \(C.bold)\(row)\(C.reset)"
        }
        return " \(row)"
    }

    private func inferredHomeRow(prop: InferredProperty, globalIndex: Int,
                                  isSelected: Bool, innerWidth: Int,
                                  sessionResult: PropertyRunSummary?,
                                  dbResult: LastResult?) -> String {
        let isReady: Bool
        if case .ready = prop.runability { isReady = true } else { isReady = false }

        let sym      = isReady ? "◈" : "○"
        let symColor = isReady ? C.accent : C.muted
        let cursor   = isSelected ? "\(symColor)›\(C.reset)" : " "

        // Right: rule label (fixed 16 chars) + last run badge (8 chars)
        let ruleLabel = truncate(prop.rule.ruleLabel, to: 16)
        let rulePad   = ruleLabel + String(repeating: " ", count: max(0, 16 - ruleLabel.count))

        let badge: String
        let badgeLen = 8
        if let r = sessionResult {
            switch r.outcome {
            case .passed:    badge = "\(C.ok)✓ now   \(C.reset)"
            case .failed:    badge = "\(C.fail)✗ now   \(C.reset)"
            case .cancelled: badge = "\(C.muted)─       \(C.reset)"
            }
        } else if let db = dbResult {
            let t = truncate(db.relativeTime, to: badgeLen - 2)
            let tPad = t + String(repeating: " ", count: max(0, badgeLen - 2 - t.count))
            switch db.status {
            case .passed:    badge = "\(C.muted)✓ \(tPad)\(C.reset)"
            case .failed:    badge = "\(C.muted)✗ \(tPad)\(C.reset)"
            case .cancelled: badge = "\(C.muted)─ \(tPad)\(C.reset)"
            }
        } else {
            badge = String(repeating: " ", count: badgeLen)
        }

        let rightLen = 16 + 1 + badgeLen  // rule + space + badge
        let right    = "\(C.muted)\(rulePad)\(C.reset) \(badge)"

        // Left: cursor(1) + sym(1) + space(1) + name
        let prefixLen = 3
        let nameAlloc = max(4, innerWidth - prefixLen - rightLen - 2)
        let nameStr   = truncate(prop.description, to: nameAlloc)
        let namePad   = nameStr + blank(max(0, nameAlloc - visLen(nameStr)))

        let row = "\(cursor)\(symColor)\(sym)\(C.reset) \(namePad)  \(right)"

        // Total visible length must equal innerWidth exactly
        let rowLen = 1 + 1 + 1 + nameAlloc + 2 + rightLen
        let overflow = blank(max(0, innerWidth - rowLen))

        if isSelected {
            return " \(C.bold)\(row)\(overflow)\(C.reset)"
        }
        return " \(row)\(overflow)"
    }

    // MARK: - Run screen

    private func renderRun(model: WorkspaceModel, cols: Int, rows: Int) -> String {
        guard let rm = model.runModel else { return "" }
        var out = ""

        // Row 1: header
        let brand  = "  \(C.brand)◈ SwiftQC\(C.reset)"
        var pills: [String] = []
        if rm.succeededCount > 0 { pills.append("\(C.ok)✓ \(rm.succeededCount)\(C.reset)") }
        if rm.runningCount   > 0 { pills.append("\(C.accent)↻ \(rm.runningCount)\(C.reset)") }
        if rm.shrinkingCount > 0 { pills.append("\(C.warn)✂ \(rm.shrinkingCount)\(C.reset)") }
        if rm.failedCount    > 0 { pills.append("\(C.fail)✗ \(rm.failedCount)\(C.reset)") }
        if rm.pendingCount   > 0 { pills.append("\(C.muted)○ \(rm.pendingCount)\(C.reset)") }
        let center = pills.joined(separator: "  ")
        let totalSecs = Int(Date().timeIntervalSince(rm.sessionStart))
        let elapsed   = formatDuration(totalSecs)
        let bar       = miniBar(fraction: rm.overallFraction, width: 12)
        let pct       = Int(rm.overallFraction * 100)
        let right: String
        if rm.allRunsCompleted && rm.failedCount == 0 {
            right = "\(C.ok)\(C.bold)all passed\(C.reset)  \(C.muted)\(elapsed)\(C.reset)  "
        } else if rm.allRunsCompleted && rm.failedCount > 0 {
            right = "\(C.fail)\(C.bold)\(rm.failedCount) failed\(C.reset)  \(C.muted)\(elapsed)\(C.reset)  "
        } else {
            right = "\(bar)  \(C.muted)\(pct)%\(C.reset)  \(C.muted)\(elapsed)\(C.reset)  "
        }
        out += C.move(1, 1) + paddedRow(left: brand, center: center, right: right, cols: cols)

        // Row 2: separator
        out += C.move(2, 1) + C.muted + String(repeating: Box.h, count: cols) + C.reset

        // Panels
        let panelTop    = 3
        let panelBottom = rows - 1
        let panelHeight = max(2, panelBottom - panelTop + 1)
        out += runPanels(rm: rm, cols: cols, height: panelHeight, startRow: panelTop)

        // Footer
        let hasCompleted = rm.properties.contains { $0.status.isTerminal }
        var footParts: [String] = []
        footParts.append("\(C.bold)↑↓\(C.reset) \(C.muted)navigate\(C.reset)")
        if hasCompleted { footParts.append("\(C.bold)enter\(C.reset) \(C.muted)detail\(C.reset)") }
        footParts.append("\(C.bold)tab\(C.reset) \(C.muted)panel\(C.reset)")
        if !rm.allRunsCompleted { footParts.append("\(C.bold)s\(C.reset) \(C.muted)stop\(C.reset)") }
        footParts.append("\(C.bold)esc\(C.reset) \(C.muted)back\(C.reset)")
        footParts.append("\(C.bold)q\(C.reset) \(C.muted)quit\(C.reset)")
        out += C.move(rows, 1) + C.clearLine() + "  " + footParts.joined(separator: "    ")
        return out
    }

    private func runPanels(rm: TUIModel, cols: Int, height: Int, startRow: Int) -> String {
        let leftW  = max(22, min(40, cols * 30 / 100))
        let rightW = cols - leftW - 1

        let leftLines  = runListPanel(rm: rm, width: leftW,  height: height, focused: rm.focusedPanel == .list)
        let rightLines = runDetailPanel(rm: rm, width: rightW, height: height, focused: rm.focusedPanel == .detail)

        var out = ""
        for i in 0..<height {
            let l = i < leftLines.count  ? leftLines[i]  : blank(leftW)
            let r = i < rightLines.count ? rightLines[i] : blank(rightW)
            out += C.move(startRow + i, 1) + l + " " + r
        }
        return out
    }

    private func runListPanel(rm: TUIModel, width: Int, height: Int, focused: Bool) -> [String] {
        let bc    = focused ? C.accent : C.muted
        let inner = width - 2
        var lines: [String] = []

        lines.append(bc + Box.tl + titleStr(" Properties ", total: inner) + Box.tr + C.reset)

        let rowCount = height - 2
        var rowsUsed = 0
        var propIdx  = 0

        while rowsUsed < rowCount && propIdx < rm.properties.count {
            let content = runListRow(prop: rm.properties[propIdx], index: propIdx,
                                     selected: propIdx == rm.selected, innerWidth: inner)
            lines.append(bc + Box.v + C.reset + content + bc + Box.v + C.reset)
            rowsUsed += 1

            if rm.expandedIndex == propIdx {
                let expansion = inlineExpansion(prop: rm.properties[propIdx], innerWidth: inner)
                for expLine in expansion {
                    guard rowsUsed < rowCount else { break }
                    let padded = expLine + blank(max(0, inner - visLen(expLine)))
                    lines.append(bc + Box.v + C.reset + padded + bc + Box.v + C.reset)
                    rowsUsed += 1
                }
            }

            propIdx += 1
        }

        while rowsUsed < rowCount {
            lines.append(bc + Box.v + C.reset + blank(inner) + bc + Box.v + C.reset)
            rowsUsed += 1
        }

        lines.append(bc + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset)
        return lines
    }

    private func inlineExpansion(prop: PropertyState, innerWidth: Int) -> [String] {
        let pad = "    "
        var lines: [String] = []

        switch prop.status {
        case let .falsified(input, error, shrinks, seed):
            lines.append("\(pad)\(C.muted)minimal\(C.reset) \(truncate(input, to: innerWidth - 12))")
            lines.append("\(pad)\(C.muted)error  \(C.reset) \(truncate(error, to: innerWidth - 12))")
            for s in prop.shrinkTrace.suffix(2) {
                lines.append("\(pad)\(C.muted)\(s.step). →\(C.reset) \(truncate(s.to, to: innerWidth - 10))")
            }
            lines.append("\(pad)\(C.muted)seed \(seed) · \(shrinks) shrinks\(C.reset)")

        case let .succeeded(iterations, edges, guards, _):
            let elap = prop.elapsed.map { formatDuration(Int($0)) } ?? "—"
            lines.append("\(pad)\(C.ok)✓\(C.reset) \(formatNum(iterations)) iterations  \(C.muted)\(elap)\(C.reset)")
            if guards > 0 {
                lines.append("\(pad)\(C.muted)coverage \(edges)/\(guards)\(C.reset)")
            }
            for entry in prop.distribution.entries.prefix(2) {
                lines.append("\(pad)\(C.muted)\(String(format: "%5.1f", entry.percentage))%  \(truncate(entry.label, to: innerWidth - 14))\(C.reset)")
            }

        default:
            break
        }

        return lines
    }

    private func runListRow(prop: PropertyState, index: Int, selected: Bool, innerWidth: Int) -> String {
        let cursor: String
        let sym: String
        let symColor: String
        switch prop.status {
        case .pending:
            cursor = " "; sym = "○"; symColor = C.muted
        case .running:
            cursor = selected ? "\(C.accent)›\(C.reset)" : " "
            sym = "↻"; symColor = C.accent
        case .shrinking:
            cursor = selected ? "\(C.warn)›\(C.reset)" : " "
            sym = "✂"; symColor = C.warn
        case .succeeded:
            cursor = selected ? "\(C.ok)›\(C.reset)" : " "
            sym = "✓"; symColor = C.ok
        case .falsified:
            cursor = selected ? "\(C.fail)›\(C.reset)" : " "
            sym = "✗"; symColor = C.fail
        }

        var nameAlloc = innerWidth - 4
        var suffix = ""
        if case let .running(iteration, _, _) = prop.status, prop.planned > 0 {
            let pct = Double(iteration) / Double(prop.planned)
            let barW = 8
            let bar  = miniBar(fraction: pct, width: barW)
            suffix   = "  \(C.muted)\(bar)  \(Int(pct * 100))%\(C.reset)"
            nameAlloc -= (barW + 6)
        } else if let e = prop.elapsed, prop.status.isTerminal {
            let t = "  \(C.muted)\(formatDuration(Int(e)))\(C.reset)"
            suffix = t
            nameAlloc -= visLen(t)
        }

        let name    = truncate(prop.description, to: max(4, nameAlloc))
        let namePad = name + blank(max(0, nameAlloc - visLen(name)))
        let row     = "\(cursor)\(symColor)\(sym)\(C.reset) \(namePad)\(suffix)"

        if selected {
            return " \(C.bold)\(row)\(C.reset)"
        }
        return " \(row)"
    }

    private func runDetailPanel(rm: TUIModel, width: Int, height: Int, focused: Bool) -> [String] {
        let bc = focused ? C.accent : C.muted
        var lines: [String] = []

        guard let prop = rm.selectedProperty else {
            let inner = width - 2
            lines.append(bc + Box.tl + String(repeating: Box.h, count: inner) + Box.tr + C.reset)
            for _ in 0..<(height - 2) { lines.append(bc + Box.v + blank(inner) + bc + Box.v + C.reset) }
            lines.append(bc + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset)
            return lines
        }

        let inner  = width - 2
        let title  = " \(truncate(prop.description, to: inner - 4)) "
        lines.append(bc + Box.tl + titleStr(title, total: inner) + Box.tr + C.reset)

        let content  = runDetailContent(prop: prop, inner: inner)
        let bodyRows = height - 2

        for i in 0..<bodyRows {
            let raw    = i < content.count ? content[i] : ""
            let padded = raw + blank(max(0, inner - visLen(raw)))
            lines.append(bc + Box.v + C.reset + padded + bc + Box.v + C.reset)
        }

        lines.append(bc + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset)
        return lines
    }

    // swiftlint:disable:next function_body_length
    private func runDetailContent(prop: PropertyState, inner: Int) -> [String] {
        var L: [String] = []
        let pad = "  "

        switch prop.status {
        case .pending:
            L.append("")
            L.append("\(pad)\(C.muted)○  waiting to run…\(C.reset)")

        case let .running(iteration, edges, corpus):
            let pct = prop.planned > 0 ? Double(iteration) / Double(prop.planned) : 0
            let bar = wideBar(fraction: pct, width: inner - 8)
            let rateStr = prop.iterationRate > 0 ? "  \(formatRate(prop.iterationRate))/s" : ""
            let elap = prop.elapsed.map { "  \(formatDuration(Int($0)))" } ?? ""
            L.append("")
            L.append("\(pad)\(C.accent)↻  running\(C.reset)\(C.muted)\(elap)\(rateStr)\(C.reset)")
            L.append("")
            L.append("\(pad)\(formatNum(iteration)) / \(formatNum(prop.planned)) iterations")
            L.append("\(pad)\(C.muted)\(bar)\(C.reset)  \(Int(pct * 100))%")
            if edges > 0 {
                L.append("")
                L.append("\(pad)\(C.accent)◎\(C.reset)  \(edges) edges   \(C.muted)corpus \(corpus)\(C.reset)")
            }

        case let .shrinking(from, best, step):
            L.append("")
            L.append("\(pad)\(C.warn)✂  shrinking\(C.reset)  \(C.muted)step \(step)\(C.reset)")
            L.append("")
            L.append("\(pad)\(C.muted)from\(C.reset)   \(truncate(from, to: inner - 9))")
            L.append("\(pad)\(C.muted)best\(C.reset)   \(truncate(best, to: inner - 9))")
            if !prop.shrinkTrace.isEmpty {
                L.append("")
                L.append("\(pad)\(C.muted)trace\(C.reset)")
                let halfW = max(6, (inner - 12) / 2)
                for s in prop.shrinkTrace.suffix(8) {
                    L.append("\(pad)  \(C.muted)\(s.step).\(C.reset) \(truncate(s.from, to: halfW)) \(C.muted)→\(C.reset) \(truncate(s.to, to: halfW))")
                }
            }

        case let .succeeded(iterations, edges, guards, corpus):
            let elap = prop.elapsed.map { formatDuration(Int($0)) } ?? "—"
            L.append("")
            L.append("\(pad)\(C.ok)\(C.bold)✓  passed\(C.reset)")
            L.append("")
            L.append("\(pad)\(formatNum(iterations)) iterations   \(C.muted)\(elap)\(C.reset)")
            if guards > 0 {
                let bar = wideBar(fraction: Double(edges) / Double(guards), width: inner - 8)
                L.append("")
                L.append("\(pad)\(C.accent)◎  coverage\(C.reset)")
                L.append("\(pad)\(C.muted)\(bar)\(C.reset)  \(edges)/\(guards)")
                L.append("\(pad)\(C.muted)corpus  \(corpus) entries\(C.reset)")
            }

        case let .falsified(input, error, shrinks, seed):
            let elap = prop.elapsed.map { formatDuration(Int($0)) } ?? "—"
            L.append("")
            L.append("\(pad)\(C.fail)\(C.bold)✗  falsified\(C.reset)  \(C.muted)\(shrinks) shrinks   \(elap)\(C.reset)")
            L.append("")
            L.append("\(pad)\(C.muted)minimal\(C.reset)   \(truncate(input, to: inner - 11))")
            L.append("\(pad)\(C.muted)error  \(C.reset)   \(truncate(error, to: inner - 11))")
            L.append("")
            L.append("\(pad)\(C.muted)reproduce\(C.reset)")
            L.append("\(pad)  swiftqc --seed \(seed)")
            if !prop.shrinkTrace.isEmpty {
                L.append("")
                L.append("\(pad)\(C.muted)shrink trace\(C.reset)")
                let halfW = max(6, (inner - 12) / 2)
                if prop.shrinkTrace.count > 4 {
                    L.append("\(pad)  \(C.muted)… \(prop.shrinkTrace.count - 4) earlier steps\(C.reset)")
                }
                for s in prop.shrinkTrace.suffix(4) {
                    L.append("\(pad)  \(C.muted)\(s.step).\(C.reset) \(truncate(s.from, to: halfW)) \(C.muted)→\(C.reset) \(truncate(s.to, to: halfW))")
                }
            }
        }

        if prop.seed != 0 {
            L.append("")
            L.append("\(pad)\(C.muted)seed  \(prop.seed)\(C.reset)")
        }

        if !prop.distribution.isEmpty {
            L.append("")
            L.append("\(pad)\(C.muted)distribution\(C.reset)")
            let barW = max(10, inner - 16)
            for entry in prop.distribution.entries.prefix(8) {
                let bar   = filledBar(fraction: entry.percentage / 100.0, width: barW)
                let label = truncate(entry.label, to: 14)
                let lpad  = label + blank(max(0, 14 - visLen(label)))
                L.append("\(pad)\(String(format: "%5.1f", entry.percentage))%  \(lpad)  \(C.muted)\(bar)\(C.reset)")
            }
        }

        return L
    }

    // MARK: - Config screen

    private func renderConfig(model: WorkspaceModel, cols: Int, rows: Int) -> String {
        var out = ""
        out += C.move(1, 1) + screenHeader(title: "Config", subtitle: nil, cols: cols)

        let boxRow = 3
        let inner  = min(cols - 6, 60)
        let margin = (cols - inner - 2) / 2

        out += C.move(boxRow, margin) + C.muted + Box.tl + String(repeating: Box.h, count: inner) + Box.tr + C.reset
        out += C.move(boxRow + 1, margin) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset

        // Row 0: iterations
        let iterRow: String
        if let state = model.configInputState, state.field == 0 {
            iterRow = configInputRow(label: "iterations", buffer: state.buffer, inner: inner)
        } else {
            iterRow = configFieldRow(
                label: "iterations",
                value: "←  \(formatNum(model.config.iterations))  →",
                hint: "enter to type",
                selected: model.configCursor == 0,
                inner: inner
            )
        }
        out += C.move(boxRow + 2, margin) + C.muted + Box.v + C.reset + iterRow + C.muted + Box.v + C.reset

        // Row 1: seed
        let seedRow: String
        if let state = model.configInputState, state.field == 1 {
            seedRow = configInputRow(label: "seed", buffer: state.buffer, inner: inner)
        } else {
            let seedVal: String
            let seedHint: String
            if let s = model.config.seed {
                seedVal  = "\(s)"
                seedHint = "enter to type · ←→ adjust"
            } else {
                seedVal  = "random"
                seedHint = "enter to type"
            }
            seedRow = configFieldRow(label: "seed", value: seedVal, hint: seedHint,
                                      selected: model.configCursor == 1, inner: inner)
        }
        out += C.move(boxRow + 3, margin) + C.muted + Box.v + C.reset + seedRow + C.muted + Box.v + C.reset

        // Row 2: coverage
        let covVal  = model.config.coverageEnabled ? "on" : "off"
        let covRow  = configFieldRow(label: "coverage", value: covVal, hint: "enter to toggle",
                                      selected: model.configCursor == 2, inner: inner)
        out += C.move(boxRow + 4, margin) + C.muted + Box.v + C.reset + covRow + C.muted + Box.v + C.reset

        out += C.move(boxRow + 5, margin) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        out += C.move(boxRow + 6, margin) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset

        // Saved notice
        out += C.move(boxRow + 8, 1) + paddedRow(left: "", center: "\(C.muted)Saved to ~/.swiftqc/config.json\(C.reset)", right: "", cols: cols)

        // Footer
        let footParts: [String]
        if model.configInputState != nil {
            footParts = [
                "\(C.bold)0-9\(C.reset) \(C.muted)type value\(C.reset)",
                "\(C.bold)enter\(C.reset) \(C.muted)confirm\(C.reset)",
                "\(C.bold)esc\(C.reset) \(C.muted)cancel\(C.reset)",
            ]
        } else {
            footParts = [
                "\(C.bold)↑ ↓\(C.reset) \(C.muted)select field\(C.reset)",
                "\(C.bold)← →\(C.reset) \(C.muted)adjust\(C.reset)",
                "\(C.bold)enter\(C.reset) \(C.muted)type value / toggle\(C.reset)",
                "\(C.bold)esc\(C.reset) \(C.muted)back\(C.reset)",
            ]
        }
        out += C.move(rows, 1) + C.clearLine() + "  " + footParts.joined(separator: "    ")
        return out
    }

    private func configFieldRow(label: String, value: String, hint: String?,
                                  selected: Bool, inner: Int) -> String {
        let cursor   = selected ? "\(C.accent)›\(C.reset)" : " "
        let labelStr = selected ? "\(C.bold)\(label)\(C.reset)" : "\(C.muted)\(label)\(C.reset)"
        let valStr   = selected ? "\(C.bold)\(value)\(C.reset)" : value
        let hintStr  = hint.map { "  \(C.muted)\($0)\(C.reset)" } ?? ""

        let content  = "  \(cursor)  \(labelStr)      \(valStr)\(hintStr)"
        let pad      = blank(max(0, inner - visLen(content)))
        return content + pad
    }

    private func configInputRow(label: String, buffer: String, inner: Int) -> String {
        let cursor     = "\(C.accent)›\(C.reset)"
        let labelStr   = "\(C.bold)\(label)\(C.reset)"
        let bufDisplay = buffer.isEmpty ? "\(C.muted)_\(C.reset)" : "\(C.bold)\(buffer)\(C.reset)"
        let caret      = "\(C.accent)▎\(C.reset)"
        let hints      = "  \(C.muted)enter confirm · esc cancel\(C.reset)"
        let content    = "  \(cursor)  \(labelStr)      \(bufDisplay)\(caret)\(hints)"
        let pad        = blank(max(0, inner - visLen(content)))
        return content + pad
    }

    // MARK: - Export screen

    private func renderExport(candidates: [ExportCandidate], cursor: Int,
                               framework: ExportFramework, outputPath: String,
                               cols: Int, rows: Int,
                               exportError: String? = nil) -> String {
        var out = ""
        out += C.move(1, 1) + screenHeader(title: "Export · \(framework.displayName)",
                                            subtitle: nil, cols: cols)

        let inner = cols - 4
        var row   = 3

        // ── Candidate list ─────────────────────────────────────────────────────
        out += C.move(row, 3) + C.muted + Box.tl + titleStr(" Properties to export ", total: inner) + Box.tr + C.reset
        row += 1
        out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        row += 1

        for (i, candidate) in candidates.enumerated() {
            guard row < rows - 2 else { break }
            let isSel   = i == cursor
            let marker  = candidate.included ? "\(C.accent)◈\(C.reset)" : "\(C.muted)○\(C.reset)"
            let cursor_ = isSel ? "\(C.accent)›\(C.reset)" : " "
            let nameStr = truncate(candidate.property.description, to: inner - 6)
            let namePad = nameStr + blank(max(0, inner - 6 - visLen(nameStr)))
            let content = " \(cursor_)\(marker)  \(isSel ? C.bold : "")\(namePad)\(C.reset)"
            out += C.move(row, 3) + C.muted + Box.v + C.reset + content + C.muted + Box.v + C.reset
            row += 1
        }

        out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        row += 1
        out += C.move(row, 3) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset
        row += 2

        // ── Output path ────────────────────────────────────────────────────────
        let pathLine = "  \(C.muted)Output:\(C.reset)  \(truncate(outputPath, to: cols - 14))"
        out += C.move(row, 1) + pathLine
        row += 1
        if let err = exportError {
            out += C.move(row, 1) + "  \(C.fail)✗ \(truncate(err, to: cols - 6))\(C.reset)"
        }
        row += 1

        // ── Preview ───────────────────────────────────────────────────────────
        let previewLines = CodeGenerator.preview(candidates: candidates, framework: framework)
        let previewHeight = max(4, rows - row - 2)
        out += C.move(row, 3) + C.muted + Box.tl + titleStr(" Preview ", total: inner) + Box.tr + C.reset
        row += 1

        for i in 0..<previewHeight {
            let line   = i < previewLines.count ? previewLines[i] : ""
            let padded = truncate(line, to: inner) + blank(max(0, inner - visLen(line)))
            out += C.move(row, 3) + C.muted + Box.v + C.reset
                 + " \(C.muted)\(padded)\(C.reset)"
                 + C.muted + Box.v + C.reset
            row += 1
        }

        out += C.move(row, 3) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset

        // ── Footer ─────────────────────────────────────────────────────────────
        let footParts = [
            "\(C.bold)↑ ↓\(C.reset) \(C.muted)select\(C.reset)",
            "\(C.bold)space\(C.reset) \(C.muted)toggle\(C.reset)",
            "\(C.bold)tab\(C.reset) \(C.muted)\(framework == .swiftTesting ? "→ XCTest" : "→ Swift Testing")\(C.reset)",
            "\(C.bold)enter\(C.reset) \(C.muted)write file\(C.reset)",
            "\(C.bold)esc\(C.reset) \(C.muted)back\(C.reset)",
        ]
        out += C.move(rows, 1) + C.clearLine() + "  " + footParts.joined(separator: "    ")
        return out
    }

    // MARK: - Shrink explorer screen

    private func renderShrinkExplorer(steps: [ShrinkStep], propertyName: String,
                                       selection: Int, cols: Int, rows: Int) -> String {
        var out = ""
        out += C.move(1, 1) + screenHeader(title: "Shrink Explorer", subtitle: propertyName, cols: cols)

        let boxRow = 3
        let inner  = cols - 4
        out += C.move(boxRow, 3) + C.muted + Box.tl + titleStr(" Shrink history ", total: inner) + Box.tr + C.reset
        out += C.move(boxRow + 1, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset

        let maxRows = max(1, rows - boxRow - 4)

        if steps.isEmpty {
            let msg = "  \(C.muted)No shrink steps recorded.\(C.reset)"
            out += C.move(boxRow + 2, 3) + C.muted + Box.v + C.reset + msg + blank(max(0, inner - visLen(msg))) + C.muted + Box.v + C.reset
            for i in 1..<maxRows {
                out += C.move(boxRow + 2 + i, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
            }
        } else {
            // Show step 0 = original (from step), then each shrink step
            let allEntries = shrinkEntries(steps: steps)
            for i in 0..<maxRows {
                let row: String
                if i < allEntries.count {
                    let (stepLabel, value, isMinimal) = allEntries[i]
                    let isSel = i == selection
                    let cursor = isSel ? "\(C.accent)›\(C.reset)" : " "
                    let numStr = isSel ? "\(C.bold)\(stepLabel)\(C.reset)" : "\(C.muted)\(stepLabel)\(C.reset)"
                    let minimal = isMinimal ? "  \(C.muted)← minimal\(C.reset)" : ""
                    let valStr  = truncate(value, to: max(10, inner - 20))
                    row = "  \(cursor)  \(numStr)   \(valStr)\(minimal)"
                } else {
                    row = ""
                }
                let padded = row + blank(max(0, inner - visLen(row)))
                out += C.move(boxRow + 2 + i, 3) + C.muted + Box.v + C.reset + padded + C.muted + Box.v + C.reset
            }
        }

        let blankRow = boxRow + 2 + maxRows
        out += C.move(blankRow, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        out += C.move(blankRow + 1, 3) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset

        let footParts = [
            "\(C.bold)↑ ↓\(C.reset) \(C.muted)navigate\(C.reset)",
            "\(C.bold)esc\(C.reset) \(C.muted)back\(C.reset)",
            "\(C.bold)q\(C.reset) \(C.muted)quit\(C.reset)",
        ]
        out += C.move(rows, 1) + C.clearLine() + "  " + footParts.joined(separator: "    ")
        return out
    }

    /// Returns (label, value, isMinimal) tuples: first is the original, then each step.
    private func shrinkEntries(steps: [ShrinkStep]) -> [(String, String, Bool)] {
        guard !steps.isEmpty else { return [] }
        var entries: [(String, String, Bool)] = []
        entries.append(("0  (original)", steps[0].from, false))
        for (i, s) in steps.enumerated() {
            let isLast = i == steps.count - 1
            entries.append(("\(s.step)", s.to, isLast))
        }
        return entries
    }

    // MARK: - Distribution screen

    private func renderDistribution(propertyName: String, dist: LabelDistribution,
                                      cols: Int, rows: Int) -> String {
        var out = ""
        out += C.move(1, 1) + screenHeader(title: "Distribution", subtitle: propertyName, cols: cols)

        let barW = max(20, cols - 20)
        let startRow = 3
        var row = startRow + 1

        for entry in dist.entries.prefix(rows - 6) {
            let bar   = filledBar(fraction: entry.percentage / 100.0, width: barW)
            let label = truncate(entry.label, to: 12)
            let lpad  = label + blank(max(0, 12 - visLen(label)))
            let line  = "   \(String(format: "%5.1f", entry.percentage))%  \(lpad)  \(bar)"
            out += C.move(row, 1) + line
            row += 1
        }

        if dist.isEmpty {
            out += C.move(startRow + 1, 1) + "   \(C.muted)No distribution data.\(C.reset)"
        }

        let footParts = [
            "\(C.bold)esc\(C.reset) \(C.muted)back\(C.reset)",
            "\(C.bold)q\(C.reset) \(C.muted)quit\(C.reset)",
        ]
        out += C.move(rows, 1) + C.clearLine() + "  " + footParts.joined(separator: "    ")
        return out
    }

    // MARK: - History screen

    private func renderHistory(runs: [RunSummary], cursor: Int,
                                detail: [PersistedResult], cols: Int, rows: Int) -> String {
        var out  = ""
        let inner = cols - 4

        // Row 1: shared header
        out += C.move(1, 1) + screenHeader(title: "History", subtitle: nil, cols: cols)

        // overhead = 2 (header+sep) + 4 (runs chrome) + 1 (gap) + 4 (detail chrome) + 1 (footer) = 12
        let totalItems  = max(2, rows - 12)
        let runsShare   = max(1, totalItems * 2 / 3)
        let detailShare = max(1, totalItems - runsShare)
        let runsVisible = max(1, min(runs.count, runsShare))

        var row = 3

        // ── Runs box ──────────────────────────────────────────────────────────
        out += C.move(row, 3) + C.muted + Box.tl + titleStr(" Runs ", total: inner) + Box.tr + C.reset
        row += 1
        out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        row += 1

        if runs.isEmpty {
            let msg = "  \(C.muted)No runs recorded yet. Run properties to build history.\(C.reset)"
            let padded = msg + blank(max(0, inner - visLen(msg)))
            out += C.move(row, 3) + C.muted + Box.v + C.reset + padded + C.muted + Box.v + C.reset
            row += 1
            for _ in 1..<runsVisible {
                out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
                row += 1
            }
        } else {
            // Scroll offset: keep selected run visible.
            let scrollOffset = max(0, min(cursor - runsVisible + 1, runs.count - runsVisible))
            let runsTitle = runs.count > runsVisible
                ? " Runs (\(scrollOffset + 1)–\(scrollOffset + runsVisible) of \(runs.count)) "
                : " Runs "
            // Re-draw the title with scroll indicator (overwrite the one above).
            out += C.move(row - 2, 3) + C.muted + Box.tl + titleStr(runsTitle, total: inner) + Box.tr + C.reset

            for i in 0..<runsVisible {
                let runIdx = scrollOffset + i
                let content = runIdx < runs.count
                    ? historyRunRow(run: runs[runIdx], isSelected: runIdx == cursor, innerWidth: inner)
                    : blank(inner)
                out += C.move(row, 3) + C.muted + Box.v + C.reset + content + C.muted + Box.v + C.reset
                row += 1
            }
        }

        out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        row += 1
        out += C.move(row, 3) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset
        row += 2   // bottom border + gap

        // ── Properties box ────────────────────────────────────────────────────
        let subtitle: String
        if let sel = runs[safe: cursor] {
            let df = DateFormatter(); df.dateFormat = "MMM dd HH:mm"
            subtitle = "\(df.string(from: sel.date)) · \(sel.mode)"
        } else {
            subtitle = "—"
        }
        let propTitle = " Properties · \(subtitle) "
        out += C.move(row, 3) + C.muted + Box.tl + titleStr(propTitle, total: inner) + Box.tr + C.reset
        row += 1
        out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        row += 1

        if detail.isEmpty {
            let msg = "  \(C.muted)No property results for this run.\(C.reset)"
            let padded = msg + blank(max(0, inner - visLen(msg)))
            out += C.move(row, 3) + C.muted + Box.v + C.reset + padded + C.muted + Box.v + C.reset
            row += 1
            for _ in 1..<detailShare {
                out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
                row += 1
            }
        } else {
            for i in 0..<detailShare {
                let content = i < detail.count
                    ? historyDetailRow(result: detail[i], innerWidth: inner)
                    : blank(inner)
                out += C.move(row, 3) + C.muted + Box.v + C.reset + content + C.muted + Box.v + C.reset
                row += 1
            }
        }

        out += C.move(row, 3) + C.muted + Box.v + C.reset + blank(inner) + C.muted + Box.v + C.reset
        row += 1
        out += C.move(row, 3) + C.muted + Box.bl + String(repeating: Box.h, count: inner) + Box.br + C.reset

        // ── Footer ────────────────────────────────────────────────────────────
        let footParts = [
            "\(C.bold)↑ ↓\(C.reset) \(C.muted)select run\(C.reset)",
            "\(C.bold)esc\(C.reset) \(C.muted)back\(C.reset)",
            "\(C.bold)q\(C.reset) \(C.muted)quit\(C.reset)",
        ]
        out += C.move(rows, 1) + C.clearLine() + "  " + footParts.joined(separator: "    ")
        return out
    }

    private func historyRunRow(run: RunSummary, isSelected: Bool, innerWidth: Int) -> String {
        let cursor   = isSelected ? "\(C.accent)›\(C.reset)" : " "
        let df       = DateFormatter(); df.dateFormat = "MMM dd HH:mm"
        let dateStr  = df.string(from: run.date)          // "Apr 07 14:32"

        let badge: String
        if run.failed == 0 {
            badge = "\(C.ok)✓ \(run.passed)/\(run.total)\(C.reset)"
        } else {
            badge = "\(C.fail)✗ \(run.failed)\(C.reset)  \(C.ok)\(run.passed)/\(run.total)\(C.reset)"
        }
        // Layout: cursor(1) + sp(1) + date(12) + sp(2) + mode(12) + sp(2) + badge
        let dateFixed = 12; let modeFixed = 12
        let datePad  = dateStr + blank(max(0, dateFixed - dateStr.count))
        let modePad  = run.mode + blank(max(0, modeFixed - run.mode.count))
        let content  = "\(cursor) \(C.muted)\(datePad)\(C.reset)  \(C.muted)\(modePad)\(C.reset)  \(badge)"
        let padded   = content + blank(max(0, innerWidth - visLen(content)))

        return isSelected ? " \(C.bold)\(padded)\(C.reset)" : " \(padded)"
    }

    private func historyDetailRow(result: PersistedResult, innerWidth: Int) -> String {
        let (sym, symColor): (String, String)
        switch result.status {
        case "passed":    (sym, symColor) = ("✓", C.ok)
        case "failed":    (sym, symColor) = ("✗", C.fail)
        default:          (sym, symColor) = ("─", C.muted)
        }

        let right: String
        switch result.status {
        case "passed":
            right = "\(C.muted)\(formatNum(result.iterations)) iters  \(String(format: "%.2fs", result.elapsed))\(C.reset)"
        case "failed":
            right = "\(C.fail)\(result.shrinks) shrinks\(C.reset)"
        default:
            right = "\(C.muted)─\(C.reset)"
        }

        let prefixLen = 4   // sp + sym + sp + sp
        let rightLen  = visLen(right)
        let nameAlloc = max(4, innerWidth - prefixLen - rightLen - 2)
        let nameStr   = truncate(result.name, to: nameAlloc)
        let namePad   = nameStr + blank(max(0, nameAlloc - visLen(nameStr)))

        return "  \(symColor)\(sym)\(C.reset) \(namePad)  \(right)"
    }

    // MARK: - Shared header

    private func screenHeader(title: String, subtitle: String?, cols: Int) -> String {
        var parts = ["\(C.brand)◈ SwiftQC\(C.reset)"]
        parts.append("\(C.muted)·\(C.reset)  \(C.bold)\(title)\(C.reset)")
        if let sub = subtitle, !sub.isEmpty {
            parts.append("\(C.muted)·\(C.reset)  \(C.muted)\(truncate(sub, to: 40))\(C.reset)")
        }
        let left  = "  " + parts.joined(separator: "  ")
        let right = "\(C.muted)esc back\(C.reset)  "
        return paddedRow(left: left, center: "", right: right, cols: cols)
    }

    // MARK: - Drawing helpers

    private func titleStr(_ title: String, total: Int) -> String {
        let tLen = visLen(title)
        let rem  = max(0, total - tLen)
        return String(repeating: Box.h, count: rem / 2) + title + String(repeating: Box.h, count: rem - rem / 2)
    }

    private func paddedRow(left: String, center: String, right: String, cols: Int) -> String {
        let lLen = visLen(left)
        let cLen = visLen(center)
        let rLen = visLen(right)
        let space    = max(0, cols - lLen - cLen - rLen)
        let leftGap  = space / 2
        let rightGap = space - leftGap
        return left + blank(leftGap) + center + blank(rightGap) + right
    }

    private func miniBar(fraction: Double, width: Int) -> String {
        let f = min(width, Int((fraction * Double(width)).rounded()))
        return String(repeating: "█", count: f) + String(repeating: "░", count: width - f)
    }

    private func wideBar(fraction: Double, width: Int) -> String {
        guard width > 0 else { return "" }
        let f = min(width, Int((fraction * Double(width)).rounded()))
        return String(repeating: "█", count: f) + String(repeating: "░", count: width - f)
    }

    private func filledBar(fraction: Double, width: Int) -> String {
        guard width > 0 else { return "" }
        let f = min(width, Int((fraction * Double(width)).rounded()))
        return String(repeating: "█", count: f) + String(repeating: "░", count: width - f)
    }

    private func blank(_ n: Int) -> String { String(repeating: " ", count: max(0, n)) }

    private func formatNum(_ n: Int) -> String {
        let nf = NumberFormatter(); nf.numberStyle = .decimal
        return nf.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    private func formatRate(_ r: Double) -> String {
        if r >= 1_000_000 { return String(format: "%.1fM", r / 1_000_000) }
        if r >= 1_000     { return String(format: "%.1fk", r / 1_000) }
        return String(format: "%.0f", r)
    }

    private func formatDuration(_ s: Int) -> String {
        s < 60 ? "0:\(String(format: "%02d", s))" : "\(s / 60):\(String(format: "%02d", s % 60))"
    }

    private func truncate(_ s: String, to width: Int) -> String {
        guard visLen(s) > width, width > 1 else { return s }
        var out = ""; var len = 0
        for ch in s {
            if len + 1 > width - 1 { break }
            out.append(ch); len += 1
        }
        return out + "…"
    }

    /// Visible (ANSI-stripped) column width of a string.
    private func visLen(_ s: String) -> Int {
        var n = 0; var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "\u{1B}",
               let b = s.index(i, offsetBy: 1, limitedBy: s.endIndex), b < s.endIndex,
               s[b] == "[" {
                var j = s.index(b, offsetBy: 1, limitedBy: s.endIndex) ?? s.endIndex
                while j < s.endIndex, !"ABCDEFGHJKSTfmnsulh".contains(s[j]) { j = s.index(after: j) }
                if j < s.endIndex { i = s.index(after: j); continue }
            }
            n += 1; i = s.index(after: i)
        }
        return n
    }
}
