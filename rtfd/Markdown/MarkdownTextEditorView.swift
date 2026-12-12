import AppKit
import SwiftUI

/// High-performance AppKit `NSTextView` wrapper for raw Markdown source editing
/// with native macOS undo/redo, soft wrapping, automatic light/dark colors, and native Find Bar (`Cmd+F`).
struct MarkdownTextEditorView: NSViewRepresentable {
    let tabID: UUID
    let text: String
    let externalRevision: Int
    let findTriggerNonce: Int
    let onTextChange: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTextChange: onTextChange)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = NSTextView()
        textView.delegate = context.coordinator

        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        textView.textContainer?.containerSize = NSSize(width: scrollView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 24, height: 20)

        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true

        // Disable smart substitutions that corrupt Markdown syntax (quotes, dashes, code fences)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false

        // Enable native macOS Find Bar (Cmd+F)
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        // Clean native macOS monospace typography and adaptive light/dark colors
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineHeightMultiple = 1.35
        textView.defaultParagraphStyle = paragraphStyle
        textView.font = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = .controlAccentColor
        textView.typingAttributes = [
            .font: NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular),
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: paragraphStyle
        ]

        scrollView.documentView = textView

        context.coordinator.textView = textView
        context.coordinator.applyExternalText(text, tabID: tabID, externalRevision: externalRevision, resetUndo: true)
        context.coordinator.lastFindTriggerNonce = findTriggerNonce

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onTextChange = onTextChange

        let didSwitchTab = context.coordinator.currentTabID != tabID
        let didExternalReload = context.coordinator.lastExternalRevision != externalRevision

        if didSwitchTab || didExternalReload {
            context.coordinator.applyExternalText(
                text,
                tabID: tabID,
                externalRevision: externalRevision,
                resetUndo: didSwitchTab
            )
        }

        if context.coordinator.lastFindTriggerNonce != findTriggerNonce {
            context.coordinator.lastFindTriggerNonce = findTriggerNonce
            context.coordinator.showFindBar()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onTextChange: (String) -> Void
        weak var textView: NSTextView?
        var currentTabID: UUID?
        var lastExternalRevision: Int = -1
        var lastFindTriggerNonce: Int = 0
        private var isApplyingProgrammaticChange = false

        init(onTextChange: @escaping (String) -> Void) {
            self.onTextChange = onTextChange
        }

        func applyExternalText(_ newText: String, tabID: UUID, externalRevision: Int, resetUndo: Bool) {
            currentTabID = tabID
            lastExternalRevision = externalRevision

            guard let textView else { return }
            guard textView.string != newText || resetUndo else { return }

            isApplyingProgrammaticChange = true
            let savedRanges = textView.selectedRanges
            textView.string = newText
            if resetUndo {
                textView.undoManager?.removeAllActions()
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                textView.scrollToBeginningOfDocument(nil)
            } else {
                let maxLength = (newText as NSString).length
                let clamped = savedRanges.compactMap { value -> NSValue? in
                    let range = value.rangeValue
                    let location = min(range.location, maxLength)
                    let length = min(range.length, max(0, maxLength - location))
                    return NSValue(range: NSRange(location: location, length: length))
                }
                if !clamped.isEmpty {
                    textView.selectedRanges = clamped
                }
            }
            isApplyingProgrammaticChange = false
        }

        func showFindBar() {
            guard let textView else { return }
            textView.window?.makeFirstResponder(textView)
            let item = NSMenuItem()
            item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
            textView.performFindPanelAction(item)
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammaticChange,
                  let textView = notification.object as? NSTextView
            else { return }
            onTextChange(textView.string)
        }
    }
}
