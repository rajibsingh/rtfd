import Foundation

/// Hit metadata reported by the formatted Markdown preview when the user invokes "Edit Here".
public struct PreviewClickHit: Equatable, Sendable {
    /// True when the user right-clicked inside the rendered YAML frontmatter card.
    public let isFrontmatter: Bool
    /// True for non-text blocks (Mermaid diagrams, display LaTeX math, images) where cursor should land at block start.
    public let isBlockStartOnly: Bool
    /// UTF-16 character offset of the enclosing top-level Markdown block inside the frontmatter-stripped body.
    public let blockBodyUTF16Offset: Int
    /// UTF-16 length of the enclosing top-level Markdown block (0 if unknown).
    public let blockBodyUTF16Length: Int
    /// Short text immediately preceding the clicked caret inside the clicked DOM text node.
    public let beforeText: String
    /// Short text immediately following the clicked caret inside the clicked DOM text node.
    public let afterText: String

    public init(
        isFrontmatter: Bool = false,
        isBlockStartOnly: Bool = false,
        blockBodyUTF16Offset: Int,
        blockBodyUTF16Length: Int = 0,
        beforeText: String = "",
        afterText: String = ""
    ) {
        self.isFrontmatter = isFrontmatter
        self.isBlockStartOnly = isBlockStartOnly
        self.blockBodyUTF16Offset = blockBodyUTF16Offset
        self.blockBodyUTF16Length = blockBodyUTF16Length
        self.beforeText = beforeText
        self.afterText = afterText
    }
}

/// Maps a right-click location in the formatted Markdown preview back to an exact UTF-16 offset
/// in the raw Markdown document (accounting for YAML frontmatter and inline syntax).
public enum MarkdownSourceMapper {
    public static func resolveUTF16Offset(
        in fullMarkdown: String,
        hit: PreviewClickHit
    ) -> Int {
        let nsFull = fullMarkdown as NSString
        let totalLength = nsFull.length
        guard totalLength > 0 else { return 0 }

        if hit.isFrontmatter {
            return 0
        }

        let parsed = MarkdownFrontmatterParser.parse(fullMarkdown)
        let blockStart = max(0, min(totalLength, parsed.bodyUTF16Offset + max(0, hit.blockBodyUTF16Offset)))

        if hit.isBlockStartOnly {
            return blockStart
        }

        let rawBlockEnd: Int
        if hit.blockBodyUTF16Length > 0 {
            rawBlockEnd = min(totalLength, blockStart + hit.blockBodyUTF16Length)
        } else {
            rawBlockEnd = min(totalLength, blockStart + 2048)
        }
        guard rawBlockEnd > blockStart else { return blockStart }

        let searchRange = NSRange(location: blockStart, length: rawBlockEnd - blockStart)
        let before = hit.beforeText
        let after = hit.afterText

        // 1. Exact match on combined `before + after`
        let combined = before + after
        if !combined.isEmpty {
            let match = nsFull.range(of: combined, options: [], range: searchRange)
            if match.location != NSNotFound {
                return min(totalLength, match.location + (before as NSString).length)
            }
        }

        // 2. Match suffix of `before` (handles caret right after formatted span)
        let trimmedBefore = trimAnchor(before, fromEnd: true)
        if !trimmedBefore.isEmpty {
            let match = nsFull.range(of: trimmedBefore, options: [], range: searchRange)
            if match.location != NSNotFound {
                return min(totalLength, match.location + match.length)
            }
        }

        // 3. Match prefix of `after` (handles caret at start of word/span)
        let trimmedAfter = trimAnchor(after, fromEnd: false)
        if !trimmedAfter.isEmpty {
            let match = nsFull.range(of: trimmedAfter, options: [], range: searchRange)
            if match.location != NSNotFound {
                return match.location
            }
        }

        // 4. Case-insensitive fallback on shortest non-empty word
        if let word = firstSignificantWord(in: after) ?? lastSignificantWord(in: before) {
            let match = nsFull.range(of: word, options: [.caseInsensitive], range: searchRange)
            if match.location != NSNotFound {
                return match.location
            }
        }

        return blockStart
    }

    private static func trimAnchor(_ text: String, fromEnd: Bool) -> String {
        let collapsed = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "" }
        if collapsed.count <= 24 { return collapsed }
        return fromEnd ? String(collapsed.suffix(24)) : String(collapsed.prefix(24))
    }

    private static func firstSignificantWord(in text: String) -> String? {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .first { $0.count >= 2 }
    }

    private static func lastSignificantWord(in text: String) -> String? {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .last { $0.count >= 2 }
    }
}
