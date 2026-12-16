import Foundation

/// Pure-Swift Core `vi` modal editing state machine operating on UTF-16 offsets (matching `NSTextView`).
public struct ViKeyEngine: Sendable {
    private enum Operator: String, Sendable {
        case delete = "d"
        case change = "c"
        case yank = "y"
    }

    private enum PendingPrefix: Equatable, Sendable {
        case g
        case findChar(forward: Bool, till: Bool)
        case textObject(inner: Bool)
    }

    private struct MotionResult {
        let target: Int
        let inclusive: Bool
        let linewise: Bool
    }

    public private(set) var mode: ViMode = .normal
    public private(set) var searchQuery: String = ""
    public private(set) var lastSearchQuery: String = ""
    public private(set) var yankRegister: String = ""
    public private(set) var yankIsLinewise: Bool = false

    private var countPrefix: String = ""
    private var pendingOperator: Operator?
    private var pendingPrefix: PendingPrefix?
    private var visualAnchor: Int?
    private var preferredColumn: Int?

    public init(initialMode: ViMode = .normal) {
        self.mode = initialMode
    }

    public var pendingCommandDisplay: String {
        var parts = countPrefix
        if let op = pendingOperator {
            parts += op.rawValue
        }
        if let prefix = pendingPrefix {
            switch prefix {
            case .g: parts += "g"
            case .findChar(let fwd, let till):
                parts += fwd ? (till ? "t" : "f") : (till ? "T" : "F")
            case .textObject(let inner):
                parts += inner ? "i" : "a"
            }
        }
        return parts
    }

    public mutating func reset(to newMode: ViMode = .normal) {
        mode = newMode
        clearPendingState()
        visualAnchor = nil
        preferredColumn = nil
    }

    private mutating func clearPendingState() {
        countPrefix = ""
        pendingOperator = nil
        pendingPrefix = nil
    }

    /// Processes a single key event against the current document `text` and UTF-16 `selection`.
    public mutating func handleKey(
        _ input: ViKeyInput,
        text: String,
        selectionLocation: Int,
        selectionLength: Int
    ) -> ViAction {
        handleKey(input, textNSString: text as NSString, selectionLocation: selectionLocation, selectionLength: selectionLength)
    }

    /// Zero-copy overload operating directly on an `NSString` backing store (such as `NSTextStorage.string`).
    public mutating func handleKey(
        _ input: ViKeyInput,
        textNSString ns: NSString,
        selectionLocation: Int,
        selectionLength: Int
    ) -> ViAction {
        // Always let Command shortcuts (⌘S, ⌘C, ⌘V, ⌘/, ⌘F, ⌘W, etc.) pass through to macOS
        if input.modifiers.contains(.command) {
            return .passthroughToEditor
        }

        let isEscape = input.keyCode == ViKeyInput.escapeKeyCode ||
            (input.modifiers.contains(.control) && input.characters == "[")

        switch mode {
        case .insert:
            if isEscape {
                mode = .normal
                clearPendingState()
                preferredColumn = nil
                let clamped = min(selectionLocation, ns.length)
                return .moveCursor(utf16Offset: ViBufferScanner.stepLeftWithinLine(ns, from: clamped))
            }
            return .passthroughToEditor

        case .search:
            return handleSearchMode(input, isEscape: isEscape, ns: ns, cursor: selectionLocation)

        case .normal:
            if isEscape {
                clearPendingState()
                return .handled
            }
            return handleNormalMode(input, ns: ns, cursor: selectionLocation)

        case .visual, .visualLine:
            if isEscape {
                mode = .normal
                clearPendingState()
                let anchor = visualAnchor ?? selectionLocation
                visualAnchor = nil
                return .moveCursor(utf16Offset: min(anchor, ns.length))
            }
            return handleVisualMode(input, ns: ns, selectionLocation: selectionLocation, selectionLength: selectionLength)
        }
    }

    // MARK: - Search Mode (`/`)

    private mutating func handleSearchMode(
        _ input: ViKeyInput,
        isEscape: Bool,
        ns: NSString,
        cursor: Int
    ) -> ViAction {
        if isEscape {
            mode = .normal
            searchQuery = ""
            return .handled
        }

        if input.keyCode == ViKeyInput.returnKeyCode {
            let query = searchQuery
            mode = .normal
            if !query.isEmpty {
                lastSearchQuery = query
                if let found = ViBufferScanner.findMatch(query, in: ns, from: cursor, forward: true) {
                    return .moveCursor(utf16Offset: found)
                }
                return .beep
            }
            return .handled
        }

        if input.keyCode == ViKeyInput.deleteKeyCode {
            if !searchQuery.isEmpty {
                searchQuery.removeLast()
            } else {
                mode = .normal
            }
            return .handled
        }

        if !input.characters.isEmpty && !input.modifiers.contains(.control) {
            searchQuery += input.characters
            return .handled
        }

        return .handled
    }

