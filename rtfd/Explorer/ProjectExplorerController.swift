import Foundation
import Observation
import RTFDCore

/// Manages the active project's filtered Explorer tree, folder expansion state,
/// session-pinned empty folders, live `FSEvents` watching, and Explorer file/folder CRUD.
@MainActor
@Observable
final class ProjectExplorerController {
    let formatRegistry: DocumentFormatRegistry
    private let treeBuilder: FilteredTreeBuilder
    private let fileWatcher: ProjectFileWatcher

    var activeProjectTree: [ExplorerNode] = []
    var isLoadingTree = false

    /// Per-project expanded subfolder relative paths (persisted across launches via `WorkspaceSnapshot`).
    var expandedFolders: [UUID: Set<String>] = [:]
    /// Newly created empty folders pinned visible for the current session only.
    var sessionPinnedEmptyFolders: [UUID: Set<String>] = [:]

    private var treeScanTask: Task<Void, Never>?
    private var treeRefreshDebounceTask: Task<Void, Never>?

    init(formatRegistry: DocumentFormatRegistry = .v1Default) {
        self.formatRegistry = formatRegistry
        self.treeBuilder = FilteredTreeBuilder(formatRegistry: formatRegistry)
        self.fileWatcher = ProjectFileWatcher()
    }

    // MARK: - Tree Scanning & File Watching

    func refreshTree(
        for projectID: UUID?,
        rootURL: URL?,
        isStillActive: @escaping @MainActor () -> Bool,
        onExpandedFoldersPruned: @escaping @MainActor () -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) {
        treeScanTask?.cancel()

        guard let projectID, let rootURL else {
            activeProjectTree = []
            isLoadingTree = false
            return
        }

        let pinned = sessionPinnedEmptyFolders[projectID] ?? []
        let builder = treeBuilder
        isLoadingTree = true

        treeScanTask = Task { [weak self] in
            do {
                let nodes = try await builder.buildTreeAsync(rootURL: rootURL, pinnedEmptyFolders: pinned)
                guard !Task.isCancelled, let self, isStillActive() else { return }
                self.activeProjectTree = nodes
                self.isLoadingTree = false
                self.cleanupFulfilledPinnedFolders(for: projectID, nodes: nodes, rootURL: rootURL)
                if self.pruneExpandedFolders(for: projectID, against: nodes) {
                    onExpandedFoldersPruned()
                }
            } catch {
                guard !Task.isCancelled, let self, isStillActive() else { return }
                self.activeProjectTree = []
                self.isLoadingTree = false
                onError("Failed to scan project folder: \(error.localizedDescription)")
            }
        }
    }

    func updateFileWatcher(
        rootURL: URL?,
        onEvents: @escaping @MainActor @Sendable (ProjectFileEventBatch) -> Void
    ) {
        guard let rootURL else {
            fileWatcher.stop()
            return
        }
        fileWatcher.watch(rootURL: rootURL, onEvents: onEvents)
    }

