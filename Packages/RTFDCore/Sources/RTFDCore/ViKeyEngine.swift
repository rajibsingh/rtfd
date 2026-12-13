import Foundation

/// Active modal state for `ViKeyEngine`.
public enum ViMode: Equatable, Hashable, Sendable {
    case normal
    case insert
    case visual
    case visualLine
    case search(forward: Bool)

    public var statusLabel: String {
        switch self {
        case .normal: "NORMAL"
        case .insert: "INSERT"
        case .visual: "VISUAL"
        case .visualLine: "VISUAL LINE"
        case .search(let forward): forward ? "SEARCH" : "SEARCH BACK"
        }
    }
}

/// Modifier flags relevant to vi key handling.
public struct ViModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = ViModifiers(rawValue: 1 << 0)
    public static let shift   = ViModifiers(rawValue: 1 << 1)
    public static let command = ViModifiers(rawValue: 1 << 2)
    public static let option  = ViModifiers(rawValue: 1 << 3)
}

/// Platform-independent key input for `ViKeyEngine`.
public struct ViKeyInput: Equatable, Sendable {
    public let characters: String
    public let keyCode: UInt16
    public let modifiers: ViModifiers

    public static let escapeKeyCode: UInt16 = 53
    public static let returnKeyCode: UInt16 = 36
    public static let deleteKeyCode: UInt16 = 51

    public init(characters: String, keyCode: UInt16 = 0, modifiers: ViModifiers = []) {
        self.characters = characters
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// Action returned by `ViKeyEngine` for the host text view to apply.
public enum ViAction: Equatable, Sendable {
    case handled
    case passthroughToEditor
    case moveCursor(utf16Offset: Int)
    case selectRange(location: Int, length: Int)
    case replaceRange(location: Int, length: Int, replacement: String, cursorAfter: Int)
    case undo
    case redo
    case beep
}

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
                let ns = text as NSString
                let clamped = min(selectionLocation, ns.length)
                let target = stepLeftWithinLine(ns, from: clamped)
                return .moveCursor(utf16Offset: target)
            }
            return .passthroughToEditor

        case .search(let forward):
            return handleSearchMode(input, isEscape: isEscape, forward: forward, text: text, cursor: selectionLocation)

        case .normal:
            if isEscape {
                clearPendingState()
                return .handled
            }
            return handleNormalMode(input, text: text, cursor: selectionLocation)

