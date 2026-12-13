import AppKit
import SwiftUI

/// Bridges native macOS document-edited state (`NSWindow.isDocumentEdited`) and titlebar
/// document proxy icon/path menu (`NSWindow.representedURL`) to the hosting `NSWindow`
/// without replacing SwiftUI's internal window delegate.
struct WindowDocumentStateBridge: NSViewRepresentable {
    let isDocumentEdited: Bool
    let representedURL: URL?

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.apply(isDocumentEdited: isDocumentEdited, representedURL: representedURL)
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.apply(isDocumentEdited: isDocumentEdited, representedURL: representedURL)
    }

    final class BridgeView: NSView {
        private var isDocumentEdited = false
        private var representedURL: URL?

        func apply(isDocumentEdited: Bool, representedURL: URL?) {
            self.isDocumentEdited = isDocumentEdited
            self.representedURL = representedURL
            syncWindow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncWindow()
        }

        private func syncWindow() {
            guard let window else { return }
            if window.isDocumentEdited != isDocumentEdited {
                window.isDocumentEdited = isDocumentEdited
            }
            if window.representedURL != representedURL {
                window.representedURL = representedURL
            }
        }
    }
}