    // MARK: - Normal Mode

    private mutating func handleNormalMode(_ input: ViKeyInput, ns: NSString, cursor rawCursor: Int) -> ViAction {
        let len = ns.length
        let cursor = max(0, min(rawCursor, len))

        if input.modifiers.contains(.control) {
            switch input.characters.lowercased() {
            case "r":
                clearPendingState()
                return .redo
            case "d":
                let count = consumeCount()
                clearPendingState()
                return .moveCursor(utf16Offset: ViBufferScanner.moveVertical(ns, from: cursor, deltaLines: 15 * count, preferredColumn: &preferredColumn))
            case "u":
                let count = consumeCount()
                clearPendingState()
                return .moveCursor(utf16Offset: ViBufferScanner.moveVertical(ns, from: cursor, deltaLines: -15 * count, preferredColumn: &preferredColumn))
            default:
                return .handled
            }
        }

        guard let ch = input.characters.first else {
            return .handled
        }

        if let prefix = pendingPrefix {
            pendingPrefix = nil
            return handlePendingPrefix(prefix, char: ch, ns: ns, cursor: cursor)
        }

        if ch.isASCII && ch.isNumber && (ch != "0" || !countPrefix.isEmpty) {
            countPrefix.append(ch)
            return .handled
        }

        if let op = pendingOperator {
            if (op == .delete && ch == "d") || (op == .change && ch == "c") || (op == .yank && ch == "y") {
                let count = consumeCount()
                clearPendingState()
                return applyLinewiseOperator(op, ns: ns, cursor: cursor, lineCount: count)
            }
            if ch == "i" || ch == "a" {
                pendingPrefix = .textObject(inner: ch == "i")
                return .handled
            }
        }

        switch ch {
        case "g":
            pendingPrefix = .g
            return .handled
        case "f":
            pendingPrefix = .findChar(forward: true, till: false)
            return .handled
        case "F":
            pendingPrefix = .findChar(forward: false, till: false)
            return .handled
        case "t":
            pendingPrefix = .findChar(forward: true, till: true)
            return .handled
        case "T":
            pendingPrefix = .findChar(forward: false, till: true)
            return .handled
        default:
            break
        }

        if pendingOperator == nil {
            switch ch {
            case "d":
                pendingOperator = .delete
                return .handled
            case "c":
                pendingOperator = .change
                return .handled
            case "y":
                pendingOperator = .yank
                return .handled
            default:
                break
            }
        }

        if let motionResult = resolveMotion(ch, ns: ns, cursor: cursor, count: peekCount()) {
            let op = pendingOperator
            clearPendingState()
            if let op {
                return applyOperator(op, over: motionResult, ns: ns, cursor: cursor)
            }
            return .moveCursor(utf16Offset: motionResult.target)
        }

        if pendingOperator != nil {
            clearPendingState()
            return .beep
        }

        let count = consumeCount()
        clearPendingState()

        switch ch {
        case "i":
            mode = .insert
            return .moveCursor(utf16Offset: cursor)

        case "I":
            mode = .insert
            return .moveCursor(utf16Offset: ViBufferScanner.firstNonWhitespaceOffset(ns, onLineContaining: cursor))

        case "a":
            mode = .insert
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            return .moveCursor(utf16Offset: cursor < lineEnd ? cursor + 1 : cursor)

        case "A":
            mode = .insert
            return .moveCursor(utf16Offset: ViBufferScanner.lineContentEnd(ns, containing: cursor))

        case "o":
            mode = .insert
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            return .replaceRange(location: lineEnd, length: 0, replacement: "\n", cursorAfter: lineEnd + 1)

        case "O":
            mode = .insert
            let lineStart = ViBufferScanner.lineStartOffset(ns, containing: cursor)
            return .replaceRange(location: lineStart, length: 0, replacement: "\n", cursorAfter: lineStart)

        case "v":
            mode = .visual
            visualAnchor = cursor
            return .selectRange(location: cursor, length: cursor < len ? 1 : 0)

        case "V":
            mode = .visualLine
            visualAnchor = cursor
            let range = ViBufferScanner.fullLineRange(ns, from: cursor, to: cursor)
            return .selectRange(location: range.location, length: range.length)

        case "x":
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            guard cursor < lineEnd else { return .handled }
            let delLen = min(count, lineEnd - cursor)
            yankRegister = ns.substring(with: NSRange(location: cursor, length: delLen))
            yankIsLinewise = false
            return .replaceRange(location: cursor, length: delLen, replacement: "", cursorAfter: cursor)

        case "D":
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            guard cursor < lineEnd else { return .handled }
            let delLen = lineEnd - cursor
            yankRegister = ns.substring(with: NSRange(location: cursor, length: delLen))
            yankIsLinewise = false
            return .replaceRange(location: cursor, length: delLen, replacement: "", cursorAfter: cursor)

        case "C":
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            let delLen = max(0, lineEnd - cursor)
            yankRegister = ns.substring(with: NSRange(location: cursor, length: delLen))
            yankIsLinewise = false
            mode = .insert
            return .replaceRange(location: cursor, length: delLen, replacement: "", cursorAfter: cursor)

        case "p":
            return paste(ns: ns, cursor: cursor, after: true)

        case "P":
            return paste(ns: ns, cursor: cursor, after: false)

        case "J":
            let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
            let nextLineStart = lineRange.location + lineRange.length
            guard nextLineStart < len else { return .handled }
            let contentEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            var scan = nextLineStart
            while scan < len {
                let unit = ns.character(at: scan)
                if unit == 32 || unit == 9 { scan += 1 } else { break }
            }
            return .replaceRange(location: contentEnd, length: scan - contentEnd, replacement: " ", cursorAfter: contentEnd)

        case "u":
            return .undo

        case "/":
            mode = .search
            searchQuery = ""
            return .handled

        case "n", "N":
            guard !lastSearchQuery.isEmpty else { return .beep }
            if let found = ViBufferScanner.findMatch(lastSearchQuery, in: ns, from: cursor, forward: ch == "n") {
                return .moveCursor(utf16Offset: found)
            }
            return .beep

        default:
            return .handled
        }
    }

