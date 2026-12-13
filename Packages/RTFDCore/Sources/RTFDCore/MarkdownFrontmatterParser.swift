import Foundation

/// A single key-value entry parsed from a Markdown document's leading YAML frontmatter block.
public struct FrontmatterEntry: Equatable, Hashable, Codable, Sendable {
    public let key: String
    public let value: String

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }
}

/// Result of splitting a Markdown document into optional leading YAML frontmatter and body Markdown.
public struct ParsedMarkdownDocument: Equatable, Hashable, Sendable {
    public let frontmatter: [FrontmatterEntry]
    public let body: String
    /// UTF-16 offset in the original Markdown string where `body` begins (0 when no frontmatter exists).
    public let bodyUTF16Offset: Int

    public init(frontmatter: [FrontmatterEntry], body: String, bodyUTF16Offset: Int = 0) {
        self.frontmatter = frontmatter
        self.body = body
        self.bodyUTF16Offset = bodyUTF16Offset
    }
}

/// Extracts leading YAML frontmatter delimited by `---` lines from a Markdown document.
public enum MarkdownFrontmatterParser {
    public static func parse(_ markdown: String) -> ParsedMarkdownDocument {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)

        guard let firstLine = lines.first,
              firstLine.trimmingCharacters(in: .whitespaces) == "---"
        else {
            return ParsedMarkdownDocument(frontmatter: [], body: markdown, bodyUTF16Offset: 0)
        }

        var closingIndex: Int?
        for idx in 1..<lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                closingIndex = idx
                break
            }
        }

        guard let endIdx = closingIndex, endIdx > 1 else {
            return ParsedMarkdownDocument(frontmatter: [], body: markdown, bodyUTF16Offset: 0)
        }

        let yamlLines = lines[1..<endIdx].map(String.init)
        let entries = parseSimpleYAML(yamlLines)
        guard !entries.isEmpty else {
            return ParsedMarkdownDocument(frontmatter: [], body: markdown, bodyUTF16Offset: 0)
        }

        let remainingLines = lines[(endIdx + 1)...]
        let body = remainingLines.joined(separator: "\n")

        // Compute exact UTF-16 offset of body inside original `markdown` (handling both LF and CRLF)
        let lineCountToSkip = endIdx + 1
        var cursor = markdown.startIndex
        var linesSkipped = 0
        while linesSkipped < lineCountToSkip && cursor < markdown.endIndex {
            if markdown[cursor] == "\n" {
                linesSkipped += 1
            }
            cursor = markdown.index(after: cursor)
        }
        let utf16Offset = markdown.utf16.distance(from: markdown.startIndex, to: cursor)
        return ParsedMarkdownDocument(frontmatter: entries, body: body, bodyUTF16Offset: utf16Offset)
    }

    private static func parseSimpleYAML(_ lines: [String]) -> [FrontmatterEntry] {
        var entries: [FrontmatterEntry] = []
        var currentKey: String?
        var currentValues: [String] = []

        func flushCurrent() {
            if let key = currentKey {
                let joined = currentValues
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .joined(separator: ", ")
                entries.append(FrontmatterEntry(key: key, value: joined))
                currentKey = nil
                currentValues = []
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            // Indented list item (e.g. "  - swift") or continuation line
            if (line.hasPrefix(" ") || line.hasPrefix("\t")) && currentKey != nil {
                if trimmed.hasPrefix("- ") {
                    currentValues.append(stripQuotes(String(trimmed.dropFirst(2))))
                } else {
                    currentValues.append(stripQuotes(trimmed))
                }
                continue
            }

            // Top-level "key: value"
            if let colonIndex = line.firstIndex(of: ":") {
                let key = line[..<colonIndex].trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { continue }
                flushCurrent()

                let rawValue = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
                currentKey = key
                if !rawValue.isEmpty {
                    if rawValue.hasPrefix("[") && rawValue.hasSuffix("]") {
                        let inner = String(rawValue.dropFirst().dropLast())
                        let items = inner.split(separator: ",").map { stripQuotes(String($0).trimmingCharacters(in: .whitespaces)) }
                        currentValues = items
                    } else {
                        currentValues = [stripQuotes(rawValue)]
                    }
                }
            }
        }

        flushCurrent()
        return entries
    }

    private static func stripQuotes(_ value: String) -> String {
        if value.count >= 2 {
            if (value.hasPrefix("\"") && value.hasSuffix("\"")) ||
               (value.hasPrefix("'") && value.hasSuffix("'"))
            {
                return String(value.dropFirst().dropLast())
            }
        }
        return value
    }
}
