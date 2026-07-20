import Foundation
import SwiftQC

// MARK: - Property definition

struct PropertyDef {
    enum TestType: String { case property = "prop", stateful = "state", parallel = "par" }
    let name: String
    let testType: TestType
    /// Runs the property. Must use RunObserver task-local for event emission.
    let runner: @Sendable (WorkspaceConfig) async -> Void
}

// MARK: - Shrink step

struct ShrinkStep: Sendable {
    let step: Int
    let from: String
    let to: String
}

// MARK: - Per-property run summary (stored after run)

struct PropertyRunSummary: Sendable {
    enum Outcome: Sendable {
        case passed(iterations: Int, elapsed: TimeInterval, seed: UInt64)
        case failed(minimal: String, error: String, shrinks: Int, seed: UInt64)
        case cancelled
    }
    let propertyName: String
    let outcome: Outcome
    let distribution: LabelDistribution
    let edgesCovered: Int
    let totalGuards: Int
}

// MARK: - Export

enum ExportFramework: Sendable {
    case swiftTesting, xcTest
    var displayName: String { self == .swiftTesting ? "Swift Testing" : "XCTest" }
    mutating func toggle() { self = self == .swiftTesting ? .xcTest : .swiftTesting }
}

struct ExportCandidate: Sendable {
    let property: InferredProperty
    let summary: PropertyRunSummary
    var included: Bool = true
}

// MARK: - Scan state

enum ScanState: Sendable {
    case pending
    case scanning
    case done(PackageScan, [InferredProperty])
    case failed(String)
}

// MARK: - Config input state

struct ConfigInputState: Sendable {
    var field: Int        // 0 = iterations, 1 = seed
    var buffer: String
}

// MARK: - Workspace screens

enum WorkspaceScreen: Sendable {
    case home
    case run
    case shrinkExplorer(steps: [ShrinkStep], propertyName: String, selection: Int)
    case distribution(propertyName: String, dist: LabelDistribution)
    case config
    case export(candidates: [ExportCandidate], cursor: Int,
                framework: ExportFramework, outputPath: String)
    case history(runs: [RunSummary], cursor: Int, detail: [PersistedResult])
}

// MARK: - Workspace model

struct WorkspaceModel: Sendable {
    var screen: WorkspaceScreen = .home
    var homeSelection: Int = 0
    var config: WorkspaceConfig
    let propertyNames: [String]
    let propertyTypes: [PropertyDef.TestType]
    var results: [PropertyRunSummary?]   // indexed by property
    var runModel: TUIModel?              // non-nil while screen == .run
    var configCursor: Int = 0            // 0=iterations 1=seed 2=coverage
    var scanState: ScanState = .pending
    var inferredResults: [String: PropertyRunSummary] = [:]  // key = property description
    var packageRoot: URL? = nil
    var lastDBResults: [String: LastResult] = [:]            // key = property name/description
    var exportError: String? = nil
    var configInputState: ConfigInputState? = nil

    init(defs: [PropertyDef], config: WorkspaceConfig) {
        propertyNames = defs.map { $0.name }
        propertyTypes = defs.map { $0.testType }
        results = Array(repeating: nil, count: defs.count)
        self.config = config
    }

    var inferredProperties: [InferredProperty] {
        if case let .done(_, inferred) = scanState { return inferred }
        return []
    }

    /// Total selectable property items on the home screen (authored + inferred).
    var totalHomeItems: Int { propertyNames.count + inferredProperties.count }

    /// Whether the cursor is in the action bar (below all properties).
    var isInActionBar: Bool { homeSelection >= totalHomeItems }

    /// Which action bar item is selected (0-based offset from totalHomeItems).
    var homeActionIndex: Int { homeSelection - totalHomeItems }

    /// Action bar labels. Export only shown when there are exportable results.
    var homeActionLabels: [String] {
        var labels = ["Run All", "History", "Config"]
        if !inferredResults.isEmpty { labels.append("Export") }
        return labels
    }

