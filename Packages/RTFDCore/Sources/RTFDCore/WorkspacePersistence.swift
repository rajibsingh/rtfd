import Foundation

/// Serializable snapshot of the full application workspace state.
public struct WorkspaceSnapshot: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var projects: [ProjectRecord]
    public var activeProjectID: UUID?
    public var sessions: [UUID: TabSession]
    /// Per-project expanded Explorer directory relative paths (sorted, deduplicated, omitted when empty).
    public var expandedFolders: [UUID: [String]]

    private enum CodingKeys: String, CodingKey {
        case version
        case projects
        case activeProjectID
        case sessions
        case expandedFolders
    }

    public init(
        version: Int = WorkspaceSnapshot.currentVersion,
        projects: [ProjectRecord] = [],
        activeProjectID: UUID? = nil,
        sessions: [UUID: TabSession] = [:],
        expandedFolders: [UUID: [String]] = [:]
    ) {
        self.version = version
        self.projects = projects
        self.activeProjectID = activeProjectID
        self.sessions = sessions
        self.expandedFolders = Self.sanitizedExpandedFolders(
            expandedFolders,
            validProjectIDs: Set(projects.map(\.id))
        )
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decode(Int.self, forKey: .version)
        self.projects = try container.decode([ProjectRecord].self, forKey: .projects)
        self.activeProjectID = try container.decodeIfPresent(UUID.self, forKey: .activeProjectID)
        self.sessions = try container.decode([UUID: TabSession].self, forKey: .sessions)
        let rawExpanded = try container.decodeIfPresent([UUID: [String]].self, forKey: .expandedFolders) ?? [:]
        self.expandedFolders = Self.sanitizedExpandedFolders(
            rawExpanded,
            validProjectIDs: Set(self.projects.map(\.id))
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(projects, forKey: .projects)
        try container.encodeIfPresent(activeProjectID, forKey: .activeProjectID)
        try container.encode(sessions, forKey: .sessions)

        let cleanExpanded = Self.sanitizedExpandedFolders(
            expandedFolders,
            validProjectIDs: Set(projects.map(\.id))
        )
        if !cleanExpanded.isEmpty {
            try container.encode(cleanExpanded, forKey: .expandedFolders)
        }
    }

    /// Removes orphaned project entries, empty paths, duplicates, and empty lists so `workspace.json` stays uncluttered.
    public static func sanitizedExpandedFolders(
        _ raw: [UUID: [String]],
        validProjectIDs: Set<UUID>
    ) -> [UUID: [String]] {
        var result: [UUID: [String]] = [:]
        for (projectID, paths) in raw where validProjectIDs.contains(projectID) {
            let uniqueSorted = Set(paths.filter { !$0.isEmpty }).sorted()
            if !uniqueSorted.isEmpty {
                result[projectID] = uniqueSorted
            }
        }
        return result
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
