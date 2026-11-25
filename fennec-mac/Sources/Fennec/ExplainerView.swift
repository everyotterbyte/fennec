import AppKit
import SwiftUI
import WebKit

// MARK: 0 How Fennec works

/// The bundled explainer in a web view that loads only its own files: nothing is stored, every network
/// request and every navigation away is refused, and its last button's `fennec:explainer-done` event moves on.
struct ExplainerView: NSViewRepresentable {
    static let scheme = "fennec-explainer"
    /// Only bundled files: scripts, styles and images from the explainer itself, nothing from the network.
    static let policy = "default-src 'none'; script-src \(scheme): 'unsafe-inline'; style-src \(scheme): 'unsafe-inline'; img-src \(scheme): data:; font-src \(scheme): data:; media-src \(scheme):"
    let done: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(context.coordinator, forURLScheme: Self.scheme)
        let controller = configuration.userContentController
        controller.add(context.coordinator, name: "explainerDone")
        controller.addUserScript(WKUserScript(source: "window.addEventListener('fennec:explainer-done', function (e) { e.preventDefault(); window.webkit.messageHandlers.explainerDone.postMessage(true); });",
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setAccessibilityLabel("How Fennec works")
        view.load(URLRequest(url: URL(string: "\(Self.scheme)://explainer/index.html")!))
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.done = done }
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "explainerDone")
    }

    /// The bundled file a request names, or nil for anything outside the explainer's folder.
    static func file(for url: URL, in root: URL) -> URL? {
        guard url.scheme == scheme else { return nil }
        let base = root.standardizedFileURL.path, file = root.appendingPathComponent(url.path).standardizedFileURL
        return file.path.hasPrefix(base + "/") ? file : nil
    }

    @MainActor final class Coordinator: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKScriptMessageHandler {
        var done: () -> Void
        private let root = Bundle.module.url(forResource: "Explainer", withExtension: nil)
        init(done: @escaping () -> Void) { self.done = done }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            guard let url = task.request.url, let root, let file = ExplainerView.file(for: url, in: root), let data = try? Data(contentsOf: file) else {
                task.didFailWithError(URLError(.fileDoesNotExist)); return
            }
            let type = ["html": "text/html; charset=utf-8", "css": "text/css", "js": "text/javascript", "jpg": "image/jpeg", "png": "image/png", "svg": "image/svg+xml"][file.pathExtension] ?? "application/octet-stream"
            task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Security-Policy": ExplainerView.policy])!)
            task.didReceive(data); task.didFinish()
        }
        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.request.url?.scheme == ExplainerView.scheme ? .allow : .cancel
        }
        // The arrow keys and Return work at once.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { webView.window?.makeFirstResponder(webView) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "explainerDone" { done() }
        }
    }
}