    /// Total selectable positions on home (properties + action items).
    var totalSelectableOnHome: Int { totalHomeItems + homeActionLabels.count }
}

// MARK: - Run task holder (class for reference semantics)

final class RunTaskHolder: @unchecked Sendable {
    private var _task: Task<Void, Never>?
    var isRunning: Bool { _task != nil }
    func store(_ task: Task<Void, Never>) { _task = task }
    func cancel() { _task?.cancel(); _task = nil }
}

// MARK: - Actions

enum WorkspaceAction: Sendable {
    case moveUp, moveDown
    case select
    case back
    case quit
    case runSelected          // r
    case runAll               // R
    case stopRun              // s
    case switchPanel          // tab (run screen)
    case openConfig           // g
    case openShrinkExplorer   // x (after failure)
    case openDistribution     // d (during/after run)
    case incrementConfig      // → in config
    case decrementConfig      // ← in config
    case runEvent(RunEvent)
    case runCompleted
    case runCancelled
    case scanStarted
    case scanCompleted(URL, PackageScan, [InferredProperty])
    case scanFailed(String)
    case openExport
    case exportToggleCandidate          // space
    case exportToggleFramework          // tab (on export screen)
    case exportConfirm                  // enter → write file
    case openHistory                    // h — open from home screen
    case keyEvent(KeyEvent)             // raw key forwarded from key task
    case configCharInput(Character)     // digit typed in config input mode
    case configInputBackspace           // delete last char from config input
    case configConfirmInput             // enter: parse and apply config input
    case configCancelInput              // escape: discard config input
}

// MARK: - Update (returns true = exit workspace)