    func scheduleDebouncedTreeRefresh(action: @escaping @MainActor () -> Void) {
        treeRefreshDebounceTask?.cancel()
        treeRefreshDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    func clearState(for projectID: UUID) {
        expandedFolders.removeValue(forKey: projectID)
        sessionPinnedEmptyFolders.removeValue(forKey: projectID)
    }

    // MARK: - Folder Expansion & Persistence

    func restoreExpandedFolders(from persisted: [UUID: [String]]) {
        var restored: [UUID: Set<String>] = [:]
        for (projectID, paths) in persisted where !paths.isEmpty {
            restored[projectID] = Set(paths)
        }
        expandedFolders = restored
    }

    /// Returns a clean, sorted dictionary suitable for `workspace.json`, omitting removed projects,
    /// empty sets, and ephemeral session-pinned empty folders.
    func persistedExpandedFolders(forProjectIDs validIDs: Set<UUID>) -> [UUID: [String]] {
        var result: [UUID: [String]] = [:]
        for (projectID, paths) in expandedFolders where validIDs.contains(projectID) {
            let pinnedEmpty = sessionPinnedEmptyFolders[projectID] ?? []
            let persistable = paths.subtracting(pinnedEmpty)
            if !persistable.isEmpty {
                result[projectID] = persistable.sorted()
            }
        }
        return result
    }

    func isFolderExpanded(_ relativePath: String, in projectID: UUID) -> Bool {
        expandedFolders[projectID]?.contains(relativePath) ?? false
    }

    func toggleFolderExpanded(_ relativePath: String, in projectID: UUID) {
        var set = expandedFolders[projectID] ?? []
        if set.contains(relativePath) {
            set.remove(relativePath)
        } else {
            set.insert(relativePath)
        }
        if set.isEmpty {
            expandedFolders.removeValue(forKey: projectID)
        } else {
            expandedFolders[projectID] = set
        }
    }

    /// Prunes expanded folder entries that no longer appear in the project's filtered tree.
    /// Returns `true` if any stale entries were removed.
    @discardableResult
    private func pruneExpandedFolders(for projectID: UUID, against nodes: [ExplorerNode]) -> Bool {
        guard let existing = expandedFolders[projectID], !existing.isEmpty else { return false }
        let pruned = ExplorerNode.prunedExpandedPaths(existing, in: nodes)
        guard pruned != existing else { return false }
        if pruned.isEmpty {
            expandedFolders.removeValue(forKey: projectID)
        } else {
            expandedFolders[projectID] = pruned
        }
        return true
    }

    func expandAncestors(of relativePath: String, in projectID: UUID) {
        let ancestors = RelativePathUtilities.ancestorPaths(of: relativePath)
        guard !ancestors.isEmpty else { return }
        var set = expandedFolders[projectID] ?? []
        for ancestor in ancestors {
            set.insert(ancestor)
        }
        expandedFolders[projectID] = set
    }

    // MARK: - CRUD Operations

    func createFile(
        named rawName: String,
        formatID: String?,
        inParentRelativePath parentRelativePath: String,
        projectID: UUID,
        rootURL: URL
    ) -> Result<(relativePath: String, standardizedPath: String), ExplorerCRUDError> {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RelativePathUtilities.isValidEntryName(trimmed) else {
            return .failure(.message("Enter a valid file name without path separators."))
        }

        let chosenFormat = formatID.flatMap { formatRegistry.format(forID: $0) }
            ?? formatRegistry.creatableFormats.first
        let fileName = ensureExtension(for: trimmed, preferredFormat: chosenFormat)
        let relativePath = parentRelativePath.isEmpty ? fileName : "\(parentRelativePath)/\(fileName)"
        let targetURL = rootURL.appendingPathComponent(relativePath)

        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            return .failure(.message("A file or folder named \"\(fileName)\" already exists here."))
        }

        do {
            try "".write(to: targetURL, atomically: true, encoding: .utf8)
            expandAncestors(of: relativePath, in: projectID)
            return .success((relativePath, targetURL.standardizedFileURL.path))
        } catch {
            return .failure(.message("Could not create file: \(error.localizedDescription)"))
        }
    }

    func createFolder(
        named rawName: String,
        inParentRelativePath parentRelativePath: String,
        projectID: UUID,
        rootURL: URL
    ) -> Result<String, ExplorerCRUDError> {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RelativePathUtilities.isValidEntryName(trimmed) else {
            return .failure(.message("Enter a valid folder name without path separators."))
        }

        let relativePath = parentRelativePath.isEmpty ? trimmed : "\(parentRelativePath)/\(trimmed)"
        let targetURL = rootURL.appendingPathComponent(relativePath, isDirectory: true)

        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            return .failure(.message("A file or folder named \"\(trimmed)\" already exists here."))
        }

        do {
            try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: false)
            var pinned = sessionPinnedEmptyFolders[projectID] ?? []
            pinned.insert(relativePath)
            for ancestor in RelativePathUtilities.ancestorPaths(of: relativePath) {
                pinned.insert(ancestor)
            }
            sessionPinnedEmptyFolders[projectID] = pinned

