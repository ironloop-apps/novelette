import SwiftUI

// The server's AI book tools in the app: "Previously On" when returning to a book, "Who's Who"
// from the reader's menu, recaps under finished sections in the contents and tags on the book's
// page. The rules (what to show when, spoiler safety) live in Core/BookRecaps.swift.

/// App-wide: whether the server writes AI recaps, with which model, and the reader's switches.
@MainActor
@Observable
final class BookAIService {
    enum Server: String, Codable { case on, off, unsupported }
    private struct Saved: Codable { var server: Server; var model: String? }

    private let api: APIClient
    private let store: OfflineStore
    private let defaults: UserDefaults
    @ObservationIgnored private var checkedAt: Date?

    /// nil until the server has been asked once (on this device, ever).
    private(set) var server: Server? = nil
    private(set) var model: String? = nil

    /// The reader's own switch for every AI tool.
    var enabled: Bool { didSet { defaults.set(enabled, forKey: "ai.enabled") } }
    /// "Previously On" by itself when a book is opened after a break.
    var previouslyOnReturn: Bool { didSet { defaults.set(previouslyOnReturn, forKey: "ai.previouslyOnReturn") } }

    init(api: APIClient, store: OfflineStore, defaults: UserDefaults) {
        self.api = api
        self.store = store
        self.defaults = defaults
        self.enabled = defaults.object(forKey: "ai.enabled") as? Bool ?? true
        self.previouslyOnReturn = defaults.object(forKey: "ai.previouslyOnReturn") as? Bool ?? true
        if let saved = store.read(Saved.self, key: "ai-status") {
            // The model isn't kept: the server may have changed writers since, and an old name is wrong.
            server = saved.server
        }
    }

    /// Whether a book's AI tools are offered at all. A server that never answered (offline since
    /// install) still gets them if this book has saved answers.
    func offered(hasData: Bool) -> Bool {
        guard enabled else { return false }
        switch server {
        case .on: return true
        case .off, .unsupported: return false
        case nil: return hasData
        }
    }

    /// Asks the server at most every ten minutes; a failure keeps the last answer.
    func refreshStatus(force: Bool = false) async {
        if !force, let checkedAt, Date().timeIntervalSince(checkedAt) < 600 { return }
        do {
            let status = try await api.aiStatus()
            apply(status.enabled ? .on : .off, model: status.model)
        } catch APIError.status(404) {
            apply(.unsupported, model: nil)
        } catch {}
    }

    private func apply(_ state: Server, model: String?) {
        checkedAt = Date()
        if server != state { server = state }
        if self.model != model { self.model = model }
        store.write(Saved(server: state, model: model), key: "ai-status")
    }

    /// Another server: nothing this one said applies.
    func reset() {
        server = nil
        model = nil
        checkedAt = nil
    }
}

/// One open book's AI tools: the answers for the reader's current section, and the card.
@MainActor
@Observable
final class BookAISession {
    let bookId: String
    let service: BookAIService
    private let api: APIClient
    private let store: OfflineStore

    private(set) var previously: PublicationPreviously? = nil
    private(set) var who: PublicationWho? = nil
    private(set) var relations: PublicationRelations? = nil
    private(set) var previouslyError: APIError? = nil
    private(set) var whoError: APIError? = nil
    private(set) var loading = false
    /// The "previously on" card over the page.
    private(set) var card: PublicationPreviously? = nil
    /// The earlier volumes' recaps when this book continues a series; nil for none or not yet known.
    private(set) var series: SeriesRecap? = nil
    /// The offer of the story so far over the page (a later volume with nothing of its own to recap).
    private(set) var seriesOffer: SeriesRecap? = nil
    /// Opened for the first time: the offer speaks of starting, not of returning.
    private(set) var neverRead = false

