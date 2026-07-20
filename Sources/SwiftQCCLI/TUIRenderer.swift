// TUIRenderer.swift
// SwiftQC — live terminal UI for property-based test runs.
//
// Architecture:
//   PropertyRunner emits RunEvents via RunObserver (task-local AsyncStream).
//   TUIRenderer.run(stream:) consumes events on its own Task, updates internal
//   state, and redraws the terminal at most every 30 ms to prevent flicker.
//   Terminal events (succeeded, falsified) trigger an immediate final render.
//
// No external dependencies — pure ANSI escape codes.

import Foundation
import SwiftQC

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - ANSI helpers

private enum ANSI {
    static let reset    = "\u{1B}[0m"
    static let bold     = "\u{1B}[1m"
    static let dim      = "\u{1B}[2m"
    static let green    = "\u{1B}[32m"
    static let red      = "\u{1B}[31m"
    static let yellow   = "\u{1B}[33m"
    static let cyan     = "\u{1B}[36m"
    static let hideCursor = "\u{1B}[?25l"
    static let showCursor = "\u{1B}[?25h"

    static func up(_ n: Int) -> String { n > 0 ? "\u{1B}[\(n)A" : "" }
    static func clearLine() -> String { "\u{1B}[2K\r" }
}

// MARK: - Terminal width

private func terminalWidth() -> Int {
#if canImport(Darwin) || canImport(Glibc)
    var ws = winsize()
    if ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &ws) == 0, ws.ws_col > 0 {
        return Int(ws.ws_col)
    }
#endif
    return Int(ProcessInfo.processInfo.environment["COLUMNS"] ?? "80") ?? 80
}

// MARK: - TUI state

private struct TUIState {
    var description: String = ""
    var planned: Int = 0
    var seed: UInt64 = 0
    var iteration: Int = 0
    var edgesCovered: Int = 0
    var totalGuards: Int = 0
    var corpusSize: Int = 0
    var distribution: LabelDistribution = LabelDistribution(entries: [], totalTestsRun: 0)
    var startTime: Date = Date()
    var phase: Phase = .running

    // Iteration rate tracking
    var rateWindowStart: Date = Date()
    var rateWindowCount: Int = 0
    var iterationsPerSecond: Double = 0

    enum Phase {
        case running
        case shrinking(from: String, best: String, step: Int)
        case succeeded(iterations: Int)
        case falsified(input: String, error: String, shrinks: Int, seed: UInt64)
    }

    mutating func updateRate() {
        rateWindowCount += 1
        let elapsed = Date().timeIntervalSince(rateWindowStart)
        if elapsed >= 0.5 {
            iterationsPerSecond = Double(rateWindowCount) / elapsed
            rateWindowStart = Date()
            rateWindowCount = 0
        }
    }
}

// MARK: - TUI renderer

final class TUIRenderer {
    private var state = TUIState()
    private var linesDrawn = 0
    private var lastRenderTime = Date.distantPast
    private let renderInterval: TimeInterval = 0.030  // 30 ms cap

    // MARK: - Public entry point

    /// Consumes events from `stream` until it ends, rendering the TUI at each update.
    /// Call `continuation.finish()` after the test run completes to exit the loop.
    func run(stream: AsyncStream<RunEvent>) async {
        print(ANSI.hideCursor, terminator: "")
        fflush(stdout)

        for await event in stream {
            apply(event)
            let isTerminal = isTerminalEvent(event)
            if isTerminal || Date().timeIntervalSince(lastRenderTime) >= renderInterval {
                render()
                if isTerminal { break }
            }
        }

        // Final render always happens — ensure clean state shown.
        render()
        print(ANSI.showCursor, terminator: "")
        fflush(stdout)
        print()  // leave a blank line after TUI
    }

    // MARK: - Event application

