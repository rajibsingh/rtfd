import AppKit
import CryptoKit
import Observation
import RTFDCore
import WebKit

/// Owns a single reusable `WKWebView` instance per window for all formatted Markdown tabs.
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

    let webView: WKWebView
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

    override init() {
        let handler = RTFDAssetSchemeHandler()
        self.schemeHandler = handler

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: RTFDAssetSchemeHandler.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        self.webView = webView

        super.init()

        let proxy = WeakScriptMessageProxy(target: self)
        configuration.userContentController.add(proxy, name: "rtfdLink")
        configuration.userContentController.add(proxy, name: "rtfdScroll")
        webView.navigationDelegate = self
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
