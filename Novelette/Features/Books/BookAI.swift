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

    /// Which tools the reader has on, and what the server still has to be told.
    private(set) var state: AISwitchState { didSet { store.write(state, key: "ai-switches") } }
    /// Called when a tool goes on or off, here or on another device.
    @ObservationIgnored var changed: (() -> Void)?
    @ObservationIgnored private var sending = false

    /// The switch for every AI tool at once.
    var enabled: Bool { state.shown.enabled }
    /// A change the server hasn't got yet.
    var hasUnsent: Bool { !state.unsent.isEmpty }

    /// Whether a tool may show: its switch, the one for all of them, and the server's own setting.
    func on(_ feature: AIFeature) -> Bool {
        state.shown.on(feature) && server != .off && server != .unsupported
    }
    /// The tool's own switch, for Settings.
    func chosen(_ feature: AIFeature) -> Bool { state.shown.chosen(feature) }

    /// Whether the server has the tool at all; Settings doesn't list one it hasn't.
    func known(_ feature: AIFeature) -> Bool { state.shown.known(feature) }

    func set(enabled: Bool) { change { $0.set(enabled: enabled) } }
    func set(_ feature: AIFeature, _ on: Bool) { change { $0.set(feature, on) } }

    private func change(_ edit: (inout AISwitchState) -> Void) {
        edit(&state)
        changed?()
        Task { await syncSwitches() }
    }

    /// Sends what changed here, or asks what changed elsewhere. A change made offline waits.
    func syncSwitches() async {
        guard api.credentials.isComplete, !sending else { return }
        sending = true
        defer { sending = false }
        let before = state.shown
        repeat {
            let sent = state.unsent
            guard let answer = try? await (sent.isEmpty ? api.aiSwitches() : api.setAISwitches(sent)) else { return }
            state.apply(answer, sent: sent)
        } while hasUnsent
        if state.shown != before { changed?() }
    }

    /// "Previously On" by itself when a book is opened after a break.
    var previouslyOnReturn: Bool { didSet { defaults.set(previouslyOnReturn, forKey: "ai.previouslyOnReturn") } }

    init(api: APIClient, store: OfflineStore, defaults: UserDefaults) {
        self.api = api
        self.store = store
        self.defaults = defaults
        var state = store.read(AISwitchState.self, key: "ai-switches") ?? AISwitchState()
        // The one switch there was before the server kept them: off here means off, once.
        if defaults.object(forKey: "ai.enabled") as? Bool == false {
            state.set(enabled: false)
            store.write(state, key: "ai-switches")
        }
        defaults.removeObject(forKey: "ai.enabled")
        self.state = state
        self.previouslyOnReturn = defaults.object(forKey: "ai.previouslyOnReturn") as? Bool ?? true
        if let saved = store.read(Saved.self, key: "ai-status") {
            // The model isn't kept: the server may have changed writers since, and an old name is wrong.
            server = saved.server
        }
    }

    /// Whether a book's AI tools are offered at all. A server that never answered (offline since
    /// install) still gets them if this book has saved answers. With every tool switched off the
    /// menu stays for Find in Book, which isn't AI.
    func offered(hasData: Bool) -> Bool {
        switch server {
        case .on: return true
        case .off, .unsupported: return false
        case nil: return hasData || !enabled
        }
    }

    /// Asks the server at most every ten minutes; a failure keeps the last answer.
    func refreshStatus(force: Bool = false) async {
        await syncSwitches()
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
        state = AISwitchState()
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
    /// The reader turned past the last page: After the Last Page is offered there.
    private(set) var endOffer = false
    /// They have been at the end while the book was open, so the menu has it too.
    private(set) var reachedEnd = false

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

    struct Cached<T: Codable>: Codable { var revision: String; var boundary: Int; var value: T }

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
        // What is switched off isn't asked for, nor shown from before.
        let wantsPreviously = service.on(.previously), wantsWho = service.on(.who)
        async let p = wantsPreviously ? Self.attempt { try await api.publicationPreviously(id, before: position) } : nil
        async let w = wantsWho ? Self.attempt { try await api.publicationWho(id, upto: position - 1) } : nil
        let (previouslyResult, whoResult) = await (p, w)
        // Once per opening: the earlier volumes don't change with the place in this one.
        var seriesResult: Result<SeriesRecap, APIError>? = nil
        if !seriesFetched, service.on(.series) { seriesResult = await Self.attempt { try await api.seriesRecap(id) } }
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
    var seriesState: SeriesState { service.on(.series) ? SeriesLogic.state(series) : .none }

    /// nil when the request was cancelled (a newer place took over).
    nonisolated private static func attempt<T>(_ operation: @escaping @Sendable () async throws -> T) async -> Result<T, APIError>? {
        do { return .success(try await operation()) }
        catch let error as APIError { return .failure(error) }
        catch { return nil }
    }

    /// The people and their ties as far as the reader has finished; kept for offline as Who's Who is.
    func loadRelations() async {
        guard service.on(.connections) else { relations = nil; return }
        if let existing = relations, let who, existing.upto == who.upto { return }
        let asked = position, revision = self.revision, key = "ai-relations:\(bookId)"
        do {
            let fetched = try await api.publicationRelations(bookId)
            // The reader went back while it loaded: it could be from further on.
            guard asked == position else { return }
            relations = RelationsLogic.canonical(fetched, who: who)
            store.write(Cached(revision: revision, boundary: fetched.upto, value: fetched), key: key)
        } catch {
            guard asked == position, let asked, let saved = store.read(Cached<PublicationRelations>.self, key: key),
                  RecapLogic.cacheUsable(cachedBoundary: saved.boundary, cachedRevision: saved.revision, wanted: asked - 1, revision: revision)
            else { return }
            relations = RelationsLogic.canonical(saved.value, who: who)
        }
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
        guard card != nil || seriesOffer != nil || endOffer else { return false }
        cardPlace = nil
        withAnimation(.snappy) { card = nil; seriesOffer = nil; endOffer = false }
        return true
    }

    /// The reader turned past the last page. `place`: that page, so going back closes the card.
    /// The card is there with every AI tool off too: it is where a book is marked finished.
    func offerEnd(place: String) {
        guard !endOffer else { return }
        reachedEnd = true
        cardPlace = place
        withAnimation(.snappy) { endOffer = true }
    }

    /// The page moved: a card opened from the menu goes once the reader reads on.
    func pageChanged(to place: String) {
        guard card != nil || seriesOffer != nil || endOffer, let cardPlace, place != cardPlace else { return }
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
    /// The recap is at its top, and whether the drag under way began there.
    @State private var atTop = true
    @State private var pulling: Bool?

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
                CardCloseButton(id: "previously.close", action: close)
            }
            // Short recaps sit in the card as they are; long ones scroll inside it.
            ScrollView {
                paragraphs
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.textHeight = $0 }
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .named("previously.scroll")).minY > -1 } action: { atTop = $0 }
            }
            .coordinateSpace(name: "previously.scroll")
            .scrollBounceBehavior(.basedOnSize)
            // From the top, a drag down moves the card, as it does a sheet.
            .scrollDisabled(pulling == true && drag > 0)
            .simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .global)
                    .onChanged { value in
                        if pulling == nil { pulling = atTop && value.translation.height > 0 }
                        if pulling == true { drag = value.translation.height }
                    }
                    .onEnded { value in
                        if pulling == true { dropped(value) }
                        pulling = nil
                    }
            )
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
            DragGesture(minimumDistance: 10, coordinateSpace: .global)
                .onChanged { drag = $0.translation.height }
                .onEnded(dropped)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("previously.card")
    }

    private func dropped(_ value: DragGesture.Value) {
        if value.translation.height > 50 || value.predictedEndTranslation.height > 140 { close() }
        withAnimation(.snappy) { drag = 0 }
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
    /// nil where it has a button of its own in the bar (iPad).
    var lost: (() -> Void)? = nil
    var ask: (() -> Void)? = nil
    var newAnswer = false
    var talk: (() -> Void)? = nil
    var newReply = false
    var find: (() -> Void)? = nil
    let previously: () -> Void
    let who: () -> Void
    var cast: (() -> Void)? = nil
    /// Only for a book that jumps in time.
    var timeline: (() -> Void)? = nil
    var story: () -> Void = {}
    var theories: (() -> Void)? = nil
    /// Only once the book is finished.
    var afterword: (() -> Void)? = nil

    /// Three groups: what the book has told so far, questions to it, and what waits for its end.
    var body: some View {
        // Without a recap or a name list there is no writer to credit here.
        if session.service.on(.previously) || session.service.on(.who) {
            Section(session.attribution) { soFar }
        } else {
            Section { soFar }
        }
        Section { questions }
        Section { ending }
    }

    @ViewBuilder private var soFar: some View {
        let service = session.service
        if let lost {
            Button(action: lost) { Label(BriefKind.lost.title, systemImage: "signpost.right") }
                .accessibilityIdentifier("book.lost")
        }
        if service.on(.previously) {
            entry("Previously On", icon: "clock.arrow.circlepath", state: session.previouslyState, names: false, action: previously)
        }
        if service.on(.who) {
            entry("Who's Who", icon: "person.2", state: session.whoState, names: true, action: who)
        }
        if let cast, session.whoState == .ready {
            Button(action: cast) { Label("Cast Map", systemImage: "point.3.connected.trianglepath.dotted") }
                .accessibilityIdentifier("book.cast")
        }
        if let timeline {
            Button(action: timeline) { Label("Timeline", systemImage: BookTool.timeline.icon) }
                .accessibilityIdentifier("book.timeline")
        }
        // Only for a later volume of a series; never anything about this book itself.
        if session.seriesState != .none {
            Button(action: story) {
                Label("Story So Far", systemImage: "books.vertical")
                if session.seriesState == .pending { Text("Being written…") }
            }
            .disabled(session.seriesState != .ready)
        }
    }

    @ViewBuilder private var questions: some View {
        if let ask {
            Button(action: ask) {
                Label("Ask the Book", systemImage: "text.bubble")
                if newAnswer { Text("New answer") }
            }
            .accessibilityIdentifier("book.ask")
        }
        if let talk {
            Button(action: talk) {
                Label("Talk About the Book", systemImage: BookTool.talk.icon)
                if newReply { Text("New reply") }
            }
            .accessibilityIdentifier("book.talk")
        }
        if let find {
            Button(action: find) {
                Label("Find in Book", systemImage: "text.magnifyingglass")
            }
            .accessibilityIdentifier("book.find")
        }
    }

    @ViewBuilder private var ending: some View {
        if let theories {
            Button(action: theories) { Label("My Theories", systemImage: BookTool.theories.icon) }
                .accessibilityIdentifier("book.theories")
        }
        if let afterword {
            Button(action: afterword) { Label(BriefKind.afterword.title, systemImage: "text.book.closed") }
                .accessibilityIdentifier("book.afterword")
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
    @State private var castMap: CastMapSource?
    @State private var showCastMap = false

    var body: some View {
        let shown = RecapLogic.filter(who.items ?? [], query: query)
        let relations = ai?.relations
        NavigationStack {
            List {
                Group {
                    if castMap != nil, query.isEmpty {
                        Section { CastMapRow { showCastMap = true } }
                    }
                    if !shown.isEmpty {
                    Section {
                        ForEach(shown, id: \.name) { item in row(item, relations: relations) }
                    } header: {
                        Text(attribution).font(.footnote).textCase(nil)
                    } footer: {
                        if query.isEmpty {
                            Text("Only from the chapters you've finished. AI can make mistakes.")
                        }
                    }
                    }
                }
                .readerCards()
            }
            .accessibilityIdentifier("who.list")
            .readerSurfaceInside()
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
                castMap = CastMapSource.make(relations: ai?.relations, who: who, label: label)
            }
            .castMap(isPresented: $showCastMap, source: castMap)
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
                .padding(.trailing, 24)
                .frame(minHeight: 44)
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
    @State private var showNotes = false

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
                // Behind a tap: to some readers a content note is a spoiler.
                if showNotes {
                    Label("Content notes: " + notes.joined(separator: ", "), systemImage: "exclamationmark.bubble")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        // One thing to VoiceOver, not a picture and then the words.
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("bookdetail.notes")
                } else {
                    Button { withAnimation(.snappy) { showNotes = true } } label: {
                        Label("Show Content Notes", systemImage: "eye.slash").font(.footnote.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("bookdetail.notes.show")
                }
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
                Toggle("Book AI", isOn: Binding(get: { ai.enabled }, set: { ai.set(enabled: $0) }))
                    .disabled(unavailable)
                    .accessibilityIdentifier("ai.enabled")
            } footer: {
                if ai.server == .off { Text("AI is turned off on the server.") }
                else if ai.server == .unsupported { Text("This server doesn't write AI texts.") }
                else if ai.hasUnsent { Text("Saved on this device. Your server gets it when it can be reached.").accessibilityIdentifier("ai.unsent") }
                else { Text("The same on all your devices. Turning something off hides it and stops new writing for it; what is already written is kept.") }
            }
            ForEach(AIFeature.Group.allCases) { group in
                Section(group.rawValue) {
                    ForEach(group.features.filter { ai.known($0) }, id: \.self) { feature in
                        row(feature, ai: ai)
                        if feature == .previously {
                            // This device's own: whether it opens by itself.
                            Toggle(isOn: $ai.previouslyOnReturn) {
                                Text("Show It After a Break")
                                Text("When you open a book after two days away.")
                            }
                            .disabled(!ai.chosen(.previously))
                            .accessibilityIdentifier("ai.return")
                        }
                    }
                }
                .disabled(unavailable || !ai.enabled)
            }
        }
        .navigationTitle("Book AI")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
        .task { await ai.refreshStatus(force: true) }
    }

    private func row(_ feature: AIFeature, ai: BookAIService) -> some View {
        Toggle(isOn: Binding(get: { ai.chosen(feature) && (feature.parent.map(ai.chosen) ?? true) }, set: { ai.set(feature, $0) })) {
            Text(feature.title)
            Text(feature.line)
        }
        .disabled(feature.parent.map { !ai.chosen($0) } ?? false)
        .accessibilityIdentifier("ai.switch.\(feature.rawValue)")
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
