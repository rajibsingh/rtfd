import AppKit
import WebKit

/// Custom `WKWebView` subclass adding native "Edit Here" context-menu integration
/// and optional vi-style scroll/search navigation in formatted preview mode.
@MainActor
final class RTFDWebView: WKWebView {
    var onRequestEditHereAtPoint: ((CGPoint) -> Void)?
    var isViModeEnabled: Bool = false
    var onViScrollCommand: ((String) -> Void)?
    var onViOpenSearch: (() -> Void)?
    var onViSearchStep: ((Bool) -> Void)?

    private var lastContextClickDOMPoint: CGPoint = .zero
    private var lastGKeyTimestamp: Date?

    private static let removedContextMenuIdentifiers: Set<String> = [
        "WKMenuItemIdentifierReload",
        "WKMenuItemIdentifierGoBack",
        "WKMenuItemIdentifierGoForward",
        "WKMenuItemIdentifierOpenLinkInNewWindow",
        "WKMenuItemIdentifierDownloadLinkedFile",
        "WKMenuItemIdentifierDownloadImage"
    ]

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)

        let localPoint = convert(event.locationInWindow, from: nil)
        let domY = isFlipped ? localPoint.y : (bounds.height - localPoint.y)
        lastContextClickDOMPoint = CGPoint(x: localPoint.x, y: domY)

        // Strip irrelevant browser-only actions while preserving Copy, Look Up, Search with Google, etc.
        for item in menu.items.reversed() {
            if let identifier = item.identifier?.rawValue,
               Self.removedContextMenuIdentifiers.contains(identifier)
            {
                menu.removeItem(item)
            }
        }
        while let first = menu.items.first, first.isSeparatorItem {
            menu.removeItem(first)
        }

        let editHereItem = NSMenuItem(
            title: "Edit Here",
            action: #selector(handleEditHereAction),
            keyEquivalent: ""
        )
        editHereItem.target = self

        menu.insertItem(editHereItem, at: 0)
        if menu.items.count > 1 {
            menu.insertItem(.separator(), at: 1)
        }
    }

    @objc private func handleEditHereAction() {
        onRequestEditHereAtPoint?(lastContextClickDOMPoint)
    }

    override func keyDown(with event: NSEvent) {
        guard isViModeEnabled else {
            super.keyDown(with: event)
            return
        }

        if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
            return
        }

        if event.modifierFlags.contains(.control), let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "d" {
                lastGKeyTimestamp = nil
                onViScrollCommand?("halfDown")
                return
            } else if ch == "u" {
                lastGKeyTimestamp = nil
                onViScrollCommand?("halfUp")
                return
            }
        }

        guard let chars = event.characters, chars.count == 1, let ch = chars.first else {
            lastGKeyTimestamp = nil
            super.keyDown(with: event)
            return
        }

        switch ch {
        case "j":
            lastGKeyTimestamp = nil
            onViScrollCommand?("down")
        case "k":
            lastGKeyTimestamp = nil
            onViScrollCommand?("up")
        case "G":
            lastGKeyTimestamp = nil
            onViScrollCommand?("bottom")
        case "g":
            let now = Date()
            if let prev = lastGKeyTimestamp, now.timeIntervalSince(prev) < 0.6 {
                lastGKeyTimestamp = nil
                onViScrollCommand?("top")
            } else {
                lastGKeyTimestamp = now
            }
        case "/":
            lastGKeyTimestamp = nil
            onViOpenSearch?()
        case "n":
            lastGKeyTimestamp = nil
            onViSearchStep?(true)
        case "N":
            lastGKeyTimestamp = nil
            onViSearchStep?(false)
        default:
            lastGKeyTimestamp = nil
            super.keyDown(with: event)
        }
    }
}
