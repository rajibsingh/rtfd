import Foundation

/// Pure, stateless UTF-16 text geometry, motion, text-object, and search helpers backing `ViKeyEngine`.
enum ViBufferScanner {
    static let delimiterPairs: [Character: (open: UInt16, close: UInt16)] = [
        "\"": (34, 34),
        "'": (39, 39),
        "`": (96, 96),
        "(": (40, 41), ")": (40, 41),
        "[": (91, 93), "]": (91, 93),
        "{": (123, 125), "}": (123, 125)
    ]

    // MARK: - Line Boundaries

    static func lineStartOffset(_ ns: NSString, containing offset: Int) -> Int {
        guard ns.length > 0 else { return 0 }
        let clamped = min(offset, ns.length)
        return ns.lineRange(for: NSRange(location: clamped, length: 0)).location
    }

    static func lineContentEnd(_ ns: NSString, containing offset: Int) -> Int {
        guard ns.length > 0 else { return 0 }
        let clamped = min(offset, ns.length)
        let range = ns.lineRange(for: NSRange(location: clamped, length: 0))
        var end = range.location + range.length
        while end > range.location {
            let u = ns.character(at: end - 1)
            if u == 10 || u == 13 { end -= 1 } else { break }
        }
        return end
    }

    static func firstNonWhitespaceOffset(_ ns: NSString, onLineContaining offset: Int) -> Int {
        let start = lineStartOffset(ns, containing: offset)
        let end = lineContentEnd(ns, containing: offset)
        var scan = start
        while scan < end {
            let u = ns.character(at: scan)
            if u == 32 || u == 9 { scan += 1 } else { break }
        }
        return scan
    }

    static func stepLeftWithinLine(_ ns: NSString, from offset: Int) -> Int {
        let start = lineStartOffset(ns, containing: offset)
        return max(start, offset - 1)
    }

    static func fullLineRange(_ ns: NSString, from a: Int, to b: Int) -> NSRange {
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let first = ns.lineRange(for: NSRange(location: min(a, b, ns.length), length: 0))
        let second = ns.lineRange(for: NSRange(location: min(max(a, b), ns.length), length: 0))
        return NSRange(location: first.location, length: (second.location + second.length) - first.location)
    }

    static func lastLineStartOffset(_ ns: NSString) -> Int {
        guard ns.length > 0 else { return 0 }
        let probe = max(0, ns.length - (ns.character(at: ns.length - 1) == 10 ? 2 : 1))
        return lineStartOffset(ns, containing: probe)
    }

    static func lineOffset(_ ns: NSString, oneBasedLine targetLine: Int) -> Int {
        var currentLine = 1
        var index = 0
        while currentLine < targetLine && index < ns.length {
            let r = ns.lineRange(for: NSRange(location: index, length: 0))
            let next = r.location + r.length
            if next >= ns.length { return r.location }
            index = next
            currentLine += 1
        }
        return min(index, ns.length)
    }

    static func moveVertical(
        _ ns: NSString,
        from cursor: Int,
        deltaLines: Int,
        preferredColumn: inout Int?
    ) -> Int {
        guard ns.length > 0, deltaLines != 0 else { return cursor }
        let startRange = ns.lineRange(for: NSRange(location: min(cursor, ns.length), length: 0))
        let col = preferredColumn ?? (cursor - startRange.location)
        preferredColumn = col

        var currentStart = startRange.location
        if deltaLines > 0 {
            for _ in 0..<deltaLines {
                let r = ns.lineRange(for: NSRange(location: currentStart, length: 0))
                let next = r.location + r.length
                if next >= ns.length { break }
                currentStart = next
            }
        } else {
            for _ in 0..<(-deltaLines) {
                if currentStart == 0 { break }
                let prevRange = ns.lineRange(for: NSRange(location: currentStart - 1, length: 0))
                currentStart = prevRange.location
            }
        }

        let targetContentEnd = lineContentEnd(ns, containing: currentStart)
        let maxCol = max(0, targetContentEnd - currentStart - (targetContentEnd > currentStart ? 1 : 0))
        return currentStart + min(col, maxCol)
    }

    // MARK: - Character & Document Search

    static func findCharacterOnLine(
        _ ns: NSString,
        from cursor: Int,
        target: Character,
        forward: Bool,
        till: Bool,
        count: Int
    ) -> Int? {
        guard let targetUnit = target.utf16.first else { return nil }
        let start = lineStartOffset(ns, containing: cursor)
        let end = lineContentEnd(ns, containing: cursor)
        var remaining = count

        if forward {
            var idx = cursor + 1
            while idx < end {
                if ns.character(at: idx) == targetUnit {
                    remaining -= 1
                    if remaining == 0 {
                        return till ? max(cursor, idx - 1) : idx
                    }
                }
                idx += 1
            }
        } else {
            var idx = cursor - 1
            while idx >= start {
                if ns.character(at: idx) == targetUnit {
                    remaining -= 1
                    if remaining == 0 {
                        return till ? min(cursor, idx + 1) : idx
                    }
                }
                idx -= 1
            }
        }
        return nil
    }

