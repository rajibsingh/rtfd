import Foundation

/// Safe relative path resolution for Markdown links and local images inside a project root.
/// Prevents path traversal (`..`) from escaping the active project root directory.
public enum MarkdownPathResolver {
    public struct ResolvedLocalLink: Equatable, Hashable, Sendable {
        public let relativePath: String
        public let fragment: String?

        public init(relativePath: String, fragment: String?) {
            self.relativePath = relativePath
            self.fragment = fragment
        }
    }

    /// Resolves a relative reference (e.g. `"./ARCHITECTURE.md#storage"` or `"../images/arch.png"`)
    /// relative to `documentRelativePath` (e.g. `"doc/PROJECT_VISION.md"`).
    /// Returns `nil` if the path escapes the project root or is an external URL/scheme.
    public static func resolveRelativeReference(
        _ rawReference: String,
        fromDocumentRelativePath documentRelativePath: String
    ) -> ResolvedLocalLink? {
        let trimmed = rawReference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Ignore external schemes (http:, https:, mailto:, data:, etc.)
        if let schemeRange = trimmed.range(of: ":") {
            let prefix = trimmed[..<schemeRange.lowerBound]
            if !prefix.isEmpty && !prefix.contains("/") {
                return nil
            }
        }

        // Split off optional `#fragment` and `?query`
        let pathAndQuery: String
        let fragment: String?
        if let hashIndex = trimmed.firstIndex(of: "#") {
            pathAndQuery = String(trimmed[..<hashIndex])
            let rawFrag = String(trimmed[trimmed.index(after: hashIndex)...])
            fragment = rawFrag.isEmpty ? nil : rawFrag
        } else {
            pathAndQuery = trimmed
            fragment = nil
        }

        let pathOnly: String
        if let queryIndex = pathAndQuery.firstIndex(of: "?") {
            pathOnly = String(pathAndQuery[..<queryIndex])
        } else {
            pathOnly = pathAndQuery
        }

        // Same-document `#anchor` link
        if pathOnly.isEmpty {
            return ResolvedLocalLink(relativePath: documentRelativePath, fragment: fragment)
        }

        let decodedPath = pathOnly.removingPercentEncoding ?? pathOnly

        let baseComponents: [String]
        if decodedPath.hasPrefix("/") {
            // Treat leading `/` as project-root-relative
            baseComponents = []
        } else {
            let docDir = RelativePathUtilities.parentDirectory(of: documentRelativePath)
            baseComponents = docDir.isEmpty ? [] : docDir.split(separator: "/").map(String.init)
        }

        var stack = baseComponents
        for part in decodedPath.split(separator: "/", omittingEmptySubsequences: true) {
            let segment = String(part)
            if segment == "." {
                continue
            } else if segment == ".." {
                guard !stack.isEmpty else {
                    // Attempted traversal above project root
                    return nil
                }
                stack.removeLast()
            } else {
                stack.append(segment)
            }
        }

        guard !stack.isEmpty else { return nil }
        return ResolvedLocalLink(relativePath: stack.joined(separator: "/"), fragment: fragment)
    }

    /// Safely resolves a project-relative path to a file URL inside `projectRootURL`,
    /// verifying the standardized URL stays strictly within `projectRootURL`.
    public static func safeFileURL(
        relativePath: String,
        within projectRootURL: URL
    ) -> URL? {
        let normalizedRoot = projectRootURL.standardizedFileURL
        guard let resolved = resolveRelativeReference(relativePath, fromDocumentRelativePath: "") else {
            return nil
        }
        let candidate = normalizedRoot.appendingPathComponent(resolved.relativePath).standardizedFileURL
        let rootPrefix = normalizedRoot.path.hasSuffix("/") ? normalizedRoot.path : normalizedRoot.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) else { return nil }
        return candidate
    }
}
