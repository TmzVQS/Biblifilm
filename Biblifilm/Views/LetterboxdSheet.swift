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

/// The film being rated, its web page and its state. Held by LibraryModel rather than by the view:
/// a library refresh or a rotated iPad must not take away a review half written.
/// Cookies are kept by the app, so signing in is done once.
@MainActor
final class LetterboxdPage: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    /// A question asked by the page ("Delete this entry?"). Always answered exactly once.
    struct Question {
        let text: String
        let canRefuse: Bool
        let answer: (Bool) -> Void
    }

    let item: MediaItem
    let webView: WKWebView
    @Published private(set) var question: Question?
    private var lastCrash = Date.distantPast
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var problem: String?
    private var watching: [NSKeyValueObservation] = []
    private var wanted: URL?

    init(_ item: MediaItem) {
        self.item = item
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

    /// Shown again after a rotation, the page stays where it was.
    func start() {
        if wanted == nil { open(Letterboxd.page(for: item)) }
    }

    func open(_ url: URL) {
        wanted = url
        problem = nil
        webView.load(URLRequest(url: url))
    }

    func retry() {
        if let url = wanted ?? webView.url { open(url) }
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
        // The page that failed is the one to try again, not the one still behind it.
        if let failed = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL { wanted = failed }
        problem = error.localizedDescription
    }

    /// The system stops a page that takes too much memory. Brought back once, not in a loop.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        wanted = webView.url ?? wanted
        if Date.now.timeIntervalSince(lastCrash) > 30 { retry() } else { problem = "La page s'est arrêtée." }
        lastCrash = .now
    }

    // Without these two, WebKit answers "no" by itself and nothing can be deleted on the site.
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        reply(false)
        question = Question(text: message, canRefuse: true, answer: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        reply(false)
        question = Question(text: message, canRefuse: false) { _ in completionHandler() }
    }

    func reply(_ yes: Bool) {
        guard let asked = question else { return }
        question = nil
        asked.answer(yes)
    }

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
    @ObservedObject var page: LetterboxdPage
    let onDone: () -> Void

    @State private var isChoosing = false
    /// Set while an automatic search is on its way: its answer, and nothing else, changes the page.
    /// Otherwise a background lookup could replace a review being written.
    @State private var followsNextMatch = false
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var height
    #endif

    /// As the library knows it now; as it was when opened if it has left the library since.
    private var item: MediaItem { model.items.first { $0.id == page.item.id } ?? page.item }

    private var isFlat: Bool {
        #if os(iOS)
        return height == .compact
        #else
        return false
        #endif
    }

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
                WebPage(view: page.webView).ignoresSafeArea(.container, edges: .bottom)
                if let problem = page.problem { failure(problem) }
            }
        }
        .background(Theme.windowBackground)
        #if os(macOS)
        .frame(minWidth: 760, idealWidth: 960, minHeight: 560, idealHeight: 760)
        #endif
        // Only « Fermer » closes it: Escape or a swipe meant for the page would lose the review.
        .interactiveDismissDisabled()
        .onAppear { page.start() }
        .onDisappear { page.reply(false) }
        .onChange(of: tmdbID) { _, id in
            guard followsNextMatch, let id else { return }
            followsNextMatch = false
            page.open(Letterboxd.film(tmdbID: id))
        }
        .sheet(isPresented: $isChoosing) {
            CorrectionSheet(model: model, item: item, initialTitle: item.parsed.title, onPick: { picked in
                followsNextMatch = picked == nil
                if let picked { page.open(Letterboxd.film(tmdbID: picked.providerID)) }
            }) { isChoosing = false }
        }
        .alert("Letterboxd", isPresented: Binding(
            get: { page.question != nil },
            // The buttons answer. Answering here too could say "no" just before a click on OK counts.
            set: { _ in }), presenting: page.question) { asked in
            Button("OK") { page.reply(true) }
            if asked.canRefuse { Button("Annuler", role: .cancel) { page.reply(false) } }
        } message: { Text($0.text) }
    }

    @ViewBuilder private var header: some View {
        // An iPhone on its side has little height: everything on one line.
        if isFlat {
            HStack(spacing: 8) {
                Text(filmName).font(.headline).lineLimit(1)
                actions
                closing
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ArtworkView(urlString: item.metadata?.posterURL, seed: item.groupingTitle,
                                symbol: "film", cornerRadius: 4)
                        .frame(width: 34)
                    filmLabel
                    Spacer(minLength: 0)
                    closing
                }
                actions
            }
            .padding(12)
        }
    }

    private var filmLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(filmName).font(.headline).lineLimit(2)
            Text(tmdbID != nil
                 ? "Film proposé d'après votre bibliothèque"
                 : "Film non identifié : choisissez-le dans les résultats")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var closing: some View {
        if page.isLoading { ProgressView().controlSize(.small) }
        Button("Fermer") { onDone() }
    }

    private var actions: some View {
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
