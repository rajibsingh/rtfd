import RTFDCore
import SwiftUI
import WebKit

/// Hosts the single reusable `RTFDWebView` for formatted Markdown viewing,
/// along with a lightweight native macOS find bar overlay triggered by `Cmd+F` or `/` (in vi mode).
struct MarkdownFormattedView: View {
    private struct RenderTrigger: Equatable {
        let tabID: UUID
        let externalRevision: Int
        let textLength: Int
        let documentRelativePath: String
        let isDarkMode: Bool
    }

    let controller: ReusableMarkdownWebViewController
    let tabID: UUID
    let markdown: String
    let externalRevision: Int
    let documentRelativePath: String
    let projectRootURL: URL?
    let findTriggerNonce: Int
    let viKeybindingsEnabled: Bool

    @Environment(\.colorScheme) private var colorScheme

    @State private var isFindBarVisible = false
    @State private var findQuery = ""
    @State private var lastHandledFindNonce = 0
    @FocusState private var isFindFieldFocused: Bool

    private var renderTrigger: RenderTrigger {
        RenderTrigger(
            tabID: tabID,
            externalRevision: externalRevision,
            textLength: markdown.utf8.count,
            documentRelativePath: documentRelativePath,
            isDarkMode: colorScheme == .dark
        )
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ReusableWebViewHost(webView: controller.webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isFindBarVisible {
                FormattedFindBarView(
                    query: $findQuery,
                    matchFound: controller.lastFindMatched,
                    isFieldFocused: $isFindFieldFocused,
                    onFindNext: { controller.find(findQuery, backwards: false) },
                    onFindPrevious: { controller.find(findQuery, backwards: true) },
                    onClose: dismissFindBar
                )
                .padding(.top, 10)
                .padding(.trailing, 14)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onAppear {
            lastHandledFindNonce = findTriggerNonce
            controller.setViModeEnabled(viKeybindingsEnabled)
            wireViCallbacks()
            renderCurrentDocument()
        }
        .onChange(of: viKeybindingsEnabled) { _, newValue in
            controller.setViModeEnabled(newValue)
        }
        .onChange(of: renderTrigger) { oldValue, newValue in
            renderCurrentDocument()
            if oldValue.tabID != newValue.tabID && isFindBarVisible && !findQuery.isEmpty {
                controller.find(findQuery, backwards: false)
            }
        }
        .onChange(of: findTriggerNonce) { _, newValue in
            guard newValue != lastHandledFindNonce else { return }
            lastHandledFindNonce = newValue
            showFindBar()
        }
        .onChange(of: findQuery) { _, newValue in
            controller.find(newValue, backwards: false)
        }
    }

    private func wireViCallbacks() {
        controller.onViOpenSearch = {
            showFindBar()
        }
        controller.onViSearchStep = { forward in
            guard !findQuery.isEmpty else { return }
            controller.find(findQuery, backwards: !forward)
        }
    }

    private func showFindBar() {
        withAnimation(.easeOut(duration: 0.14)) {
            isFindBarVisible = true
        }
        isFindFieldFocused = true
    }

    private func renderCurrentDocument() {
        controller.render(
            tabID: tabID,
            markdown: markdown,
            documentRelativePath: documentRelativePath,
            projectRootURL: projectRootURL,
            isDarkMode: colorScheme == .dark
        )
    }

    private func dismissFindBar() {
        withAnimation(.easeIn(duration: 0.12)) {
            isFindBarVisible = false
        }
        isFindFieldFocused = false
        controller.clearFindSelection()
        // Return focus to the WebView so vi scrolling (`j`/`k`/`gg`/`G`/`n`/`N`) resumes immediately
        controller.webView.window?.makeFirstResponder(controller.webView)
    }
}

private struct ReusableWebViewHost: NSViewRepresentable {
    let webView: RTFDWebView

    func makeNSView(context: Context) -> RTFDWebView {
        webView
    }

    func updateNSView(_ nsView: RTFDWebView, context: Context) {}
}

private struct FormattedFindBarView: View {
    @Binding var query: String
    let matchFound: Bool?
    var isFieldFocused: FocusState<Bool>.Binding
    let onFindNext: () -> Void
    let onFindPrevious: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)

            TextField("Find in document…", text: $query)
                .textFieldStyle(.plain)
                .frame(width: 190)
                .focused(isFieldFocused)
                .onSubmit(onFindNext)

            if matchFound == false && !query.isEmpty {
                Text("No match")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()
                .frame(height: 16)

            Button(action: onFindPrevious) {
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .disabled(query.isEmpty)
            .accessibilityLabel("Previous Match")
            .help("Previous Match")

            Button(action: onFindNext) {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .disabled(query.isEmpty)
            .accessibilityLabel("Next Match")
            .help("Next Match")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.escape, modifiers: [])
            .accessibilityLabel("Close Find Bar")
            .help("Close Find Bar (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 6, y: 2)
    }
}
