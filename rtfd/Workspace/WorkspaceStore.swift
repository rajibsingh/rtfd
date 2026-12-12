import AppKit
import Observation
import RTFDCore

/// Central observable workspace state managing persisted projects, security-scoped access,
/// filtered Explorer trees, Explorer CRUD operations, and per-project tab sessions.
@MainActor
@Observable
final class WorkspaceStore {
    let formatRegistry: DocumentFormatRegistry
    let formattedWebViewController: ReusableMarkdownWebViewController
    private let persistence: WorkspacePersistence
    private let bookmarkManager: BookmarkManager
    private let treeBuilder: FilteredTreeBuilder
    private let fileWatcher: ProjectFileWatcher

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

    /// Lazily loaded document buffers keyed by `DocumentTab.id`.
    var buffers: [UUID: DocumentBuffer] = [:]

    /// Incremented to trigger the active viewer/editor find bar (`Cmd+F`).
    var findTriggerNonce: Int = 0

    var userErrorMessage: String?

    private var treeScanTask: Task<Void, Never>?
    private var treeRefreshDebounceTask: Task<Void, Never>?
    private var bufferLoadTasks: [UUID: Task<Void, Never>] = [:]
    private var autoSaveTasks: [UUID: Task<Void, Never>] = [:]
    /// Brief guard tracking files just written by `rtfd` itself so FSEvents ignores self-writes.
    private var recentSelfWrites: [String: Date] = [:]

    private static let autoSaveDebounceNanoseconds: UInt64 = 1_500_000_000
    private static let selfWriteGuardInterval: TimeInterval = 1.5