    static func findMatch(_ query: String, in ns: NSString, from cursor: Int, forward: Bool) -> Int? {
        guard !query.isEmpty, ns.length > 0 else { return nil }
        if forward {
            let start = min(ns.length, cursor + 1)
            let afterRange = NSRange(location: start, length: ns.length - start)
            let hit = ns.range(of: query, options: [.caseInsensitive], range: afterRange)
            if hit.location != NSNotFound { return hit.location }
            let wrapHit = ns.range(of: query, options: [.caseInsensitive], range: NSRange(location: 0, length: start))
            return wrapHit.location == NSNotFound ? nil : wrapHit.location
        } else {
            let beforeRange = NSRange(location: 0, length: min(cursor, ns.length))
            let hit = ns.range(of: query, options: [.caseInsensitive, .backwards], range: beforeRange)
            if hit.location != NSNotFound { return hit.location }
            let wrapStart = min(cursor, ns.length)
            let wrapHit = ns.range(
                of: query,
                options: [.caseInsensitive, .backwards],
                range: NSRange(location: wrapStart, length: ns.length - wrapStart)
            )
            return wrapHit.location == NSNotFound ? nil : wrapHit.location
        }
    }

    // MARK: - Word & Text Object Ranges

    static func nextWordStart(_ ns: NSString, from offset: Int) -> Int {
        let len = ns.length
        guard offset < len else { return len }
        var i = offset
        let initialClass = charClass(ns.character(at: i))
        if initialClass != 0 {
            while i < len && charClass(ns.character(at: i)) == initialClass { i += 1 }
        }
        while i < len && charClass(ns.character(at: i)) == 0 { i += 1 }
        return min(i, max(0, len - 1))
    }

    static func previousWordStart(_ ns: NSString, from offset: Int) -> Int {
        guard offset > 0 else { return 0 }
        var i = min(offset - 1, ns.length - 1)
        while i > 0 && charClass(ns.character(at: i)) == 0 { i -= 1 }
        let targetClass = charClass(ns.character(at: i))
        while i > 0 && charClass(ns.character(at: i - 1)) == targetClass { i -= 1 }
        return i
    }

    static func nextWordEnd(_ ns: NSString, from offset: Int) -> Int {
        let len = ns.length
        guard offset + 1 < len else { return max(0, len - 1) }
        var i = offset + 1
        while i < len && charClass(ns.character(at: i)) == 0 { i += 1 }
        guard i < len else { return max(0, len - 1) }
        let cls = charClass(ns.character(at: i))
        while i + 1 < len && charClass(ns.character(at: i + 1)) == cls { i += 1 }
        return i
    }

    static func resolveTextObject(char ch: Character, inner: Bool, ns: NSString, cursor: Int) -> NSRange? {
        guard ns.length > 0 else { return nil }
        let pos = min(cursor, ns.length - 1)

        if ch == "w" {
            return wordObjectRange(ns: ns, at: pos, inner: inner)
        }

        guard let pair = delimiterPairs[ch] else { return nil }

        if pair.open == pair.close {
            let lineStart = lineStartOffset(ns, containing: pos)
            let lineEnd = lineContentEnd(ns, containing: pos)
            var quoteIndices: [Int] = []
            for idx in lineStart..<lineEnd where ns.character(at: idx) == pair.open {
                quoteIndices.append(idx)
            }
            guard quoteIndices.count >= 2 else { return nil }
            for i in stride(from: 0, to: quoteIndices.count - 1, by: 2) {
                let openIdx = quoteIndices[i]
                let closeIdx = quoteIndices[i + 1]
                if pos <= closeIdx {
                    let start = inner ? openIdx + 1 : openIdx
                    let end = inner ? closeIdx : closeIdx + 1
                    return NSRange(location: start, length: max(0, end - start))
                }
            }
            return nil
        }

        var depth = 0
        var openIdx: Int?
        var i = pos
        while i >= 0 {
            let u = ns.character(at: i)
            if u == pair.close && i != pos {
                depth += 1
            } else if u == pair.open {
                if depth == 0 {
                    openIdx = i
                    break
                }
                depth -= 1
            }
            i -= 1
        }
        guard let startDelim = openIdx else { return nil }

        depth = 0
        var closeIdx: Int?
        var j = startDelim + 1
        while j < ns.length {
            let u = ns.character(at: j)
            if u == pair.open {
                depth += 1
            } else if u == pair.close {
                if depth == 0 {
                    closeIdx = j
                    break
                }
                depth -= 1
            }
            j += 1
        }
        guard let endDelim = closeIdx else { return nil }

        let start = inner ? startDelim + 1 : startDelim
        let end = inner ? endDelim : endDelim + 1
        return NSRange(location: start, length: max(0, end - start))
    }

    private static func wordObjectRange(ns: NSString, at pos: Int, inner: Bool) -> NSRange {
        let len = ns.length
        let isWord = isWordUnit(ns.character(at: pos))
        var start = pos
        while start > 0 && isWordUnit(ns.character(at: start - 1)) == isWord && ns.character(at: start - 1) != 10 {
            start -= 1
        }
        var end = pos + 1
        while end < len && isWordUnit(ns.character(at: end)) == isWord && ns.character(at: end) != 10 {
            end += 1
        }
        if !inner {
            while end < len && (ns.character(at: end) == 32 || ns.character(at: end) == 9) {
                end += 1
            }
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    static func isWordUnit(_ u: UInt16) -> Bool {
        (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95
    }

    /// 0 = whitespace, 1 = word char, 2 = punctuation
    static func charClass(_ u: UInt16) -> Int {
        if u == 32 || u == 9 || u == 10 || u == 13 { return 0 }
        if isWordUnit(u) { return 1 }
        return 2
    }
}
