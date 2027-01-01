import SwiftUI
import WebKit

/// Letterboxd's own pages, opened on the right film.
///
/// Its API is closed to personal projects, so the film page itself is shown in the app: the user
/// signs in, rates and reviews there. Biblifilm never sees the password, and never clicks for them.
/// Same file in Biblifilm (Mac) and Biblifilm-iPad.
enum Letterboxd {
    static var base = URL(string: "https://letterboxd.com")!

    /// Letterboxd files its films under TMDB's ids: this address leads to that very film.
    static func film(tmdbID: Int) -> URL {
        base.appendingPathComponent("tmdb/\(tmdbID)/", isDirectory: true)
    }

    static func search(_ title: String) -> URL {
        // A slash ("Face/Off") would cut the address in two.
        let words = title.replacingOccurrences(of: "/", with: " ").split(separator: " ").joined(separator: " ")
        return base.appendingPathComponent("search/films", isDirectory: true)
            .appendingPathComponent(words, isDirectory: true)
    }

    /// The film's page when TMDB identified it, a search for its title otherwise.
    static func page(for item: MediaItem) -> URL {
        if let id = tmdbID(of: item) { return film(tmdbID: id) }
        return search(item.displayTitle)
    }

    static func tmdbID(of item: MediaItem) -> Int? {
        guard item.kind == .movie, let meta = item.metadata, meta.matched else { return nil }
        return meta.tmdbID
    }

    static func isOwn(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), let own = base.host else { return false }
        return host == own || host.hasSuffix("." + own)
    }
}

/// The web page and its state. Cookies are kept by the app, so signing in is done once.
@MainActor
final class LetterboxdPage: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var problem: String?
    private var watching: [NSKeyValueObservation] = []
    private var wanted: URL?

    override init() {
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        watching = [
            webView.observe(\.isLoading) { [weak self] view, _ in
                Task { @MainActor in self?.isLoading = view.isLoading }
            },
            webView.observe(\.canGoBack) { [weak self] view, _ in
                Task { @MainActor in self?.canGoBack = view.canGoBack }
            }
        ]
    }

    func open(_ url: URL) {
        wanted = url
        problem = nil
        webView.load(URLRequest(url: url))
    }

    func retry() {
        if let url = webView.url ?? wanted { open(url) }
    }

    /// Links that leave Letterboxd (JustWatch, TMDB…) go to the browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, action.navigationType == .linkActivated,
           action.targetFrame?.isMainFrame != false, !Letterboxd.isOwn(url) {
            Self.openOutside(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    /// Links meant for a new tab: there is only this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if Letterboxd.isOwn(url) { webView.load(action.request) } else { Self.openOutside(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { problem = nil }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        // Cancelled: another page was asked for meanwhile, or the link went to the browser.
        let code = (error as NSError).code
        guard code != NSURLErrorCancelled, code != 102 else { return }
        problem = error.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { retry() }

    static func openOutside(_ url: URL) {
        guard url.scheme == "https" || url.scheme == "http" else { return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}

#if os(macOS)
private struct WebPage: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct WebPage: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif

/// Rate and review a film. The film Biblifilm recognised is proposed; another can be picked.
struct LetterboxdSheet: View {
    @ObservedObject var model: LibraryModel
    let item: MediaItem
    let onDone: () -> Void

    @StateObject private var page = LetterboxdPage()
    @State private var isChoosing = false

    private var tmdbID: Int? { Letterboxd.tmdbID(of: item) }

    private var filmName: String {
        guard let year = item.metadata?.year ?? item.parsed.year else { return item.displayTitle }
        return "\(item.displayTitle) (\(String(year)))"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            ZStack {
                WebPage(view: page.webView)
                if let problem = page.problem { failure(problem) }
            }
        }
        .background(Theme.windowBackground)
        #if os(macOS)
        .frame(minWidth: 760, idealWidth: 960, minHeight: 560, idealHeight: 760)
        #endif
        .onAppear { page.open(Letterboxd.page(for: item)) }
        .onChange(of: tmdbID) { _, id in
            if let id { page.open(Letterboxd.film(tmdbID: id)) }
        }
        .sheet(isPresented: $isChoosing) {
            CorrectionSheet(model: model, item: item, initialTitle: item.parsed.title) {
                isChoosing = false
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ArtworkView(urlString: item.metadata?.posterURL, seed: item.groupingTitle,
                            symbol: "film", cornerRadius: 4)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(filmName).font(.headline).lineLimit(2)
                    Text(tmdbID != nil
                         ? "Film proposé d'après votre bibliothèque"
                         : "Film non identifié : choisissez-le dans les résultats")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if page.isLoading { ProgressView().controlSize(.small) }
                Button("Fermer") { onDone() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 8) {
                Button { page.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!page.canGoBack)
                    .accessibilityLabel("Page précédente")
                Button("Autre film…") { isChoosing = true }
                    .help("Choisir le bon film. La fiche de Biblifilm est corrigée aussi.")
                Button("Chercher") { page.open(Letterboxd.search(item.displayTitle)) }
                    .help("Chercher ce titre sur Letterboxd")
                Spacer(minLength: 0)
                Button { LetterboxdPage.openOutside(page.webView.url ?? Letterboxd.page(for: item)) } label: {
                    Image(systemName: "safari")
                }
                .help("Ouvrir dans le navigateur")
                .accessibilityLabel("Ouvrir dans le navigateur")
            }
            .buttonStyle(.bordered)
            .lineLimit(1)
        }
        .padding(12)
    }

    private func failure(_ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "wifi.slash").font(.largeTitle).foregroundStyle(.secondary)
            Text("Letterboxd ne répond pas").font(.headline)
            Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Réessayer") { page.retry() }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.windowBackground)
    }
}
