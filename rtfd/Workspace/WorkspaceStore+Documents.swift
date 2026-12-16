import Foundation
import RTFDCore

extension WorkspaceStore {
    func ensureActiveTabBufferLoaded() {
        guard let rootURL = activeProjectURL, let tab = activeTab else { return }
        syncController.ensureLoaded(tab: tab, rootURL: rootURL)
    }

    func retryLoadActiveTab() {
        guard let activeTab else { return }
        discardTabState(for: activeTab.id)
        ensureActiveTabBufferLoaded()
    }

    func updateBufferText(_ newText: String, for tabID: UUID) {
        guard let projectID = activeProjectID else { return }
        syncController.updateText(
            newText,
            for: tabID,
            resolveTarget: { [weak self] in
                guard let self,
                      let rootURL = self.resolvedProjectURLs[projectID],
                      let tab = self.sessions[projectID]?.openTabs.first(where: { $0.id == tabID })
                else { return nil }
                return (rootURL.appendingPathComponent(tab.relativePath), tab.title)
            },
            onError: { [weak self] in self?.userErrorMessage = $0 }
        )
    }

    func saveActiveTabIfDirty() {
        guard let rootURL = activeProjectURL, let tab = activeTab else { return }
        syncController.saveIfDirtySync(
            tabID: tab.id,
            fileURL: rootURL.appendingPathComponent(tab.relativePath),
            title: tab.title,
            onError: { [weak self] in self?.userErrorMessage = $0 }
        )
    }

    /// Flushes all dirty, non-conflicted open tabs across projects (used on resign, window close, and terminate).
    func saveAllDirtyTabs() {
        for (projectID, session) in sessions {
            guard let rootURL = resolvedProjectURLs[projectID] else { continue }
            for tab in session.openTabs {
                guard let buffer = syncController.buffers[tab.id],
                      buffer.isLoaded,
                      buffer.isDirty,
                      !buffer.hasConflict
                else { continue }
                syncController.saveIfDirtySync(
                    tabID: tab.id,
                    fileURL: rootURL.appendingPathComponent(tab.relativePath),
                    title: tab.title,
                    onError: { [weak self] in self?.userErrorMessage = $0 }
                )
            }
        }
    }

    func saveActiveTabNow() {
        guard let activeTab else { return }
        if syncController.buffers[activeTab.id]?.hasConflict == true {
            pendingConflictSaveAlertTabID = activeTab.id
            return
        }
        saveActiveTabIfDirty()
    }

    func presentSaveAsPanel() {
        guard let activeTab,
              let buffer = syncController.buffers[activeTab.id],
              buffer.isLoaded,
              buffer.loadError == nil
        else { return }

        let currentDir = activeProjectURL?
            .appendingPathComponent(activeTab.relativePath)
            .deletingLastPathComponent()

        guard let destinationURL = WorkspacePanelPresenter.chooseSaveDestination(
            suggestedName: activeTab.title,
            directoryURL: currentDir
        ) else { return }

        let standardizedDest = destinationURL.standardizedFileURL
        let textToSave = syncController.text(for: activeTab.id)

        do {
            _ = try DocumentSyncEngine.forceSave(text: textToSave, to: standardizedDest)

            if let projectID = activeProjectID,
               let rootURL = activeProjectURL?.standardizedFileURL
            {
                let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
                if standardizedDest.path.hasPrefix(rootPrefix) {
                    let relativePath = String(standardizedDest.path.dropFirst(rootPrefix.count))
                    syncController.recordSelfWrite(path: standardizedDest.path)
                    if formatRegistry.isSupported(standardizedDest) {
                        explorerController.expandAncestors(of: relativePath, in: projectID)
                        openFile(relativePath: relativePath, defaultViewMode: activeTab.viewMode)
                    }
                    refreshActiveProjectTree()
                }
            }
        } catch {
            userErrorMessage = "Could not save copy to \"\(destinationURL.lastPathComponent)\": \(error.localizedDescription)"
        }
    }

    func resolveConflictByReloading(tabID: UUID) {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID],
              let tab = sessions[projectID]?.openTabs.first(where: { $0.id == tabID })
        else { return }

        syncController.resolveConflictByReloading(
            tabID: tabID,
            fileURL: rootURL.appendingPathComponent(tab.relativePath),
            onDeletedDiscard: { [weak self] in
                self?.closeDeletedCleanTab(id: tabID, in: projectID)
            }
        )
    }

    func resolveConflictByKeepingLocal(tabID: UUID) {
        guard let projectID = activeProjectID,
              let rootURL = resolvedProjectURLs[projectID],
              let tab = sessions[projectID]?.openTabs.first(where: { $0.id == tabID })
        else { return }

        syncController.resolveConflictByKeepingLocal(
            tabID: tabID,
            fileURL: rootURL.appendingPathComponent(tab.relativePath),
            title: tab.title,
            onRecreated: { [weak self] in self?.refreshActiveProjectTree() },
            onError: { [weak self] in self?.userErrorMessage = $0 }
        )
    }
}
