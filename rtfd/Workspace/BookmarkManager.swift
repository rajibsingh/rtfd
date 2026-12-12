import Foundation

/// Manages App Sandbox security-scoped bookmarks and active resource access lifetimes per project.
@MainActor
final class BookmarkManager {
    enum ResolutionError: LocalizedError {
        case missingBookmarkData
        case bookmarkResolutionFailed(Error)
        case securityScopeDenied
        case folderMissingOnDisk(String)

        var errorDescription: String? {
            switch self {
            case .missingBookmarkData:
                "Missing folder access bookmark. Relink the project folder to grant access."
            case .bookmarkResolutionFailed(let error):
                "Could not resolve saved folder bookmark: \(error.localizedDescription)"
            case .securityScopeDenied:
                "macOS denied sandbox access to this project folder. Relink the folder to restore access."
            case .folderMissingOnDisk(let path):
                "Project folder could not be found at \(path)."
            }
        }
    }

    struct ResolvedProject: Sendable {
        let url: URL
        let refreshedBookmarkData: Data?
    }

    private var activeSecurityScopedURLs: [UUID: URL] = [:]

    func createBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// Resolves a project's security-scoped bookmark (or falls back to a path if running unsandboxed in tests)
    /// and begins security-scoped access for the resolved root folder.
    func activate(
        projectID: UUID,
        bookmarkData: Data?,
        fallbackPath: String?
    ) -> Result<ResolvedProject, ResolutionError> {
        stopAccessing(projectID: projectID)

        if let bookmarkData {
            do {
                var isStale = false
                let url = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: .withSecurityScope,
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )

                guard url.startAccessingSecurityScopedResource() else {
                    return .failure(.securityScopeDenied)
                }

                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      isDirectory.boolValue
                else {
                    url.stopAccessingSecurityScopedResource()
                    return .failure(.folderMissingOnDisk(url.path))
                }

                activeSecurityScopedURLs[projectID] = url
                let refreshed = isStale ? (try? createBookmark(for: url)) : nil
                return .success(ResolvedProject(url: url, refreshedBookmarkData: refreshed))
            } catch {
                return .failure(.bookmarkResolutionFailed(error))
            }
        }

        if let fallbackPath {
            let url = URL(fileURLWithPath: fallbackPath, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
               isDirectory.boolValue
            {
                return .success(ResolvedProject(url: url, refreshedBookmarkData: nil))
            }
            return .failure(.folderMissingOnDisk(fallbackPath))
        }

        return .failure(.missingBookmarkData)
    }

    /// Tracks an already-accessible URL (such as one just selected via `NSOpenPanel`).
    func registerActiveURL(_ url: URL, for projectID: UUID, isSecurityScoped: Bool) {
        stopAccessing(projectID: projectID)
        if isSecurityScoped, url.startAccessingSecurityScopedResource() {
            activeSecurityScopedURLs[projectID] = url
        }
    }

    func stopAccessing(projectID: UUID) {
        if let url = activeSecurityScopedURLs.removeValue(forKey: projectID) {
            url.stopAccessingSecurityScopedResource()
        }
    }

    func stopAll() {
        for (_, url) in activeSecurityScopedURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedURLs.removeAll()
    }
}
