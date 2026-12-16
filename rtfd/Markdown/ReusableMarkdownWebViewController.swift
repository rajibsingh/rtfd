import AppKit
import CryptoKit
import Observation
import RTFDCore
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
        // Clean up any leading or consecutive separators left after stripping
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

        // Always allow Command shortcuts to bubble normally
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

/// Owns a single reusable `RTFDWebView` instance per window for all formatted Markdown tabs.
/// Defers loading the shell HTML until the first formatted render so empty or raw-text-only launches
/// avoid spinning up WebKit helper processes unnecessarily.
@MainActor
@Observable
final class ReusableMarkdownWebViewController: NSObject, WKNavigationDelegate {
    private struct RenderKey: Equatable {
        let tabID: UUID
        let markdownByteCount: Int
        let markdownDigest: SHA256.Digest
        let documentRelativePath: String
        let projectRootPath: String
        let isDarkMode: Bool
        let fragment: String?
    }

    private struct PendingRender {
        let key: RenderKey
        let markdown: String
        let scrollY: Double
    }

    let webView: RTFDWebView
    private let schemeHandler: RTFDAssetSchemeHandler

    private var hasRequestedShellLoad = false
    private var isShellLoaded = false
    private var pendingRender: PendingRender?
    private var lastRenderedKey: RenderKey?

    private var currentTabID: UUID?
    private var currentDocumentRelativePath: String = ""
    private var scrollPositions: [UUID: Double] = [:]

    var lastFindMatched: Bool?
    var pendingFragmentByTab: [UUID: String] = [:]

    var onOpenLocalDocument: ((String, String?) -> Void)?
    var onEditHere: ((UUID, PreviewClickHit) -> Void)?
    var onViOpenSearch: (() -> Void)?
    var onViSearchStep: ((Bool) -> Void)?

    override init() {
        let handler = RTFDAssetSchemeHandler()
        self.schemeHandler = handler

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: RTFDAssetSchemeHandler.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = RTFDWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        self.webView = webView

        super.init()

        let proxy = WeakScriptMessageProxy(target: self)
        configuration.userContentController.add(proxy, name: "rtfdLink")
        configuration.userContentController.add(proxy, name: "rtfdScroll")
        configuration.userContentController.add(proxy, name: "rtfdCopyCode")
        webView.navigationDelegate = self

        webView.onRequestEditHereAtPoint = { [weak self] point in
            self?.locateClickAndRequestEditHere(at: point)
        }
        webView.onViScrollCommand = { [weak self] command in
            self?.performViScroll(command)
        }
        webView.onViOpenSearch = { [weak self] in
            self?.onViOpenSearch?()
        }
        webView.onViSearchStep = { [weak self] forward in
            self?.onViSearchStep?(forward)
        }
    }

    func setViModeEnabled(_ enabled: Bool) {
        webView.isViModeEnabled = enabled
    }

    private func ensureShellLoaded() {
        guard !hasRequestedShellLoad else { return }
        hasRequestedShellLoad = true
        guard let shellURL = URL(string: "\(RTFDAssetSchemeHandler.scheme)://bundle/index.html") else { return }
        webView.load(URLRequest(url: shellURL))
    }

    func render(
        tabID: UUID,
        markdown: String,
        documentRelativePath: String,
        projectRootURL: URL?,
        isDarkMode: Bool
    ) {
        ensureShellLoaded()

        schemeHandler.activeProjectRootURL = projectRootURL
        schemeHandler.activeDocumentRelativePath = documentRelativePath
        currentTabID = tabID
        currentDocumentRelativePath = documentRelativePath

        let fragment = pendingFragmentByTab.removeValue(forKey: tabID)
        let (byteCount, digest) = Self.hashUTF8(markdown)
        let key = RenderKey(
            tabID: tabID,
            markdownByteCount: byteCount,
            markdownDigest: digest,
            documentRelativePath: documentRelativePath,
            projectRootPath: projectRootURL?.standardizedFileURL.path ?? "",
            isDarkMode: isDarkMode,
            fragment: fragment
        )

        if lastRenderedKey == key {
            return
        }

        let savedScroll = scrollPositions[tabID] ?? 0
        let request = PendingRender(key: key, markdown: markdown, scrollY: savedScroll)

        if !isShellLoaded {
            pendingRender = request
            return
        }

        executeRender(request)
    }

    func clearScrollState(for tabID: UUID) {
        scrollPositions.removeValue(forKey: tabID)
        pendingFragmentByTab.removeValue(forKey: tabID)
    }

    // MARK: - Edit Here & Vi Scroll

