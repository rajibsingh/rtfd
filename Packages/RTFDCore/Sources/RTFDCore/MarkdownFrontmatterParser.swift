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
        // O(1) fast path: skip full-document scanning/allocations whenever the first line isn't `---`
        guard let firstLineSlice = nextLine(in: markdown, from: markdown.startIndex),
              isDelimiter(firstLineSlice.content, allowingEllipsis: false)
        else {
            return ParsedMarkdownDocument(frontmatter: [], body: markdown, bodyUTF16Offset: 0)
        }

        // Scan only the frontmatter header lines without splitting or copying the document body
        var yamlLines: [String] = []
        var cursor = firstLineSlice.nextStart
        var bodyStartIndex: String.Index?

        while cursor < markdown.endIndex {
            guard let line = nextLine(in: markdown, from: cursor) else { break }
            if isDelimiter(line.content, allowingEllipsis: true) {
                bodyStartIndex = line.nextStart
                break
            }
            yamlLines.append(String(line.content))
            cursor = line.nextStart
        }

        guard let bodyStart = bodyStartIndex, !yamlLines.isEmpty else {
            return ParsedMarkdownDocument(frontmatter: [], body: markdown, bodyUTF16Offset: 0)
        }

        let entries = parseSimpleYAML(yamlLines)
        guard !entries.isEmpty else {
            return ParsedMarkdownDocument(frontmatter: [], body: markdown, bodyUTF16Offset: 0)
        }

        let utf16Offset = markdown.utf16.distance(from: markdown.startIndex, to: bodyStart)
        let bodySlice = markdown[bodyStart...]
        let body = bodySlice.utf8.contains(13)
            ? bodySlice.replacingOccurrences(of: "\r\n", with: "\n")
            : String(bodySlice)
        return ParsedMarkdownDocument(frontmatter: entries, body: body, bodyUTF16Offset: utf16Offset)
    }

    private static func nextLine(
        in text: String,
        from start: String.Index
    ) -> (content: Substring, nextStart: String.Index)? {
        guard start < text.endIndex else { return nil }
        var end = start
        while end < text.endIndex && text[end] != "\n" && text[end] != "\r" && text[end] != "\r\n" {
            end = text.index(after: end)
        }
        let content = text[start..<end]
        var nextStart = end
        if nextStart < text.endIndex {
            // Note: in Swift, "\r\n" is a single extended grapheme cluster Character
            nextStart = text.index(after: nextStart)
        }
        return (content, nextStart)
    }

    private static func isDelimiter(_ line: Substring, allowingEllipsis: Bool) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed == "---" || (allowingEllipsis && trimmed == "...")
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
