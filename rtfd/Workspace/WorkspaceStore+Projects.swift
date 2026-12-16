import Foundation
import RTFDCore

extension WorkspaceStore {
    func loadPersistedWorkspace() {
        do {
            let snapshot = try persistence.load()
            projects = snapshot.projects
            sortProjectsInPlace()
            sessions = snapshot.sessions
            explorerController.restoreExpandedFolders(from: snapshot.expandedFolders)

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
                activeProjectID = projects.first?.id
            }

            if didRefreshAnyBookmark {
                persistWorkspace()
            }

            activateCurrentProject()
        } catch {
            userErrorMessage = "Failed to load saved workspace: \(error.localizedDescription)"
        }
    }

    func presentAddProjectPanel() {
        guard let url = WorkspacePanelPresenter.chooseProjectFolder(
            title: "Add Project Folder",
            prompt: "Add Project"
        ) else { return }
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

        saveActiveTabIfDirty()
        projects.append(record)
        sortProjectsInPlace()
        sessions[record.id] = TabSession()
        activeProjectID = record.id

        evictInactiveProjectBuffers()
        persistWorkspace()
        activateCurrentProject()
    }

    func relinkProject(id: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        guard let url = WorkspacePanelPresenter.chooseProjectFolder(
            title: "Relink Project Folder: \(projects[index].displayName)",
            prompt: "Relink Project"
        ) else { return }

        do {
            let bookmark = try bookmarkManager.createBookmark(for: url)
            projects[index].bookmarkData = bookmark
            projects[index].displayName = url.lastPathComponent
            projects[index].lastKnownPath = url.standardizedFileURL.path
            sortProjectsInPlace()

            bookmarkManager.registerActiveURL(url, for: id, isSecurityScoped: true)
            resolvedProjectURLs[id] = url
            projectErrors.removeValue(forKey: id)

            pruneMissingTabs(for: id, rootURL: url)
            persistWorkspace()
            if activeProjectID == id {
                activateCurrentProject()
            }
        } catch {
            userErrorMessage = "Could not relink project folder: \(error.localizedDescription)"
        }
    }

    func selectProject(id: UUID) {
        guard projects.contains(where: { $0.id == id }), activeProjectID != id else { return }
        saveActiveTabIfDirty()
        activeProjectID = id
        if sessions[id] == nil {
            sessions[id] = TabSession()
        }
        evictInactiveProjectBuffers()
        persistWorkspace()
        activateCurrentProject()
    }

    func removeProject(id: UUID) {
        if let session = sessions[id] {
            for tab in session.openTabs {
                discardTabState(for: tab.id)
            }
        }
        bookmarkManager.stopAccessing(projectID: id)
        explorerController.clearState(for: id)
        projects.removeAll { $0.id == id }
        sessions.removeValue(forKey: id)
        resolvedProjectURLs.removeValue(forKey: id)
        projectErrors.removeValue(forKey: id)

        if activeProjectID == id {
            activeProjectID = projects.first?.id
        }

        persistWorkspace()
        activateCurrentProject()
    }

    func activateCurrentProject() {
        refreshActiveProjectTree()
        updateActiveProjectFileWatcher()
        ensureActiveTabBufferLoaded()
    }

    private func sortProjectsInPlace() {
        projects.sort {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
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

    private func evictInactiveProjectBuffers() {
        let activeTabIDs = Set((activeSession?.openTabs ?? []).map(\.id))
        syncController.evictCleanBuffers(keepingTabIDs: activeTabIDs)
    }

    private func updateActiveProjectFileWatcher() {
        guard let projectID = activeProjectID, let rootURL = activeProjectURL else {
            explorerController.updateFileWatcher(rootURL: nil) { _ in }
            return
        }

        explorerController.updateFileWatcher(rootURL: rootURL) { [weak self] batch in
            self?.handleFileWatcherEvents(batch, for: projectID)
        }
    }

    private func handleFileWatcherEvents(_ batch: ProjectFileEventBatch, for projectID: UUID) {
        guard activeProjectID == projectID, let rootURL = resolvedProjectURLs[projectID] else { return }

        if batch.hasStructuralChange {
            explorerController.scheduleDebouncedTreeRefresh { [weak self] in
                self?.refreshActiveProjectTree()
            }
        }

        guard let session = sessions[projectID] else { return }
        syncController.handleExternalEvents(
            batch: batch,
            openTabs: session.openTabs,
            rootURL: rootURL,
            onDeletedClean: { [weak self] deletedTabID in
                self?.closeDeletedCleanTab(id: deletedTabID, in: projectID)
            }
        )
    }
}