    init(
        formatRegistry: DocumentFormatRegistry = .v1Default,
        persistenceURL: URL? = nil
    ) {
        self.formatRegistry = formatRegistry
        self.formattedWebViewController = ReusableMarkdownWebViewController()
        self.persistence = WorkspacePersistence(fileURL: persistenceURL ?? Self.defaultPersistenceURL())
        self.bookmarkManager = BookmarkManager()
        self.treeBuilder = FilteredTreeBuilder(formatRegistry: formatRegistry)
        self.fileWatcher = ProjectFileWatcher()

        self.formattedWebViewController.onOpenLocalDocument = { [weak self] relativePath, fragment in
            self?.openLinkedLocalDocument(relativePath: relativePath, fragment: fragment)
        }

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

    var canCloseActiveTab: Bool {
        activeTab != nil
    }

    var activeBuffer: DocumentBuffer? {
        guard let activeTab else { return nil }
        return buffers[activeTab.id]
    }

    var activeDocumentURL: URL? {
        guard let activeProjectURL, let activeTab else { return nil }
        return activeProjectURL.appendingPathComponent(activeTab.relativePath)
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
            updateActiveProjectFileWatcher()
            ensureActiveTabBufferLoaded()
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
        let standardizedPath = url.standardizedFileURL.path

        if let existing = projects.first(where: { $0.lastKnownPath == standardizedPath }) {
            selectProject(id: existing.id)
            return
        }

        let bookmarkData: Data?
        do {
            bookmarkData = try bookmarkManager.createBookmark(for: url)
        } catch {
            bookmarkData = nil
            userErrorMessage = "Added project, but could not persist sandbox bookmark: \(error.localizedDescription)"
        }

        let record = ProjectRecord(
            displayName: url.lastPathComponent,
            bookmarkData: bookmarkData,
            lastKnownPath: standardizedPath
        )

        bookmarkManager.registerActiveURL(url, for: record.id, isSecurityScoped: true)
        resolvedProjectURLs[record.id] = url
        projectErrors.removeValue(forKey: record.id)

        projects.append(record)
        sessions[record.id] = TabSession()
        activeProjectID = record.id

        persistWorkspace()
        refreshActiveProjectTree()
        updateActiveProjectFileWatcher()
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
        let standardizedPath = url.standardizedFileURL.path

        do {
            let bookmark = try bookmarkManager.createBookmark(for: url)
            projects[index].bookmarkData = bookmark
            projects[index].displayName = url.lastPathComponent
            projects[index].lastKnownPath = standardizedPath

            bookmarkManager.registerActiveURL(url, for: id, isSecurityScoped: true)
            resolvedProjectURLs[id] = url
            projectErrors.removeValue(forKey: id)

            pruneMissingTabs(for: id, rootURL: url)
            persistWorkspace()
            if activeProjectID == id {
                refreshActiveProjectTree()
                updateActiveProjectFileWatcher()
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
        saveActiveTabIfDirty()
        activeProjectID = id
        if sessions[id] == nil {
            sessions[id] = TabSession()
        }
        persistWorkspace()
        refreshActiveProjectTree()
        updateActiveProjectFileWatcher()
        ensureActiveTabBufferLoaded()
    }

    func removeProject(id: UUID) {
        if let session = sessions[id] {
            for tab in session.openTabs {
                discardBuffer(for: tab.id)
            }
        }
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
        updateActiveProjectFileWatcher()
        ensureActiveTabBufferLoaded()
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
        saveActiveTabIfDirty()
        var session = sessions[activeProjectID] ?? TabSession()
        session.openOrFocus(relativePath: relativePath, defaultViewMode: defaultViewMode)
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func selectTab(id: UUID) {
        guard let activeProjectID,
              var session = sessions[activeProjectID],
              session.openTabs.contains(where: { $0.id == id })
        else { return }
        if session.activeTabID == id { return }
        saveActiveTabIfDirty()
        session.activeTabID = id
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func selectPreviousTab() {
        guard let activeProjectID, var session = sessions[activeProjectID] else { return }
        saveActiveTabIfDirty()
        session.selectPreviousTab()
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func selectNextTab() {
        guard let activeProjectID, var session = sessions[activeProjectID] else { return }
        saveActiveTabIfDirty()
        session.selectNextTab()
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func closeTab(id: UUID) {
        guard let activeProjectID,
              var session = sessions[activeProjectID]
        else { return }
        if let tab = session.openTabs.first(where: { $0.id == id }) {
            saveTabIfDirty(tab: tab, in: activeProjectID)
            // If pre-write verification detected an external conflict, focus the tab so the user can resolve it.
            if buffers[id]?.hasConflict == true {
                session.activeTabID = id
                sessions[activeProjectID] = session
                return
            }
        }
        discardBuffer(for: id)
        session.closeTab(id: id)
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func closeActiveTab() {
        guard let activeTab else { return }
        closeTab(id: activeTab.id)
    }

    func toggleSourceView() {
        guard let activeProjectID,
              var session = sessions[activeProjectID]
        else { return }
        saveActiveTabIfDirty()
        session.toggleActiveTabViewMode()
        sessions[activeProjectID] = session
        persistWorkspace()
    }

    func triggerFindInActiveDocument() {
        guard activeTab != nil else { return }
        findTriggerNonce += 1
    }

    func revealInFinder(projectID: UUID, relativePath: String? = nil) {
        guard let rootURL = resolvedProjectURLs[projectID] else { return }
        let targetURL: URL
        if let relativePath, !relativePath.isEmpty {
            targetURL = rootURL.appendingPathComponent(relativePath)
        } else {
            targetURL = rootURL
        }
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
    }

    func retryLoadActiveTab() {
        guard let activeTab else { return }
        discardBuffer(for: activeTab.id)
        ensureActiveTabBufferLoaded()
    }

    // MARK: - Live Filesystem Watching (`FSEvents`)

    private func updateActiveProjectFileWatcher() {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID]
        else {
            fileWatcher.stop()
            return
        }

        fileWatcher.watch(rootURL: rootURL) { [weak self] batch in
            self?.handleFileWatcherEvents(batch, for: projectID)
        }
    }

    private func handleFileWatcherEvents(_ batch: ProjectFileEventBatch, for projectID: UUID) {
        guard activeProjectID == projectID,
              let rootURL = resolvedProjectURLs[projectID]
        else { return }

        pruneExpiredSelfWrites()

        if batch.hasStructuralChange {
            scheduleDebouncedTreeRefresh()
        }

        guard let session = sessions[projectID] else { return }

        for tab in session.openTabs {
            guard let buffer = buffers[tab.id],
                  buffer.isLoaded,
                  buffer.loadError == nil,
                  let lastSynced = buffer.lastSyncedSnapshot
            else { continue }

            let fileURL = rootURL.appendingPathComponent(tab.relativePath).standardizedFileURL
            let standardizedPath = fileURL.path

            // Skip self-writes that just happened
            if isRecentSelfWrite(path: standardizedPath) {
                continue
            }

            // Evaluate if this file (or a structural/parent change) was reported
            let fileAffected = batch.hasStructuralChange || batch.changedPaths.contains(standardizedPath)
            guard fileAffected else { continue }

            evaluateExternalChange(for: tab, in: projectID, fileURL: fileURL, isDirty: buffer.isDirty, lastSynced: lastSynced)
        }
    }

    private func scheduleDebouncedTreeRefresh() {
        treeRefreshDebounceTask?.cancel()
        treeRefreshDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshActiveProjectTree()
        }
    }

    private func evaluateExternalChange(
        for tab: DocumentTab,
        in projectID: UUID,
        fileURL: URL,
        isDirty: Bool,
        lastSynced: FileSnapshot
    ) {
        do {
            let outcome = try DocumentSyncEngine.evaluateExternalChange(
                at: fileURL,
                isDirty: isDirty,
                lastSynced: lastSynced
            )

            guard var buffer = buffers[tab.id] else { return }

            switch outcome {
            case .noContentChange:
                break

            case .autoReload(let text, let snapshot):
                buffer.text = text
                buffer.isDirty = false
                buffer.lastSyncedSnapshot = snapshot
                buffer.conflict = nil
                buffer.externalRevision += 1
                buffers[tab.id] = buffer

            case .conflictModifiedOnDisk(let diskText, let diskSnapshot):
                cancelAutoSave(for: tab.id)
                buffer.conflict = .modifiedOnDisk(diskText: diskText, diskSnapshot: diskSnapshot)
                buffers[tab.id] = buffer

            case .conflictDeletedOnDisk:
                cancelAutoSave(for: tab.id)
                buffer.conflict = .deletedOnDisk
                buffers[tab.id] = buffer

            case .deletedClean:
                discardBuffer(for: tab.id)
                if var session = sessions[projectID] {
                    session.closeTab(id: tab.id)
                    sessions[projectID] = session
                    persistWorkspace()
                    ensureActiveTabBufferLoaded()
                }
            }
        } catch {
            // Transient mid-write read error from an external tool; next coalesced event will re-check.
        }
    }

    // MARK: - Document Buffer Loading, Debounced Auto-Save & Conflict Resolution

    func ensureActiveTabBufferLoaded() {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID],
              let tab = activeTab
        else { return }

        if let existing = buffers[tab.id], existing.isLoaded {
            return
        }
        if bufferLoadTasks[tab.id] != nil {
            return
        }

        let fileURL = rootURL.appendingPathComponent(tab.relativePath)
        let tabID = tab.id
        buffers[tabID] = DocumentBuffer(isLoaded: false)

        bufferLoadTasks[tabID] = Task { [weak self] in
            let result: Result<(text: String, snapshot: FileSnapshot), Error> = await Task.detached(priority: .userInitiated) {
                do {
                    return .success(try DocumentSyncEngine.load(at: fileURL))
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }
            self.bufferLoadTasks.removeValue(forKey: tabID)
            guard !Task.isCancelled else { return }

            switch result {
            case .success(let loaded):
                let nextRev = (self.buffers[tabID]?.externalRevision ?? 0) + 1
                self.buffers[tabID] = DocumentBuffer(
                    text: loaded.text,
                    isDirty: false,
                    isLoaded: true,
                    loadError: nil,
                    externalRevision: nextRev,
                    lastSyncedSnapshot: loaded.snapshot,
                    conflict: nil
                )
            case .failure(let error):
                self.buffers[tabID] = DocumentBuffer(
                    text: "",
                    isDirty: false,
                    isLoaded: true,
                    loadError: "Could not read \"\(tab.title)\": \(error.localizedDescription)",
                    externalRevision: 0,
                    lastSyncedSnapshot: nil,
                    conflict: nil
                )
            }
        }
    }

    func updateBufferText(_ newText: String, for tabID: UUID) {
        guard var buffer = buffers[tabID], buffer.isLoaded else { return }
        guard buffer.text != newText else { return }
        buffer.text = newText
        buffer.isDirty = true
        buffers[tabID] = buffer

        if !buffer.hasConflict {
            scheduleDebouncedAutoSave(for: tabID)
        }
    }

    private func scheduleDebouncedAutoSave(for tabID: UUID) {
        cancelAutoSave(for: tabID)
        guard let projectID = activeProjectID else { return }

        autoSaveTasks[tabID] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.autoSaveDebounceNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.autoSaveTasks.removeValue(forKey: tabID)

            guard let session = self.sessions[projectID],
                  let tab = session.openTabs.first(where: { $0.id == tabID })
            else { return }
            self.saveTabIfDirty(tab: tab, in: projectID)
        }
    }

    private func cancelAutoSave(for tabID: UUID) {
        autoSaveTasks[tabID]?.cancel()
        autoSaveTasks.removeValue(forKey: tabID)
    }

    func saveActiveTabIfDirty() {
        guard let activeProjectID, let activeTab else { return }
        saveTabIfDirty(tab: activeTab, in: activeProjectID)
    }

    func saveActiveTabNow() {
        saveActiveTabIfDirty()
    }

    private func saveTabIfDirty(tab: DocumentTab, in projectID: UUID) {
        cancelAutoSave(for: tab.id)

        guard var buffer = buffers[tab.id],
              buffer.isLoaded,
              buffer.isDirty,
              !buffer.hasConflict,
              let rootURL = resolvedProjectURLs[projectID]
        else { return }

        let fileURL = rootURL.appendingPathComponent(tab.relativePath).standardizedFileURL
        do {
            if let lastSynced = buffer.lastSyncedSnapshot {
                let outcome = try DocumentSyncEngine.saveIfUnchanged(
                    text: buffer.text,
                    to: fileURL,
                    lastSynced: lastSynced
                )
                switch outcome {
                case .saved(let newSnapshot):
                    recordSelfWrite(path: fileURL.path)
                    buffer.isDirty = false
                    buffer.lastSyncedSnapshot = newSnapshot
                    buffer.conflict = nil
                    buffers[tab.id] = buffer

                case .conflictModifiedOnDisk(let diskText, let diskSnapshot):
                    buffer.conflict = .modifiedOnDisk(diskText: diskText, diskSnapshot: diskSnapshot)
                    buffers[tab.id] = buffer

                case .conflictDeletedOnDisk:
                    buffer.conflict = .deletedOnDisk
                    buffers[tab.id] = buffer
                }
            } else {
                let newSnapshot = try DocumentSyncEngine.forceSave(text: buffer.text, to: fileURL)
                recordSelfWrite(path: fileURL.path)
                buffer.isDirty = false
                buffer.lastSyncedSnapshot = newSnapshot
                buffers[tab.id] = buffer
            }
        } catch {
            userErrorMessage = "Could not save \"\(tab.title)\": \(error.localizedDescription)"
        }
    }

    func resolveConflictByReloading(tabID: UUID) {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID],
              let session = sessions[projectID],
              let tab = session.openTabs.first(where: { $0.id == tabID }),
              var buffer = buffers[tabID],
              let conflict = buffer.conflict
        else { return }

        cancelAutoSave(for: tabID)

        switch conflict {
        case .modifiedOnDisk(let cachedDiskText, let cachedSnapshot):
            let fileURL = rootURL.appendingPathComponent(tab.relativePath)
            if let fresh = try? DocumentSyncEngine.load(at: fileURL) {
                buffer.text = fresh.text
                buffer.lastSyncedSnapshot = fresh.snapshot
            } else {
                buffer.text = cachedDiskText
                buffer.lastSyncedSnapshot = cachedSnapshot
            }
            buffer.isDirty = false
            buffer.conflict = nil
            buffer.externalRevision += 1
            buffers[tabID] = buffer

        case .deletedOnDisk:
            discardBuffer(for: tabID)
            var updatedSession = session
            updatedSession.closeTab(id: tabID)
            sessions[projectID] = updatedSession
            persistWorkspace()
            ensureActiveTabBufferLoaded()
        }
    }

    func resolveConflictByKeepingLocal(tabID: UUID) {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID],
              let session = sessions[projectID],
              let tab = session.openTabs.first(where: { $0.id == tabID }),
              var buffer = buffers[tabID]
        else { return }

        cancelAutoSave(for: tabID)
        let wasDeleted = (buffer.conflict == .deletedOnDisk)
        let fileURL = rootURL.appendingPathComponent(tab.relativePath).standardizedFileURL

        do {
            let newSnapshot = try DocumentSyncEngine.forceSave(text: buffer.text, to: fileURL)
            recordSelfWrite(path: fileURL.path)
            buffer.isDirty = false
            buffer.lastSyncedSnapshot = newSnapshot
            buffer.conflict = nil
            buffers[tabID] = buffer

            if wasDeleted {
                refreshActiveProjectTree()
            }
        } catch {
            userErrorMessage = "Could not save \"\(tab.title)\": \(error.localizedDescription)"
        }
    }

    private func discardBuffer(for tabID: UUID) {
        cancelAutoSave(for: tabID)
        bufferLoadTasks[tabID]?.cancel()
        bufferLoadTasks.removeValue(forKey: tabID)
        buffers.removeValue(forKey: tabID)
        formattedWebViewController.clearScrollState(for: tabID)
    }

    private func recordSelfWrite(path: String) {
        recentSelfWrites[path] = Date()
    }

    private func isRecentSelfWrite(path: String) -> Bool {
        guard let timestamp = recentSelfWrites[path] else { return false }
        return Date().timeIntervalSince(timestamp) < Self.selfWriteGuardInterval
    }

    private func pruneExpiredSelfWrites() {
        let now = Date()
        recentSelfWrites = recentSelfWrites.filter {
            now.timeIntervalSince($0.value) < Self.selfWriteGuardInterval
        }
    }

    func openLinkedLocalDocument(relativePath: String, fragment: String?) {
        guard let activeProjectID,
              let rootURL = resolvedProjectURLs[activeProjectID],
              let targetURL = MarkdownPathResolver.safeFileURL(relativePath: relativePath, within: rootURL)
        else { return }

        guard formatRegistry.isSupported(targetURL),
              FileManager.default.fileExists(atPath: targetURL.path)
        else { return }

        saveActiveTabIfDirty()
        var session = sessions[activeProjectID] ?? TabSession()
        let tab = session.openOrFocus(relativePath: relativePath, defaultViewMode: .formatted)
        if let fragment {
            formattedWebViewController.pendingFragmentByTab[tab.id] = fragment
        }
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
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
            recordSelfWrite(path: targetURL.standardizedFileURL.path)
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
                let removedIDs = Set(session.openTabs.map(\.id))
                session.closeTabs(matching: node.relativePath, isDirectory: node.isDirectory)
                let remainingIDs = Set(session.openTabs.map(\.id))
                for closedID in removedIDs.subtracting(remainingIDs) {
                    discardBuffer(for: closedID)
                }
                sessions[activeProjectID] = session
            }

            persistWorkspace()
            refreshActiveProjectTree()
            updateActiveProjectFileWatcher()
            ensureActiveTabBufferLoaded()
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
