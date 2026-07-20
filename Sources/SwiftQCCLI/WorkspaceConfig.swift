import Foundation

struct WorkspaceConfig: Codable, Sendable {
    var iterations: Int = 100
    var seed: UInt64? = nil           // nil = random
    var lastFixedSeed: UInt64 = 42    // remembered for toggle
    var coverageEnabled: Bool = true

    static let `default` = WorkspaceConfig()

    private static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".swiftqc/config.json")
    }

    static func load() -> WorkspaceConfig {
        guard let data = try? Data(contentsOf: configURL),
              let cfg  = try? JSONDecoder().decode(WorkspaceConfig.self, from: data)
        else { return .default }
        return cfg
    }

    @discardableResult
    func save() -> Bool {
        let url = Self.configURL
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: nil)
            let data = try JSONEncoder().encode(self)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
