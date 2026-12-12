import AppKit
import Observation
import RTFDCore

/// Central observable workspace state managing persisted projects, security-scoped access,
/// filtered Explorer trees, Explorer CRUD operations, and per-project tab sessions.
@MainActor
@Observable
final class WorkspaceStore {
    let formatRegistry: DocumentFormatRegistry
    private let persistence: WorkspacePersistence
    private let bookmarkManager: BookmarkManager
    private let treeBuilder: FilteredTreeBuilder

    var projects: [ProjectRecord] = []
    var activeProjectID: UUID?
    var sessions: [UUID: TabSession] = [:]

    var resolvedProjectURLs: [UUID: URL] = [:]
    var projectErrors: [UUID: String] = [:]

    var activeProjectTree: [ExplorerNode] = []
    var isLoadingTree = false

    /// Per-project expanded subfolder relative paths (in-memory for current session).
    var expandedFolders: [UUID: Set<String>] = [:]
    /// Newly created empty folders pinned visible for the current session only.
    var sessionPinnedEmptyFolders: [UUID: Set<String>] = [:]

    var userErrorMessage: String?

    private var treeScanTask: Task<Void, Never>?

    init(
        formatRegistry: DocumentFormatRegistry = .v1Default,
        persistenceURL: URL? = nil
    ) {
        self.formatRegistry = formatRegistry
        self.persistence = WorkspacePersistence(fileURL: persistenceURL ?? Self.defaultPersistenceURL())
        self.bookmarkManager = BookmarkManager()
        self.treeBuilder = FilteredTreeBuilder(formatRegistry: formatRegistry)

        loadPersistedWorkspace()
    }

    static func defaultPersistenceURL() -> URL {
        let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return baseDir
            .appendingPathComponent("rtfd", isDirectory: true)
            .appendingPathComponent("workspace.json", isDirectory: false)
    }

    // MARK: - Computed Workspace Views

