import Foundation
import RTFDCore
import UniformTypeIdentifiers
import WebKit

/// Custom `WKURLSchemeHandler` serving strictly local resources under `rtfd-asset://`:
/// - `rtfd-asset://bundle/<path>` → app-bundled assets in `Renderer.bundle`
/// - `rtfd-asset://project/<path>` → local project images within the active security-scoped project root
@MainActor
final class RTFDAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "rtfd-asset"

    var activeProjectRootURL: URL?

    private let rendererBundleURL: URL?

    override init() {
        self.rendererBundleURL = Bundle.main.url(forResource: "Renderer", withExtension: "bundle")
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let requestURL = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        let host = requestURL.host ?? ""
        let rawPath = requestURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let relativePath = rawPath.removingPercentEncoding ?? rawPath

        let resolvedFileURL: URL?
        switch host {
        case "bundle":
            resolvedFileURL = resolveBundleFile(relativePath: relativePath)
        case "project":
            resolvedFileURL = resolveProjectFile(relativePath: relativePath)
        default:
            resolvedFileURL = nil
        }

        guard let fileURL = resolvedFileURL,
              let data = try? Data(contentsOf: fileURL)
        else {
            let response = HTTPURLResponse(
                url: requestURL,
                statusCode: 404,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain; charset=utf-8"]
            ) ?? URLResponse(url: requestURL, mimeType: "text/plain", expectedContentLength: 0, textEncodingName: "utf-8")
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didFinish()
            return
        }

        let mimeType = Self.mimeType(for: fileURL)
        let headers: [String: String] = [
            "Content-Type": mimeType,
            "Content-Length": "\(data.count)",
            "Cache-Control": host == "bundle" ? "max-age=3600" : "no-cache"
        ]

        let response = HTTPURLResponse(
            url: requestURL,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) ?? URLResponse(url: requestURL, mimeType: mimeType, expectedContentLength: data.count, textEncodingName: nil)

        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Responses complete synchronously from local disk; nothing in-flight to cancel.
    }

    private func resolveBundleFile(relativePath: String) -> URL? {
        guard let bundleRoot = rendererBundleURL?.standardizedFileURL else { return nil }
        return MarkdownPathResolver.safeFileURL(relativePath: relativePath, within: bundleRoot)
    }

    private func resolveProjectFile(relativePath: String) -> URL? {
        guard let projectRoot = activeProjectRootURL?.standardizedFileURL else { return nil }
        return MarkdownPathResolver.safeFileURL(relativePath: relativePath, within: projectRoot)
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "ico": return "image/x-icon"
        default:
            if let utType = UTType(filenameExtension: url.pathExtension),
               let preferred = utType.preferredMIMEType
            {
                return preferred
            }
            return "application/octet-stream"
        }
    }
}
