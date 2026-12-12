import Foundation

/// Persisted metadata for a user-added project root folder.
public struct ProjectRecord: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var displayName: String
    public var bookmarkData: Data?
    public var lastKnownPath: String?

    public init(
        id: UUID = UUID(),
        displayName: String,
        bookmarkData: Data? = nil,
        lastKnownPath: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.lastKnownPath = lastKnownPath
    }
}

/// An open document tab within a single project's workspace.
public struct DocumentTab: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var relativePath: String
    public var viewMode: DocumentViewMode

    public init(
        id: UUID = UUID(),
        relativePath: String,
        viewMode: DocumentViewMode = .formatted
    ) {
        self.id = id
        self.relativePath = relativePath
        self.viewMode = viewMode
    }

    public var title: String {
        (relativePath as NSString).lastPathComponent
    }
}

/// Isolated tab workspace owned by a single project.
public struct TabSession: Codable, Hashable, Sendable {
    public var openTabs: [DocumentTab]
    public var activeTabID: UUID?

    public init(openTabs: [DocumentTab] = [], activeTabID: UUID? = nil) {
        self.openTabs = openTabs
        self.activeTabID = activeTabID
    }

    public var activeTab: DocumentTab? {
        guard let activeTabID else { return nil }
        return openTabs.first { $0.id == activeTabID }
    }

    /// Opens `relativePath` in a new tab or refocuses the existing tab if already open.
    @discardableResult
    public mutating func openOrFocus(
        relativePath: String,
        defaultViewMode: DocumentViewMode = .formatted
    ) -> DocumentTab {
        if let existing = openTabs.first(where: { $0.relativePath == relativePath }) {
            activeTabID = existing.id
            return existing
        }

        let newTab = DocumentTab(relativePath: relativePath, viewMode: defaultViewMode)
        openTabs.append(newTab)
        activeTabID = newTab.id
        return newTab
    }

    /// Closes the specified tab and updates `activeTabID` to an adjacent remaining tab if needed.
    public mutating func closeTab(id: UUID) {
        guard let index = openTabs.firstIndex(where: { $0.id == id }) else { return }
        openTabs.remove(at: index)

        if activeTabID == id {
            if openTabs.isEmpty {
                activeTabID = nil
            } else {
                let nextIndex = min(index, openTabs.count - 1)
                activeTabID = openTabs[nextIndex].id
            }
        }
    }

    /// Toggles the view mode for the active tab, returning the updated mode if an active tab exists.
    @discardableResult
    public mutating func toggleActiveTabViewMode() -> DocumentViewMode? {
        guard let activeTabID,
              let index = openTabs.firstIndex(where: { $0.id == activeTabID })
        else { return nil }

        let nextMode = openTabs[index].viewMode.toggled
        openTabs[index].viewMode = nextMode
        return nextMode
    }

    /// Updates open tab paths when a file or folder is renamed inside the project.
    public mutating func updatePathsAfterRename(
        oldRelativePath: String,
        newRelativePath: String,
        isDirectory: Bool
    ) {
        let oldPrefix = oldRelativePath + "/"
        for index in openTabs.indices {
            let current = openTabs[index].relativePath
            if current == oldRelativePath {
                openTabs[index].relativePath = newRelativePath
            } else if isDirectory && current.hasPrefix(oldPrefix) {
                let suffix = current.dropFirst(oldPrefix.count)
                openTabs[index].relativePath = "\(newRelativePath)/\(suffix)"
            }
        }
    }

    /// Closes open tabs matching a deleted file or residing under a deleted directory.
    public mutating func closeTabs(matching relativePath: String, isDirectory: Bool) {
        let dirPrefix = relativePath + "/"
        let idsToClose = openTabs.compactMap { tab -> UUID? in
            if tab.relativePath == relativePath || (isDirectory && tab.relativePath.hasPrefix(dirPrefix)) {
                return tab.id
            }
            return nil
        }
        for id in idsToClose {
            closeTab(id: id)
        }
    }

    /// Selects the previous tab in the session (wrapping around if at the beginning).
    public mutating func selectPreviousTab() {
        guard openTabs.count > 1,
              let activeTabID,
              let index = openTabs.firstIndex(where: { $0.id == activeTabID })
        else { return }
        let prevIndex = (index - 1 + openTabs.count) % openTabs.count
        self.activeTabID = openTabs[prevIndex].id
    }

    /// Selects the next tab in the session (wrapping around if at the end).
    public mutating func selectNextTab() {
        guard openTabs.count > 1,
              let activeTabID,
              let index = openTabs.firstIndex(where: { $0.id == activeTabID })
        else { return }
        let nextIndex = (index + 1) % openTabs.count
        self.activeTabID = openTabs[nextIndex].id
    }

    /// Returns an optional disambiguating parent folder label for tabs that share the same filename.
    public func disambiguatingSubtitle(for tab: DocumentTab) -> String? {
        let duplicates = openTabs.filter { $0.title == tab.title }
        guard duplicates.count > 1 else { return nil }
        let parent = (tab.relativePath as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }
}
