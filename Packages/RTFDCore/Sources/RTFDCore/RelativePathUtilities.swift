import Foundation

/// Shared pure-Swift utilities for manipulating project-relative POSIX paths and validating entry names.
public enum RelativePathUtilities {
    /// Validates a single file or folder name (disallowing empty strings, `.`, `..`, `/` and `:`).
    public static func isValidEntryName(_ name: String) -> Bool {
        !name.isEmpty &&
        name != "." &&
        name != ".." &&
        !name.contains("/") &&
        !name.contains(":")
    }

    /// Returns all ancestor directory relative paths for `relativePath`, ordered top-down.
    /// Example: `"doc/guides/setup.md"` → `["doc", "doc/guides"]`.
    public static func ancestorPaths(of relativePath: String) -> [String] {
        let components = relativePath.split(separator: "/")
        guard components.count > 1 else { return [] }
        var result: [String] = []
        result.reserveCapacity(components.count - 1)
        var current = ""
        for component in components.dropLast() {
            current = current.isEmpty ? String(component) : "\(current)/\(component)"
            result.append(current)
        }
        return result
    }

    /// Rebases `path` if it equals `oldPrefix` or (when `isDirectory` is true) resides under `oldPrefix/`.
    public static func rebase(
        _ path: String,
        oldPrefix: String,
        newPrefix: String,
        isDirectory: Bool
    ) -> String {
        if path == oldPrefix {
            return newPrefix
        }
        if isDirectory {
            let slashPrefix = oldPrefix + "/"
            if path.hasPrefix(slashPrefix) {
                return "\(newPrefix)/\(path.dropFirst(slashPrefix.count))"
            }
        }
        return path
    }

    /// Returns `true` if `path` equals `target` or (when `isDirectory` is true) resides under `target/`.
    public static func matchesOrIsDescendant(
        _ path: String,
        of target: String,
        isDirectory: Bool
    ) -> Bool {
        if path == target { return true }
        if isDirectory {
            return path.hasPrefix(target + "/")
        }
        return false
    }

    /// Pure-Swift basename extraction (avoids Obj-C `NSString` bridging overhead in tight loops).
    public static func basename(of path: String) -> Substring {
        basename(of: path[...])
    }

    /// Pure-Swift basename extraction on an existing `Substring`.
    public static func basename(of path: Substring) -> Substring {
        if let lastSlash = path.lastIndex(of: "/") {
            return path[path.index(after: lastSlash)...]
        }
        return path
    }

    /// Pure-Swift parent directory extraction (`"doc/guides/setup.md"` → `"doc/guides"`, `"README.md"` → `""`).
    public static func parentDirectory(of path: String) -> String {
        guard let lastSlash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<lastSlash])
    }
}
