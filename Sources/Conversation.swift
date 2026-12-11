import SwiftUI
import WebKit

struct ConversationView: NSViewRepresentable {
    let messages: [ChatMessage]
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        if let page = Bundle.main.url(forResource: "Conversation", withExtension: "html") {
            web.loadFileURL(page, allowingReadAccessTo: Bundle.main.resourceURL!)
        }
        return web
    }
    func updateNSView(_ web: WKWebView, context: Context) {
        guard let data = try? JSONEncoder().encode(messages), let json = String(data: data, encoding: .utf8) else { return }
        let script = "setMessages(\(json))"
        guard context.coordinator.script != script else { return }
        context.coordinator.script = script
        if context.coordinator.ready { web.evaluateJavaScript(script) }
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var script = "setMessages([])", ready = false
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true; webView.evaluateJavaScript(script) }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
        }
    }
}