    // MARK: - Visual & Visual-Line Modes

    private mutating func handleVisualMode(
        _ input: ViKeyInput,
        ns: NSString,
        selectionLocation: Int,
        selectionLength: Int
    ) -> ViAction {
        let len = ns.length
        let anchor = min(visualAnchor ?? selectionLocation, len)
        let head = (selectionLocation == anchor)
            ? min(len, selectionLocation + max(0, selectionLength - 1))
            : selectionLocation

        guard let ch = input.characters.first else { return .handled }

        if let prefix = pendingPrefix {
            pendingPrefix = nil
            if prefix == .g && ch == "g" {
                return visualSelectionAction(ns: ns, anchor: anchor, head: 0)
            }
            if case .findChar(let forward, let till) = prefix,
               let target = ViBufferScanner.findCharacterOnLine(ns, from: head, target: ch, forward: forward, till: till, count: 1)
            {
                return visualSelectionAction(ns: ns, anchor: anchor, head: target)
            }
            return .beep
        }

        if ch == "g" {
            pendingPrefix = .g
            return .handled
        }
        if ch == "f" || ch == "F" || ch == "t" || ch == "T" {
            pendingPrefix = .findChar(forward: ch == "f" || ch == "t", till: ch == "t" || ch == "T")
            return .handled
        }

        if (ch == "v" && mode == .visual) || (ch == "V" && mode == .visualLine) {
            mode = .normal
            visualAnchor = nil
            return .moveCursor(utf16Offset: head)
        }
        if ch == "V" && mode == .visual {
            mode = .visualLine
            return visualSelectionAction(ns: ns, anchor: anchor, head: head)
        }
        if ch == "v" && mode == .visualLine {
            mode = .visual
            return visualSelectionAction(ns: ns, anchor: anchor, head: head)
        }

        if ch == "d" || ch == "x" || ch == "c" || ch == "y" {
            let range = NSRange(location: selectionLocation, length: selectionLength)
            yankRegister = ns.substring(with: range)
            yankIsLinewise = (mode == .visualLine)
            visualAnchor = nil

            if ch == "y" {
                mode = .normal
                return .moveCursor(utf16Offset: range.location)
            }
            mode = (ch == "c") ? .insert : .normal
            return .replaceRange(location: range.location, length: range.length, replacement: "", cursorAfter: range.location)
        }

        if let motion = resolveMotion(ch, ns: ns, cursor: head, count: 1) {
            return visualSelectionAction(ns: ns, anchor: anchor, head: motion.target)
        }

        return .handled
    }