    @ObservationIgnored private var position: Int?
    @ObservationIgnored private var revision = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var offerOnReturn = false
    @ObservationIgnored private var offerSeries = false
    @ObservationIgnored private var seriesFetched = false
    @ObservationIgnored private var stillAtStart: () -> Bool = { false }
    /// Where the page was when the card was asked for from the menu; moving on closes it.
    @ObservationIgnored private var cardPlace: String?

    init(bookId: String, service: BookAIService, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.service = service
        self.api = api
        self.store = store
    }

    var previouslyState: AIEntryState { RecapLogic.previouslyState(previously, error: previouslyError, loading: loading) }
    var whoState: AIEntryState { RecapLogic.whoState(who, error: whoError, loading: loading) }
    /// Names the writer of this book's texts as they themselves say, never the server's current choice.
    var attribution: String { RecapLogic.attribution(previously?.model ?? who?.model) }
    /// Whether the reader's menu has the AI tools at all.
    var offered: Bool { service.offered(hasData: previously != nil || who != nil) }

    /// The book is open at `position`. After a break (`returning`), "previously on" shows by
    /// itself once the answer is in, unless the reader has already turned a page.
    func opened(position: Int?, revision: String, returning: Bool, neverRead: Bool = false, stillAtStart: @escaping () -> Bool) {
        offerOnReturn = returning && service.previouslyOnReturn
        // A later volume opened for the first time, or after a break, may offer the story so far.
        offerSeries = (returning || neverRead) && service.previouslyOnReturn
        self.neverRead = neverRead
        self.stillAtStart = stillAtStart
        moved(to: position, revision: revision)
    }

    /// The reader is in another section: what can be shown changes with it.
    func moved(to position: Int?, revision: String) {
        guard let position, service.enabled else { return }
        guard position != self.position || revision != self.revision else { return }
        // Back to an earlier section: what was fetched for the later place could spoil it, so
        // it goes now rather than when the new answer lands.
        if revision != self.revision || position < (self.position ?? .max) {
            previously = nil
            who = nil
            relations = nil
        }
        self.position = position
        self.revision = revision
        task?.cancel()
        task = Task { [weak self] in await self?.fetch(position: position, revision: revision) }
    }

    private struct Cached<T: Codable>: Codable { var revision: String; var boundary: Int; var value: T }

    private func fetch(position: Int, revision: String) async {
        loading = true
        defer { if self.position == position { loading = false } }
        await service.refreshStatus()
        guard !Task.isCancelled else { return }
        if service.server == .off || service.server == .unsupported {
            previously = nil; who = nil; previouslyError = nil; whoError = nil
            return
        }
        let api = self.api, id = bookId
        async let p = Self.attempt { try await api.publicationPreviously(id, before: position) }
        async let w = Self.attempt { try await api.publicationWho(id, upto: position - 1) }
        let (previouslyResult, whoResult) = await (p, w)
        // Once per opening: the earlier volumes don't change with the place in this one.
        var seriesResult: Result<SeriesRecap, APIError>? = nil
        if !seriesFetched { seriesResult = await Self.attempt { try await api.seriesRecap(id) } }
        guard !Task.isCancelled, self.position == position else { return }

        switch seriesResult {
        case .success(let value)?:
            seriesFetched = true
            series = value
            store.write(value, key: "series:\(id)")
        case .failure?:
            // Offline, the last answer: it only covers books before this one, so it can't spoil.
            if series == nil { series = store.read(SeriesRecap.self, key: "series:\(id)") }
        case nil:
            break
        }

        switch previouslyResult {
        case .success(let value)?:
            previously = value
            previouslyError = nil
            store.write(Cached(revision: revision, boundary: value.before, value: value), key: "ai-previously:\(id)")
        case .failure(let error)?:
            // Offline, a saved answer from no further on than here may stand in.
            let saved = store.read(Cached<PublicationPreviously>.self, key: "ai-previously:\(id)")
            if error.isOffline, let saved,
               RecapLogic.cacheUsable(cachedBoundary: saved.boundary, cachedRevision: saved.revision, wanted: position, revision: revision) {
                previously = saved.value
                previouslyError = nil
            } else {
                previously = nil
                previouslyError = error
            }
        case nil:
            break
        }
        switch whoResult {
        case .success(let value)?:
            who = value
            whoError = nil
            store.write(Cached(revision: revision, boundary: value.upto, value: value), key: "ai-who:\(id)")
        case .failure(let error)?:
            let saved = store.read(Cached<PublicationWho>.self, key: "ai-who:\(id)")
            if error.isOffline, let saved,
               RecapLogic.cacheUsable(cachedBoundary: saved.boundary, cachedRevision: saved.revision, wanted: position - 1, revision: revision) {
                who = saved.value
                whoError = nil
            } else {
                who = nil
                whoError = error
            }
        case nil:
            break
        }

        if offerOnReturn {
            offerOnReturn = false
            if stillAtStart(), let previously, RecapLogic.hasContent(previously) {
                cardPlace = nil
                withAnimation(.snappy) { card = previously }
            }
        }
        if offerSeries {
            offerSeries = false
            if stillAtStart(), card == nil,
               SeriesLogic.shouldOffer(series, neverRead: neverRead, returning: !neverRead, previouslyHasContent: RecapLogic.hasContent(previously)) {
                cardPlace = nil
                withAnimation(.snappy) { seriesOffer = series }
            }
        }
    }

