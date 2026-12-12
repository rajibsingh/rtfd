import Foundation

/// Evaluates `.gitignore` rules relative to the directory containing each `.gitignore` file.
public struct GitIgnoreMatcher: Sendable {
    public struct Rule: Sendable, Hashable {
        public let pattern: String
        public let baseRelativeDir: String
        public let isNegated: Bool
        public let isDirectoryOnly: Bool
        public let isAnchored: Bool

        public init(
            pattern: String,
            baseRelativeDir: String,
            isNegated: Bool,
            isDirectoryOnly: Bool,
            isAnchored: Bool
        ) {
            self.pattern = pattern
            self.baseRelativeDir = baseRelativeDir
            self.isNegated = isNegated
            self.isDirectoryOnly = isDirectoryOnly
            self.isAnchored = isAnchored
        }
    }

    public let rules: [Rule]

    public init(rules: [Rule] = []) {
        self.rules = rules
    }

    /// Parses a `.gitignore` file's contents scoped to `baseRelativeDir` (`""` for project root).
    public static func parse(contents: String, baseRelativeDir: String = "") -> [Rule] {
        var parsed: [Rule] = []
        let normalizedBase = normalizeRelativePath(baseRelativeDir)

        for rawLine in contents.split(whereSeparator: \.isNewline) {
            var line = String(rawLine)
            // Strip trailing unescaped spaces
            while line.hasSuffix(" ") && !line.hasSuffix("\\ ") {
                line.removeLast()
            }
            if line.isEmpty { continue }

            // Comment lines start with unescaped #
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("\\#") || line.hasPrefix("\\!") {
                line.removeFirst()
            }

            var isNegated = false
            if line.hasPrefix("!") {
                isNegated = true
                line.removeFirst()
            }
            if line.isEmpty { continue }

            var isDirectoryOnly = false
            if line.hasSuffix("/") {
                isDirectoryOnly = true
                while line.hasSuffix("/") {
                    line.removeLast()
                }
            }
            if line.isEmpty { continue }

            var isAnchored = false
            if line.hasPrefix("/") {
                isAnchored = true
                line.removeFirst()
            } else if line.contains("/") {
                isAnchored = true
            }
            if line.isEmpty { continue }

            parsed.append(
                Rule(
                    pattern: line,
                    baseRelativeDir: normalizedBase,
                    isNegated: isNegated,
                    isDirectoryOnly: isDirectoryOnly,
                    isAnchored: isAnchored
                )
            )
        }
        return parsed
    }

    public func appending(contents: String, baseRelativeDir: String) -> GitIgnoreMatcher {
        GitIgnoreMatcher(rules: rules + Self.parse(contents: contents, baseRelativeDir: baseRelativeDir))
    }

    /// Returns `true` if `relativePath` (relative to project root, e.g. `"docs/build/out.md"`) is ignored.
    public func isIgnored(relativePath: String, isDirectory: Bool) -> Bool {
        let normalizedPath = Self.normalizeRelativePath(relativePath)
        guard !normalizedPath.isEmpty else { return false }

        var ignored = false
        for rule in rules {
            if rule.isDirectoryOnly && !isDirectory {
                continue
            }

            guard let pathWithinBase = Self.relativePath(normalizedPath, within: rule.baseRelativeDir) else {
                continue
            }

            if Self.matches(rule: rule, pathWithinBase: pathWithinBase) {
                ignored = !rule.isNegated
            }
        }
        return ignored
    }

    private static func relativePath(_ fullPath: String, within base: String) -> String? {
        if base.isEmpty { return fullPath }
        if fullPath == base { return "" }
        let prefix = base + "/"
        guard fullPath.hasPrefix(prefix) else { return nil }
        return String(fullPath.dropFirst(prefix.count))
    }

    private static func matches(rule: Rule, pathWithinBase: String) -> Bool {
        guard !pathWithinBase.isEmpty else { return false }

        if rule.isAnchored {
            return globMatch(pattern: rule.pattern, text: pathWithinBase)
        } else {
            let basename = (pathWithinBase as NSString).lastPathComponent
            if globMatch(pattern: rule.pattern, text: basename) {
                return true
            }
            return globMatch(pattern: rule.pattern, text: pathWithinBase)
        }
    }

    /// Lightweight glob matcher supporting `*`, `?`, and `**` without regex compilation overhead.
    static func globMatch(pattern: String, text: String) -> Bool {
        let p = Array(pattern)
        let t = Array(text)
        return matchSegments(p: p, pi: 0, t: t, ti: 0)
    }

    private static func matchSegments(p: [Character], pi: Int, t: [Character], ti: Int) -> Bool {
        var pi = pi
        var ti = ti

        while pi < p.count {
            if pi + 1 < p.count && p[pi] == "*" && p[pi + 1] == "*" {
                // Consume consecutive '*'
                var nextPi = pi + 2
                let consumeSlash = nextPi < p.count && p[nextPi] == "/"
                if consumeSlash {
                    nextPi += 1
                }

                // `**/` matches zero or more path segments; trailing `**` matches everything
                if nextPi == p.count {
                    return true
                }

                if matchSegments(p: p, pi: nextPi, t: t, ti: ti) {
                    return true
                }
                var scan = ti
                while scan < t.count {
                    if !consumeSlash || t[scan] == "/" {
                        let nextTi = consumeSlash ? scan + 1 : scan + 1
                        if matchSegments(p: p, pi: nextPi, t: t, ti: nextTi) {
                            return true
                        }
                    }
                    scan += 1
                }
                return false
            }

            if p[pi] == "*" {
                // Single `*` matches zero or more non-slash characters
                let nextPi = pi + 1
                var scan = ti
                while true {
                    if matchSegments(p: p, pi: nextPi, t: t, ti: scan) {
                        return true
                    }
                    if scan >= t.count || t[scan] == "/" {
                        return false
                    }
                    scan += 1
                }
            }

            guard ti < t.count else { return false }

            if p[pi] == "?" {
                guard t[ti] != "/" else { return false }
                pi += 1
                ti += 1
            } else if p[pi] == t[ti] {
                pi += 1
                ti += 1
            } else {
                return false
            }
        }

        return ti == t.count
    }

    static func normalizeRelativePath(_ path: String) -> String {
        path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
