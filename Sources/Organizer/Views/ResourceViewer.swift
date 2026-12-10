import SwiftUI
import WebKit

/// Built-in web reader for resources: local HTML files open here instead of the browser
/// (web links too, on demand). One window per resource (`WindowGroup` "resource").
@MainActor
final class ResourceWebModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var loading = false
    @Published var pageTitle = ""
    @Published var error: String?
    private var loaded: URL?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    func load(_ url: URL) {
        guard url != loaded else { return }
        loaded = url
        error = nil
        if url.isFileURL {
            // Read access to the whole folder so the page finds its CSS, scripts and images.
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    func reload() {
        error = nil
        if webView.url == nil, let loaded { self.loaded = nil; load(loaded) } else { webView.reload() }
    }

    private func refresh() {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        loading = webView.isLoading
        pageTitle = webView.title ?? ""
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { refresh() }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { refresh() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { refresh() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fail(error) }

    private func fail(_ e: Error) {
        refresh()
        if (e as NSError).code != NSURLErrorCancelled { error = e.localizedDescription }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // mailto:, tel:… and other non-web schemes go to the system.
        if let u = action.request.url, let scheme = u.scheme?.lowercased(),
           !["http", "https", "file", "about", "data", "blob"].contains(scheme) {
            NSWorkspace.shared.open(u)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    /// Links with target="_blank": stay in the same reader.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url {
            if u.isFileURL { webView.loadFileURL(u, allowingReadAccessTo: u.deletingLastPathComponent()) }
            else { webView.load(action.request) }
        }
        return nil
    }
}

private struct ResourceWebView: NSViewRepresentable {
    let model: ResourceWebModel
    func makeNSView(context: Context) -> WKWebView { model.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct ResourceViewerView: View {
    @EnvironmentObject var store: Store
    let artifactId: String
    @StateObject private var model = ResourceWebModel()

    var body: some View {
        if let item = store.artifact(artifactId), let url = item.resolvedURL {
            Group {
                if item.isMissing {
                    EmptyState(icon: "exclamationmark.triangle", title: "Fichier introuvable", message: item.location)
                } else if let error = model.error {
                    EmptyState(icon: "wifi.exclamationmark", title: "Impossible d'afficher la page", message: error)
                } else {
                    ResourceWebView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(item.title.isEmpty ? "Ressource" : item.title)
            .navigationSubtitle(model.pageTitle.isEmpty || model.pageTitle == item.title ? item.location : model.pageTitle)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { model.webView.goBack() } label: { Label("Précédent", systemImage: "chevron.left") }
                        .disabled(!model.canGoBack)
                        .keyboardShortcut("[")
                    Button { model.webView.goForward() } label: { Label("Suivant", systemImage: "chevron.right") }
                        .disabled(!model.canGoForward)
                        .keyboardShortcut("]")
                }
                ToolbarItemGroup {
                    if model.loading { ProgressView().controlSize(.small) }
                    Button { model.reload() } label: { Label("Recharger", systemImage: "arrow.clockwise") }
                        .keyboardShortcut("r")
                        .help("Recharger (⌘R)")
                    if item.isLocalFile {
                        Button { item.revealInFinder() } label: { Label("Afficher dans le Finder", systemImage: "folder") }
                            .help("Afficher dans le Finder")
                    }
                    Button { NSWorkspace.shared.open(model.webView.url ?? url) } label: { Label("Ouvrir dans le navigateur", systemImage: "safari") }
                        .help("Ouvrir dans le navigateur")
                }
            }
            .task(id: url) { if !item.isMissing { model.load(url) } }
        } else {
            EmptyState(icon: "questionmark.folder", title: "Ressource introuvable", message: "Elle a peut-être été supprimée.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