    var sortedProjects: [ProjectRecord] {
        projects.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    var activeProject: ProjectRecord? {
        guard let activeProjectID else { return nil }
        return projects.first { $0.id == activeProjectID }
    }

    var activeProjectURL: URL? {
        guard let activeProjectID else { return nil }
        return resolvedProjectURLs[activeProjectID]
    }

    var activeProjectError: String? {
        guard let activeProjectID else { return nil }
        return projectErrors[activeProjectID]
    }

    var activeSession: TabSession? {
        guard let activeProjectID else { return nil }
        return sessions[activeProjectID]
    }

    var activeTab: DocumentTab? {
        activeSession?.activeTab
    }

    var activeViewMode: DocumentViewMode {
        get { activeTab?.viewMode ?? .formatted }
        set {
            guard let activeProjectID,
                  var session = sessions[activeProjectID],
                  let activeTabID = session.activeTabID,
                  let index = session.openTabs.firstIndex(where: { $0.id == activeTabID })
            else { return }

            session.openTabs[index].viewMode = newValue
            sessions[activeProjectID] = session
            persistWorkspace()
        }
    }

    var canToggleSourceView: Bool {
        activeTab != nil
    }

    // MARK: - Persistence & Restoration

    private func loadPersistedWorkspace() {
        do {
            let snapshot = try persistence.load()
            projects = snapshot.projects
            sessions = snapshot.sessions

            var didRefreshAnyBookmark = false
            for index in projects.indices {
                let project = projects[index]
                switch bookmarkManager.activate(
                    projectID: project.id,
                    bookmarkData: project.bookmarkData,
                    fallbackPath: project.lastKnownPath
                ) {
                case .success(let resolved):
                    resolvedProjectURLs[project.id] = resolved.url
                    projectErrors.removeValue(forKey: project.id)
                    if let refreshed = resolved.refreshedBookmarkData {
                        projects[index].bookmarkData = refreshed
                        didRefreshAnyBookmark = true
                    }
                    let standardizedPath = resolved.url.standardizedFileURL.path
                    if projects[index].lastKnownPath != standardizedPath {
                        projects[index].lastKnownPath = standardizedPath
                        didRefreshAnyBookmark = true
                    }
                    pruneMissingTabs(for: project.id, rootURL: resolved.url)

                case .failure(let error):
                    projectErrors[project.id] = error.localizedDescription
                }
            }

            if let savedActive = snapshot.activeProjectID,
               projects.contains(where: { $0.id == savedActive })
            {
                activeProjectID = savedActive
            } else {
                activeProjectID = sortedProjects.first?.id
            }

            if didRefreshAnyBookmark {
                persistWorkspace()
            }

            refreshActiveProjectTree()
        } catch {
            userErrorMessage = "Failed to load saved workspace: \(error.localizedDescription)"
        }
    }

    private func pruneMissingTabs(for projectID: UUID, rootURL: URL) {
        guard var session = sessions[projectID] else { return }
        let fm = FileManager.default
        let missingIDs = session.openTabs.compactMap { tab -> UUID? in
            let url = rootURL.appendingPathComponent(tab.relativePath)
            return fm.fileExists(atPath: url.path) ? nil : tab.id
        }
        for id in missingIDs {
            session.closeTab(id: id)
        }
        sessions[projectID] = session
    }

    func persistWorkspace() {
        let snapshot = WorkspaceSnapshot(
            projects: projects,
            activeProjectID: activeProjectID,
            sessions: sessions
        )
        do {
            try persistence.save(snapshot)
        } catch {
            userErrorMessage = "Failed to save workspace state: \(error.localizedDescription)"
        }
    }

    // MARK: - Project Management

    func presentAddProjectPanel() {
        let panel = NSOpenPanel()
        panel.title = "Add Project Folder"
        panel.prompt = "Add Project"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        addProject(url: url)
    }

    func addProject(url: URL) {
        let standardizedURL = url.standardizedFileURL
        let standardizedPath = standardizedURL.path

        if let existing = projects.first(where: { $0.lastKnownPath == standardizedPath }) {
            selectProject(id: existing.id)
            return
        }

        let bookmarkData: Data?
        do {
            bookmarkData = try bookmarkManager.createBookmark(for: standardizedURL)
        } catch {
            bookmarkData = nil
            userErrorMessage = "Added project, but could not persist sandbox bookmark: \(error.localizedDescription)"
        }

        let record = ProjectRecord(
            displayName: standardizedURL.lastPathComponent,
            bookmarkData: bookmarkData,
            lastKnownPath: standardizedPath
        )

        bookmarkManager.registerActiveURL(standardizedURL, for: record.id, isSecurityScoped: true)
        resolvedProjectURLs[record.id] = standardizedURL
        projectErrors.removeValue(forKey: record.id)

        projects.append(record)
        sessions[record.id] = TabSession()
        activeProjectID = record.id

        persistWorkspace()
        refreshActiveProjectTree()
    }

    func relinkProject(id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }

        let panel = NSOpenPanel()
        panel.title = "Relink Project Folder: \(projects[index].displayName)"
        panel.prompt = "Relink Project"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let standardizedURL = url.standardizedFileURL

        do {
            let bookmark = try bookmarkManager.createBookmark(for: standardizedURL)
            projects[index].bookmarkData = bookmark
            projects[index].displayName = standardizedURL.lastPathComponent
            projects[index].lastKnownPath = standardizedURL.path

            bookmarkManager.registerActiveURL(standardizedURL, for: id, isSecurityScoped: true)
            resolvedProjectURLs[id] = standardizedURL
            projectErrors.removeValue(forKey: id)

            pruneMissingTabs(for: id, rootURL: standardizedURL)
            persistWorkspace()
            if activeProjectID == id {
                refreshActiveProjectTree()
            }
        } catch {
            userErrorMessage = "Could not relink project folder: \(error.localizedDescription)"
        }
    }

    func selectProject(id: UUID) {
        guard projects.contains(where: { $0.id == id }) else { return }
        if activeProjectID == id {
            return
        }
        activeProjectID = id
        if sessions[id] == nil {
            sessions[id] = TabSession()
        }
        persistWorkspace()
        refreshActiveProjectTree()
    }

    func removeProject(id: UUID) {
        bookmarkManager.stopAccessing(projectID: id)
        projects.removeAll { $0.id == id }
        sessions.removeValue(forKey: id)
        resolvedProjectURLs.removeValue(forKey: id)
        projectErrors.removeValue(forKey: id)
        expandedFolders.removeValue(forKey: id)
        sessionPinnedEmptyFolders.removeValue(forKey: id)

        if activeProjectID == id {
            activeProjectID = sortedProjects.first?.id
        }

        persistWorkspace()
        refreshActiveProjectTree()
    }

    // MARK: - Tree Scanning & Expansion

