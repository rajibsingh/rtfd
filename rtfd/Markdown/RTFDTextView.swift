import AppKit
import RTFDCore

/// Live vi status bar snapshot published by `RTFDTextView`.
struct ViStatusSnapshot: Equatable {
    var mode: ViMode = .normal
    var searchQuery: String = ""
    var pendingCommand: String = ""
}

/// AppKit `NSTextView` subclass integrating `ViKeyEngine` and block-cursor rendering in Normal/Visual modes.
@MainActor
final class RTFDTextView: NSTextView {
    var viKeybindingsEnabled: Bool = false {
        didSet {
            if viKeybindingsEnabled != oldValue {
                viEngine.reset(to: .normal)
                publishViStatus()
                needsDisplay = true
            }
        }
    }

    var viEngine = ViKeyEngine(initialMode: .normal)
    var onViStatusChange: ((ViStatusSnapshot) -> Void)?

    private var utf16Length: Int {
        textStorage?.length ?? 0
    }

    func resetViMode(_ mode: ViMode) {
        viEngine.reset(to: mode)
        publishViStatus()
        needsDisplay = true
    }

    func publishViStatus() {
        onViStatusChange?(
            ViStatusSnapshot(
                mode: viEngine.mode,
                searchQuery: viEngine.searchQuery,
                pendingCommand: viEngine.pendingCommandDisplay
            )
        )
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        if viKeybindingsEnabled && viEngine.mode != .insert {
            var blockRect = rect
            let charWidth = font?.maximumAdvancement.width ?? 8
            blockRect.size.width = max(7, min(10, charWidth))
            super.drawInsertionPoint(in: blockRect, color: color.withAlphaComponent(0.55), turnedOn: flag)
        } else {
            super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard viKeybindingsEnabled else {
            super.keyDown(with: event)
            return
        }

        var modifiers: ViModifiers = []
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }

        let chars = modifiers.contains(.control)
            ? (event.charactersIgnoringModifiers ?? "")
            : (event.characters ?? "")

        let input = ViKeyInput(characters: chars, keyCode: event.keyCode, modifiers: modifiers)
        let currentSelection = selectedRange()
        let backingText = (textStorage?.string as NSString?) ?? (string as NSString)
        let action = viEngine.handleKey(
            input,
            textNSString: backingText,
            selectionLocation: currentSelection.location,
            selectionLength: currentSelection.length
        )

        publishViStatus()

        switch action {
        case .handled:
            needsDisplay = true

        case .passthroughToEditor:
            super.keyDown(with: event)

        case .moveCursor(let offset):
            selectAndScroll(location: offset, length: 0)

        case .selectRange(let location, let length):
            selectAndScroll(location: location, length: length)

        case .replaceRange(let location, let length, let replacement, let cursorAfter):
            let targetRange = clampedRange(location: location, length: length)
            if shouldChangeText(in: targetRange, replacementString: replacement) {
                replaceCharacters(in: targetRange, with: replacement)
                didChangeText()
                selectAndScroll(location: cursorAfter, length: 0)
            } else {
                needsDisplay = true
            }

        case .undo:
            undoManager?.undo()
            needsDisplay = true

        case .redo:
            undoManager?.redo()
            needsDisplay = true

        case .beep:
            NSSound.beep()
        }
    }

    private func clampedRange(location: Int, length: Int) -> NSRange {
        let maxLen = utf16Length
        let clampedLoc = max(0, min(location, maxLen))
        let clampedLen = max(0, min(length, maxLen - clampedLoc))
        return NSRange(location: clampedLoc, length: clampedLen)
    }

    private func selectAndScroll(location: Int, length: Int) {
        let range = clampedRange(location: location, length: length)
        setSelectedRange(range)
        scrollRangeToVisible(range)
        needsDisplay = true
    }
}