            expandAncestors(of: relativePath, in: projectID)
            var expanded = expandedFolders[projectID] ?? []
            expanded.insert(relativePath)
            expandedFolders[projectID] = expanded
            return .success(relativePath)
        } catch {
            return .failure(.message("Could not create folder: \(error.localizedDescription)"))
        }
    }

    func renameNode(
        _ node: ExplorerNode,
        to rawNewName: String,
        projectID: UUID,
        rootURL: URL
    ) -> Result<String?, ExplorerCRUDError> {
        let trimmed = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RelativePathUtilities.isValidEntryName(trimmed) else {
            return .failure(.message("Enter a valid name without path separators."))
        }

        let finalName = node.isDirectory ? trimmed : ensureExtension(for: trimmed, preferredFormat: formatRegistry.format(for: URL(fileURLWithPath: node.name)))
        let parentPath = RelativePathUtilities.parentDirectory(of: node.relativePath)
        let newRelativePath = parentPath.isEmpty ? finalName : "\(parentPath)/\(finalName)"
        guard newRelativePath != node.relativePath else { return .success(nil) }

        let oldURL = rootURL.appendingPathComponent(node.relativePath)
        let newURL = rootURL.appendingPathComponent(newRelativePath)

        guard !FileManager.default.fileExists(atPath: newURL.path) else {
            return .failure(.message("A file or folder named \"\(finalName)\" already exists here."))
        }

        do {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
            if node.isDirectory {
                rebasePathSet(&sessionPinnedEmptyFolders[projectID], oldPrefix: node.relativePath, newPrefix: newRelativePath)
                rebasePathSet(&expandedFolders[projectID], oldPrefix: node.relativePath, newPrefix: newRelativePath)
            }
            return .success(newRelativePath)
        } catch {
            return .failure(.message("Could not rename \"\(node.name)\": \(error.localizedDescription)"))
        }
    }

    func trashNode(
        _ node: ExplorerNode,
        projectID: UUID,
        rootURL: URL
    ) -> Result<Void, ExplorerCRUDError> {
        let targetURL = rootURL.appendingPathComponent(node.relativePath)
        do {
            try FileManager.default.trashItem(at: targetURL, resultingItemURL: nil)
            if node.isDirectory {
                prunePathSet(&sessionPinnedEmptyFolders[projectID], matching: node.relativePath)
                prunePathSet(&expandedFolders[projectID], matching: node.relativePath)
            }
            return .success(())
        } catch {
            return .failure(.message("Could not move \"\(node.name)\" to Trash: \(error.localizedDescription)"))
        }
    }

    // MARK: - Helpers

    private func ensureExtension(for name: String, preferredFormat: (any DocumentFormat)?) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        if let preferredFormat {
            if preferredFormat.fileExtensions.contains(ext) {
                return name
            }
            if !preferredFormat.defaultExtension.isEmpty {
                return "\(name).\(preferredFormat.defaultExtension)"
            }
        }
        return formatRegistry.isSupported(extension: ext) ? name : "\(name).md"
    }

    private func rebasePathSet(_ set: inout Set<String>?, oldPrefix: String, newPrefix: String) {
        guard let existing = set else { return }
        set = Set(existing.map {
            RelativePathUtilities.rebase($0, oldPrefix: oldPrefix, newPrefix: newPrefix, isDirectory: true)
        })
    }

    private func prunePathSet(_ set: inout Set<String>?, matching prefix: String) {
        guard let existing = set else { return }
        set = existing.filter {
            !RelativePathUtilities.matchesOrIsDescendant($0, of: prefix, isDirectory: true)
        }
    }

    private func cleanupFulfilledPinnedFolders(
        for projectID: UUID,
        nodes: [ExplorerNode],
        rootURL: URL
    ) {
        guard var pinned = sessionPinnedEmptyFolders[projectID], !pinned.isEmpty else { return }
        let fm = FileManager.default

        func findNode(path: String, in list: [ExplorerNode]) -> ExplorerNode? {
            for node in list {
                if node.relativePath == path { return node }
                if node.isDirectory, let found = findNode(path: path, in: node.children) {
                    return found
                }
            }
            return nil
        }

        for path in Array(pinned) {
            let fullURL = rootURL.appendingPathComponent(path)
            if !fm.fileExists(atPath: fullURL.path) {
                pinned.remove(path)
            } else if let node = findNode(path: path, in: nodes), !node.children.isEmpty {
                pinned.remove(path)
            }
        }
        sessionPinnedEmptyFolders[projectID] = pinned
    }
}

enum ExplorerCRUDError: Error {
    case message(String)

    var text: String {
        switch self {
        case .message(let msg): msg
        }
    }
}
