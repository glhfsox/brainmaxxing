import AppKit
import SwiftUI
import WebKit

/// An assistant message with formulas: Markdown + KaTeX in a small offline web view (`DigestWeb/chat.html`),
/// as tall as its content. While `streaming`, an unclosed formula is held back until its closing delimiter arrives.
struct ChatMathView: View {
    let text: String
    let streaming: Bool
    let home: URL
    let onOpen: @MainActor (String) -> Void
    @State private var height: CGFloat
    @State private var failed = false
    /// The page has drawn this message at least once; until then the native text before the first formula stands
    /// in, so a message that just switched from `Text` to this view (first `$` mid-stream) never goes blank.
    @State private var ready = false

    /// Last measured height per message text, so a view recreated by the lazy stack (or the finished copy of a
    /// streamed answer) starts at its size instead of growing from zero.
    @MainActor private static var heights: [Int: CGFloat] = [:]

    init(text: String, streaming: Bool, home: URL, onOpen: @escaping @MainActor (String) -> Void) {
        self.text = text
        self.streaming = streaming
        self.home = home
        self.onOpen = onOpen
        _height = State(initialValue: Self.heights[text.hashValue] ?? 0)
    }

    var body: some View {
        if failed {
            Text(ChatMarkdown.attributed(text))         // the page did not load: raw formulas beat an empty message
        } else {
            ZStack(alignment: .topLeading) {
                ChatMathWebView(text: text, streaming: streaming, home: home, onOpen: onOpen,
                                onFailure: { failed = true },
                                onHeight: { measured in
                                    height = measured
                                    ready = true
                                    Self.heights[text.hashValue] = measured
                                })
                .frame(height: height)
                .opacity(ready ? 1 : 0)
                if !ready {
                    Text(ChatMarkdown.attributed(Self.beforeMath(text)))
                }
            }
        }
    }

    private static func beforeMath(_ text: String) -> String {
        let first = ["$", "\\(", "\\["].compactMap { text.range(of: $0)?.lowerBound }.min()
        return first.map { String(text[..<$0]) } ?? text
    }
}

private struct ChatMathWebView: NSViewRepresentable {
    let text: String
    let streaming: Bool
    let home: URL
    let onOpen: @MainActor (String) -> Void
    let onFailure: @MainActor () -> Void
    let onHeight: @MainActor (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakMessageHandler(context.coordinator), name: "chat")
        let webView = TranscriptWebView(frame: .zero, configuration: config)
        // No public API for a transparent WKWebView on macOS; the message sits on the transcript's background.
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        context.coordinator.attach(webView, home: home)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onOpen = onOpen
        context.coordinator.onFailure = onFailure
        context.coordinator.onHeight = onHeight
        context.coordinator.show(text: text, streaming: streaming)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "chat")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onOpen: (@MainActor (String) -> Void)?
        var onFailure: (@MainActor () -> Void)?
        var onHeight: (@MainActor (CGFloat) -> Void)?
        private weak var webView: WKWebView?
        private var pageURL: URL?
        private var pageLoaded = false
        private var latest: (text: String, streaming: Bool)?
        private var sent: (text: String, streaming: Bool)?

        func attach(_ webView: WKWebView, home: URL) {
            self.webView = webView
            Task { await load(home: home) }
        }

        private func load(home: URL) async {
            guard let webView else { return }
            do {
                // Same offline rules as the digest page: nothing but file: loads.
                guard let rules = try await WKContentRuleListStore.default()?.compileContentRuleList(
                    forIdentifier: "brainmaxxing.offline", encodedContentRuleList: DigestWebView.Coordinator.offlineRules)
                else { throw WebBundle.Failure.offlineRules }
                webView.configuration.userContentController.add(rules)
                let page = try await WebBundle.page(home: home).deletingLastPathComponent().appendingPathComponent("chat.html")
                pageURL = page
                webView.loadFileURL(page, allowingReadAccessTo: home)
            } catch {
                onFailure?()
            }
        }

        func show(text: String, streaming: Bool) {
            latest = (text, streaming)
            flush()
        }

        private func flush() {
            guard pageLoaded, let webView, let latest, sent.map({ $0 != latest }) ?? true else { return }
            sent = latest
            webView.callAsyncJavaScript("window.update(t, s)", arguments: ["t": latest.text, "s": latest.streaming],
                                        in: nil, in: .page)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, url.isFileURL, url.path == pageURL?.path else { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pageLoaded = true
            sent = nil
            flush()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            pageLoaded = false
            webView.reload()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            switch body["type"] as? String {
            case "height":
                if let h = body["height"] as? Double, h.isFinite, h >= 0 { onHeight?(CGFloat(h)) }
            case "open":
                if let url = body["url"] as? String { onOpen?(url) }
            default:
                break
            }
        }
    }
}

/// Vertical wheel scrolling belongs to the transcript around the message; horizontal stays here for wide
/// formulas and code blocks.
private final class TranscriptWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
