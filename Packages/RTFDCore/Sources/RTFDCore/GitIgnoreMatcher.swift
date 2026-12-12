import Foundation

/// Evaluates `.gitignore` rules relative to the directory containing each `.gitignore` file.
/// Pre-encodes rule patterns as UTF-8 bytes at parse time to avoid per-file heap allocations during tree scans.
public struct GitIgnoreMatcher: Sendable {
    public struct Rule: Sendable, Hashable {
        public let pattern: String
        public let baseRelativeDir: String
        public let isNegated: Bool
        public let isDirectoryOnly: Bool
        public let isAnchored: Bool

        fileprivate let patternBytes: [UInt8]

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
            self.patternBytes = Array(pattern.utf8)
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
            while line.hasSuffix(" ") && !line.hasSuffix("\\ ") {
                line.removeLast()
            }
            if line.isEmpty || line.hasPrefix("#") { continue }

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
        guard !rules.isEmpty else { return false }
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

    private static func relativePath(_ fullPath: String, within base: String) -> Substring? {
        if base.isEmpty { return fullPath[...] }
        if fullPath == base { return "" }
        guard fullPath.count > base.count,
              fullPath.hasPrefix(base),
              fullPath[fullPath.index(fullPath.startIndex, offsetBy: base.count)] == "/"
        else { return nil }
        let start = fullPath.index(fullPath.startIndex, offsetBy: base.count + 1)
        return fullPath[start...]
    }

    private static func matches(rule: Rule, pathWithinBase: Substring) -> Bool {
        guard !pathWithinBase.isEmpty else { return false }

        if rule.isAnchored {
            return globMatchBytes(pattern: rule.patternBytes, text: pathWithinBase.utf8)
        } else {
            let basename: Substring
            if let lastSlash = pathWithinBase.lastIndex(of: "/") {
                basename = pathWithinBase[pathWithinBase.index(after: lastSlash)...]
            } else {
                basename = pathWithinBase
            }
            if globMatchBytes(pattern: rule.patternBytes, text: basename.utf8) {
                return true
            }
            return globMatchBytes(pattern: rule.patternBytes, text: pathWithinBase.utf8)
        }
    }

    /// Zero-allocation UTF-8 glob matcher supporting `*`, `?`, and `**`.
    static func globMatch(pattern: String, text: String) -> Bool {
        globMatchBytes(pattern: Array(pattern.utf8), text: text.utf8)
    }

    private static func globMatchBytes(pattern p: [UInt8], text: Substring.UTF8View) -> Bool {
        matchSegments(p: p, pi: 0, t: text, ti: text.startIndex)
    }

    private static func globMatchBytes(pattern p: [UInt8], text: String.UTF8View) -> Bool {
        matchSegments(p: p, pi: 0, t: text, ti: text.startIndex)
    }

    private static let starByte: UInt8 = 42       // '*'
    private static let questionByte: UInt8 = 63   // '?'
    private static let slashByte: UInt8 = 47      // '/'

    private static func matchSegments<C: BidirectionalCollection>(
        p: [UInt8],
        pi: Int,
        t: C,
        ti: C.Index
    ) -> Bool where C.Element == UInt8 {
        var pi = pi
        var ti = ti

        while pi < p.count {
            if pi + 1 < p.count && p[pi] == starByte && p[pi + 1] == starByte {
                var nextPi = pi + 2
                let consumeSlash = nextPi < p.count && p[nextPi] == slashByte
                if consumeSlash {
                    nextPi += 1
                }

                if nextPi == p.count {
                    return true
                }

                if matchSegments(p: p, pi: nextPi, t: t, ti: ti) {
                    return true
                }
                var scan = ti
                while scan < t.endIndex {
                    let nextTi = t.index(after: scan)
                    if !consumeSlash || t[scan] == slashByte {
                        if matchSegments(p: p, pi: nextPi, t: t, ti: nextTi) {
                            return true
                        }
                    }
                    scan = nextTi
                }
                return false
            }

            if p[pi] == starByte {
                let nextPi = pi + 1
                var scan = ti
                while true {
                    if matchSegments(p: p, pi: nextPi, t: t, ti: scan) {
                        return true
                    }
                    if scan == t.endIndex || t[scan] == slashByte {
                        return false
                    }
                    scan = t.index(after: scan)
                }
            }

            guard ti < t.endIndex else { return false }

            if p[pi] == questionByte {
                guard t[ti] != slashByte else { return false }
                pi += 1
                ti = t.index(after: ti)
            } else if p[pi] == t[ti] {
                pi += 1
                ti = t.index(after: ti)
            } else {
                return false
            }
        }

        return ti == t.endIndex
    }

    static func normalizeRelativePath(_ path: String) -> String {
        var start = path.startIndex
        var end = path.endIndex
        while start < end && path[start] == "/" {
            start = path.index(after: start)
        }
        while end > start && path[path.index(before: end)] == "/" {
            end = path.index(before: end)
        }
        return start == path.startIndex && end == path.endIndex ? path : String(path[start..<end])
    }
}
