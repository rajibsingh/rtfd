import Foundation
import RTFDCore

extension WorkspaceStore {
    func refreshActiveProjectTree() {
        let projectID = activeProjectID
        explorerController.refreshTree(
            for: projectID,
            rootURL: activeProjectURL,
            isStillActive: { [weak self] in self?.activeProjectID == projectID },
            onExpandedFoldersPruned: { [weak self] in
                self?.persistWorkspace()
            },
            onError: { [weak self] message in
                if let projectID {
                    self?.projectErrors[projectID] = message
                }
            }
        )
    }

    func toggleFolderExpanded(_ relativePath: String, in projectID: UUID) {
        explorerController.toggleFolderExpanded(relativePath, in: projectID)
        persistWorkspace()
    }

    func createFile(named rawName: String, formatID: String?, inParentRelativePath parentRelativePath: String) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.createFile(
            named: rawName,
            formatID: formatID,
            inParentRelativePath: parentRelativePath,
            projectID: activeProjectID,
            rootURL: rootURL
        ) {
        case .success(let created):
            syncController.recordSelfWrite(path: created.standardizedPath)
            openFile(relativePath: created.relativePath, defaultViewMode: .rawText)
            refreshActiveProjectTree()
        case .failure(let error):
            userErrorMessage = error.text
        }
    }

    func createFolder(named rawName: String, inParentRelativePath parentRelativePath: String) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.createFolder(
            named: rawName,
            inParentRelativePath: parentRelativePath,
            projectID: activeProjectID,
            rootURL: rootURL
        ) {
        case .success:
            persistWorkspace()
            refreshActiveProjectTree()
        case .failure(let error):
            userErrorMessage = error.text
        }
    }

    func renameNode(_ node: ExplorerNode, to rawNewName: String) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.renameNode(node, to: rawNewName, projectID: activeProjectID, rootURL: rootURL) {
        case .success(let newRelativePath):
            guard let newRelativePath else { return }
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
        case .failure(let error):
            userErrorMessage = error.text
        }
    }

    func trashNode(_ node: ExplorerNode) {
        guard let activeProjectID, let rootURL = activeProjectURL else { return }
        switch explorerController.trashNode(node, projectID: activeProjectID, rootURL: rootURL) {
        case .success:
            if var session = sessions[activeProjectID] {
                let before = Set(session.openTabs.map(\.id))
                session.closeTabs(matching: node.relativePath, isDirectory: node.isDirectory)
                let after = Set(session.openTabs.map(\.id))
                for closedID in before.subtracting(after) {
                    discardTabState(for: closedID)
                }
                sessions[activeProjectID] = session
            }
            persistWorkspace()
            refreshActiveProjectTree()
            ensureActiveTabBufferLoaded()
        case .failure(let error):
            userErrorMessage = error.text
        }
    }
}
