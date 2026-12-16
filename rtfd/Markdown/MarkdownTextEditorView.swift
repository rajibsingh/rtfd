import AppKit
import RTFDCore
import SwiftUI

/// Request to focus the raw text editor at a specific UTF-16 offset (used by "Edit Here").
struct EditorNavigationRequest: Equatable {
    let id = UUID()
    let tabID: UUID
    let utf16Offset: Int
    let enterViInsertMode: Bool
}

/// Raw Markdown source editor combining `RTFDTextView` (AppKit `NSTextView` with optional `ViKeyEngine`)
/// and a subtle native bottom vi status bar when vi keybindings are enabled.
struct MarkdownTextEditorView: View {
    let tabID: UUID
    let text: String
    let externalRevision: Int
    let findTriggerNonce: Int
    let viKeybindingsEnabled: Bool
    let navigationRequest: EditorNavigationRequest?
    let onConsumeNavigation: (UUID) -> Void
    let onTextChange: (String) -> Void

    @State private var viStatus = ViStatusSnapshot()

    var body: some View {
        VStack(spacing: 0) {
            MarkdownTextEditorRepresentable(
                tabID: tabID,
                text: text,
                externalRevision: externalRevision,
                findTriggerNonce: findTriggerNonce,
                viKeybindingsEnabled: viKeybindingsEnabled,
                navigationRequest: navigationRequest,
                onConsumeNavigation: onConsumeNavigation,
                onTextChange: onTextChange,
                onViStatusChange: { viStatus = $0 }
            )

            if viKeybindingsEnabled {
                ViStatusBarView(status: viStatus)
            }
        }
    }
}

private struct ViStatusBarView: View {
    let status: ViStatusSnapshot

    var body: some View {
        HStack(spacing: 10) {
            if status.mode == .search {
                Text("/\(status.searchQuery)")
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.primary)
            } else {
                Text("-- \(status.mode.statusLabel) --")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .foregroundStyle(modeTint)
            }

            Spacer()

            if !status.pendingCommand.isEmpty {
                Text(status.pendingCommand)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private var modeTint: Color {
        switch status.mode {
        case .normal: .secondary
        case .insert: .accentColor
        case .visual, .visualLine: .orange
        case .search: .primary
        }
    }
}

private struct MarkdownTextEditorRepresentable: NSViewRepresentable {
    let tabID: UUID
    let text: String
    let externalRevision: Int
    let findTriggerNonce: Int
    let viKeybindingsEnabled: Bool
    let navigationRequest: EditorNavigationRequest?
    let onConsumeNavigation: (UUID) -> Void
    let onTextChange: (String) -> Void
    let onViStatusChange: (ViStatusSnapshot) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTextChange: onTextChange, onViStatusChange: onViStatusChange)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = RTFDTextView()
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

        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false

        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        let editorFont = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineHeightMultiple = 1.35
        textView.defaultParagraphStyle = paragraphStyle
        textView.font = editorFont
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = .controlAccentColor
        textView.typingAttributes = [
            .font: editorFont,
            .foregroundColor: NSColor.textColor,
            .paragraphStyle: paragraphStyle
        ]

        textView.onViStatusChange = { status in
            Task { @MainActor in
                context.coordinator.onViStatusChange(status)
            }
        }
        textView.viKeybindingsEnabled = viKeybindingsEnabled

        scrollView.documentView = textView

        context.coordinator.textView = textView
        context.coordinator.applyExternalText(text, tabID: tabID, externalRevision: externalRevision, resetUndo: true)
        context.coordinator.lastFindTriggerNonce = findTriggerNonce

        if let nav = navigationRequest, nav.tabID == tabID {
            context.coordinator.applyNavigation(nav, onConsume: onConsumeNavigation)
        } else if viKeybindingsEnabled {
            textView.resetViMode(.normal)
        }

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onTextChange = onTextChange
        context.coordinator.onViStatusChange = onViStatusChange

        if let textView = context.coordinator.textView,
           textView.viKeybindingsEnabled != viKeybindingsEnabled
        {
            textView.viKeybindingsEnabled = viKeybindingsEnabled
        }

        let didSwitchTab = context.coordinator.currentTabID != tabID
        let didExternalReload = context.coordinator.lastExternalRevision != externalRevision

        if didSwitchTab || didExternalReload {
            context.coordinator.applyExternalText(
                text,
                tabID: tabID,
                externalRevision: externalRevision,
                resetUndo: didSwitchTab
            )
            if didSwitchTab && viKeybindingsEnabled && navigationRequest?.tabID != tabID {
                context.coordinator.textView?.resetViMode(.normal)
            }
        }

        if let nav = navigationRequest,
           nav.tabID == tabID,
           context.coordinator.lastHandledNavigationID != nav.id
        {
            context.coordinator.applyNavigation(nav, onConsume: onConsumeNavigation)
        }

        if context.coordinator.lastFindTriggerNonce != findTriggerNonce {
            context.coordinator.lastFindTriggerNonce = findTriggerNonce
            context.coordinator.showFindBar()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onTextChange: (String) -> Void
        var onViStatusChange: (ViStatusSnapshot) -> Void
        weak var textView: RTFDTextView?
        var currentTabID: UUID?
        var lastExternalRevision: Int = -1
        var lastFindTriggerNonce: Int = 0
        var lastHandledNavigationID: UUID?
        private var isApplyingProgrammaticChange = false

        init(
            onTextChange: @escaping (String) -> Void,
            onViStatusChange: @escaping (ViStatusSnapshot) -> Void
        ) {
            self.onTextChange = onTextChange
            self.onViStatusChange = onViStatusChange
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
                let maxLength = textView.textStorage?.length ?? 0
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

        func applyNavigation(_ request: EditorNavigationRequest, onConsume: @escaping (UUID) -> Void) {
            lastHandledNavigationID = request.id
            guard let textView else { return }

            let maxLen = textView.textStorage?.length ?? 0
            let clampedOffset = max(0, min(request.utf16Offset, maxLen))
            let targetRange = NSRange(location: clampedOffset, length: 0)

            // Defer slightly so SwiftUI has attached the NSView to the window before making first responder
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                if textView.viKeybindingsEnabled {
                    textView.resetViMode(request.enterViInsertMode ? .insert : .normal)
                }
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(targetRange)
                textView.scrollRangeToVisible(targetRange)
                textView.centerSelectionInVisibleArea(nil)
                onConsume(request.id)
            }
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