    /// The reader's menu entry for the story so far, or nil when this book has no earlier volume.
    var seriesState: SeriesState { SeriesLogic.state(series) }

    /// nil when the request was cancelled (a newer place took over).
    nonisolated private static func attempt<T>(_ operation: @escaping @Sendable () async throws -> T) async -> Result<T, APIError>? {
        do { return .success(try await operation()) }
        catch let error as APIError { return .failure(error) }
        catch { return nil }
    }

    /// Character Connections stay out of the app until the server's rebuilt relations are judged
    /// good; without them Who's Who is the plain list. The tours still cover the screens.
    private static let connectionsReady = ProcessInfo.processInfo.arguments.contains("-uiTesting")

    func loadRelations() async {
        guard Self.connectionsReady, service.enabled, service.server != .off, service.server != .unsupported else { return }
        if let existing = relations, let who, existing.upto == who.upto { return }
        guard let fetched = try? await api.publicationRelations(bookId) else { return }
        relations = fetched
    }

    /// A request that failed (server down, no network) is tried again, as when the reader
    /// brings up the controls, so the menu is current by the time it's opened.
    func retryIfFailed() {
        guard previouslyError != nil || whoError != nil, !loading, let position else { return }
        task?.cancel()
        let revision = self.revision
        task = Task { [weak self] in await self?.fetch(position: position, revision: revision) }
    }

    /// From the reader's menu. `place`: where the page is, so turning it closes the card.
    func showCard(place: String) {
        guard let previously, RecapLogic.hasContent(previously) else { return }
        cardPlace = place
        withAnimation(.snappy) { card = previously }
    }

    /// Closes the card; false when there was none (the tap then does what it normally does).
    @discardableResult
    func dismissCard() -> Bool {
        guard card != nil || seriesOffer != nil else { return false }
        cardPlace = nil
        withAnimation(.snappy) { card = nil; seriesOffer = nil }
        return true
    }

    /// The page moved: a card opened from the menu goes once the reader reads on.
    func pageChanged(to place: String) {
        guard card != nil || seriesOffer != nil, let cardPlace, place != cardPlace else { return }
        dismissCard()
    }
}

// MARK: Previously On card

/// A glass card at the foot of the page: what happened before the reader's place. One tap on
/// the page, a drag down or the close button puts it away; it never covers the controls.
struct PreviouslyCard: View {
    let previously: PublicationPreviously
    let attribution: String
    let close: () -> Void
    @State private var drag: CGFloat = 0
    /// The page area's height; long recaps scroll inside the card past a share of it.
    @State private var height: CGFloat = 600
    /// The recap's own height; the text area takes that, up to its share of the page.
    @State private var textHeight: CGFloat?