    private func visualSelectionAction(ns: NSString, anchor: Int, head: Int) -> ViAction {
        if mode == .visualLine {
            let range = ViBufferScanner.fullLineRange(ns, from: anchor, to: head)
            return .selectRange(location: range.location, length: range.length)
        } else {
            let start = min(anchor, head)
            let end = min(ns.length, max(anchor, head) + 1)
            return .selectRange(location: start, length: max(0, end - start))
        }
    }

    // MARK: - Pending Prefixes & Motions

    private mutating func handlePendingPrefix(
        _ prefix: PendingPrefix,
        char ch: Character,
        ns: NSString,
        cursor: Int
    ) -> ViAction {
        switch prefix {
        case .g:
            guard ch == "g" else {
                clearPendingState()
                return .beep
            }
            let targetLine = countPrefix.isEmpty ? 1 : max(1, Int(countPrefix) ?? 1)
            let op = pendingOperator
            clearPendingState()
            let target = ViBufferScanner.lineOffset(ns, oneBasedLine: targetLine)
            if let op {
                let range = ViBufferScanner.fullLineRange(ns, from: cursor, to: target)
                return applyOperatorRange(op, range: range, linewise: true, ns: ns)
            }
            preferredColumn = nil
            return .moveCursor(utf16Offset: target)

        case .findChar(let forward, let till):
            let count = consumeCount()
            let op = pendingOperator
            clearPendingState()
            guard let target = ViBufferScanner.findCharacterOnLine(ns, from: cursor, target: ch, forward: forward, till: till, count: count) else {
                return .beep
            }
            if let op {
                let start = min(cursor, target)
                let end = min(ns.length, max(cursor, target) + (forward ? 1 : 0))
                return applyOperatorRange(op, range: NSRange(location: start, length: max(0, end - start)), linewise: false, ns: ns)
            }
            preferredColumn = nil
            return .moveCursor(utf16Offset: target)

        case .textObject(let inner):
            let op = pendingOperator
            clearPendingState()
            guard let op,
                  let range = ViBufferScanner.resolveTextObject(char: ch, inner: inner, ns: ns, cursor: cursor)
            else {
                return .beep
            }
            return applyOperatorRange(op, range: range, linewise: false, ns: ns)
        }
    }

    private mutating func resolveMotion(_ ch: Character, ns: NSString, cursor: Int, count: Int) -> MotionResult? {
        switch ch {
        case "h":
            preferredColumn = nil
            let lineStart = ViBufferScanner.lineStartOffset(ns, containing: cursor)
            return MotionResult(target: max(lineStart, cursor - count), inclusive: false, linewise: false)

        case "l":
            preferredColumn = nil
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            let maxCol = max(ViBufferScanner.lineStartOffset(ns, containing: cursor), lineEnd - 1)
            return MotionResult(target: min(maxCol, cursor + count), inclusive: false, linewise: false)

        case "j":
            let target = ViBufferScanner.moveVertical(ns, from: cursor, deltaLines: count, preferredColumn: &preferredColumn)
            return MotionResult(target: target, inclusive: true, linewise: true)

        case "k":
            let target = ViBufferScanner.moveVertical(ns, from: cursor, deltaLines: -count, preferredColumn: &preferredColumn)
            return MotionResult(target: target, inclusive: true, linewise: true)

        case "0":
            preferredColumn = nil
            return MotionResult(target: ViBufferScanner.lineStartOffset(ns, containing: cursor), inclusive: false, linewise: false)

        case "^":
            preferredColumn = nil
            return MotionResult(target: ViBufferScanner.firstNonWhitespaceOffset(ns, onLineContaining: cursor), inclusive: false, linewise: false)

        case "$":
            preferredColumn = nil
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            let lineStart = ViBufferScanner.lineStartOffset(ns, containing: cursor)
            let target = max(lineStart, lineEnd - (pendingOperator == nil ? 1 : 0))
            return MotionResult(target: target, inclusive: true, linewise: false)

        case "G":
            preferredColumn = nil
            let target = !countPrefix.isEmpty
                ? ViBufferScanner.lineOffset(ns, oneBasedLine: max(1, count))
                : ViBufferScanner.lastLineStartOffset(ns)
            return MotionResult(target: target, inclusive: true, linewise: true)

        case "w":
            preferredColumn = nil
            var pos = cursor
            for _ in 0..<count { pos = ViBufferScanner.nextWordStart(ns, from: pos) }
            return MotionResult(target: pos, inclusive: false, linewise: false)

        case "b":
            preferredColumn = nil
            var pos = cursor
            for _ in 0..<count { pos = ViBufferScanner.previousWordStart(ns, from: pos) }
            return MotionResult(target: pos, inclusive: false, linewise: false)

        case "e":
            preferredColumn = nil
            var pos = cursor
            for _ in 0..<count { pos = ViBufferScanner.nextWordEnd(ns, from: pos) }
            return MotionResult(target: pos, inclusive: true, linewise: false)

        default:
            return nil
        }
    }