        case .visual, .visualLine:
            if isEscape {
                mode = .normal
                clearPendingState()
                let anchor = visualAnchor ?? selectionLocation
                visualAnchor = nil
                return .moveCursor(utf16Offset: min(anchor, (text as NSString).length))
            }
            return handleVisualMode(input, text: text, selectionLocation: selectionLocation, selectionLength: selectionLength)
        }
    }

    // MARK: - Search Mode (`/`)

    private mutating func handleSearchMode(
        _ input: ViKeyInput,
        isEscape: Bool,
        forward: Bool,
        text: String,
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
                if let found = findMatch(query, in: text as NSString, from: cursor, forward: forward) {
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

    private mutating func handleNormalMode(_ input: ViKeyInput, text: String, cursor rawCursor: Int) -> ViAction {
        let ns = text as NSString
        let len = ns.length
        let cursor = max(0, min(rawCursor, len))

        // Control chords
        if input.modifiers.contains(.control) {
            switch input.characters.lowercased() {
            case "r":
                clearPendingState()
                return .redo
            case "d":
                let count = consumeCount()
                clearPendingState()
                let target = moveVertical(ns, from: cursor, deltaLines: 15 * count)
                return .moveCursor(utf16Offset: target)
            case "u":
                let count = consumeCount()
                clearPendingState()
                let target = moveVertical(ns, from: cursor, deltaLines: -15 * count)
                return .moveCursor(utf16Offset: target)
            default:
                return .handled
            }
        }

        guard let ch = input.characters.first else {
            return .handled
        }

        // Complete pending prefix (`g`, `f`/`F`/`t`/`T`, `i`/`a` text object)
        if let prefix = pendingPrefix {
            pendingPrefix = nil
            return handlePendingPrefix(prefix, char: ch, ns: ns, cursor: cursor)
        }

        // Numeric count prefix (`1`–`9`, or `0` if count already started)
        if ch.isASCII && ch.isNumber {
            if ch != "0" || !countPrefix.isEmpty {
                countPrefix.append(ch)
                return .handled
            }
        }

        // Handle operator-pending doubled commands (`dd`, `cc`, `yy`) and text objects (`i`/`a`)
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

        // Prefix triggers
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

        // Operators (only when no operator is already pending)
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

        // Motions (also resolve any pending operator!)
        if let motionResult = resolveMotion(ch, ns: ns, cursor: cursor, count: consumeCountForMotion()) {
            let op = pendingOperator
            clearPendingState()
            if let op {
                return applyOperator(op, over: motionResult, ns: ns, cursor: cursor)
            }
            return .moveCursor(utf16Offset: motionResult.target)
        }

        // If an operator was pending and the key wasn't a valid motion, cancel it
        if pendingOperator != nil {
            clearPendingState()
            return .beep
        }

        // Standalone Normal-mode commands
        let count = consumeCount()
        clearPendingState()

        switch ch {
        case "i":
            mode = .insert
            return .moveCursor(utf16Offset: cursor)

        case "I":
            mode = .insert
            return .moveCursor(utf16Offset: firstNonWhitespaceOffset(ns, onLineContaining: cursor))

        case "a":
            mode = .insert
            let lineEnd = lineContentEnd(ns, containing: cursor)
            let next = cursor < lineEnd ? cursor + 1 : cursor
            return .moveCursor(utf16Offset: next)

        case "A":
            mode = .insert
            return .moveCursor(utf16Offset: lineContentEnd(ns, containing: cursor))

        case "o":
            mode = .insert
            let lineEnd = lineContentEnd(ns, containing: cursor)
            return .replaceRange(location: lineEnd, length: 0, replacement: "\n", cursorAfter: lineEnd + 1)

        case "O":
            mode = .insert
            let lineStart = lineStartOffset(ns, containing: cursor)
            return .replaceRange(location: lineStart, length: 0, replacement: "\n", cursorAfter: lineStart)

        case "v":
            mode = .visual
            visualAnchor = cursor
            let selLen = cursor < len ? 1 : 0
            return .selectRange(location: cursor, length: selLen)

        case "V":
            mode = .visualLine
            visualAnchor = cursor
            let range = fullLineRange(ns, from: cursor, to: cursor)
            return .selectRange(location: range.location, length: range.length)

        case "x":
            let lineEnd = lineContentEnd(ns, containing: cursor)
            guard cursor < lineEnd else { return .handled }
            let delLen = min(count, lineEnd - cursor)
            yankRegister = ns.substring(with: NSRange(location: cursor, length: delLen))
            yankIsLinewise = false
            return .replaceRange(location: cursor, length: delLen, replacement: "", cursorAfter: cursor)

        case "D":
            let lineEnd = lineContentEnd(ns, containing: cursor)
            guard cursor < lineEnd else { return .handled }
            let delLen = lineEnd - cursor
            yankRegister = ns.substring(with: NSRange(location: cursor, length: delLen))
            yankIsLinewise = false
            let nextCursor = max(lineStartOffset(ns, containing: cursor), cursor - (cursor == lineEnd ? 1 : 0))
            return .replaceRange(location: cursor, length: delLen, replacement: "", cursorAfter: min(nextCursor, cursor))

        case "C":
            let lineEnd = lineContentEnd(ns, containing: cursor)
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
            let contentEnd = lineContentEnd(ns, containing: cursor)
            var scan = nextLineStart
            while scan < len {
                let unit = ns.character(at: scan)
                if unit == 32 || unit == 9 { scan += 1 } else { break }
            }
            let replaceLen = scan - contentEnd
            return .replaceRange(location: contentEnd, length: replaceLen, replacement: " ", cursorAfter: contentEnd)

        case "u":
            return .undo

        case "/":
            mode = .search(forward: true)
            searchQuery = ""
            return .handled

        case "n":
            guard !lastSearchQuery.isEmpty else { return .beep }
            if let found = findMatch(lastSearchQuery, in: ns, from: cursor, forward: true) {
                return .moveCursor(utf16Offset: found)
            }
            return .beep

        case "N":
            guard !lastSearchQuery.isEmpty else { return .beep }
            if let found = findMatch(lastSearchQuery, in: ns, from: cursor, forward: false) {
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
        text: String,
        selectionLocation: Int,
        selectionLength: Int
    ) -> ViAction {
        let ns = text as NSString
        let len = ns.length
        let anchor = min(visualAnchor ?? selectionLocation, len)

        // Compute current active end ("head") of the selection
        let head: Int
        if selectionLocation == anchor {
            head = min(len, selectionLocation + max(0, selectionLength - 1))
        } else {
            head = selectionLocation
        }

        guard let ch = input.characters.first else { return .handled }

        if let prefix = pendingPrefix {
            pendingPrefix = nil
            if prefix == .g && ch == "g" {
                let target = 0
                return visualSelectionAction(ns: ns, anchor: anchor, head: target)
            }
            if case .findChar(let forward, let till) = prefix,
               let target = findCharacterOnLine(ns, from: head, target: ch, forward: forward, till: till, count: 1)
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

        if ch == "v" && mode == .visual {
            mode = .normal
            visualAnchor = nil
            return .moveCursor(utf16Offset: head)
        }
        if ch == "V" && mode == .visualLine {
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

        // Visual operators
        if ch == "d" || ch == "x" || ch == "c" || ch == "y" {
            let range = NSRange(location: selectionLocation, length: selectionLength)
            let isLinewise = (mode == .visualLine)
            yankRegister = ns.substring(with: range)
            yankIsLinewise = isLinewise
            visualAnchor = nil

            if ch == "y" {
                mode = .normal
                return .moveCursor(utf16Offset: range.location)
            }
            mode = (ch == "c") ? .insert : .normal
            return .replaceRange(location: range.location, length: range.length, replacement: "", cursorAfter: range.location)
        }

        // Motions extend visual selection
        if let motion = resolveMotion(ch, ns: ns, cursor: head, count: 1) {
            return visualSelectionAction(ns: ns, anchor: anchor, head: motion.target)
        }

        return .handled
    }

    private func visualSelectionAction(ns: NSString, anchor: Int, head: Int) -> ViAction {
        if mode == .visualLine {
            let range = fullLineRange(ns, from: anchor, to: head)
            return .selectRange(location: range.location, length: range.length)
        } else {
            let start = min(anchor, head)
            let end = min(ns.length, max(anchor, head) + 1)
            return .selectRange(location: start, length: max(0, end - start))
        }
    }

    // MARK: - Pending Prefixes & Text Objects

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
            let target = lineOffset(ns, oneBasedLine: targetLine)
            if let op {
                let range = fullLineRange(ns, from: cursor, to: target)
                return applyOperatorRange(op, range: range, linewise: true, ns: ns)
            }
            preferredColumn = nil
            return .moveCursor(utf16Offset: target)

        case .findChar(let forward, let till):
            let count = consumeCount()
            let op = pendingOperator
            clearPendingState()
            guard let target = findCharacterOnLine(ns, from: cursor, target: ch, forward: forward, till: till, count: count) else {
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
                  let range = resolveTextObject(char: ch, inner: inner, ns: ns, cursor: cursor)
            else {
                return .beep
            }
            return applyOperatorRange(op, range: range, linewise: false, ns: ns)
        }
    }

    private func resolveTextObject(char ch: Character, inner: Bool, ns: NSString, cursor: Int) -> NSRange? {
        guard ns.length > 0 else { return nil }
        let pos = min(cursor, ns.length - 1)

        if ch == "w" {
            return wordObjectRange(ns: ns, at: pos, inner: inner)
        }

        let pairs: [Character: (open: UInt16, close: UInt16)] = [
            "\"": (34, 34),
            "'": (39, 39),
            "`": (96, 96),
            "(": (40, 41), ")": (40, 41),
            "[": (91, 93), "]": (91, 93),
            "{": (123, 125), "}": (123, 125)
        ]
        guard let pair = pairs[ch] else { return nil }

        if pair.open == pair.close {
            // Symmetric quote on current line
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
        } else {
            // Balanced delimiter pair around cursor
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
    }

    private func wordObjectRange(ns: NSString, at pos: Int, inner: Bool) -> NSRange {
        let len = ns.length
        let isWord = Self.isWordUnit(ns.character(at: pos))
        var start = pos
        while start > 0 && Self.isWordUnit(ns.character(at: start - 1)) == isWord && ns.character(at: start - 1) != 10 {
            start -= 1
        }
        var end = pos + 1
        while end < len && Self.isWordUnit(ns.character(at: end)) == isWord && ns.character(at: end) != 10 {
            end += 1
        }
        if !inner {
            while end < len && (ns.character(at: end) == 32 || ns.character(at: end) == 9) {
                end += 1
            }
        }
        return NSRange(location: start, length: max(0, end - start))
    }

    // MARK: - Motions

    private struct MotionResult {
        let target: Int
        let inclusive: Bool
        let linewise: Bool
    }

    private mutating func resolveMotion(_ ch: Character, ns: NSString, cursor: Int, count: Int) -> MotionResult? {
        switch ch {
        case "h":
            preferredColumn = nil
            let lineStart = lineStartOffset(ns, containing: cursor)
            return MotionResult(target: max(lineStart, cursor - count), inclusive: false, linewise: false)

        case "l":
            preferredColumn = nil
            let lineEnd = lineContentEnd(ns, containing: cursor)
            let maxCol = max(lineStartOffset(ns, containing: cursor), lineEnd - 1)
            return MotionResult(target: min(maxCol, cursor + count), inclusive: false, linewise: false)

        case "j":
            let target = moveVertical(ns, from: cursor, deltaLines: count)
            return MotionResult(target: target, inclusive: true, linewise: true)

        case "k":
            let target = moveVertical(ns, from: cursor, deltaLines: -count)
            return MotionResult(target: target, inclusive: true, linewise: true)

        case "0":
            preferredColumn = nil
            return MotionResult(target: lineStartOffset(ns, containing: cursor), inclusive: false, linewise: false)

        case "^":
            preferredColumn = nil
            return MotionResult(target: firstNonWhitespaceOffset(ns, onLineContaining: cursor), inclusive: false, linewise: false)

        case "$":
            preferredColumn = nil
            let lineEnd = lineContentEnd(ns, containing: cursor)
            let lineStart = lineStartOffset(ns, containing: cursor)
            let target = max(lineStart, lineEnd - (pendingOperator == nil ? 1 : 0))
            return MotionResult(target: target, inclusive: true, linewise: false)

        case "G":
            preferredColumn = nil
            let target: Int
            if !countPrefix.isEmpty {
                target = lineOffset(ns, oneBasedLine: max(1, count))
            } else {
                target = lastLineStartOffset(ns)
            }
            return MotionResult(target: target, inclusive: true, linewise: true)

        case "w":
            preferredColumn = nil
            var pos = cursor
            for _ in 0..<count {
                pos = nextWordStart(ns, from: pos)
            }
            return MotionResult(target: pos, inclusive: false, linewise: false)

        case "b":
            preferredColumn = nil
            var pos = cursor
            for _ in 0..<count {
                pos = previousWordStart(ns, from: pos)
            }
            return MotionResult(target: pos, inclusive: false, linewise: false)

        case "e":
            preferredColumn = nil
            var pos = cursor
            for _ in 0..<count {
                pos = nextWordEnd(ns, from: pos)
            }
            return MotionResult(target: pos, inclusive: true, linewise: false)

        default:
            return nil
        }
    }

    // MARK: - Operators & Paste

    private mutating func applyOperator(_ op: Operator, over motion: MotionResult, ns: NSString, cursor: Int) -> ViAction {
        if motion.linewise {
            let range = fullLineRange(ns, from: cursor, to: motion.target)
            return applyOperatorRange(op, range: range, linewise: true, ns: ns)
        }
        let start = min(cursor, motion.target)
        let rawEnd = max(cursor, motion.target)
        let end = min(ns.length, rawEnd + (motion.inclusive && rawEnd < ns.length ? 1 : 0))
        return applyOperatorRange(op, range: NSRange(location: start, length: max(0, end - start)), linewise: false, ns: ns)
    }

    private mutating func applyLinewiseOperator(_ op: Operator, ns: NSString, cursor: Int, lineCount: Int) -> ViAction {
        let endCursor = moveVertical(ns, from: cursor, deltaLines: max(0, lineCount - 1))
        var range = fullLineRange(ns, from: cursor, to: endCursor)

        if op == .change {
            // `cc` clears line content while keeping the trailing newline intact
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
                let lineStart = lineStartOffset(ns, containing: cursor)
                return .replaceRange(location: lineStart, length: 0, replacement: content, cursorAfter: lineStart)
            }
        } else {
            let lineEnd = lineContentEnd(ns, containing: cursor)
            let insertAt = after ? min(lineEnd, cursor + 1) : cursor
            let endCursor = max(insertAt, insertAt + (yankRegister as NSString).length - 1)
            return .replaceRange(location: insertAt, length: 0, replacement: yankRegister, cursorAfter: endCursor)
        }
    }

    // MARK: - Low-Level UTF-16 Navigation Helpers

    private mutating func consumeCount() -> Int {
        defer { countPrefix = "" }
        return max(1, Int(countPrefix) ?? 1)
    }

    private func consumeCountForMotion() -> Int {
        max(1, Int(countPrefix) ?? 1)
    }

    private func lineStartOffset(_ ns: NSString, containing offset: Int) -> Int {
        guard ns.length > 0 else { return 0 }
        let clamped = min(offset, ns.length)
        return ns.lineRange(for: NSRange(location: clamped, length: 0)).location
    }

    private func lineContentEnd(_ ns: NSString, containing offset: Int) -> Int {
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

    private func firstNonWhitespaceOffset(_ ns: NSString, onLineContaining offset: Int) -> Int {
        let start = lineStartOffset(ns, containing: offset)
        let end = lineContentEnd(ns, containing: offset)
        var scan = start
        while scan < end {
            let u = ns.character(at: scan)
            if u == 32 || u == 9 { scan += 1 } else { break }
        }
        return scan
    }

    private func stepLeftWithinLine(_ ns: NSString, from offset: Int) -> Int {
        let start = lineStartOffset(ns, containing: offset)
        return max(start, offset - 1)
    }

    private func fullLineRange(_ ns: NSString, from a: Int, to b: Int) -> NSRange {
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let first = ns.lineRange(for: NSRange(location: min(a, b, ns.length), length: 0))
        let second = ns.lineRange(for: NSRange(location: min(max(a, b), ns.length), length: 0))
        return NSRange(location: first.location, length: (second.location + second.length) - first.location)
    }

    private func lastLineStartOffset(_ ns: NSString) -> Int {
        guard ns.length > 0 else { return 0 }
        let probe = max(0, ns.length - (ns.character(at: ns.length - 1) == 10 ? 2 : 1))
        return lineStartOffset(ns, containing: probe)
    }

    private func lineOffset(_ ns: NSString, oneBasedLine targetLine: Int) -> Int {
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

    private mutating func moveVertical(_ ns: NSString, from cursor: Int, deltaLines: Int) -> Int {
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

    private func findCharacterOnLine(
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

    private func findMatch(_ query: String, in ns: NSString, from cursor: Int, forward: Bool) -> Int? {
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
            let wrapHit = ns.range(of: query, options: [.caseInsensitive, .backwards], range: NSRange(location: wrapStart, length: ns.length - wrapStart))
            return wrapHit.location == NSNotFound ? nil : wrapHit.location
        }
    }

    private func nextWordStart(_ ns: NSString, from offset: Int) -> Int {
        let len = ns.length
        guard offset < len else { return len }
        var i = offset
        let initialClass = Self.charClass(ns.character(at: i))
        if initialClass != 0 {
            while i < len && Self.charClass(ns.character(at: i)) == initialClass { i += 1 }
        }
        while i < len && Self.charClass(ns.character(at: i)) == 0 { i += 1 }
        return min(i, max(0, len - 1))
    }

    private func previousWordStart(_ ns: NSString, from offset: Int) -> Int {
        guard offset > 0 else { return 0 }
        var i = min(offset - 1, ns.length - 1)
        while i > 0 && Self.charClass(ns.character(at: i)) == 0 { i -= 1 }
        let targetClass = Self.charClass(ns.character(at: i))
        while i > 0 && Self.charClass(ns.character(at: i - 1)) == targetClass { i -= 1 }
        return i
    }

    private func nextWordEnd(_ ns: NSString, from offset: Int) -> Int {
        let len = ns.length
        guard offset + 1 < len else { return max(0, len - 1) }
        var i = offset + 1
        while i < len && Self.charClass(ns.character(at: i)) == 0 { i += 1 }
        guard i < len else { return max(0, len - 1) }
        let cls = Self.charClass(ns.character(at: i))
        while i + 1 < len && Self.charClass(ns.character(at: i + 1)) == cls { i += 1 }
        return i
    }

    private static func isWordUnit(_ u: UInt16) -> Bool {
        (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || u == 95
    }

    /// 0 = whitespace, 1 = word char, 2 = punctuation
    private static func charClass(_ u: UInt16) -> Int {
        if u == 32 || u == 9 || u == 10 || u == 13 { return 0 }
        if isWordUnit(u) { return 1 }
        return 2
    }
}
