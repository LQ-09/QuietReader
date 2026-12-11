import AppKit
import WebKit
import PDFKit

// Reuse the local Markdown/KaTeX renderer, then let WebKit paginate for paper.
@MainActor final class Appendix: NSObject, WKNavigationDelegate {
    private let web: WKWebView
    private var printed: CheckedContinuation<Bool, Never>?
    private var printWindow: NSWindow?
    private var loaded: CheckedContinuation<Void, Error>?
    override init() {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 960), configuration: config)
        super.init(); web.navigationDelegate = self
    }
    func render(_ messages: [ChatMessage], resources: URL, paperSize: NSSize) async throws -> PDFDocument {
        let horizontalMargin = min(48, paperSize.width * 0.08)
        let verticalMargin = min(48, paperSize.height * 0.07)
        web.frame.size = NSSize(width: max(1, paperSize.width - 2 * horizontalMargin),
                                height: max(1, paperSize.height - 2 * verticalMargin))
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            web.loadFileURL(resources.appendingPathComponent("Conversation.html"), allowingReadAccessTo: resources)
        }
        try Task.checkCancellation()
        let json = String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
        _ = try await web.evaluateJavaScript("document.body.classList.add('paper'); setMessages(\(json));")
        _ = try await web.callAsyncJavaScript("await document.fonts.ready; return true;", arguments: [:], in: nil, contentWorld: .page)
        try Task.checkCancellation()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("QuietReader-layout-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("layout.pdf")
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: target])
        info.paperSize = paperSize
        info.topMargin = verticalMargin; info.bottomMargin = verticalMargin
        info.leftMargin = horizontalMargin; info.rightMargin = horizontalMargin
        info.isVerticallyCentered = false; info.isHorizontallyCentered = false
        let operation = web.printOperation(with: info)
        operation.showsPrintPanel = false; operation.showsProgressPanel = false
        operation.canSpawnSeparateThread = true
        let window = NSWindow(contentRect: web.frame, styleMask: [], backing: .buffered, defer: false)
        window.contentView = web; printWindow = window
        defer { window.contentView = nil; printWindow = nil }
        let success = await withCheckedContinuation { continuation in
            printed = continuation
            operation.runModal(for: window, delegate: self, didRun: #selector(didPrint(_:success:context:)), contextInfo: nil)
        }
        try Task.checkCancellation()
        guard success, let data = try? Data(contentsOf: target),
              let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw ReaderError("回答排版失败，请重试。")
        }
        return document
    }
    @objc private func didPrint(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) { printed?.resume(returning: success); printed = nil }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded?.resume(throwing: error); loaded = nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loaded?.resume(throwing: error); loaded = nil }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { loaded?.resume(throwing: ReaderError("回答排版进程已退出，请重试。")); loaded = nil }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) { decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel) }
}
