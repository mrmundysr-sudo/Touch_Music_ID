import SwiftUI
import WebKit

struct WebsiteView: View {
    var url: URL; var title: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = WebsiteModel()
    var body: some View {
        NavigationStack {
            WebsiteWebView(model: model, url: url).ignoresSafeArea(edges: .bottom)
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }; ToolbarItemGroup(placement: .topBarTrailing) { Button { model.web.goBack() } label: { Image(systemName: "chevron.left") }; Button { model.web.reload() } label: { Image(systemName: "arrow.clockwise") }; Link(destination: model.web.url ?? url) { Image(systemName: "safari") } } }
                .overlay(alignment: .bottom) { if let error = model.error { Text(error).font(.caption).padding().background(.regularMaterial) } }
        }
    }
}
final class WebsiteModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    @Published var error: String?
    override init() { let c = WKWebViewConfiguration(); c.allowsInlineMediaPlayback = true; c.allowsPictureInPictureMediaPlayback = true; web = WKWebView(frame: .zero, configuration: c); super.init(); web.navigationDelegate = self; web.uiDelegate = self; web.allowsBackForwardNavigationGestures = true }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) { guard let url = navigationAction.request.url, ["http", "https", "about"].contains(url.scheme ?? "") else { decisionHandler(.cancel); return }; decisionHandler(.allow) }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { if navigationAction.targetFrame == nil, let url = navigationAction.request.url, Net.httpURL(url.absoluteString) != nil { webView.load(navigationAction.request) }; return nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if (error as NSError).code != NSURLErrorCancelled { self.error = "This page could not open. Try Reload or open it in Safari." } }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { error = nil }
}
struct WebsiteWebView: UIViewRepresentable {
    var model: WebsiteModel; var url: URL
    func makeUIView(context: Context) -> WKWebView { model.web.load(URLRequest(url: url)); return model.web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
    static func dismantleUIView(_ uiView: WKWebView, coordinator: ()) { uiView.stopLoading(); uiView.loadHTMLString("", baseURL: nil) }
}
