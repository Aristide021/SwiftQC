// TUIModel.swift
// SwiftQC — Elm-style Model for the interactive TUI.
//
// Model is a pure value type; update() is a pure function.
// The Elm loop in InteractiveTUI.swift owns state mutation.

import Foundation
import SwiftQC

// MARK: - Property status

enum PropertyStatus: Sendable {
    case pending
    case running(iteration: Int, edgesCovered: Int, corpusSize: Int)
    case shrinking(from: String, best: String, step: Int)
    case succeeded(iterations: Int, edgesCovered: Int, totalGuards: Int, corpusSize: Int)
    case falsified(input: String, error: String, shrinks: Int, seed: UInt64)

    var isTerminal: Bool {
        switch self {
        case .succeeded, .falsified: return true
        default: return false
        }
    }

    var isFailed: Bool {
        if case .falsified = self { return true }
        return false
    }
}

// MARK: - Per-property state

struct PropertyState: Sendable {
    var description: String
    var status: PropertyStatus = .pending
    var seed: UInt64 = 0
    var planned: Int = 0
    var distribution: LabelDistribution = LabelDistribution(entries: [], totalTestsRun: 0)
    var startTime: Date? = nil
    var endTime: Date? = nil
    var shrinkTrace: [ShrinkStep] = []
    var iterationRate: Double = 0          // iterations/sec rolling estimate
    private(set) var _rateWindowStart: Date = Date()
    private(set) var _rateWindowCount: Int = 0

    init(description: String) {
        self.description = description
    }

    mutating func tickRate() {
        _rateWindowCount += 1
        let elapsed = Date().timeIntervalSince(_rateWindowStart)
        if elapsed >= 0.5 {
            iterationRate = Double(_rateWindowCount) / elapsed
            _rateWindowStart = Date()
            _rateWindowCount = 0
        }
    }

    var elapsed: TimeInterval? {
        guard let s = startTime else { return nil }
        return (endTime ?? Date()).timeIntervalSince(s)
    }
}

// MARK: - Focused panel

enum Panel: Sendable, Equatable {
    case list, detail
}

// MARK: - TUI model

struct TUIModel: Sendable {
    var properties: [PropertyState]
    var selected: Int = 0
    var focusedPanel: Panel = .list
    var expandedIndex: Int? = nil
    var allRunsCompleted: Bool = false
    var sessionStart: Date = Date()
    var shrinkSteps: [ShrinkStep] = []

    init(propertyCount: Int) {
        properties = (0..<propertyCount).map { i in
            PropertyState(description: "Property \(i + 1)")
        }
    }

    var selectedProperty: PropertyState? {
        guard properties.indices.contains(selected) else { return nil }
        return properties[selected]
    }

    // MARK: - Status counts

    var pendingCount: Int  { properties.filter { if case .pending  = $0.status { return true }; return false }.count }
    var runningCount: Int  { properties.filter { if case .running  = $0.status { return true }; return false }.count }
    var shrinkingCount: Int { properties.filter { if case .shrinking = $0.status { return true }; return false }.count }
    var succeededCount: Int { properties.filter { if case .succeeded = $0.status { return true }; return false }.count }
    var failedCount: Int   { properties.filter { $0.status.isFailed }.count }
    var terminalCount: Int { properties.filter { $0.status.isTerminal }.count }

    var overallFraction: Double {
        guard !properties.isEmpty else { return 0 }
        return Double(terminalCount) / Double(properties.count)
    }
}

// MARK: - Actions

enum TUIAction: Sendable {
    case moveUp
    case moveDown
    case switchPanel
    case quit
    case runEvent(RunEvent)
    case runsCompleted
}

// MARK: - Update

/// Applies `action` to `model`. Returns `true` if the loop should exit.
@discardableResult
func update(model: inout TUIModel, action: TUIAction) -> Bool {
    switch action {

    case .moveUp:
        if model.focusedPanel == .list {
            model.selected = max(0, model.selected - 1)
            model.expandedIndex = nil
        }
        return false

    case .moveDown:
        if model.focusedPanel == .list {
            model.selected = min(model.properties.count - 1, model.selected + 1)
            model.expandedIndex = nil
        }
        return false

    case .switchPanel:
        model.focusedPanel = model.focusedPanel == .list ? .detail : .list
        return false

    case .quit:
        return true

    case .runsCompleted:
        model.allRunsCompleted = true
        return false

    case let .runEvent(event):
        applyRunEvent(event, to: &model)
        return false
    }
}

// MARK: - Run-event application

private func applyRunEvent(_ event: RunEvent, to model: inout TUIModel) {
    switch event {

    case let .started(desc, planned, seed):
        // Claim the first pending slot.
        if let idx = pendingIndex(in: model) {
            model.properties[idx].description = desc
            model.properties[idx].planned = planned
            model.properties[idx].seed = seed
            model.properties[idx].startTime = Date()
            model.properties[idx].status = .running(iteration: 0, edgesCovered: 0, corpusSize: 0)
            model.selected = idx
        }

    case .propertyStarted:
        break

    case let .iteration(index, edges, corpus):
        if let idx = runningIndex(in: model) {
            model.properties[idx].status = .running(
                iteration: index + 1,
                edgesCovered: edges,
                corpusSize: corpus
            )
            model.properties[idx].tickRate()
        }

    case .coverageGrew, .corpusEntrySaved:
        break  // reflected in .iteration

    case let .distributionSnapshot(_, dist):
        if let idx = runningIndex(in: model) {
            model.properties[idx].distribution = dist
        }

    case let .shrinkStarted(input):
        if let idx = runningIndex(in: model) {
            model.properties[idx].status = .shrinking(from: input, best: input, step: 0)
        }

    case let .shrinkImproved(from, to, step):
        model.shrinkSteps.append(ShrinkStep(step: step, from: from, to: to))
        if let idx = shrinkingIndex(in: model) {
            model.properties[idx].shrinkTrace.append(ShrinkStep(step: step, from: from, to: to))
            if case let .shrinking(origFrom, _, _) = model.properties[idx].status {
                model.properties[idx].status = .shrinking(from: origFrom, best: to, step: step)
            }
        }

    case let .succeeded(iterations, dist, edges, guards, corpus):
        if let idx = runningOrShrinkingIndex(in: model) {
            model.properties[idx].distribution = dist
            model.properties[idx].endTime = Date()
            model.properties[idx].status = .succeeded(
                iterations: iterations,
                edgesCovered: edges,
                totalGuards: guards,
                corpusSize: corpus
            )
        }

    case let .falsified(input, error, shrinks, seed):
        if let idx = runningOrShrinkingIndex(in: model) {
            model.properties[idx].endTime = Date()
            model.properties[idx].status = .falsified(
                input: input,
                error: error,
                shrinks: shrinks,
                seed: seed
            )
        }
    }
}

// MARK: - Index helpers

private func pendingIndex(in model: TUIModel) -> Int? {
    model.properties.firstIndex { if case .pending = $0.status { return true }; return false }
}

private func runningIndex(in model: TUIModel) -> Int? {
    model.properties.firstIndex { if case .running = $0.status { return true }; return false }
}

private func shrinkingIndex(in model: TUIModel) -> Int? {
    model.properties.firstIndex { if case .shrinking = $0.status { return true }; return false }
}

private func runningOrShrinkingIndex(in model: TUIModel) -> Int? {
    runningIndex(in: model) ?? shrinkingIndex(in: model)
}