    // MARK: - Operators & Paste

    private mutating func applyOperator(_ op: Operator, over motion: MotionResult, ns: NSString, cursor: Int) -> ViAction {
        if motion.linewise {
            let range = ViBufferScanner.fullLineRange(ns, from: cursor, to: motion.target)
            return applyOperatorRange(op, range: range, linewise: true, ns: ns)
        }
        let start = min(cursor, motion.target)
        let rawEnd = max(cursor, motion.target)
        let end = min(ns.length, rawEnd + (motion.inclusive && rawEnd < ns.length ? 1 : 0))
        return applyOperatorRange(op, range: NSRange(location: start, length: max(0, end - start)), linewise: false, ns: ns)
    }

    private mutating func applyLinewiseOperator(_ op: Operator, ns: NSString, cursor: Int, lineCount: Int) -> ViAction {
        let endCursor = ViBufferScanner.moveVertical(ns, from: cursor, deltaLines: max(0, lineCount - 1), preferredColumn: &preferredColumn)
        var range = ViBufferScanner.fullLineRange(ns, from: cursor, to: endCursor)

        if op == .change {
            let endPos = range.location + range.length
            if range.length > 0 && endPos > 0 && ns.character(at: endPos - 1) == 10 {
                range.length -= 1
            }
            yankRegister = ns.substring(with: range)
            yankIsLinewise = true
            mode = .insert
            return .replaceRange(location: range.location, length: range.length, replacement: "", cursorAfter: range.location)
        }

        return applyOperatorRange(op, range: range, linewise: true, ns: ns)
    }

    private mutating func applyOperatorRange(_ op: Operator, range: NSRange, linewise: Bool, ns: NSString) -> ViAction {
        guard range.length > 0 || op == .change else { return .handled }
        yankRegister = ns.substring(with: range)
        yankIsLinewise = linewise

        switch op {
        case .yank:
            return .moveCursor(utf16Offset: range.location)
        case .delete:
            return .replaceRange(location: range.location, length: range.length, replacement: "", cursorAfter: range.location)
        case .change:
            mode = .insert
            return .replaceRange(location: range.location, length: range.length, replacement: "", cursorAfter: range.location)
        }
    }

    private func paste(ns: NSString, cursor: Int, after: Bool) -> ViAction {
        guard !yankRegister.isEmpty else { return .handled }

        if yankIsLinewise {
            var content = yankRegister
            if !content.hasSuffix("\n") { content += "\n" }
            if after {
                let lineRange = ns.lineRange(for: NSRange(location: cursor, length: 0))
                let insertAt = lineRange.location + lineRange.length
                let needsLeadingNewline = insertAt == ns.length && insertAt > 0 && ns.character(at: insertAt - 1) != 10
                if needsLeadingNewline {
                    let trimmed = String(content.dropLast())
                    return .replaceRange(location: insertAt, length: 0, replacement: "\n" + trimmed, cursorAfter: insertAt + 1)
                }
                return .replaceRange(location: insertAt, length: 0, replacement: content, cursorAfter: insertAt)
            } else {
                let lineStart = ViBufferScanner.lineStartOffset(ns, containing: cursor)
                return .replaceRange(location: lineStart, length: 0, replacement: content, cursorAfter: lineStart)
            }
        } else {
            let lineEnd = ViBufferScanner.lineContentEnd(ns, containing: cursor)
            let insertAt = after ? min(lineEnd, cursor + 1) : cursor
            let endCursor = max(insertAt, insertAt + yankRegister.utf16.count - 1)
            return .replaceRange(location: insertAt, length: 0, replacement: yankRegister, cursorAfter: endCursor)
        }
    }

    private mutating func consumeCount() -> Int {
        defer { countPrefix = "" }
        return max(1, Int(countPrefix) ?? 1)
    }

    private func peekCount() -> Int {
        max(1, Int(countPrefix) ?? 1)
    }
}
