import Foundation

/// Active modal state for `ViKeyEngine`.
public enum ViMode: Equatable, Hashable, Sendable {
    case normal
    case insert
    case visual
    case visualLine
    case search

    public var statusLabel: String {
        switch self {
        case .normal: "NORMAL"
        case .insert: "INSERT"
        case .visual: "VISUAL"
        case .visualLine: "VISUAL LINE"
        case .search: "SEARCH"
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
