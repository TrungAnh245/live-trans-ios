import Observation
import SwiftUI
import WebKit

/// Turns what the user typed into a URL: a full URL is kept, a bare domain gets https,
/// anything else becomes a web search.
func webAddress(from input: String) -> URL? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    let lower = text.lowercased()
    if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
        return URL(string: text)
    }
    if !text.contains(" "), text.contains("."), let url = URL(string: "https://" + text), url.host != nil {
        return url
    }
    var components = URLComponents(string: "https://www.google.com/search")
    components?.queryItems = [URLQueryItem(name: "q", value: text)]
    return components?.url
}

@MainActor
@Observable
final class WebModel: NSObject, WKNavigationDelegate {
    static let home = "https://m.youtube.com"

    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored let probe: MediaProbe
    @ObservationIgnored let audio: PageAudioBridge
    var addressText = WebModel.home
    var canGoBack = false
    var canGoForward = false
    var loading = false

    override init() {
        let config = WKWebViewConfiguration()
        // Keep video inside the page: the native fullscreen player would cover the captions.
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let probe = MediaProbe()
        probe.install(in: config.userContentController)
        self.probe = probe
        let audio = PageAudioBridge()
        audio.install(in: config.userContentController)
        self.audio = audio
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        go()
    }

    func go() {
        guard let url = webAddress(from: addressText) else { return }
        webView.load(URLRequest(url: url))
    }

    private func sync() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        loading = webView.isLoading
        if let url = webView.url { addressText = url.absoluteString }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { sync() }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        probe.reset()
        audio.reset()
        sync()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { sync() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { sync() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { sync() }
}

struct WebView: UIViewRepresentable {
    let model: WebModel
    func makeUIView(context: Context) -> WKWebView { model.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