    var body: some View {
        // A spacer above the card, not a geometry reader: touches outside the card reach the page.
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            card(cap: max(120, height * 0.42))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
    }

    private func card(cap: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                Label("Previously", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                }
                .glassButton()
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("previously.close")
            }
            // Short recaps sit in the card as they are; long ones scroll inside it.
            ScrollView {
                paragraphs
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.textHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(self.textHeight ?? cap, cap))
            Text(attribution)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("previously.model")
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(maxWidth: 620, alignment: .leading)
        .glassSurface(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .offset(y: max(drag, 0))
        .gesture(
            DragGesture(minimumDistance: 10)
                .onChanged { drag = $0.translation.height }
                .onEnded { value in
                    if value.translation.height > 50 || value.predictedEndTranslation.height > 140 { close() }
                    withAnimation(.snappy) { drag = 0 }
                }
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("previously.card")
    }

    private var paragraphs: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(RecapLogic.blocks(previously).enumerated()), id: \.offset) { _, block in
                VStack(alignment: .leading, spacing: 3) {
                    if let label = block.label {
                        Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(block.text).font(.callout)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("previously.text")
    }
}

// MARK: Reader menu

/// The book's AI tools in the reader's More menu. An entry with nothing to show stays, greyed,
/// with a short line saying why, so the tools can be found before they have anything.
struct BookAIMenuItems: View {
    let session: BookAISession
    var ask: (() -> Void)? = nil
    var newAnswer = false
    var find: (() -> Void)? = nil
    let previously: () -> Void
    let who: () -> Void
    var story: () -> Void = {}

    var body: some View {
        Section(session.attribution) {
            if let ask {
                Button(action: ask) {
                    Label("Ask the Book", systemImage: "text.bubble")
                    if newAnswer { Text("New answer") }
                }
                .accessibilityIdentifier("book.ask")
            }
            if let find {
                Button(action: find) {
                    Label("Find in Book", systemImage: "text.magnifyingglass")
                }
                .accessibilityIdentifier("book.find")
            }
            entry("Previously On", icon: "clock.arrow.circlepath", state: session.previouslyState, names: false, action: previously)
            entry("Who's Who", icon: "person.2", state: session.whoState, names: true, action: who)
            // Only for a later volume of a series; never anything about this book itself.
            if session.seriesState != .none {
                Button(action: story) {
                    Label("Story So Far", systemImage: "books.vertical")
                    if session.seriesState == .pending { Text("Being written…") }
                }
                .disabled(session.seriesState != .ready)
            }
        }
    }

    private func entry(_ title: String, icon: String, state: AIEntryState, names: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
            if let line = state.subtitle(names: names) { Text(line) }
        }
        .disabled(state != .ready)
    }
}

// MARK: Who's Who

/// Everyone and everything named so far, searchable, as far as the reader has finished.
struct WhoIsWhoView: View {
    @Environment(\.dismiss) private var dismiss
    let who: PublicationWho
    let attribution: String
    /// The contents' name for a spine position.
    let label: (Int) -> String?
    var ai: BookAISession? = nil
    var surface: Color? = nil
    @State private var query = ""

