import SwiftUI
import WebKit

struct BooksShelf: View {
    @Environment(AppModel.self) private var app
    let query: String
    @State private var books: [Publication] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var reading: Publication?

    private let columns = [GridItem(.adaptive(minimum: 100, maximum: 180), spacing: 14, alignment: .top)]

    private var shown: [Publication] {
        let list = query.isEmpty ? books : books.filter {
            $0.title.localizedCaseInsensitiveContains(query) || ($0.author ?? "").localizedCaseInsensitiveContains(query)
        }
        return list.sorted { ($0.lastReadAt ?? "") > ($1.lastReadAt ?? "") }
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(shown) { book in
                    Button { reading = book } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            NovelCard(title: book.title, cover: book.cover, subtitle: book.author)
                            ProgressView(value: book.finished == true ? 1 : (book.totalProgression ?? 0))
                                .tint(book.finished == true ? .green : .accentColor)
                                .opacity(book.totalProgression == nil && book.finished != true ? 0 : 1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("book.\(book.id)")
                }
            }
            .padding()
        }
        .overlay {
            if !loaded { ProgressView() }
            else if books.isEmpty {
                ContentUnavailableView(error == nil ? "No books" : "Couldn't load books", systemImage: "book.closed",
                                       description: Text(error ?? "Books imported on the server appear here."))
            }
        }
        .task { if !loaded { await load() } }
        .refreshable { await load() }
        .fullScreenCover(item: $reading, onDismiss: { Task { await load() } }) { book in
            BookReaderView(book: book).environment(app)
        }
    }

    private func load() async {
        do {
            books = try await app.api.publications()
            app.store.write(books, key: "books")
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
            if books.isEmpty { books = app.store.read([Publication].self, key: "books") ?? [] }
        }
        loaded = true
    }
}

/// Serves `novelette-book://` requests from the API with the key in a header, so book
/// images load inside the web view without the key ever appearing in a URL.
final class BookAssetHandler: NSObject, WKURLSchemeHandler {
    let api: APIClient
    private var stopped = Set<ObjectIdentifier>()

