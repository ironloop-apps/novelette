import SwiftUI

// The server's AI book tools in the app: the recap when returning to a book, "People" from the
// reader's menu, a line and a recap under finished sections in the contents and tags on the book's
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
    func chosen(_ feature: AIFeature) -> Bool { feature.together.contains(where: state.shown.chosen) }

    /// Whether the server has the tool at all; Settings doesn't list one it hasn't.
    func known(_ feature: AIFeature) -> Bool { state.shown.known(feature) }

    func set(enabled: Bool) { change { $0.set(enabled: enabled) } }
    func set(_ feature: AIFeature, _ on: Bool) { change { state in feature.together.forEach { state.set($0, on) } } }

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
    /// install) still gets them if this book has saved answers.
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
    /// The "previously on" card over the page, and how much it says: by how long the book lay.
    private(set) var card: PublicationPreviously? = nil
    private(set) var back = CatchUpLogic.Return.none
    /// The earlier volumes' recaps when this book continues a series; nil for none or not yet known.
    private(set) var series: SeriesRecap? = nil
    /// Everybody the earlier volumes name, each as far as that one was read.
    private(set) var earlier: [EarlierPerson] = []
    /// The offer of the story so far over the page (a later volume with nothing of its own to recap).
    private(set) var seriesOffer: SeriesRecap? = nil
    /// Opened for the first time: the offer speaks of starting, not of returning.
    private(set) var neverRead = false
    /// The reader turned past the last page: After the Last Page is offered there.
    private(set) var endOffer = false
    /// They have been at the end while the book was open, so the menu has it too.
    private(set) var reachedEnd = false

    /// Somebody met so far is something to somebody: the menus and People offer the Cast Map. Found out
    /// in the background, and kept with the book, so that it is mostly known as the book opens.
    private(set) var mapped = false
    /// It was known then.
    private(set) var mapKnown = false

    /// The ties as the server told them; `relations` has everybody under one name.
    @ObservationIgnored private var told: PublicationRelations?
    @ObservationIgnored private var position: Int?
    @ObservationIgnored private var revision = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var offerOnReturn = CatchUpLogic.Return.none
    @ObservationIgnored private var offerSeries = false
    @ObservationIgnored private var seriesFetched = false
    @ObservationIgnored private var earlierAsked = false
    @ObservationIgnored private var stillAtStart: () -> Bool = { false }
    /// Where the page was when the end was offered; moving on closes it.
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
    /// Over the ••• menu's AI group: who writes the recaps and the names, where either is on.
    var menuCredit: String? { service.on(.previously) || service.on(.who) ? attribution : nil }

    /// The book is open at `position`. After a break (`back`), "previously on" shows by itself once
    /// the answer is in, unless the reader has already turned a page.
    func opened(position: Int?, revision: String, back: CatchUpLogic.Return = .none, neverRead: Bool = false, stillAtStart: @escaping () -> Bool = { false }) {
        offerOnReturn = service.previouslyOnReturn ? back : .none
        // A later volume opened for the first time, or after a break, may offer the story so far.
        offerSeries = (back != .none || neverRead) && service.previouslyOnReturn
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
            told = nil
            relations = nil
            // True as long as the reader only went on since.
            let there = store.read(Cached<Bool>.self, key: "cast-map-there:\(bookId)")
            mapped = there.map { $0.value && RecapLogic.cacheUsable(cachedBoundary: $0.boundary, cachedRevision: $0.revision, wanted: position - 1, revision: revision) } ?? false
            mapKnown = mapped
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
        // Their people come back in this one, so its People need the volumes as well.
        if !seriesFetched, service.on(.series) || wantsWho { seriesResult = await Self.attempt { try await api.seriesRecap(id) } }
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

        if !mapped, who != nil, service.on(.connections) { Task { [weak self] in await self?.loadRelations() } }

        if wantsWho, let series, !earlierAsked {
            earlierAsked = true
            Task { [weak self] in await self?.loadEarlier(series) }
        }

        if offerOnReturn != .none {
            let away = offerOnReturn
            offerOnReturn = .none
            if stillAtStart(), let previously, RecapLogic.hasContent(previously) {
                cardPlace = nil
                withAnimation(.snappy) { back = away; card = previously }
            }
        }
        if offerSeries {
            offerSeries = false
            if stillAtStart(), card == nil, service.on(.series),
               SeriesLogic.shouldOffer(series, neverRead: neverRead, returning: !neverRead, previouslyHasContent: RecapLogic.hasContent(previously)) {
                cardPlace = nil
                withAnimation(.snappy) { seriesOffer = series }
            }
        }
    }

    /// The people of the volumes before this one. The server goes by the reader's place in each, and
    /// what is kept for offline came the same way.
    private func loadEarlier(_ series: SeriesRecap) async {
        var found: [EarlierPerson] = []
        for volume in (series.items ?? []).reversed() {
            guard let id = volume.publicationId, id != bookId else { continue }
            let key = "who-earlier:\(id)"
            var who: PublicationWho?
            if let fresh = try? await api.publicationWho(id, upto: nil) {
                who = fresh
                store.write(fresh, key: key)
            } else { who = store.read(PublicationWho.self, key: key) }
            let book = [SeriesLogic.volumeLabel(volume.volume).map { "Book \($0)" }, volume.title].compactMap { $0 }.joined(separator: ", ")
            found += (who?.items ?? []).map { EarlierPerson($0, book: book) }
        }
        if !found.isEmpty { earlier = found }
    }

    /// The reader's menu entry for the story so far, or nil when this book has no earlier volume.
    var seriesState: SeriesState { service.on(.series) ? SeriesLogic.state(series) : .none }

    /// nil when the request was cancelled (a newer place took over).
    nonisolated private static func attempt<T>(_ operation: @escaping @Sendable () async throws -> T) async -> Result<T, APIError>? {
        do { return .success(try await operation()) }
        catch let error as APIError { return .failure(error) }
        catch { return nil }
    }

    /// The people and their ties as far as the reader has finished; kept for offline as People is.
    func loadRelations() async {
        guard service.on(.connections) else { told = nil; relations = nil; return }
        if let existing = told, let who, existing.upto == who.upto {
            // The names may have come in after the ties.
            relations = RelationsLogic.canonical(existing, who: who)
            if !mapped { await lookForMap(position) }
            return
        }
        let asked = position, revision = self.revision, key = "ai-relations:\(bookId)"
        do {
            // As far as People, whatever the server still counts as read (a book just started over).
            let fetched = try await api.publicationRelations(bookId, upto: asked.map { $0 - 1 })
            // The reader went back while it loaded: it could be from further on.
            guard asked == position else { return }
            told = fetched
            relations = RelationsLogic.canonical(fetched, who: who)
            store.write(Cached(revision: revision, boundary: fetched.upto, value: fetched), key: key)
            await lookForMap(asked)
        } catch {
            guard asked == position, let asked, let saved = store.read(Cached<PublicationRelations>.self, key: key),
                  RecapLogic.cacheUsable(cachedBoundary: saved.boundary, cachedRevision: saved.revision, wanted: asked - 1, revision: revision)
            else { return }
            told = saved.value
            relations = RelationsLogic.canonical(saved.value, who: who)
            await lookForMap(asked)
        }
    }

    private func lookForMap(_ asked: Int?) async {
        guard let relations, let who else { return }
        let found = await Task.detached(priority: .utility) { CastMapLogic.worthAMap(CastMapLogic.cast(relations: relations, who: who)) }.value
        guard asked == position else { return }
        if found != mapped { mapped = found }
        store.write(Cached(revision: revision, boundary: relations.upto, value: found), key: "cast-map-there:\(bookId)")
    }

    /// What the Cast Map is drawn from at this place; nil without one. A tap can come before the names.
    func mapSource(start: String? = nil, label: @escaping (Int) -> String?) async -> CastMapSource? {
        for _ in 0..<50 where who == nil && loading { try? await Task.sleep(nanoseconds: 100_000_000) }
        await loadRelations()
        guard who != nil, var source = CastMapSource.make(relations: relations, who: who, start: start, label: label) else { return nil }
        let key = "cast-map:\(bookId)", store = self.store
        let upto = source.relations.upto, revision = self.revision
        source.homes = { store.read(WholeMap.Kept.self, key: key)?.homes(revision: revision, upto: upto) ?? [:] }
        source.keep = { store.write(WholeMap.Kept(revision: revision, upto: upto, homes: $0), key: key) }
        return source
    }

    /// A request that failed (server down, no network) is tried again, as when the reader
    /// brings up the controls, so the menu is current by the time it's opened.
    func retryIfFailed() {
        guard previouslyError != nil || whoError != nil, !loading, let position else { return }
        task?.cancel()
        let revision = self.revision
        task = Task { [weak self] in await self?.fetch(position: position, revision: revision) }
    }

    var shownCard: PageTap.Card { endOffer ? .end : card != nil || seriesOffer != nil ? .opening : .none }

    /// Closes the card; false when there was none.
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

    /// The page moved: the card of the last page goes once the reader reads on.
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
    /// How much of it: two sentences after a few days, all of it after a week, and who matters now
    /// after two.
    let back: CatchUpLogic.Return
    var who: PublicationWho? = nil
    let attribution: String
    /// Opens Catch Up.
    let more: () -> Void
    /// Opens a person's card.
    let person: (String) -> Void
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
            HStack(alignment: .firstTextBaseline) {
                Text(attribution)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("previously.model")
                Spacer(minLength: 8)
                Button(action: more) { Text("More").font(.subheadline.weight(.semibold)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(.borderless)
                    .accessibilityHint("Opens Catch Up")
                    .accessibilityIdentifier("previously.more")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 4)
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
        let blocks = RecapLogic.blocks(previously)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                if back == .brief {
                    Text(CatchUpLogic.ending(blocks.last?.text ?? "")).font(.callout)
                } else {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        VStack(alignment: .leading, spacing: 3) {
                            if let label = block.label {
                                Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            Text(block.text).font(.callout)
                        }
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("previously.text")
            if back == .people { people(CatchUpLogic.whoMatters(who, recap: blocks.map(\.text).joined(separator: " "))) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Who to know again; each opens their card.
    @ViewBuilder private func people(_ items: [PublicationWho.Item]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Who Matters Now").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(items, id: \.name) { item in
                    Button { person(item.name) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name).font(.subheadline.weight(.semibold))
                            if let description = item.description, !description.isEmpty {
                                Text(description).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Opens who they are")
                    .accessibilityIdentifier("previously.person.\(item.name)")
                }
            }
        }
    }
}

// MARK: Contents

/// Under a finished section in the contents: one line of what happened there, which unfolds into the
/// AI recap in place. Without a line, a small "Recap" does.
struct RecapDisclosure: View {
    let id: String
    let recaps: [SectionRecap]
    @Binding var open: Bool

    private var line: String? { recaps.lazy.compactMap(\.line).first { !$0.isEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // The recap says it again, and more.
                    Text(open ? "Recap" : line ?? "Recap")
                        .font(line == nil || open ? .footnote.weight(.medium) : .footnote)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .font(.footnote.weight(.medium))
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .foregroundStyle(.secondary)
                .padding(.trailing, 24)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Hide Recap" : line.map { "\($0) Show Recap" } ?? "Show Recap")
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
    var bookId: String = ""
    var books: [Publication] = []
    /// In as many lines as they need; on iPhone in one that scrolls.
    var wraps = false
    var openTag: ((String) -> Void)? = nil
    @State private var showNotes = false

    /// All in the same shape; those that lead to other books in the text's own colour.
    private var pills: some View {
        ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
            if let openTag, BookTagLogic.hasOtherBooks(for: tag, excluding: bookId, in: books) {
                Button { openTag(tag) } label: { pill(tag, opens: true) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bookdetail.tag.\(tag)")
            } else {
                pill(tag, opens: false)
            }
        }
    }

    private func pill(_ tag: String, opens: Bool) -> some View {
        Text(tag)
            .font(.footnote.weight(.medium))
            .foregroundStyle(opens ? Color.primary : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.secondary.opacity(opens ? 0.2 : 0.1), in: Capsule())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !tags.isEmpty {
                Group {
                    if wraps {
                        WrapLayout { pills }.frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ScrollView(.horizontal) { HStack(spacing: 6) { pills } }.scrollIndicators(.hidden)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("bookdetail.tags")
            }
            if !notes.isEmpty {
                // Behind a tap: to some readers a content note is a spoiler.
                if showNotes {
                    Label("Content notes: " + notes.joined(separator: ", "), systemImage: "exclamationmark.bubble")
                        .labelStyle(CloseLabelStyle())
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        // One thing to VoiceOver, not a picture and then the words.
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("bookdetail.notes")
                } else {
                    Button { withAnimation(.snappy) { showNotes = true } } label: {
                        Label("Show Content Notes", systemImage: "eye.slash").labelStyle(CloseLabelStyle()).font(.footnote.weight(.medium))
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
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

/// Library books sharing a tag, opened from a tappable tag on a book's page.
struct TaggedBooksView: View {
    @Environment(AppModel.self) private var app
    let tag: String

    var body: some View {
        let books = BookTagLogic.matching(tag: tag, in: app.publications)
        List {
            Section {
                ForEach(books) { book in
                    RouteLink(.book(book), row: true) {
                        HStack(spacing: 12) {
                            Color.clear.frame(width: 40, height: 60)
                                .overlay { CoverImage(url: book.cover, title: book.title) }
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(book.title).font(.headline).lineLimit(2)
                                let status = book.finished == true ? "Finished" : book.totalProgression.map { "\(Int(($0 * 100).rounded()))%" } ?? "New"
                                let detail = [book.author, status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                                if !detail.isEmpty {
                                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityIdentifier("taggedbooks.book.\(book.id)")
                }
            } header: {
                Text(books.count == 1 ? "1 book" : "\(books.count) books")
                    .textCase(nil)
                    .accessibilityIdentifier("taggedbooks.count")
            }
        }
        .accessibilityIdentifier("taggedbooks.list")
        .navigationTitle("Books tagged \(tag)")
        .navigationBarTitleDisplayMode(.inline)
        .themedBackground()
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