    private func apply(_ event: RunEvent) {
        switch event {
        case let .started(desc, planned, seed):
            state.description = desc
            state.planned = planned
            state.seed = seed
            state.startTime = Date()
            state.rateWindowStart = Date()
            state.phase = .running

        case .propertyStarted:
            break  // handled at a higher level when running multiple properties

        case let .iteration(index, edges, corpus):
            state.iteration = index + 1
            state.edgesCovered = edges
            state.corpusSize = corpus
            state.updateRate()

        case let .coverageGrew(_, newEdges):
            state.edgesCovered += newEdges  // already updated via .iteration but keep in sync

        case let .corpusEntrySaved(_, corpus):
            state.corpusSize = corpus

        case let .distributionSnapshot(_, dist):
            state.distribution = dist

        case let .shrinkStarted(input):
            state.phase = .shrinking(from: input, best: input, step: 0)

        case let .shrinkImproved(_, to, step):
            if case .shrinking(let from, _, _) = state.phase {
                state.phase = .shrinking(from: from, best: to, step: step)
            }

        case let .succeeded(iterations, dist, edges, guards, corpus):
            state.iteration = iterations
            state.distribution = dist
            state.edgesCovered = edges
            state.totalGuards = guards
            state.corpusSize = corpus
            state.phase = .succeeded(iterations: iterations)

        case let .falsified(input, error, shrinks, seed):
            state.phase = .falsified(input: input, error: error, shrinks: shrinks, seed: seed)
        }
    }

    // MARK: - Rendering

    private func render() {
        let width = terminalWidth()
        var lines: [String] = []

        // Header
        let seedStr = "\(ANSI.dim)seed \(state.seed)\(ANSI.reset)"
        let header = "  \(ANSI.bold)swiftqc\(ANSI.reset) · \"\(state.description)\""
        lines.append(padded(header, right: seedStr, width: width))
        lines.append("")

        switch state.phase {
        case .running:
            renderRunning(into: &lines, width: width)
        case let .shrinking(from, best, step):
            renderShrinking(from: from, best: best, step: step, into: &lines, width: width)
        case let .succeeded(iterations):
            renderSucceeded(iterations: iterations, into: &lines, width: width)
        case let .falsified(input, error, shrinks, seed):
            renderFalsified(input: input, error: error, shrinks: shrinks, seed: seed, into: &lines, width: width)
        }

        // Draw: move up by previous frame's line count, overwrite each line.
        var out = linesDrawn > 0 ? ANSI.up(linesDrawn) : ""
        for line in lines {
            out += ANSI.clearLine() + line + "\n"
        }
        print(out, terminator: "")
        fflush(stdout)

        linesDrawn = lines.count
        lastRenderTime = Date()
    }

    private func renderRunning(into lines: inout [String], width: Int) {
        let elapsed = Date().timeIntervalSince(state.startTime)
        let rateStr = state.iterationsPerSecond > 0
            ? "  \(formatRate(state.iterationsPerSecond))/s"
            : ""

        // Iterations row
        let iterLabel = "\(ANSI.cyan)↻\(ANSI.reset)  \(formatNumber(state.iteration)) iterations"
        let iterRight = "\(formatDuration(elapsed))\(rateStr)"
        lines.append(padded("  " + iterLabel, right: iterRight + "  ", width: width))

        // Coverage row (only when instrumented)
        if state.totalGuards > 0 {
            let pct = Double(state.edgesCovered) / Double(state.totalGuards)
            let bar = progressBar(fraction: pct, width: 20)
            let coverLabel = "\(ANSI.cyan)◎\(ANSI.reset)  \(state.edgesCovered)/\(state.totalGuards) edges   \(bar)"
            let coverRight = "corpus \(state.corpusSize)  "
            lines.append(padded("  " + coverLabel, right: coverRight, width: width))
        }

        lines.append("")

        // Distribution (live snapshot)
        if !state.distribution.isEmpty {
            lines.append("  \(ANSI.dim)distribution\(ANSI.reset)")
            let barWidth = max(12, width - 30)
            for entry in state.distribution.entries.prefix(6) {
                let pct = entry.percentage / 100.0
                let bar = filledBar(fraction: pct, width: barWidth)
                let labelPad = entry.label + String(repeating: " ", count: max(0, 20 - entry.label.count))
                lines.append("  \(ANSI.dim)\(String(format: "%5.1f", entry.percentage))%\(ANSI.reset)  \(labelPad)  \(bar)")
            }
            lines.append("")
        }
    }

    private func renderShrinking(from: String, best: String, step: Int,
                                  into lines: inout [String], width: Int) {
        lines.append("  \(ANSI.yellow)✂\(ANSI.reset)  shrinking   step \(step)")
        lines.append("     \(ANSI.dim)from\(ANSI.reset)  \(truncate(from, to: width - 12))")
        lines.append("     \(ANSI.dim)best\(ANSI.reset)  \(truncate(best, to: width - 12))")
        lines.append("")
    }

