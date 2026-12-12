import Foundation

/// A node in a project's filtered documentation tree.
public struct ExplorerNode: Identifiable, Hashable, Sendable {
    public var id: String { relativePath }
    public let name: String
    public let relativePath: String
    public let isDirectory: Bool
    public let children: [ExplorerNode]

    public init(
        name: String,
        relativePath: String,
        isDirectory: Bool,
        children: [ExplorerNode] = []
    ) {
        self.name = name
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.children = children
    }
}

/// Builds a filtered folder tree for a project root containing only supported document files
/// and folders that contain them (plus any session-pinned empty folders).
public struct FilteredTreeBuilder: Sendable {
    public static let defaultExcludedDirectoryNames: Set<String> = [
        "node_modules",
        "build",
        "DerivedData",
        "venv",
        "target",
        "dist",
        "Pods",
        "Carthage",
        "__pycache__"
    ]

    public let formatRegistry: DocumentFormatRegistry
    public let excludedDirectoryNames: Set<String>

    public init(
        formatRegistry: DocumentFormatRegistry = .v1Default,
        excludedDirectoryNames: Set<String> = FilteredTreeBuilder.defaultExcludedDirectoryNames
    ) {
        self.formatRegistry = formatRegistry
        self.excludedDirectoryNames = excludedDirectoryNames
    }

    /// Scans `rootURL` synchronously (call from a background task for UI responsiveness).
    public func buildTree(
        rootURL: URL,
        pinnedEmptyFolders: Set<String> = []
    ) throws -> [ExplorerNode] {
        let normalizedPinned = Set(pinnedEmptyFolders.map { GitIgnoreMatcher.normalizeRelativePath($0) })
        let rootMatcher = loadGitIgnore(in: rootURL, baseRelativeDir: "", parent: GitIgnoreMatcher())
        return try scanDirectory(
            directoryURL: rootURL,
            relativeDir: "",
            matcher: rootMatcher,
            pinnedEmptyFolders: normalizedPinned
        )
    }

    /// Async wrapper executing tree traversal off the caller's actor.
    public func buildTreeAsync(
        rootURL: URL,
        pinnedEmptyFolders: Set<String> = []
    ) async throws -> [ExplorerNode] {
        let builder = self
        return try await Task.detached(priority: .userInitiated) {
            try builder.buildTree(rootURL: rootURL, pinnedEmptyFolders: pinnedEmptyFolders)
        }.value
    }

    private func scanDirectory(
        directoryURL: URL,
        relativeDir: String,
        matcher: GitIgnoreMatcher,
        pinnedEmptyFolders: Set<String>
    ) throws -> [ExplorerNode] {
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey]
        let entries: [URL]
        do {
            entries = try fm.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: []
            )
        } catch {
            // Propagate errors reading the project root itself, but skip unreadable nested folders
            if relativeDir.isEmpty {
                throw error
            }
            return []
        }

        var directories: [ExplorerNode] = []
        var files: [ExplorerNode] = []

        for entryURL in entries {
            let name = entryURL.lastPathComponent
            // Always skip hidden files/folders (including .git, .build, .venv, .DS_Store)
            if name.hasPrefix(".") { continue }

            let values = try? entryURL.resourceValues(forKeys: resourceKeys)
            // Avoid infinite symlink loops
            if values?.isSymbolicLink == true { continue }

            let isDirectory = values?.isDirectory == true
            let relativePath = relativeDir.isEmpty ? name : "\(relativeDir)/\(name)"

            if isDirectory {
                if excludedDirectoryNames.contains(name) { continue }
                if matcher.isIgnored(relativePath: relativePath, isDirectory: true) { continue }

                let childMatcher = loadGitIgnore(in: entryURL, baseRelativeDir: relativePath, parent: matcher)
                let children = try scanDirectory(
                    directoryURL: entryURL,
                    relativeDir: relativePath,
                    matcher: childMatcher,
                    pinnedEmptyFolders: pinnedEmptyFolders
                )

                if !children.isEmpty || pinnedEmptyFolders.contains(relativePath) {
                    directories.append(
                        ExplorerNode(
                            name: name,
                            relativePath: relativePath,
                            isDirectory: true,
                            children: children
                        )
                    )
                }
            } else {
                guard formatRegistry.isSupported(entryURL) else { continue }
                if matcher.isIgnored(relativePath: relativePath, isDirectory: false) { continue }

                files.append(
                    ExplorerNode(
                        name: name,
                        relativePath: relativePath,
                        isDirectory: false
                    )
                )
            }
        }

        directories.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        return directories + files
    }

    private func loadGitIgnore(
        in directoryURL: URL,
        baseRelativeDir: String,
        parent: GitIgnoreMatcher
    ) -> GitIgnoreMatcher {
        let gitignoreURL = directoryURL.appendingPathComponent(".gitignore")
        guard let contents = try? String(contentsOf: gitignoreURL, encoding: .utf8) else {
            return parent
        }
        return parent.appending(contents: contents, baseRelativeDir: baseRelativeDir)
    }
}