@discardableResult
func workspaceUpdate(model: inout WorkspaceModel, action: WorkspaceAction) -> Bool {
    switch action {

    case .quit: return true

    case .back:
        switch model.screen {
        case .home:  return true  // back from home exits
        case .run:
            // Allow going back when all runs are done
            if model.runModel?.allRunsCompleted == true {
                model.runModel = nil
                model.screen = .home
            }
            // else: must stop first
        default:
            model.configInputState = nil
            model.screen = .home
        }
        return false

    case .moveUp:
        switch model.screen {
        case .home:
            model.homeSelection = max(0, model.homeSelection - 1)
        case .run:
            if var rm = model.runModel { update(model: &rm, action: .moveUp); model.runModel = rm }
        case .config:
            model.configCursor = max(0, model.configCursor - 1)
        case let .shrinkExplorer(steps, name, sel):
            model.screen = .shrinkExplorer(steps: steps, propertyName: name, selection: max(0, sel - 1))
        case let .export(candidates, cursor, framework, path):
            model.screen = .export(candidates: candidates, cursor: max(0, cursor - 1),
                                   framework: framework, outputPath: path)
        default: break
        }
        return false

    case .moveDown:
        switch model.screen {
        case .home:
            model.homeSelection = min(model.totalSelectableOnHome - 1, model.homeSelection + 1)
        case .run:
            if var rm = model.runModel { update(model: &rm, action: .moveDown); model.runModel = rm }
        case .config:
            model.configCursor = min(2, model.configCursor + 1)
        case let .shrinkExplorer(steps, name, sel):
            model.screen = .shrinkExplorer(steps: steps, propertyName: name,
                                            selection: min(steps.count - 1, sel + 1))
        case let .export(candidates, cursor, framework, path):
            model.screen = .export(candidates: candidates, cursor: min(candidates.count - 1, cursor + 1),
                                   framework: framework, outputPath: path)
        default: break
        }
        return false

    case .select:
        switch model.screen {
        case .home:
            if !model.isInActionBar && model.homeSelection < model.totalHomeItems {
                // Enter on a property → run it (same as .runSelected)
                model.runModel = TUIModel(propertyCount: 1)
                model.screen = .run
            }
            // Action bar enter handled in Elm loop via remapping
        case .run:
            if var rm = model.runModel, let prop = rm.selectedProperty, prop.status.isTerminal {
                rm.expandedIndex = (rm.expandedIndex == rm.selected) ? nil : rm.selected
                model.runModel = rm
            }
        case .config:
            if model.configInputState == nil {
                switch model.configCursor {
                case 0:
                    model.configInputState = ConfigInputState(field: 0, buffer: "\(model.config.iterations)")
                case 1:
                    model.configInputState = ConfigInputState(field: 1, buffer: model.config.seed.map { "\($0)" } ?? "")
                case 2:
                    model.config.coverageEnabled.toggle()
                    model.config.save()
                default: break
                }
            }
        default: break
        }
        return false

    case .runSelected:
        guard case .home = model.screen else { return false }
        guard !model.propertyNames.isEmpty else { return false }
        model.runModel = TUIModel(propertyCount: 1)
        model.screen = .run
        return false

    case .runAll:
        guard case .home = model.screen else { return false }
        model.runModel = TUIModel(propertyCount: model.propertyNames.count)
        model.screen = .run
        return false

    case .stopRun:
        return false  // handled externally via RunTaskHolder

    case .switchPanel:
        if case .run = model.screen {
            if var rm = model.runModel { update(model: &rm, action: .switchPanel); model.runModel = rm }
        }
        return false

    case .openConfig:
        model.screen = .config
        return false

    case .openShrinkExplorer:
        if case .run = model.screen, let rm = model.runModel, !rm.shrinkSteps.isEmpty {
            let name = rm.properties.first(where: { $0.status.isFailed })?.description ?? ""
            model.screen = .shrinkExplorer(steps: rm.shrinkSteps, propertyName: name, selection: 0)
        }
        return false

    case .openDistribution:
        if case .run = model.screen, let rm = model.runModel,
           let prop = rm.properties.first(where: { !$0.distribution.isEmpty }) {
            model.screen = .distribution(propertyName: prop.description, dist: prop.distribution)
        }
        return false

    case .incrementConfig:
        guard case .config = model.screen else { return false }
        guard model.configInputState == nil else { return false }
        switch model.configCursor {
        case 0:
            model.config.iterations = min(100_000, model.config.iterations + configStep(model.config.iterations))
            model.config.save()
        case 1:
            if model.config.seed != nil {
                model.config.seed = (model.config.seed! &+ 1)
                model.config.save()
            }
        default: break
        }
        return false

    case .decrementConfig:
        guard case .config = model.screen else { return false }
        guard model.configInputState == nil else { return false }
        switch model.configCursor {
        case 0:
            model.config.iterations = max(1, model.config.iterations - configStep(model.config.iterations))
            model.config.save()
        case 1:
            if let s = model.config.seed {
                model.config.seed = s == 0 ? nil : s - 1
                model.config.save()
            }
        default: break
        }
        return false

    case let .runEvent(event):
        if var rm = model.runModel {
            update(model: &rm, action: .runEvent(event))
            model.runModel = rm
        }
        return false

    case .runCompleted:
        // Store results but stay on run screen so user can see them.
        if let rm = model.runModel { storeResults(from: rm, into: &model) }
        return false

    case .runCancelled:
        if let rm = model.runModel { storeResults(from: rm, into: &model) }
        model.runModel = nil
        model.screen = .home
        return false

    case .openExport:
        guard case .home = model.screen else { return false }
        let candidates = model.inferredProperties.compactMap { prop -> ExportCandidate? in
            guard let summary = model.inferredResults[prop.description],
                  case .passed = summary.outcome else { return nil }
            return ExportCandidate(property: prop, summary: summary)
        }
        guard !candidates.isEmpty else { return false }
        let rootURL = model.packageRoot ?? URL(fileURLWithPath: ".")
        let path    = rootURL.appendingPathComponent("Tests/SwiftQCGeneratedTests.swift").path
        model.screen = .export(candidates: candidates, cursor: 0,
                               framework: .swiftTesting, outputPath: path)
        return false

    case .exportToggleCandidate:
        if case let .export(candidates, cursor, framework, path) = model.screen,
           candidates.indices.contains(cursor) {
            var updated = candidates
            updated[cursor].included.toggle()
            model.screen = .export(candidates: updated, cursor: cursor,
                                   framework: framework, outputPath: path)
        }
        return false

    case .exportToggleFramework:
        if case let .export(candidates, cursor, framework, path) = model.screen {
            var fw = framework
            fw.toggle()
            model.screen = .export(candidates: candidates, cursor: cursor,
                                   framework: fw, outputPath: path)
        }
        return false

    case .exportConfirm:
        return false   // handled in the Elm loop (needs file I/O)

    case .openHistory:
        return false   // handled in the Elm loop (needs DB)

    case .scanStarted:
        model.scanState = .scanning
        return false

    case let .scanCompleted(root, scan, inferred):
        model.packageRoot = root
        model.scanState = .done(scan, inferred)
        model.homeSelection = min(model.homeSelection, max(0, model.totalHomeItems - 1))
        return false

    case let .scanFailed(reason):
        model.scanState = .failed(reason)
        return false

    case .keyEvent:
        return false

    case let .configCharInput(ch):
        guard case .config = model.screen, model.configInputState != nil else { return false }
        if ch.isNumber {
            model.configInputState?.buffer.append(ch)
        }
        return false

    case .configInputBackspace:
        guard case .config = model.screen, model.configInputState != nil else { return false }
        if !(model.configInputState?.buffer.isEmpty ?? true) {
            model.configInputState?.buffer.removeLast()
        }
        return false

    case .configConfirmInput:
        guard case .config = model.screen, let state = model.configInputState else { return false }
        switch state.field {
        case 0:
            if let val = Int(state.buffer), val >= 1 {
                model.config.iterations = min(100_000, val)
            }
        case 1:
            if state.buffer.isEmpty {
                model.config.lastFixedSeed = model.config.seed ?? model.config.lastFixedSeed
                model.config.seed = nil
            } else if let val = UInt64(state.buffer) {
                model.config.seed = val
                model.config.lastFixedSeed = val
            }
        default: break
        }
        model.config.save()
        model.configInputState = nil
        return false

    case .configCancelInput:
        model.configInputState = nil
        return false
    }
}