    func refreshActiveProjectTree() {
        treeScanTask?.cancel()

        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID]
        else {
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
                guard !Task.isCancelled, let self, self.activeProjectID == projectID else { return }
                self.activeProjectTree = nodes
                self.isLoadingTree = false
                self.cleanupFulfilledPinnedFolders(for: projectID, nodes: nodes, rootURL: rootURL)
            } catch {
                guard !Task.isCancelled, let self, self.activeProjectID == projectID else { return }
                self.activeProjectTree = []
                self.isLoadingTree = false
                self.projectErrors[projectID] = "Failed to scan project folder: \(error.localizedDescription)"
            }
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
        expandedFolders[projectID] = set
    }

    private func expandAncestors(of relativePath: String, in projectID: UUID) {
        var set = expandedFolders[projectID] ?? []
        let components = relativePath.split(separator: "/").map(String.init)
        guard components.count > 1 else { return }
        var current = ""
        for component in components.dropLast() {
            current = current.isEmpty ? component : "\(current)/\(component)"
            set.insert(current)
        }
        expandedFolders[projectID] = set
    }

    // MARK: - Tab Actions

    func openFile(
        relativePath: String,
        defaultViewMode: DocumentViewMode = .formatted
    ) {
        guard let activeProjectID else { return }
        var session = sessions[activeProjectID] ?? TabSession()
        session.openOrFocus(relativePath: relativePath, defaultViewMode: defaultViewMode)
        sessions[activeProjectID] = session
        persistWorkspace()
    }

    func selectTab(id: UUID) {
        guard let activeProjectID,
              var session = sessions[activeProjectID],
              session.openTabs.contains(where: { $0.id == id })
        else { return }
        session.activeTabID = id
        sessions[activeProjectID] = session
        persistWorkspace()
    }

    func closeTab(id: UUID) {
        guard let activeProjectID,
              var session = sessions[activeProjectID]
        else { return }
        session.closeTab(id: id)
        sessions[activeProjectID] = session
        persistWorkspace()
    }

    func toggleSourceView() {
        guard let activeProjectID,
              var session = sessions[activeProjectID]
        else { return }
        session.toggleActiveTabViewMode()
        sessions[activeProjectID] = session
        persistWorkspace()
    }

    // MARK: - Explorer File & Folder CRUD

    func createMarkdownFile(named rawName: String, inParentRelativePath parentRelativePath: String) {
        guard let activeProjectID, let rootURL = resolvedProjectURLs[activeProjectID] else { return }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEntryName(trimmed) else {
            userErrorMessage = "Enter a valid file name without path separators."
            return
        }

        let fileName: String
        let ext = (trimmed as NSString).pathExtension
        if formatRegistry.isSupported(extension: ext) {
            fileName = trimmed
        } else {
            fileName = "\(trimmed).md"
        }

        let relativePath = parentRelativePath.isEmpty ? fileName : "\(parentRelativePath)/\(fileName)"
        let targetURL = rootURL.appendingPathComponent(relativePath)

        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            userErrorMessage = "A file or folder named \"\(fileName)\" already exists here."
            return
        }

        do {
            try "".write(to: targetURL, atomically: true, encoding: .utf8)
            expandAncestors(of: relativePath, in: activeProjectID)
            openFile(relativePath: relativePath, defaultViewMode: .rawText)
            refreshActiveProjectTree()
        } catch {
            userErrorMessage = "Could not create file: \(error.localizedDescription)"
        }
    }

    func createFolder(named rawName: String, inParentRelativePath parentRelativePath: String) {
        guard let activeProjectID, let rootURL = resolvedProjectURLs[activeProjectID] else { return }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEntryName(trimmed) else {
            userErrorMessage = "Enter a valid folder name without path separators."
            return
        }

        let relativePath = parentRelativePath.isEmpty ? trimmed : "\(parentRelativePath)/\(trimmed)"
        let targetURL = rootURL.appendingPathComponent(relativePath, isDirectory: true)

        guard !FileManager.default.fileExists(atPath: targetURL.path) else {
            userErrorMessage = "A file or folder named \"\(trimmed)\" already exists here."
            return
        }

        do {
            try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: false)
            var pinned = sessionPinnedEmptyFolders[activeProjectID] ?? []
            pinned.insert(relativePath)
            // Pin any empty ancestor folders as well so the path stays reachable
            let parts = relativePath.split(separator: "/").map(String.init)
            var ancestor = ""
            for part in parts.dropLast() {
                ancestor = ancestor.isEmpty ? part : "\(ancestor)/\(part)"
                pinned.insert(ancestor)
            }
            sessionPinnedEmptyFolders[activeProjectID] = pinned

            expandAncestors(of: relativePath, in: activeProjectID)
            var expanded = expandedFolders[activeProjectID] ?? []
            expanded.insert(relativePath)
            expandedFolders[activeProjectID] = expanded

            refreshActiveProjectTree()
        } catch {
            userErrorMessage = "Could not create folder: \(error.localizedDescription)"
        }
    }

    func renameNode(_ node: ExplorerNode, to rawNewName: String) {
        guard let activeProjectID, let rootURL = resolvedProjectURLs[activeProjectID] else { return }
        let trimmed = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEntryName(trimmed) else {
            userErrorMessage = "Enter a valid name without path separators."
            return
        }

        let finalName: String
        if node.isDirectory {
            finalName = trimmed
        } else {
            let ext = (trimmed as NSString).pathExtension
            finalName = formatRegistry.isSupported(extension: ext) ? trimmed : "\(trimmed).md"
        }

        let parentPath = (node.relativePath as NSString).deletingLastPathComponent
        let newRelativePath = parentPath.isEmpty ? finalName : "\(parentPath)/\(finalName)"
        guard newRelativePath != node.relativePath else { return }

        let oldURL = rootURL.appendingPathComponent(node.relativePath)
        let newURL = rootURL.appendingPathComponent(newRelativePath)

        guard !FileManager.default.fileExists(atPath: newURL.path) else {
            userErrorMessage = "A file or folder named \"\(finalName)\" already exists here."
            return
        }

        do {
            try FileManager.default.moveItem(at: oldURL, to: newURL)

            if node.isDirectory {
                updatePathSet(&sessionPinnedEmptyFolders[activeProjectID], oldPrefix: node.relativePath, newPrefix: newRelativePath)
                updatePathSet(&expandedFolders[activeProjectID], oldPrefix: node.relativePath, newPrefix: newRelativePath)
            }

            if var session = sessions[activeProjectID] {
                session.updatePathsAfterRename(
                    oldRelativePath: node.relativePath,
                    newRelativePath: newRelativePath,
                    isDirectory: node.isDirectory
                )
                sessions[activeProjectID] = session
            }

            persistWorkspace()
            refreshActiveProjectTree()
        } catch {
            userErrorMessage = "Could not rename \"\(node.name)\": \(error.localizedDescription)"
        }
    }

    func trashNode(_ node: ExplorerNode) {
        guard let activeProjectID, let rootURL = resolvedProjectURLs[activeProjectID] else { return }
        let targetURL = rootURL.appendingPathComponent(node.relativePath)

        do {
            try FileManager.default.trashItem(at: targetURL, resultingItemURL: nil)

            if node.isDirectory {
                removePathsMatching(&sessionPinnedEmptyFolders[activeProjectID], prefix: node.relativePath)
                removePathsMatching(&expandedFolders[activeProjectID], prefix: node.relativePath)
            }

            if var session = sessions[activeProjectID] {
                session.closeTabs(matching: node.relativePath, isDirectory: node.isDirectory)
                sessions[activeProjectID] = session
            }

            persistWorkspace()
            refreshActiveProjectTree()
        } catch {
            userErrorMessage = "Could not move \"\(node.name)\" to Trash: \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func isValidEntryName(_ name: String) -> Bool {
        !name.isEmpty &&
        name != "." &&
        name != ".." &&
        !name.contains("/") &&
        !name.contains(":")
    }

    private func updatePathSet(_ set: inout Set<String>?, oldPrefix: String, newPrefix: String) {
        guard let existing = set else { return }
        var updated: Set<String> = []
        let slashPrefix = oldPrefix + "/"
        for path in existing {
            if path == oldPrefix {
                updated.insert(newPrefix)
            } else if path.hasPrefix(slashPrefix) {
                updated.insert("\(newPrefix)/\(path.dropFirst(slashPrefix.count))")
            } else {
                updated.insert(path)
            }
        }
        set = updated
    }

    private func removePathsMatching(_ set: inout Set<String>?, prefix: String) {
        guard let existing = set else { return }
        let slashPrefix = prefix + "/"
        set = existing.filter { $0 != prefix && !$0.hasPrefix(slashPrefix) }
    }
}
