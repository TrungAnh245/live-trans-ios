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

/// One browser tab: a web view with its own caption hooks.
@MainActor
@Observable
final class WebModel: NSObject, WKNavigationDelegate, WKUIDelegate, Identifiable {
    static let home = "https://m.youtube.com"

    nonisolated let id = UUID()
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored let probe: MediaProbe
    @ObservationIgnored let audio: PageAudioBridge
    var addressText: String
    var title = ""
    var currentURL: URL?
    var canGoBack = false
    var canGoForward = false
    var loading = false
    var progress = 0.0
    /// Ask sites for their desktop layout.
    var desktop = false
    /// While the user types in the address field, page loads must not overwrite it.
    @ObservationIgnored var isEditingAddress = false
    /// A page wants another window: the address, and whether the user tapped a link (as opposed to a script opening it).
    @ObservationIgnored var onOpenWindow: ((URL, Bool) -> Void)?
    /// A page finished loading: title and address, for the history.
    @ObservationIgnored var onVisit: ((String, URL) -> Void)?
    @ObservationIgnored private var progressWatch: NSKeyValueObservation?

    init(address: String = WebModel.home) {
        addressText = address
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
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in self?.webView.reload() }, for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        progressWatch = webView.observe(\.estimatedProgress) { [weak self] view, _ in
            let value = view.estimatedProgress
            Task { @MainActor in self?.progress = value }
        }
        go()
    }

    func go() {
        guard let url = webAddress(from: addressText) else { return }
        webView.load(URLRequest(url: url))
    }

    func open(_ url: URL) {
        addressText = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func find() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func toggleDesktop() {
        desktop.toggle()
        webView.reload()
    }

    private func sync() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        loading = webView.isLoading
        title = webView.title ?? ""
        currentURL = webView.url
        if let url = webView.url, !isEditingAddress { addressText = url.absoluteString }
        if !webView.isLoading { webView.scrollView.refreshControl?.endRefreshing() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = desktop ? .desktop : .mobile
        // Adverts try to jump to other apps (app store, dialer): stay in the browser.
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        let allowed = ["http", "https", "about", "blob", "data", "file"].contains(scheme)
        decisionHandler(allowed ? .allow : .cancel, preferences)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, url.scheme?.lowercased().hasPrefix("http") == true {
            onOpenWindow?(url, navigationAction.navigationType == .linkActivated)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { sync() }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        probe.reset()
        audio.reset()
        sync()
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        sync()
        if let url = webView.url, url.scheme?.hasPrefix("http") == true {
            onVisit?(title.isEmpty ? (url.host ?? url.absoluteString) : title, url)
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { sync() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { sync() }
}

struct WebView: UIViewRepresentable {
    let model: WebModel
    func makeUIView(context: Context) -> UIView {
        let holder = UIView()
        attach(to: holder)
        return holder
    }
    func updateUIView(_ uiView: UIView, context: Context) { attach(to: uiView) }

    /// Shows this tab's web view in the holder (tabs keep their web views alive while hidden).
    private func attach(to holder: UIView) {
        let web = model.webView
        guard web.superview !== holder else { return }
        holder.subviews.forEach { $0.removeFromSuperview() }
        web.frame = holder.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(web)
    }
}
