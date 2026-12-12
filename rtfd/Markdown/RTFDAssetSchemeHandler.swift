import Foundation
import RTFDCore
import UniformTypeIdentifiers
import WebKit

/// Custom `WKURLSchemeHandler` serving strictly local resources under `rtfd-asset://`:
/// - `rtfd-asset://bundle/<path>` → app-bundled assets in `Renderer.bundle`
/// - `rtfd-asset://project/?ref=<rawRelativeRef>` → local project images resolved via `MarkdownPathResolver`
/// - `rtfd-asset://project/<relativePath>` → direct project-relative asset paths
@MainActor
final class RTFDAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "rtfd-asset"

    var activeProjectRootURL: URL?
    var activeDocumentRelativePath: String = ""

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
        let resolvedFileURL: URL?

        switch host {
        case "bundle":
            let rawPath = requestURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let relativePath = rawPath.removingPercentEncoding ?? rawPath
            resolvedFileURL = resolveBundleFile(relativePath: relativePath)

        case "project":
            resolvedFileURL = resolveProjectFile(for: requestURL)

        default:
            resolvedFileURL = nil
        }

        guard let fileURL = resolvedFileURL,
              let data = try? Data(contentsOf: fileURL)
        else {
            respond(
                to: urlSchemeTask,
                url: requestURL,
                statusCode: 404,
                mimeType: "text/plain; charset=utf-8",
                data: Data(),
                cacheControl: "no-cache"
            )
            return
        }

        respond(
            to: urlSchemeTask,
            url: requestURL,
            statusCode: 200,
            mimeType: Self.mimeType(for: fileURL),
            data: data,
            cacheControl: host == "bundle" ? "max-age=3600" : "no-cache"
        )
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Local disk reads complete synchronously; nothing in-flight to cancel.
    }

    private func respond(
        to task: any WKURLSchemeTask,
        url: URL,
        statusCode: Int,
        mimeType: String,
        data: Data,
        cacheControl: String
    ) {
        let headers: [String: String] = [
            "Content-Type": mimeType,
            "Content-Length": "\(data.count)",
            "Cache-Control": cacheControl
        ]
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) ?? URLResponse(
            url: url,
            mimeType: mimeType,
            expectedContentLength: data.count,
            textEncodingName: nil
        )

        task.didReceive(response)
        if !data.isEmpty {
            task.didReceive(data)
        }
        task.didFinish()
    }

    private func resolveBundleFile(relativePath: String) -> URL? {
        guard let bundleRoot = rendererBundleURL?.standardizedFileURL else { return nil }
        return MarkdownPathResolver.safeFileURL(relativePath: relativePath, within: bundleRoot)
    }

    private func resolveProjectFile(for requestURL: URL) -> URL? {
        guard let projectRoot = activeProjectRootURL?.standardizedFileURL else { return nil }

        // Preferred path: `?ref=<rawRelativeRef>` resolved via Swift's single-source-of-truth MarkdownPathResolver
        if let components = URLComponents(url: requestURL, resolvingAgainstBaseURL: false),
           let rawRef = components.queryItems?.first(where: { $0.name == "ref" })?.value
        {
            guard let resolved = MarkdownPathResolver.resolveRelativeReference(
                rawRef,
                fromDocumentRelativePath: activeDocumentRelativePath
            ) else {
                return nil
            }
            return MarkdownPathResolver.safeFileURL(relativePath: resolved.relativePath, within: projectRoot)
        }

        let rawPath = requestURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let relativePath = rawPath.removingPercentEncoding ?? rawPath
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