    init(api: APIClient) { self.api = api }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        // Bundled reader fonts: WebKit cannot see fonts registered by the app process.
        if let url = task.request.url, url.path.hasPrefix("/fonts/") {
            let name = (url.lastPathComponent as NSString).deletingPathExtension
            guard let file = Bundle.main.url(forResource: name, withExtension: "ttf"), let data = try? Data(contentsOf: file) else {
                task.didFailWithError(URLError(.fileDoesNotExist)); return
            }
            task.didReceive(URLResponse(url: url, mimeType: "font/ttf", expectedContentLength: data.count, textEncodingName: nil))
            task.didReceive(data)
            task.didFinish()
            return
        }
        guard let url = task.request.url, let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path,
              path.hasPrefix("/api/v1/publications/"), let real = try? api.makeURL(path) else {
            task.didFailWithError(URLError(.badURL)); return
        }
        let id = ObjectIdentifier(task)
        Task { @MainActor in
            do {
                let data = try await api.imageData(api.authorizedRequest(real))
                guard !stopped.contains(id) else { return }
                task.didReceive(URLResponse(url: url, mimeType: nil, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            } catch {
                if !stopped.contains(id) { task.didFailWithError(error) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }
}

@MainActor
@Observable
final class BookReaderModel {
    let book: Publication
    let app: AppModel
    var html: String?
    var error: String?
    var progress: Double = 0
    var chrome = true
    var locator: PublicationLocator?
    private var lastSaved = Date.distantPast

    init(book: Publication, app: AppModel) { self.book = book; self.app = app }

    func load(palette: ReaderPalette) async {
        do {
            var items: [PublicationReadingOrderItem] = []
            var start = 0
            var revision = book.activeRevisionId
            while true {
                let page = try await app.api.publicationContent(book.id, start: start, limit: 32)
                revision = page.revisionId
                items += page.items ?? []
                guard let next = page.next, next > start else { break }
                start = next
            }
            locator = try? await app.api.publicationProgress(book.id)
            if locator?.revisionId != revision { locator = nil }
            let styles = (try? await app.api.publicationStyles(book.id)) ?? ""
            html = BookHTML.document(items: items, revision: revision, settings: app.reader, palette: palette, publisherCSS: styles)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func report(resource: String, revision: String, progression: Double, total: Double, force: Bool = false) {
        progress = total
        locator = PublicationLocator(revisionId: revision, resourceId: resource, progression: progression, totalProgression: total)
        guard force || Date().timeIntervalSince(lastSaved) > 4 else { return }
        lastSaved = Date()
        save()
    }

    func save() {
        guard let locator else { return }
        let api = app.api
        let id = book.id
        Task { try? await api.savePublicationProgress(id, locator) }
    }
}

enum BookHTML {
    static func escapeAttr(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }

    static func hex(_ c: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02x%02x%02x", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    static let fontFaces: String = {
        let faces: [(String, String, Int, String)] = [
            ("Literata", "Literata_400Regular", 400, "normal"), ("Literata", "Literata_400Regular_Italic", 400, "italic"),
            ("Literata", "Literata_700Bold", 700, "normal"), ("Literata", "Literata_700Bold_Italic", 700, "italic"),
            ("Atkinson Hyperlegible", "AtkinsonHyperlegible_400Regular", 400, "normal"),
            ("Atkinson Hyperlegible", "AtkinsonHyperlegible_400Regular_Italic", 400, "italic"),
            ("Atkinson Hyperlegible", "AtkinsonHyperlegible_700Bold", 700, "normal"),
            ("Atkinson Hyperlegible", "AtkinsonHyperlegible_700Bold_Italic", 700, "italic"),
        ]
        return faces.map { "@font-face { font-family: '\($0.0)'; src: url('/fonts/\($0.1).ttf'); font-weight: \($0.2); font-style: \($0.3); }" }
            .joined(separator: "\n")
    }()

    static func document(items: [PublicationReadingOrderItem], revision: String, settings: ReaderSettings, palette: ReaderPalette, publisherCSS: String) -> String {
        let family: String = {
            switch settings.font {
            case .literata: return "Literata, Georgia, serif"
            case .atkinson: return "'Atkinson Hyperlegible', -apple-system, sans-serif"
            case .newYork: return "ui-serif, Georgia, serif"
            case .system: return "-apple-system, system-ui, sans-serif"
            }
        }()
        let sections = items.map { item in
            "<section class=\"nv-section\" data-resource=\"\(escapeAttr(item.resource.id))\">\(item.resource.contentHtml ?? "")</section>"
        }.joined(separator: "\n")
        // Publisher CSS is kept but scoped below ours for colour and size, so themes still apply.
        let safePublisher = publisherCSS.replacingOccurrences(of: "</style", with: "")
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>\(safePublisher)</style>
        <style>
        \(fontFaces)
        html { -webkit-text-size-adjust: 100%; }
        body { margin: 0 auto; max-width: 40em; padding: 72px \(Int(settings.margin))px 120px; background: \(hex(palette.background)) !important;
               color: \(hex(palette.text)) !important; font-family: \(family) !important; font-size: \(Int(settings.fontSize))px !important;
               line-height: \(settings.lineSpacing) !important; text-align: \(settings.justify ? "justify" : "start"); hyphens: auto; -webkit-hyphens: auto; }
        body * { color: inherit !important; background-color: transparent !important; }
        p { margin: 0 0 0.85em; }
        img, svg { max-width: 100% !important; height: auto !important; }
        a { color: inherit !important; text-decoration: none; }
        .nv-section + .nv-section { border-top: 1px solid \(hex(palette.element)); margin-top: 2em; padding-top: 2em; }
        </style></head><body>
        \(sections)
        <script>
        const revision = "\(escapeAttr(revision))";
        function locate() {
          const secs = document.querySelectorAll('.nv-section');
          const y = window.scrollY + 80;
          let current = secs[0];
          for (const s of secs) { if (s.offsetTop <= y) current = s; else break; }
          if (!current) return;
          const within = Math.min(Math.max((y - current.offsetTop) / Math.max(current.offsetHeight, 1), 0), 1);
          const total = Math.min(Math.max(window.scrollY / Math.max(document.body.scrollHeight - window.innerHeight, 1), 0), 1);
          window.webkit.messageHandlers.position.postMessage({ resource: current.dataset.resource, revision, progression: within, total });
        }
        let pending = null;
        window.addEventListener('scroll', () => { if (pending) return; pending = setTimeout(() => { pending = null; locate(); }, 250); });
        function restore(resource, progression) {
          const s = document.querySelector('.nv-section[data-resource="' + CSS.escape(resource) + '"]');
          if (s) window.scrollTo(0, s.offsetTop + s.offsetHeight * progression - 80);
          locate();
        }
        </script>
        </body></html>
        """
    }
}

struct BookReaderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let book: Publication
    @State private var model: BookReaderModel?

    private var palette: ReaderPalette { ReaderPalette.resolve(app.reader.theme, systemDark: scheme == .dark) }

    var body: some View {
        ZStack(alignment: .top) {
            Color(palette.background).ignoresSafeArea()
            if let model, let html = model.html {
                BookWebView(html: html, model: model, api: app.api).ignoresSafeArea()
            } else if let error = model?.error {
                ContentUnavailableView("Couldn't open the book", systemImage: "book.closed", description: Text(error))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button { model?.save(); dismiss() } label: {
                    Image(systemName: "chevron.down").font(.headline).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Close book")
                .accessibilityIdentifier("book.close")
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                if let p = model?.progress { Text("\(Int(p * 100))%").font(.footnote.monospacedDigit()).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.regularMaterial)
            .foregroundStyle(Color(palette.text))
        }
        .task {
            let m = BookReaderModel(book: book, app: app)
            model = m
            await m.load(palette: palette)
        }
        .onDisappear { model?.save() }
    }
}

struct BookWebView: UIViewRepresentable {
    let html: String
    let model: BookReaderModel
    let api: APIClient

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(BookAssetHandler(api: api), forURLScheme: "novelette-book")
        config.userContentController.add(context.coordinator, name: "position")
        // Books are documents, not web apps: no network access except through the asset scheme.
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.navigationDelegate = context.coordinator
        web.accessibilityIdentifier = "book.web"
        web.loadHTMLString(html, baseURL: URL(string: "novelette-book://book/"))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let model: BookReaderModel
        init(model: BookReaderModel) { self.model = model }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let resource = body["resource"] as? String,
                  let revision = body["revision"] as? String else { return }
            let progression = body["progression"] as? Double ?? 0
            let total = body["total"] as? Double ?? 0
            Task { @MainActor in model.report(resource: resource, revision: revision, progression: progression, total: total) }
        }

        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                guard let l = model.locator else { return }
                let resource = l.resourceId.replacingOccurrences(of: "\"", with: "")
                _ = try? await web.evaluateJavaScript("restore(\"\(resource)\", \(l.progression ?? 0))")
            }
        }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            // Only the initial document load; links inside books never navigate away.
            action.navigationType == .other ? .allow : .cancel
        }
    }
}
