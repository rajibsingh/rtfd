import AppKit
import RTFDCore

extension WorkspaceStore {
    func mutateActiveSession(
        saveFirst: Bool = true,
        loadAfter: Bool = true,
        _ mutation: (inout TabSession) -> Void
    ) {
        guard let activeProjectID else { return }
        if saveFirst {
            saveActiveTabIfDirty()
        }
        var session = sessions[activeProjectID] ?? TabSession()
        mutation(&session)
        sessions[activeProjectID] = session
        persistWorkspace()
        if loadAfter {
            ensureActiveTabBufferLoaded()
        }
    }

    func openFile(relativePath: String, defaultViewMode: DocumentViewMode = .formatted) {
        mutateActiveSession { session in
            session.openOrFocus(relativePath: relativePath, defaultViewMode: defaultViewMode)
        }
    }

    func openLinkedLocalDocument(relativePath: String, fragment: String?) {
        guard let rootURL = activeProjectURL,
              let targetURL = MarkdownPathResolver.safeFileURL(relativePath: relativePath, within: rootURL),
              formatRegistry.isSupported(targetURL),
              FileManager.default.fileExists(atPath: targetURL.path)
        else { return }

        mutateActiveSession { session in
            let tab = session.openOrFocus(relativePath: relativePath, defaultViewMode: .formatted)
            if let fragment {
                formattedWebViewController.pendingFragmentByTab[tab.id] = fragment
            }
        }
    }

    func selectTab(id: UUID) {
        guard activeSession?.activeTabID != id,
              activeSession?.openTabs.contains(where: { $0.id == id }) == true
        else { return }
        mutateActiveSession { session in
            session.activeTabID = id
        }
    }

    func selectPreviousTab() {
        mutateActiveSession { $0.selectPreviousTab() }
    }

    func selectNextTab() {
        mutateActiveSession { $0.selectNextTab() }
    }

    func closeTab(id: UUID) {
        guard let activeProjectID,
              var session = sessions[activeProjectID]
        else { return }

        if let tab = session.openTabs.first(where: { $0.id == id }),
           let rootURL = resolvedProjectURLs[activeProjectID]
        {
            syncController.saveIfDirtySync(
                tabID: tab.id,
                fileURL: rootURL.appendingPathComponent(tab.relativePath),
                title: tab.title,
                onError: { [weak self] in self?.userErrorMessage = $0 }
            )
            if syncController.buffers[id]?.hasConflict == true {
                session.activeTabID = id
                sessions[activeProjectID] = session
                return
            }
        }

        discardTabState(for: id)
        session.closeTab(id: id)
        sessions[activeProjectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func closeActiveTab() {
        guard let activeTab else { return }
        closeTab(id: activeTab.id)
    }

    func closeDeletedCleanTab(id: UUID, in projectID: UUID) {
        discardTabState(for: id)
        guard var session = sessions[projectID] else { return }
        session.closeTab(id: id)
        sessions[projectID] = session
        persistWorkspace()
        ensureActiveTabBufferLoaded()
    }

    func toggleSourceView() {
        mutateActiveSession(saveFirst: true, loadAfter: false) { $0.toggleActiveTabViewMode() }
    }

    func triggerFindInActiveDocument() {
        guard activeTab != nil else { return }
        findTriggerNonce += 1
    }

    func revealInFinder(projectID: UUID, relativePath: String? = nil) {
        guard let rootURL = resolvedProjectURLs[projectID] else { return }
        let targetURL = (relativePath?.isEmpty == false)
            ? rootURL.appendingPathComponent(relativePath!)
            : rootURL
        NSWorkspace.shared.activateFileViewerSelecting([targetURL])
    }

    func handleEditHere(tabID: UUID, hit: PreviewClickHit) {
        guard let activeProjectID,
              var session = sessions[activeProjectID],
              let index = session.openTabs.firstIndex(where: { $0.id == tabID }),
              let buffer = syncController.buffers[tabID],
              buffer.isLoaded
        else { return }

        let targetOffset = MarkdownSourceMapper.resolveUTF16Offset(
            in: syncController.text(for: tabID),
            hit: hit
        )
        session.activeTabID = tabID
        session.openTabs[index].viewMode = .rawText
        sessions[activeProjectID] = session
        persistWorkspace()

        pendingEditorNavigation = EditorNavigationRequest(
            tabID: tabID,
            utf16Offset: targetOffset,
            enterViInsertMode: true
        )
    }

    func consumeEditorNavigation(id: UUID) {
        if pendingEditorNavigation?.id == id {
            pendingEditorNavigation = nil
        }
    }

    func discardTabState(for tabID: UUID) {
        syncController.discardBuffer(for: tabID)
        formattedWebViewController.clearScrollState(for: tabID)
    }
}