    private func renderSucceeded(iterations: Int, into lines: inout [String], width: Int) {
        let elapsed = Date().timeIntervalSince(state.startTime)
        lines.append("  \(ANSI.green)✓\(ANSI.reset)  succeeded   \(formatNumber(iterations)) iterations   \(formatDuration(elapsed))")
        lines.append("")

        if state.totalGuards > 0 {
            let pct = Double(state.edgesCovered) / Double(state.totalGuards)
            let bar = progressBar(fraction: pct, width: 20)
            lines.append("  \(ANSI.cyan)◎\(ANSI.reset)  \(state.edgesCovered)/\(state.totalGuards) edges   \(bar)   corpus \(state.corpusSize)")
            lines.append("")
        }

        if !state.distribution.isEmpty {
            lines.append("  \(ANSI.dim)distribution\(ANSI.reset)")
            let barWidth = max(12, width - 30)
            for entry in state.distribution.entries.prefix(8) {
                let bar = filledBar(fraction: entry.percentage / 100.0, width: barWidth)
                let labelPad = entry.label + String(repeating: " ", count: max(0, 20 - entry.label.count))
                lines.append("  \(ANSI.dim)\(String(format: "%5.1f", entry.percentage))%\(ANSI.reset)  \(labelPad)  \(bar)")
            }
            lines.append("")
        }
    }

    private func renderFalsified(input: String, error: String, shrinks: Int, seed: UInt64,
                                  into lines: inout [String], width: Int) {
        let elapsed = Date().timeIntervalSince(state.startTime)
        lines.append("  \(ANSI.red)✗\(ANSI.reset)  falsified   \(shrinks) shrinks   \(formatDuration(elapsed))")
        lines.append("")
        lines.append("     \(ANSI.dim)minimal\(ANSI.reset)  \(truncate(input, to: width - 14))")
        lines.append("     \(ANSI.dim)error  \(ANSI.reset)  \(truncate(error, to: width - 14))")
        lines.append("")
        lines.append("  \(ANSI.dim)reproduce:  swiftqc --seed \(seed)\(ANSI.reset)")
        lines.append("")
    }

    // MARK: - Formatting helpers

    private func progressBar(fraction: Double, width: Int) -> String {
        let filled = Int((fraction * Double(width)).rounded())
        let clamped = max(0, min(filled, width))
        let f = String(repeating: "█", count: clamped)
        let e = String(repeating: "░", count: width - clamped)
        let pct = Int(fraction * 100)
        return "\(f)\(e)  \(pct)%"
    }

    private func filledBar(fraction: Double, width: Int) -> String {
        let filled = Int((fraction * Double(width)).rounded())
        let clamped = max(0, min(filled, width))
        return String(repeating: "█", count: clamped) + String(repeating: "░", count: width - clamped)
    }

    private func formatNumber(_ n: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        return nf.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    private func formatRate(_ rate: Double) -> String {
        if rate >= 1000 { return String(format: "%.1fk", rate / 1000) }
        return String(format: "%.0f", rate)
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        if s < 60 { return "0:\(String(format: "%02d", s))" }
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }

    private func truncate(_ s: String, to width: Int) -> String {
        guard s.count > width, width > 3 else { return s }
        return String(s.prefix(width - 1)) + "…"
    }

    /// Lays out `left` and `right` within `width`, padding between them.
    private func padded(_ left: String, right: String, width: Int) -> String {
        // Strip ANSI for length calculation
        let lLen = left.strippingANSI.count
        let rLen = right.strippingANSI.count
        let gap = max(1, width - lLen - rLen)
        return left + String(repeating: " ", count: gap) + right
    }

    private func isTerminalEvent(_ event: RunEvent) -> Bool {
        switch event {
        case .succeeded, .falsified: return true
        default: return false
        }
    }
}

// MARK: - ANSI-stripping for length calculation

private extension String {
    var strippingANSI: String {
        // Removes ESC[...m sequences for accurate visible-character counting.
        var result = ""
        var i = startIndex
        while i < endIndex {
            if self[i] == "\u{1B}", let bracket = index(i, offsetBy: 1, limitedBy: endIndex),
               bracket < endIndex, self[bracket] == "[" {
                var j = index(bracket, offsetBy: 1, limitedBy: endIndex) ?? endIndex
                while j < endIndex, self[j] != "m" { j = index(after: j) }
                if j < endIndex { i = index(after: j); continue }
            }
            result.append(self[i])
            i = index(after: i)
        }
        return result
    }
}