    var body: some View {
        let shown = RecapLogic.filter(who.items ?? [], query: query)
        let relations = ai?.relations
        NavigationStack {
            List {
                Group {
                    if !shown.isEmpty {
                    Section {
                        ForEach(shown, id: \.name) { item in row(item, relations: relations) }
                    } header: {
                        Text(attribution).font(.footnote).textCase(nil)
                    } footer: {
                        if query.isEmpty {
                            Text("Only names from the sections you've finished. AI can make mistakes.")
                        }
                    }
                    }
                }
                .readerCards()
            }
            .accessibilityIdentifier("who.list")
            .overlay {
                if shown.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Names")
            .navigationTitle("Who's Who")
            .modifier(Subtitle(text: label(who.upto).map { "Up to \($0)" }))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("who.done")
                }
            }
            .task {
                await ai?.loadRelations()
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func row(_ item: PublicationWho.Item, relations: PublicationRelations?) -> some View {
        if let relations, RelationsLogic.hasConnections(for: item.name, in: relations) {
            NavigationLink {
                CharacterConnectionsView(person: item.name, relations: relations, label: label, surface: surface)
            } label: {
                rowContent(item)
            }
            .accessibilityIdentifier("who.item.\(item.name)")
        } else {
            rowContent(item)
                .accessibilityIdentifier("who.item.\(item.name)")
        }
    }

    private func rowContent(_ item: PublicationWho.Item) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.name).font(.headline)
            if let description = item.description, !description.isEmpty {
                Text(description).font(.subheadline)
            }
            if let line = RecapLogic.appearanceLine(item, label: label) {
                Text(line).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// The system subtitle under the title on iOS 26; nothing before it.
    private struct Subtitle: ViewModifier {
        let text: String?
        func body(content: Content) -> some View {
            if let text {
                if #available(iOS 26, *) { content.navigationSubtitle(text) } else { content }
            } else {
                content
            }
        }
    }
}

// MARK: Contents

/// Under a finished section in the contents: a small "Recap" that opens the AI recap in place.
struct RecapDisclosure: View {
    let id: String
    let recaps: [SectionRecap]
    @Binding var open: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy) { open.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("Recap")
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Hide Recap" : "Show Recap")
            .accessibilityIdentifier("contents.recap.\(id)")
            if open {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(recaps, id: \.position) { recap in
                        Text(recap.text).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(RecapLogic.attribution(recaps.last?.model))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("contents.recaptext.\(id)")
            }
        }
    }
}

// MARK: Book page

/// Tags and content notes under the book's buttons, as the store's info strip sits there.
struct BookTagsRow: View {
    let tags: [String]
    let notes: [String]
    let model: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !tags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                            Text(tag)
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("bookdetail.tags")
            }
            if !notes.isEmpty {
                Label {
                    Text("Content notes: " + notes.joined(separator: ", "))
                } icon: {
                    Image(systemName: "exclamationmark.bubble")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("bookdetail.notes")
            }
            Text(RecapLogic.modelName(model).map { "Tagged by AI · \($0)" } ?? "Tagged by AI")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: Settings

struct BookAISettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var ai = app.ai
        let unavailable = ai.server == .off || ai.server == .unsupported
        Form {
            // What the server can do first: when it has no AI, the switches below do nothing.
            Section {
                LabeledContent("Server", value: serverText(ai.server))
                    .accessibilityIdentifier("ai.server")
            } footer: {
                if ai.server == .off { Text("AI recaps are turned off on the server.") }
                else if ai.server == .unsupported { Text("This server doesn't write AI recaps.") }
            }
            Section {
                Toggle("Recaps, Who's Who and Tags", isOn: $ai.enabled)
                    .accessibilityIdentifier("ai.enabled")
                Toggle("Previously On After a Break", isOn: $ai.previouslyOnReturn)
                    .disabled(!ai.enabled)
            } footer: {
                Text("Written on your server by \(RecapLogic.modelName(ai.model) ?? "AI") from the parts of a book you've finished, so they never give away what comes next. After two days away, a book opens with a short Previously On. AI summaries can be wrong.")
            }
            .disabled(unavailable)
        }
        .navigationTitle("AI Recaps")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
        .task { await ai.refreshStatus(force: true) }
    }

    private func serverText(_ server: BookAIService.Server?) -> String {
        switch server {
        case .on: return RecapLogic.modelName(app.ai.model).map { "On · \($0)" } ?? "On"
        case .off: return "Off"
        case .unsupported: return "Not available"
        case nil: return "Unknown"
        }
    }
}
