import Foundation

/// Serializable snapshot of the full application workspace state.
public struct WorkspaceSnapshot: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var projects: [ProjectRecord]
    public var activeProjectID: UUID?
    public var sessions: [UUID: TabSession]

    public init(
        version: Int = WorkspaceSnapshot.currentVersion,
        projects: [ProjectRecord] = [],
        activeProjectID: UUID? = nil,
        sessions: [UUID: TabSession] = [:]
    ) {
        self.version = version
        self.projects = projects
        self.activeProjectID = activeProjectID
        self.sessions = sessions
    }
}

/// Atomic JSON persistence for `WorkspaceSnapshot`.
public struct WorkspacePersistence: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() throws -> WorkspaceSnapshot {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return WorkspaceSnapshot()
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        return try decoder.decode(WorkspaceSnapshot.self, from: data)
    }

    public func save(_ snapshot: WorkspaceSnapshot) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: [.atomic])
    }
}