    private func locateClickAndRequestEditHere(at domPoint: CGPoint) {
        guard let tabID = currentTabID, isShellLoaded else { return }

        webView.callAsyncJavaScript(
            "return window.rtfdLocateClick(x, y);",
            arguments: ["x": Double(domPoint.x), "y": Double(domPoint.y)],
            in: nil,
            in: .page
        ) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                let hit: PreviewClickHit
                if case .success(let raw) = result, let dict = raw as? [String: Any] {
                    hit = PreviewClickHit(
                        isFrontmatter: (dict["isFrontmatter"] as? Bool) ?? false,
                        isBlockStartOnly: (dict["isBlockStartOnly"] as? Bool) ?? false,
                        blockBodyUTF16Offset: (dict["blockBodyUTF16Offset"] as? NSNumber)?.intValue ?? 0,
                        blockBodyUTF16Length: (dict["blockBodyUTF16Length"] as? NSNumber)?.intValue ?? 0,
                        beforeText: (dict["beforeText"] as? String) ?? "",
                        afterText: (dict["afterText"] as? String) ?? ""
                    )
                } else {
                    hit = PreviewClickHit(blockBodyUTF16Offset: 0)
                }
                self.onEditHere?(tabID, hit)
            }
        }
    }

    private func performViScroll(_ command: String) {
        guard isShellLoaded else { return }
        webView.callAsyncJavaScript(
            "window.rtfdViScroll(command);",
            arguments: ["command": command],
            in: nil,
            in: .page
        ) { _ in }
    }

    // MARK: - Find in Formatted View

    func find(_ query: String, backwards: Bool = false) {
        guard !query.isEmpty else {
            lastFindMatched = nil
            clearFindSelection()
            return
        }

        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true

        webView.find(query, configuration: config) { [weak self] result in
            Task { @MainActor in
                self?.lastFindMatched = result.matchFound
            }
        }
    }

    func clearFindSelection() {
        lastFindMatched = nil
        webView.evaluateJavaScript("window.getSelection()?.removeAllRanges();") { _, _ in }
    }

    // MARK: - Private Rendering

    private static func hashUTF8(_ text: String) -> (byteCount: Int, digest: SHA256.Digest) {
        var copy = text
        var byteCount = 0
        var hasher = SHA256()
        copy.withUTF8 { buffer in
            byteCount = buffer.count
            hasher.update(bufferPointer: UnsafeRawBufferPointer(buffer))
        }
        return (byteCount, hasher.finalize())
    }

    private func executeRender(_ request: PendingRender) {
        lastRenderedKey = request.key
        pendingRender = nil

        let parsed = MarkdownFrontmatterParser.parse(request.markdown)
        let frontmatterDicts: [[String: String]] = parsed.frontmatter.map {
            ["key": $0.key, "value": $0.value]
        }

        var payload: [String: Any] = [
            "markdown": parsed.body,
            "frontmatter": frontmatterDicts,
            "isDarkMode": request.key.isDarkMode,
            "scrollY": request.scrollY
        ]
        if let fragment = request.key.fragment {
            payload["fragment"] = fragment
        }

        webView.callAsyncJavaScript(
            "return window.rtfdRender(payload);",
            arguments: ["payload": payload],
            in: nil,
            in: .page
        ) { _ in }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isShellLoaded = true
        if let pending = pendingRender {
            executeRender(pending)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        if url.scheme == RTFDAssetSchemeHandler.scheme && url.host == "bundle" && url.path == "/index.html" {
            decisionHandler(.allow)
            return
        }

        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" || scheme == "mailto" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.cancel)
    }

    // MARK: - Script Message Handling

    fileprivate func handleScriptMessage(name: String, body: Any) {
        switch name {
        case "rtfdScroll":
            if let scrollY = body as? Double, let tabID = currentTabID {
                scrollPositions[tabID] = scrollY
            } else if let scrollNum = body as? NSNumber, let tabID = currentTabID {
                scrollPositions[tabID] = scrollNum.doubleValue
            }

        case "rtfdLink":
            guard let rawHref = body as? String else { return }
            handleLinkClick(rawHref: rawHref)

        case "rtfdCopyCode":
            guard let code = body as? String else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(code, forType: .string)

        default:
            break
        }
    }

    private func handleLinkClick(rawHref: String) {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" || scheme == "mailto"
        {
            NSWorkspace.shared.open(url)
            return
        }

        if let resolved = MarkdownPathResolver.resolveRelativeReference(
            trimmed,
            fromDocumentRelativePath: currentDocumentRelativePath
        ) {
            onOpenLocalDocument?(resolved.relativePath, resolved.fragment)
        }
    }
}

/// Weak proxy preventing a retain cycle between `WKUserContentController` and `ReusableMarkdownWebViewController`.
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: ReusableMarkdownWebViewController?

    init(target: ReusableMarkdownWebViewController) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        MainActor.assumeIsolated {
            target?.handleScriptMessage(name: message.name, body: message.body)
        }
    }
}