// MARK: - Helpers

private func configStep(_ n: Int) -> Int {
    switch n {
    case ..<10:    return 1
    case ..<100:   return 10
    case ..<1_000: return 100
    default:       return 1_000
    }
}

private func storeResults(from rm: TUIModel, into model: inout WorkspaceModel) {
    for prop in rm.properties {
        let summary: PropertyRunSummary
        switch prop.status {
        case let .succeeded(iterations, edges, guards, _):
            summary = PropertyRunSummary(
                propertyName: prop.description,
                outcome: .passed(iterations: iterations, elapsed: prop.elapsed ?? 0, seed: prop.seed),
                distribution: prop.distribution, edgesCovered: edges, totalGuards: guards)
        case let .falsified(input, error, shrinks, seed):
            summary = PropertyRunSummary(
                propertyName: prop.description,
                outcome: .failed(minimal: input, error: error, shrinks: shrinks, seed: seed),
                distribution: prop.distribution, edgesCovered: 0, totalGuards: 0)
        default:
            summary = PropertyRunSummary(
                propertyName: prop.description, outcome: .cancelled,
                distribution: prop.distribution, edgesCovered: 0, totalGuards: 0)
        }

        // Authored property: store by index.
        if let idx = model.propertyNames.firstIndex(of: prop.description),
           model.results.indices.contains(idx) {
            model.results[idx] = summary
        } else {
            // Inferred property: store by description key.
            model.inferredResults[prop.description] = summary
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
