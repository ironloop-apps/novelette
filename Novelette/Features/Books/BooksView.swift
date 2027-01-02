import SwiftUI
import WebKit

struct BookRequest: Identifiable, Equatable {
    let book: Publication
    var jump: PublicationLocator?
    /// The jump is to look something up (a search result, a saved word): the place the book is
    /// being read at stays saved until the reader says otherwise.
    var visit = false
    /// The cover the book zooms out of (see ReaderZoom); nil where there is none to mark.
    var zoomSource: String?
    /// Where the Cast Map stood when this visit began from it, to reopen on return.
    var castMap: CastMapReturn? = nil
    var id: String { book.id + "|" + (jump?.resourceId ?? "") + "|" + String(jump?.progression ?? -1) }
}

extension View {
    func bookConfirmations(reset: Binding<Publication?>, undo: Binding<Publication?>,
                           changed: @escaping () -> Void) -> some View {
        modifier(BookConfirmations(reset: reset, undo: undo, changed: changed))
    }
}

private struct BookConfirmations: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var reset: Publication?
    @Binding var undo: Publication?
    let changed: () -> Void

    func body(content: Content) -> some View {
        content
            // From a long-press menu: centred, as there is no button left to point at.
            .alert("Start from the beginning?", isPresented: Binding(get: { reset != nil }, set: { if !$0 { reset = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Start Over", role: .destructive) {
                    if let book = reset { run { try await app.startOver(book.id) } }
                }
            } message: { Text("This clears your saved place in the book.") }
            // From a long-press menu: centred, as there is no button left to point at.
            .alert("Undo finished?", isPresented: Binding(get: { undo != nil }, set: { if !$0 { undo = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Undo Finished", role: .destructive) {
                    if let book = undo { run { try await app.setFinished(book.id, false) } }
                }
            } message: { Text("This removes the finish date. Your place in the book is kept.") }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await work() } catch { app.say("The book couldn't be changed. \(error.localizedDescription)") }
            changed()
        }
    }
}

// MARK: Detail

struct BookDetailView: View {
    @Environment(AppModel.self) private var app
    @Room private var room: PageRoom
    @Environment(\.router) private var router
    /// This page's cover as the book's zoom source.
    @State private var zoomSource = UUID().uuidString
    @State var book: Publication
    @State private var navigation: [PublicationNavigationItem] = []
    /// The spine, for the AI recaps of finished sections in Go To.
    @State private var readingOrder: [PublicationReadingOrderItem] = []
    @State private var navigationTried = false
    /// A later volume's story so far (the earlier books' recaps), if this book continues a series.
    @State private var series: SeriesRecap?
    @State private var showAfterword = false
    @State private var castMap: CastMapSource?
    @State private var showCastMap = false
    /// The Cast Map as it was left for a page, until the look-up it led to takes it.
    @State private var leftMap: CastMapReturn?
    @State private var noMap = false
    @State private var afterword: BriefSession?
    @State private var clues: ClueSession?
    /// A passage was opened from the ending: closing the book comes back to it.
    @State private var endingWaits = false
    @State private var talk: TalkSession?
    @State private var theories: TheorySession?
    @State private var timeline: TimelineSession?
    @State private var notebook: NotebookSession?
    @State private var before: BeforeSession?
    /// Catch Up, People, Ask and Find in Book from this page, as far
    /// as the saved place (`place`) and no further.
    @State private var ai: BookAISession?
    @State private var ask: BookAskSession?
    @State private var lost: BriefSession?
    @State private var find: BookFindSession?
    @State private var people: BookPeople?
    @State private var place: PublicationLocator?
    /// The place Catch Up's scene was last asked about: another place starts it afresh.
    @State private var lostAskedAt: String?
    /// The question a person's card opened Ask with.
    @State private var askDraft: String?
    @State private var showCatchUp = false
    @State private var showWho = false
    @State private var showAsk = false
    @State private var showFind = false
    @State private var tool: BookTool?
    @State private var pendingTool: BookTool?
    @State private var showContents = false
    @State private var expanded = false
    @State private var showCover = false
    @Namespace private var coverZoom
    @State private var confirmReset: Publication?
    @State private var confirmUndo: Publication?
    /// What the page of an unopened book came up with; nil until its first answers are in.
    @State private var opened: BeforeLogic.Opened?
    @State private var seriesTried = false
    @State private var beforeTried = false
    @State private var reloaded = false
    /// Begun anew from here before (see readsAgain).
    @State private var again = false

    var body: some View {
        List {
            if wide { widePage } else { phonePage }
        }
        .listStyle(.plain)
        // No pull to refresh: a drag down closes the page, and it asks for everything anew as it opens.
        // What fits the screen stays where it is.
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle(book.title)
        .themedBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    BookActionsMenu(sections: BookActions.sections(facts), started: book.totalProgression != nil,
                                    credit: ai?.menuCredit, detail: detail, again: readsAgain, perform: perform)
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More")
                .accessibilityIdentifier("bookdetail.more")
            }
        }
        .sheet(isPresented: $showContents) {
            ContentsSheet(items: navigation, current: currentEntry, order: app.ai.on(.previously) ? readingOrder : [],
                          recapsBefore: started ? timelineUpto ?? 0 : 0,
                          highlights: BookHighlights(book: book.id, resources: readingOrder.map(\.resource), open: { showContents = false; lookAt($0, nil) },
                                                     remove: { app.wordbank.delete($0.id) })) { item in
                showContents = false
                guard let resource = item.resourceId else { return }
                app.open(book: book, at: PublicationLocator(revisionId: book.activeRevisionId, resourceId: resource, fragment: item.fragment, progression: 0),
                         visit: BookReaderModel.hasPlace(book))
            }
        }
        .coverPreview(isPresented: $showCover, url: book.cover, title: book.title, zoom: coverZoom)
        .bookConfirmations(reset: $confirmReset, undo: $confirmUndo) { Task { await placeReset() } }
        .task { await loadNavigation() }
        // The detail carries what the shelf's list leaves out (the AI tags).
        .task {
            await reload()
            reloaded = true
            comeUp()
            await app.ai.refreshStatus()
        }
        .task { await loadSeries() }
        // A slow server isn't waited for: what it says later comes in at the foot.
        .task(id: started) {
            comeUp()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !Task.isCancelled { comeUp(waited: true) }
        }
        // Most likely to be read next. Not while the page is still sliding in.
        .task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            if !Task.isCancelled { BookWebWarm.shared.prepare(app) }
        }
        .castMap(isPresented: $showCastMap, source: castMap, people: people, doors: doors, none: $noMap, onLeave: { leftMap = $0 })
        .onChange(of: app.ai.on(.connections)) { _, on in if !on { castMap = nil } }
        .sheet(isPresented: $showAfterword) {
            EndingView(book: book, finished: book.finished == true, finish: {}, ending: afterword, start: { afterword?.startAfterword(book.id) }, clues: clues,
                       theories: app.ai.on(.theories) ? theories : nil, label: sectionLabel, doors: endingDoors)
                .environment(app)
        }
        .modifier(DetailTools(tool: $tool, theories: theories, timeline: timeline, notebook: notebook, label: sectionLabel, look: lookAt, loadTimeline: loadTimeline,
                              loadNotebook: { await loadNotebook($0) }, place: "\(started) \(book.finished == true) \(readingOrder.count) \(app.readerClosed)",
                              who: ai?.who, upto: timelineUpto,
                              onDismiss: openPendingTool))
        .modifier(DetailAISheets(showCatchUp: $showCatchUp, showWho: $showWho, showAsk: $showAsk,
                                 showFind: $showFind, ai: ai, asking: asking, lost: lost, find: find, label: sectionLabel, look: lookAt,
                                 askLost: askLost, series: earlierBooks, openVolume: openEarlier, order: readingOrder, begun: started, people: people, doors: doors, notebook: notebook, askDraft: $askDraft,
                                 isTheorySaved: detailTheorySaved,
                                 saveAsTheory: canSaveTheory ? detailSaveAsTheory : nil,
                                 loadTheories: loadDetailTheories,
                                 onFindDismiss: { leftMap = nil },
                                 onAskDismiss: openPendingTool))
        .onAppear {
            again = app.begunAgain(book)
            makeSessions()
            if series == nil, app.ai.on(.series) { series = app.store.read(SeriesRecap.self, key: "series:\(book.id)") }
            comeUp()
            talk?.reopen()
            theories?.reopen()
            ask?.reopen()
            showRequestedAnswer()
        }
        // The reader has its own, and nobody waits on a page that has gone.
        .onDisappear { talk?.close(); theories?.close(); ask?.close() }
        // The saved place, once the contents can say which section it is in; again when it moves.
        .task(id: "\(started) \(book.finished == true) \(book.totalProgression ?? -1) \(readingOrder.count) \(app.readerClosed)") {
            await loadPlace()
        }
        .task(id: "\(book.finished == true) \(app.ai.on(.timeline)) \(readingOrder.count)") {
            await loadTimeline()
        }
        .task(id: offersBefore) {
            // This can run before the page's onAppear has made them.
            makeSessions()
            guard offersBefore, let before else { return }
            await before.look()
            beforeTried = true
            comeUp()
            // Not for a page only passed through.
            guard before.before?.isMissing == true || before.before?.isWriting == true else { return }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled { await before.write() }
        }
        .onChange(of: app.readerClosed) { _, _ in
            guard endingWaits else { return }
            endingWaits = false
            // Once the reader has zoomed back into its cover.
            Task { try? await Task.sleep(nanoseconds: 700_000_000); showAfterword = book.finished == true }
        }
        // Looked at a page from the map here, and closed the book without reading on: the map again, as it was.
        .onChange(of: app.readerClosed) { _, _ in
            guard let left = app.leftCastMap, left.book == book.id else { return }
            app.leftCastMap = nil
            Task { try? await Task.sleep(nanoseconds: 700_000_000); openCastMap(restore: left.map) }
        }
        .onChange(of: app.readerClosed) { _, _ in Task { await reload(); await loadNavigation(); await loadTimeline() } }
        // Back in the app: the book may have been read, finished or tagged elsewhere meanwhile.
        .onChange(of: app.scenePhase) { old, new in
            guard old == .background, new != .background else { return }
            Task { await reload(); await loadTimeline() }
        }
    }

    // MARK: The page's rows

    /// iPad: a large cover with the title and the buttons beside it, and the description next to or
    /// under those, as on a novel's page (DetailColumns).
    private var wide: Bool { room.wide }

    /// iPhone: an unopened book's description comes with the lines over it, not to be pushed down by them.
    private var described: Bool { !BeforeLogic.offered(book) || opened != nil }

    @ViewBuilder private var phonePage: some View {
        Section {
            about.listRowSeparator(.hidden)
            buttons.listRowSeparator(.hidden)
            firstLines.listRowSeparator(.hidden)
        }
        if !strip.isEmpty {
            Section { BookToolStrip(actions: strip, open: perform) }
        }
        // Before the description: on a later volume, catching up comes before reading about it.
        // Once begun, Catch Up is in the strip above.
        if opened?.series == true { earlierSection }
        if hasEnding { Section { EndingRow { showAfterword = true } } }
        if described {
            if let description = book.description, !description.isEmpty {
                Section("Description") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(DescriptionText.attributed(description)).font(.subheadline)
                            .lineLimit(expanded ? nil : 6)
                        // No line count is available, so a long description is the signal.
                        if description.count > 300 {
                            Button { withAnimation { expanded.toggle() } } label: {
                                Text(expanded ? "Less" : "More")
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                                .buttonStyle(.borderless)
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("bookdetail.description.more")
                        }
                    }
                }
            }
            if hasTags { Section { tagsRow.listRowSeparator(.hidden) } }
            late
        }
    }

    private var hasText: Bool { !(book.description ?? "").isEmpty }

    @ViewBuilder private var widePage: some View {
        Section {
            DetailColumns(hasText: hasText) {
                cover
            } info: {
                info
            } text: {
                // At once: what comes late is under it here, or in the other column.
                if let description = book.description, !description.isEmpty {
                    DetailHeading("Description")
                    NovelDescription(text: DescriptionText.attributed(description), expanded: expanded, wide: true,
                                     lines: 12, id: "bookdetail.description") { expanded.toggle() }
                }
            } lines: {
                kindOfRead
            } tools: {
                if !strip.isEmpty { BookToolStrip(actions: strip, open: perform) }
                Group {
                    if opened != nil { earlierRow }
                    if hasEnding { EndingRow { showAfterword = true } }
                }
                .padding(.horizontal, ShelfMetrics.margin)
            } tags: {
                if described, hasTags { tagsRow }
            }
            .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 16, trailing: 0))
            .listRowSeparator(.hidden)
            // Several buttons in one row, each for itself.
            .buttonStyle(.borderless)
        }
    }

    /// On a wide page all of it is in one place, which is kept for it from the start.
    @ViewBuilder private var kindOfRead: some View {
        if offersBefore, let before {
            let now = before.before, written = now?.isReady == true, working = before.working && !written
            let facts = now.map(BeforeLogic.facts) ?? opened?.facts ?? []
            if opened == nil || working || written || !facts.isEmpty {
                DetailHeading("What Kind of Read")
                BookBeforeLines(before: now, facts: facts, written: written, working: working)
            }
        }
    }

    /// iPhone: the cover, the title and how far it is read.
    private var about: some View {
        HStack(alignment: .top, spacing: DetailPage.gap(wide: false)) {
            cover
            info
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var cover: some View {
        let size = DetailPage.cover(wide: wide)
        return Color.clear.frame(width: size.width, height: size.height)
            .overlay { CoverImage(url: book.cover, title: book.title) }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .readerZoomSource(zoomSource)
            .coverZoomSource(coverZoom)
            .onTapGesture { showCover = true }
            // One element, the picture itself: else VoiceOver is given the empty view behind it.
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("bookdetail.cover")
            .accessibilityLabel("View cover image")
            .accessibilityAddTraits(.isButton)
    }

    /// The title and how far it is read; on a wide page the buttons with them.
    private var info: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(book.title).font(wide ? .title.weight(.bold) : .title3.weight(.bold)).accessibilityIdentifier("bookdetail.title")
            if let author = book.author { Text(author).font(wide ? .title3 : .subheadline).foregroundStyle(.secondary) }
            if let series = book.seriesTitle {
                Text(book.seriesIndex.map { "\(series) · Book \($0.chapterLabel)" } ?? series)
                    .font(wide ? .subheadline : .caption).foregroundStyle(.secondary)
            }
            if book.finished == true {
                Label("Finished", systemImage: "checkmark.circle.fill").font(wide ? .subheadline : .caption).foregroundStyle(.green)
            } else if let p = book.totalProgression {
                ProgressView(value: p) { Text("\(Int(p * 100))% read").font(wide ? .subheadline : .caption) }
                    .frame(maxWidth: wide ? 420 : nil)
            }
            offlineStatus.labelStyle(CloseLabelStyle())
            if wide {
                Spacer(minLength: 12)
                buttons
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button { begin() } label: {
                ReadButtonLabel(title: readsAgain ? "Read Again" : book.totalProgression == nil ? "Read" : "Continue", wide: wide)
            }
            .glassProminentButton()
            .accessibilityIdentifier("bookdetail.read")
            Button { showContents = true } label: {
                Label("Go To", systemImage: "list.bullet").lineLimit(1).padding(.vertical, wide ? 6 : 4)
            }
            .glassButton()
            // The list's own style left the words out here.
            .labelStyle(ButtonLabelStyle())
            .fixedSize(horizontal: wide, vertical: false)
            .disabled(navigation.isEmpty)
            .accessibilityIdentifier("bookdetail.goto")
        }
    }

    /// What kind of read it is, while it is unopened.
    @ViewBuilder private var firstLines: some View {
        if offersBefore, let opened, opened.hasLines {
            BookBeforeLines(before: before?.before, facts: opened.facts, written: opened.written)
        }
    }

    private var hasEnding: Bool { book.finished == true && (app.ai.on(.afterword) || app.ai.on(.clues)) }

    private var tags: [String] { app.ai.on(.tags) ? book.tags ?? [] : [] }
    private var contentNotes: [String] {
        BeforeLogic.notes(app.ai.on(.tags) ? book.contentNotes : nil, offersBefore ? before?.before : nil)
    }
    private var hasTags: Bool { !tags.isEmpty || !contentNotes.isEmpty }

    private var tagsRow: some View {
        BookTagsRow(tags: tags, notes: contentNotes, model: app.ai.on(.tags) ? book.tagsModel : before?.before?.model,
                    bookId: book.id, books: app.publications, wraps: wide) { tag in
            router?.push(.bookTag(tag))
        }
    }

    /// Under everything that opens something: what comes late comes in here.
    @ViewBuilder private var late: some View {
        if let opened, !opened.series { earlierSection }
        if offersBefore, let opened, let before {
            let late = opened.late(before.before), working = before.working && before.before?.isReady != true
            if working || late.written || !late.facts.isEmpty {
                Section("What Kind of Read") {
                    BookBeforeLines(before: before.before, facts: late.facts, written: late.written, working: working).listRowSeparator(.hidden)
                }
            }
        }
    }

    private var offersEarlier: Bool { !started && app.ai.on(.series) && SeriesLogic.state(earlierBooks) != .none }

    @ViewBuilder private var earlierSection: some View {
        if offersEarlier {
            Section { earlierRow }
        }
    }

    /// What an unopened later volume has before it.
    @ViewBuilder private var earlierRow: some View {
        if offersEarlier, let earlier = earlierBooks {
            EarlierBooksRow(recap: earlier) { showCatchUp = true }
        }
    }

    /// The first answers about an unopened book, or that they aren't coming: the page comes up with them
    /// at once. `waited`: long enough.
    private func comeUp(waited: Bool = false) {
        guard opened == nil, BeforeLogic.offered(book) else { return }
        let knowsSeries = series != nil || seriesTried || !app.ai.on(.series) || (book.seriesTitle == nil && book.seriesKey == nil)
        let knowsBefore = before?.before != nil || beforeTried || !offersBefore
        guard waited || (knowsSeries && knowsBefore && (reloaded || book.tags != nil)) else { return }
        opened = BeforeLogic.Opened(offersBefore ? before?.before : nil, series: SeriesLogic.state(earlierBooks) != .none)
    }

    // MARK: The book's tools

    private var started: Bool { ShelfLogic.isBegun(book) }

    private var readsAgain: Bool {
        !readingOrder.isEmpty && PlaceLogic.readsAgain(finished: book.finished == true, progress: book.totalProgression, again: again)
    }

    /// Read, Continue or Read Again. Again is from the first page, as if it were picked in Go To: the
    /// book stays finished.
    private func begin() {
        guard readsAgain, let first = readingOrder.first else { return app.open(book: book, from: zoomSource) }
        again = true
        app.startOver(book, at: first.resource, from: zoomSource)
    }
    private var offersBefore: Bool { app.ai.on(.before) && BeforeLogic.offered(book) && before?.unsupported != true }

    /// The volumes before this one: what is told of them, and for an unopened book the others here.
    private var earlierBooks: SeriesRecap? { SeriesLogic.joined(series, offersBefore ? before?.before : nil) }

    /// What the ••• menu and the strip go by: the saved place, and what is switched on.
    private var facts: BookActionFacts {
        var features = Set(AIFeature.allCases.filter { app.ai.on($0) })
        if asking?.offered != true { features.subtract(AIFeature.ask.together) }
        return BookActionFacts(context: .bookPage, ai: features, started: started, finished: book.finished == true,
                               inSeries: SeriesLogic.state(earlierBooks) != .none, hasContents: !navigation.isEmpty,
                               timelineReady: timeline?.isReady == true, world: WorldLogic.offer(notebook?.world), hasQuestions: notebook?.questions?.hasAny == true,
                               mapReady: ai?.mapped == true, mapKnown: ai?.mapKnown == true,
                               offline: BookOfflineState.of(book, in: app.books))
    }

    /// The three most used AI tools, then Timeline and My Theories; the Timeline only where the book
    /// jumps in time.
    private var strip: [BookAction] { BookActions.strip(facts) }

    /// Under a menu entry: why it has nothing yet, or that something new waits.
    private func detail(_ action: BookAction) -> String? {
        switch action {
        case .ask: return asking?.hasNew == true ? "New answer" : nil
        case .world: return WorldLogic.offer(notebook?.world) == .writing ? "Being written" : nil
        default: return nil
        }
    }

    /// The menu's and the strip's actions. Each opens the sheet the reader opens, which waits in
    /// its own way for an answer still being written.
    private func perform(_ action: BookAction) {
        switch action {
        case .read: begin()
        case .goTo: showContents = true
        case .find: showFind = true
        case .catchUp: showCatchUp = true
        case .who: showWho = true
        case .castMap: openCastMap()
        case .ask: showAsk = true
        case .afterword: showAfterword = true
        case .theories, .timeline, .world: tool = BookTool(action)
        case .similar: router?.push(.similar(book))
        // The reader's (BookActions leaves it out here).
        case .explanation: break
        case .finish:
            Task {
                do { try await app.setFinished(book.id, true) } catch { app.say("The book couldn't be changed. \(error.localizedDescription)") }
                await placeReset()
            }
        case .unfinish: confirmUndo = book
        case .startOver: confirmReset = book
        case .download, .updateOffline, .retryOffline: app.books.download(book)
        case .cancelOffline: app.books.cancel(book.id)
        case .removeOffline: app.books.remove(book.id)
        }
    }

    /// The place the reader opens the book at: this device's, else the server's. The recap and
    /// People are asked for as the reader asks for them there (`opened`), so they go no further.
    private func loadPlace() async {
        // This can run before the page's onAppear has made them.
        makeSessions()
        guard started else { place = nil; return }
        let id = book.id
        var found = app.store.read(PublicationLocator.self, key: "book-position:\(id)")
        if found == nil { found = try? await app.api.publicationProgress(id) }
        guard !Task.isCancelled else { return }
        place = found
        var position = BookActions.position(of: found, in: readingOrder) ?? app.store.read(Int.self, key: "book-section:\(id)")
        // Finished at its end: the last section has been read as well.
        if book.finished == true, !app.unfinishWaits(id), let last = readingOrder.last?.position, position == last { position = last + 1 }
        ai?.opened(position: position, revision: book.activeRevisionId)
    }

    /// The scene at the saved place, as the reader asks about the page on screen.
    private func askLost() {
        guard let lost else { return }
        guard let place else { return lost.start { throw APIError.status(409) } }
        let api = app.api, id = book.id
        let key = "\(place.resourceId)|\(place.progression ?? 0)"
        // Another place: what was explained for the old one must not stand in for it.
        if key != lostAskedAt { lost.reset() } else if lost.brief != nil { return }
        lostAskedAt = key
        lost.start { try await api.lost(publicationId: id, resourceId: place.resourceId, progression: place.progression ?? 0) }
    }

    /// The book's text, where it is on this device, as far as the saved place.
    private func textAndSpot() async -> BookPeople.Source? {
        guard let package = await app.books.open(book.id), let items = package.content.items else { return nil }
        let text = BookText(items: items, revision: package.revisionId)
        return BookPeople.Source(text: text, spot: FindLogic.spot(book: book, locator: place, sectionPosition: app.store.read(Int.self, key: "book-section:\(book.id)"),
                                                                 in: items, revisionId: package.revisionId))
    }

    /// Where a person's card leads from this page: the sheet it is in goes first.
    private var doors: PersonDoors {
        func close() { showWho = false; showCatchUp = false; showCastMap = false }
        /// Nothing opens while the sheet before it is still going.
        func after(_ work: @escaping @MainActor () -> Void) {
            close()
            Task { @MainActor in try? await Task.sleep(nanoseconds: 650_000_000); work() }
        }
        return PersonDoors(jump: { place, position in close(); lookAt(place, position) },
                           map: app.ai.on(.connections) ? { name in after { openCastMap(on: name) } } : nil,
                           mentions: { card in after { findMentions(of: card) } },
                           ask: asking?.offered == true ? { question in after { askDraft = question; showAsk = true } } : nil,
                           onMapLeave: { leftMap = $0 })
    }

    private var asking: BookAsking? {
        guard let talk, let ask else { return nil }
        return BookAsking(talk: talk, ask: ask, ai: app.ai)
    }

    private var endingDoors: EndingDoors {
        EndingDoors(jump: { place, position in
            showAfterword = false
            endingWaits = true
            lookAt(place, position)
        }, open: { next in
            showAfterword = false
            app.open(book: next)
        })
    }

    /// From the menu and the strip, and on somebody from a card in Catch Up; People has the map over
    /// its own list.
    private func openCastMap(on person: String? = nil, restore: CastMapReturn? = nil) {
        guard let ai else { return }
        Task {
            var source = await ai.mapSource(start: person, label: sectionLabel)
            source?.restore = restore
            castMap = source
            if source != nil { showCastMap = true } else if restore == nil { noMap = true }
        }
    }

    private func findMentions(of card: PersonCard) {
        guard let people, let find else { leftMap = nil; return }
        find.look(for: card.name)
        showFind = true
        Task { await find.show(people.mentions(of: card), of: card.name) }
    }

    private func makeSessions() {
        if afterword == nil {
            afterword = .afterword(book.id, app: app)
            clues = ClueSession(bookId: book.id, api: app.api, store: app.store)
        }
        if ai == nil {
            ai = BookAISession(bookId: book.id, service: app.ai, api: app.api, store: app.store)
            ask = BookAskSession(bookId: book.id, service: app.ai, api: app.api, store: app.store)
            lost = BriefSession(kind: .lost, key: nil, api: app.api, store: app.store)
            find = BookFindSession(publicationId: book.id, api: app.api)
            people = ai.map { ai in BookPeople(ai: ai, label: { sectionLabel($0) }, source: { await textAndSpot() }) }
        }
        guard talk == nil else { return }
        let id = book.id, app = self.app
        talk = TalkSession(bookId: id, api: app.api, store: app.store) {
            let reach = app.shelves.reach(id)
            return (reach < 0 ? nil : reach, app.shelves.book(id)?.finished == true)
        }
        theories = TheorySession(bookId: id, finished: book.finished == true, api: app.api, store: app.store)
        timeline = TimelineSession(bookId: id, api: app.api, store: app.store)
        notebook = NotebookSession(bookId: id, api: app.api, store: app.store)
        before = BeforeSession(bookId: id, api: app.api, store: app.store)
    }

    /// Opened from a notification about an answer that waits here.
    private func showRequestedAnswer() {
        guard app.bookRequest == nil, let event = app.answerToShow, event.publicationId == book.id else { return }
        app.answerToShow = nil
        Task {
            // Once the page has slid in: a sheet can't open from one still moving.
            try? await Task.sleep(nanoseconds: 600_000_000)
            switch event.type {
            case "talk" where asking?.offered == true: showAsk = true
            case "theory" where app.ai.on(.theories): tool = .theories
            case "afterword" where app.ai.on(.afterword) && book.finished == true: showAfterword = true
            default: break
            }
        }
    }

    private func loadTimeline() async {
        guard app.ai.on(.timeline), started else { return }
        // The server would still tell the whole story.
        if app.unfinishWaits(book.id) {
            await app.sendFinished()
            if app.unfinishWaits(book.id) { timeline?.forget(); return }
        }
        let position = book.finished == true ? Int.max : app.store.read(Int.self, key: "book-section:\(book.id)")
        await timeline?.load(position: position, revision: book.activeRevisionId)
    }

    private func loadNotebook(_ parts: [NotebookSession.Part] = NotebookSession.Part.allCases) async {
        guard started, let notebook else { return }
        // The server would still tell the whole story.
        if app.unfinishWaits(book.id) {
            await app.sendFinished()
            if app.unfinishWaits(book.id) { notebook.forget(); return }
        }
        let position = book.finished == true ? Int.max : app.store.read(Int.self, key: "book-section:\(book.id)")
        await notebook.load(parts, ai: app.ai, position: position, revision: book.activeRevisionId)
    }

    /// The chapter the saved place is in, for the contents.
    private var currentEntry: String? {
        guard started, let place, let section = readingOrder.firstIndex(where: { $0.resource.id == place.resourceId }) else { return nil }
        return BookChapters(navigation: navigation, order: readingOrder.map { ($0.resource.id, $0.navigationTitle) })
            .entry(saved: app.store.read(String.self, key: "book-chapter:\(book.id)"), section: section)
    }

    private var timelineUpto: Int? {
        book.finished == true ? .max : BookActions.position(of: place, in: readingOrder) ?? app.store.read(Int.self, key: "book-section:\(book.id)")
    }

    private var canSaveTheory: Bool { app.ai.on(.theories) && theories != nil && book.finished != true }

    private func detailTheorySaved(_ text: String) -> Bool {
        theories.map { TheoryLogic.contains(text, in: $0.items) } ?? false
    }

    private func loadDetailTheories() {
        guard canSaveTheory, let theories, !theories.loaded else { return }
        Task { await theories.load() }
    }

    private func detailSaveAsTheory(_ text: String) {
        guard canSaveTheory, let theories else { return }
        theories.draft = TheoryLogic.prefill(text)
        pendingTool = .theories
        tool = nil
        showAsk = false
    }

    private func openPendingTool() {
        if let next = pendingTool {
            pendingTool = nil
            tool = next
        }
    }

    private func sectionLabel(_ position: Int) -> String? { readingOrder.first { $0.position == position }?.navigationTitle }

    /// Opens the book at a passage as a look-up: the place it is being read at stays.
    private func lookAt(_ locator: PublicationLocator?, _ position: Int?) {
        let map = leftMap
        leftMap = nil
        // Imported again since: the section has another id, and its position finds it.
        if let locator, position == nil || readingOrder.isEmpty || readingOrder.contains(where: { $0.resource.id == locator.resourceId }) {
            return app.open(book: book, at: locator, visit: true, castMap: map)
        }
        guard let position, let resource = readingOrder.first(where: { $0.position == position })?.resource.id else { return }
        app.open(book: book, at: PublicationLocator(revisionId: book.activeRevisionId, resourceId: resource, progression: 0), visit: true, castMap: map)
    }

    /// An earlier volume's page, once the sheet it was tapped in has gone.
    private func openEarlier(_ id: String) {
        guard let earlier = app.publications.first(where: { $0.id == id }) else { return }
        showCatchUp = false
        Task { try? await Task.sleep(nanoseconds: 500_000_000); router?.push(.book(earlier)) }
    }

    /// One line from the start, whichever it is: the buttons under it stay where they are.
    @ViewBuilder private var offlineStatus: some View {
        if let job = app.books.jobs[book.id] {
            if let failed = job.failed {
                Label(failed, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            } else {
                Label("Downloading… \(100 * min(job.done, job.total) / max(job.total, 1))%", systemImage: "arrow.down.circle")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        } else if let installed = app.books.installed[book.id] {
            Label("On this device · " + ByteCountFormatter.string(fromByteCount: installed.bytes, countStyle: .file),
                  systemImage: "arrow.down.circle.fill").font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("bookdetail.offline")
        } else {
            Label("Not on this device", systemImage: "icloud").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func reload() async {
        // The shelf has the reader's last page already, and is all there is offline.
        func here() -> Publication? { app.publications.first { $0.id == book.id } }
        book = ShelfLogic.withLatestPlace(book, here: here())
        // Finished, or not any more, is on the shelf at once, sent or not.
        if let mine = here() { book.finished = mine.finished }
        if let fresh = try? await app.api.publication(book.id) { book = ShelfLogic.withLatestPlace(app.heard(fresh), here: here()) }
    }

    /// Finished, unfinished or started over: what was shown up to the old place goes before the
    /// new answers are in.
    private func placeReset() async {
        castMap = nil
        timeline?.forget()
        notebook?.forget()
        lost?.reset()
        clues?.forget()
        lostAskedAt = nil
        await reload()
        await loadTimeline()
        await loadNotebook()
    }

    /// The earlier volumes' recaps; offline, the last answer (it covers only earlier books).
    private func loadSeries() async {
        defer { seriesTried = true; comeUp() }
        guard app.ai.on(.series) else { return }
        if series == nil { series = app.store.read(SeriesRecap.self, key: "series:\(book.id)") }
        if let fresh = try? await app.api.seriesRecap(book.id) {
            series = fresh
            app.store.write(fresh, key: "series:\(book.id)")
        }
    }

    private func loadNavigation() async {
        defer { navigationTried = true }
        if let package = await app.books.open(book.id) {
            if !package.navigation.isEmpty { navigation = package.navigation }
            // Offline, the downloaded book names its chapters itself. Its text isn't needed here.
            if readingOrder.isEmpty {
                readingOrder = (package.content.items ?? []).map { var item = $0; item.resource.contentHtml = nil; return item }
            }
            // The chapters have their names: the Cast Map needn't wait for the server's list.
            if !readingOrder.isEmpty { navigationTried = true }
        }
        if let manifest = try? await app.api.publicationManifest(book.id) {
            navigation = manifest.navigation ?? navigation
            readingOrder = manifest.readingOrder ?? []
        }
    }
}

struct ContentsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let items: [PublicationNavigationItem]
    /// The entry being read.
    var current: String? = nil
    /// The spine with any AI recaps of finished sections, shown under their rows.
    var order: [PublicationReadingOrderItem] = []
    /// Recaps only of sections before this spine position (the reader's place).
    var recapsBefore: Int? = nil
    let highlights: BookHighlights
    let pick: (PublicationNavigationItem) -> Void
    @State private var openRecaps: Set<String> = []
    @State private var showsHighlights = false

    private struct Row: Identifiable { let item: PublicationNavigationItem; let depth: Int; var id: String { item.id } }

    private func flatten(_ list: [PublicationNavigationItem], depth: Int = 0) -> [Row] {
        list.flatMap { [Row(item: $0, depth: depth)] + flatten($0.children ?? [], depth: depth + 1) }
    }

    var body: some View {
        let rows = flatten(items)
        let here = rows.first { $0.id == current }?.id
        let recaps: [String: [SectionRecap]] = order.isEmpty ? [:]
            : RecapLogic.recapsByRow(rows: rows.map { (id: $0.id, resourceId: $0.item.resourceId) }, order: order, before: recapsBefore)
        NavigationStack {
            Group {
            if showsHighlights {
                HighlightsInBook(highlights: highlights, contents: rows.map { (title: $0.item.title, resource: $0.item.resourceId) })
            } else {
            ScrollViewReader { proxy in
                List(rows) { row in
                    let isHere = row.id == here
                    VStack(alignment: .leading, spacing: 6) {
                        Button { pick(row.item) } label: {
                            HStack {
                                Text(row.item.title)
                                    .fontWeight(isHere ? .semibold : .regular)
                                    .foregroundStyle(row.item.resourceId == nil ? .secondary : .primary)
                                    .padding(.leading, CGFloat(row.depth) * 16)
                                Spacer()
                                if isHere {
                                    Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Color.accentColor)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        // Plain rows as in Books: the accent colour is kept for where the reader is.
                        .buttonStyle(.plain)
                        .disabled(row.item.resourceId == nil)
                        .accessibilityIdentifier("contents.\(row.item.id)")
                        .accessibilityAddTraits(isHere ? .isSelected : [])
                        // A finished section's AI recap, folded away until asked for.
                        if let sectionRecaps = recaps[row.id] {
                            RecapDisclosure(id: row.item.id, recaps: sectionRecaps, open: Binding(
                                get: { openRecaps.contains(row.id) },
                                set: { if $0 { openRecaps.insert(row.id) } else { openRecaps.remove(row.id) } }))
                                .padding(.leading, CGFloat(row.depth) * 16)
                        }
                    }
                    .id(row.id)
                    .readerCards()
                }
                // Opens on the chapter being read, not the top of a long list.
                .onAppear { if let here { proxy.scrollTo(here, anchor: .center) } }
            }
            }
            }
            .topBar { HighlightsSwitch(on: $showsHighlights) }
            .navigationTitle("Contents")
            .themedBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("contents.done") } }
        }
        .toolSheet()
    }
}

struct BookDownloadsSection: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Section {
            Toggle("Keep the Book You're Reading", isOn: $app.keepBooksOffline)
                .accessibilityIdentifier("downloads.keepReading")
            if app.books.installed.isEmpty && app.books.jobs.isEmpty {
                Text("No books downloaded. Use Download for Offline on a book.").foregroundStyle(.secondary)
            }
            ForEach(app.books.jobs.keys.sorted(), id: \.self) { id in
                if let job = app.books.jobs[id] {
                    HStack {
                        if job.failed == nil { ProgressView().controlSize(.small) } else { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                        Text(app.books.installed[id]?.title ?? "Book").lineLimit(1)
                        Spacer()
                        Button("Cancel") { app.books.cancel(id) }.buttonStyle(.borderless)
                    }
                }
            }
            ForEach(app.books.installed.sorted { $0.value.title < $1.value.title }, id: \.key) { id, summary in
                LabeledContent(summary.title, value: ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file))
                    // No full swipe: a stray flick should not delete a downloaded book.
                    .swipeActions(allowsFullSwipe: false) {
                        Button(role: .destructive) { app.books.remove(id) } label: { Label("Remove", systemImage: "trash") }
                    }
                    .accessibilityIdentifier("downloads.book.\(id)")
            }
        } header: {
            Text("Offline Books")
        } footer: {
            Text("A book you begin is downloaded on Wi-Fi, to read without a connection. One you remove stays removed.")
        }
    }
}

// MARK: Asset scheme

/// Serves `novelette-book://` requests: bundled fonts, then a downloaded package's
/// assets, then the API with the key in a header so it never appears in a URL.
final class BookAssetHandler: NSObject, WKURLSchemeHandler {
    let api: APIClient
    let packageRoot: URL
    private var stopped = Set<ObjectIdentifier>()

    init(api: APIClient, packageRoot: URL) { self.api = api; self.packageRoot = packageRoot }

    private func respond(_ task: WKURLSchemeTask, url: URL, data: Data, mime: String? = nil) {
        task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { task.didFailWithError(URLError(.badURL)); return }
        // Bundled reader fonts: WebKit cannot see fonts registered by the app process.
        if url.path.hasPrefix("/fonts/") {
            let name = (url.lastPathComponent as NSString).deletingPathExtension
            guard let file = Bundle.main.url(forResource: name, withExtension: "ttf"), let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
                task.didFailWithError(URLError(.fileDoesNotExist)); return
            }
            respond(task, url: url, data: data, mime: "font/ttf")
            return
        }
        let path = url.path
        guard path.hasPrefix("/api/v1/publications/") else { task.didFailWithError(URLError(.badURL)); return }
        if let data = BookPackages.asset(root: packageRoot, path: path) {
            respond(task, url: url, data: data)
            return
        }
        guard let real = try? api.makeURL(path) else { task.didFailWithError(URLError(.badURL)); return }
        let id = ObjectIdentifier(task)
        Task { @MainActor in
            do {
                let data = try await api.imageData(api.authorizedRequest(real))
                guard stopped.remove(id) == nil else { return }
                respond(task, url: url, data: data)
            } catch {
                if stopped.remove(id) == nil { task.didFailWithError(error) }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { stopped.insert(ObjectIdentifier(task)) }
}

// MARK: Reader model

/// What the page reports about the current selection.
struct BookSelection: Equatable, Identifiable, Codable {
    var text: String
    var sentence: String
    var before: String
    var after: String
    var resource: String
    var progression: Double
    /// Where the words are on the screen, so a card about them can stand beside them.
    var rect: CGRect? = nil
    /// Where they are, in a web novel.
    var spot: ChapterSpot? = nil
    var id: String { resource + "|" + text + "|" + before }
}

@MainActor
@Observable
final class BookReaderModel {
    let book: Publication
    let app: AppModel
    var html: String?
    var error: String?
    var progress: Double = 0
    var page: Int?
    var pageCount: Int?
    /// Controls start hidden, as in the chapter reader; a tap in the middle shows them.
    var chrome = false
    /// A settings or contents panel is open over the page; a tap on the page closes it.
    var panelOpen = false
    var closePanels = 0
    /// A lookup or highlight asked for while a panel was open: shown once the panel is gone,
    /// as a sheet cannot present over another.
    private var pendingSelection: BookSelection?
    private var pendingHighlight: WordbankEntry?
    private var pendingExplain: BookSelection?
    private var pendingWho: BookSelection?

    func lookUp(_ selection: BookSelection) {
        if panelOpen { pendingSelection = selection; closePanels += 1 } else { self.selection = selection }
    }

    func explain(_ selection: BookSelection) {
        if panelOpen { pendingExplain = selection; closePanels += 1 } else { explainSelection = selection }
    }

    /// Somebody's card without a word on the page to stand beside.
    func whoIs(name: String) { whoIs(BookSelection(text: name, sentence: name, before: "", after: "", resource: currentResource ?? "", progression: 0)) }

    func whoIs(_ selection: BookSelection) {
        if panelOpen { pendingWho = selection; closePanels += 1 } else { whoSelection = selection }
    }

    func showHighlight(_ entry: WordbankEntry) {
        if panelOpen { pendingHighlight = entry; closePanels += 1 } else { tappedHighlight = entry }
    }

    /// From a person's card: the same words explained, a question about them ready to send, the map.
    /// Each once the card has gone.
    func explainInstead(_ selection: BookSelection) { afterCard { [weak self] in self?.explainSelection = selection } }
    func ask(_ question: String) {
        // It answers from the saved place: this page belongs to it.
        save()
        askDraft = question
        askRequests += 1
    }
    func afterCard(_ work: @escaping () -> Void) {
        afterwards = work
        whoSelection = nil
    }
    @ObservationIgnored private var afterwards: (() -> Void)?
    /// From an explanation: a question about the same passage, once that sheet has gone.
    func askMore(_ draft: String) {
        afterwards = { [weak self] in self?.ask(draft) }
        explainSelection = nil
    }
    /// The panel open now makes way for this tool.
    func queueTool(_ tool: BookTool) { afterwards = { [weak self] in self?.requestedTool = tool } }
    /// What Ask opens with.
    var askDraft: String?
    var askRequests = 0
    var requestedTool: BookTool?

    /// Said at the foot of the page for a moment.
    private(set) var notice: String?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    func say(_ text: String) {
        withAnimation(.snappy) { notice = text }
        UIAccessibility.post(notification: .announcement, argument: text)
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { withAnimation(.snappy) { self?.notice = nil } }
        }
    }

    /// Called when a panel finished dismissing.
    func presentPending() {
        if let work = afterwards { afterwards = nil; work() }
        if let s = pendingSelection { pendingSelection = nil; selection = s }
        if let h = pendingHighlight { pendingHighlight = nil; tappedHighlight = h }
        if let e = pendingExplain { pendingExplain = nil; explainSelection = e }
        if let w = pendingWho { pendingWho = nil; whoSelection = w }
    }
    var offline = false
    /// Layout numbers from the page, exposed to UI tests.
    var debug = ""
    var locator: PublicationLocator?
    var revision = ""
    var navigation: [PublicationNavigationItem] = []
    var selection: BookSelection?
    var explainSelection: BookSelection?
    var whoSelection: BookSelection?
    var tappedHighlight: WordbankEntry?
    /// A picture on the page, opened on the whole screen.
    var picture: BookPicture?

    func pictureClosed() {
        run("window.getSelection().removeAllRanges();")
        focusPage?()
    }

    /// Its file: from the book's copy on this device, else from the server.
    func pictureImage(_ src: String) async -> UIImage? {
        guard let url = URL(string: src) else { return nil }
        let root = app.books.assetRoot, api = app.api
        let data: Data?
        if url.scheme == "data" { data = try? Data(contentsOf: url) }
        else if url.path.hasPrefix("/api/v1/publications/") {
            if let here = BookPackages.asset(root: root, path: url.path) { data = here }
            else if let real = try? api.makeURL(url.path) { data = try? await api.imageData(api.authorizedRequest(real)) }
            else { data = nil }
        } else { data = nil }
        // Sharp when looked at closely, without a scanned map filling the memory.
        guard let data else { return nil }
        return await Task.detached(priority: .userInitiated) { CoverCache.thumbnail(data, maxPixels: 4096) }.value
    }

    /// JavaScript the web view should run next (navigation, highlights), keyed by a token.
    var command: Command?
    struct Command: Equatable { var token: Int; var script: String }
    private var items: [PublicationReadingOrderItem] = []
    private var totalTextLength: Int?
    /// The section on screen when the book is read one section at a time.
    private(set) var sectionIndex = 0
    private var lastPalette: ReaderPalette?
    /// Set while a section switch is pending, so one overscroll does not skip several.
    var switching = false
    private var styles = ""
    private var lastSaved = Date.distantPast
    private var lastSent: PublicationLocator?

    // MARK: Looking something up

    /// The page is somewhere the reader only came to look (see PlaceVisit): nothing is saved.
    private(set) var visiting = false
    /// The place to go back to is known.
    private(set) var canReturn = false
    @ObservationIgnored private var visit: PlaceVisit?
    /// Gone back to the page read from the Cast Map: the map to open again over it.
    var mapToReopen: CastMapReturn?
    /// The visit began on the Cast Map of the book's own page, which gets it back when the book closes.
    @ObservationIgnored private var mapOnPage = false

    /// Pages have been turned since: what says so moves out of the text's way.
    private(set) var visitTurned = false
    /// The page the visit left from.
    @ObservationIgnored private var visitPage = ""
    private func pageKey(_ resource: String?, _ page: Int?, _ count: Int?) -> String {
        "\(resource ?? "")|\(page ?? -1)/\(count ?? -1)"
    }

    private func beginVisit(_ home: PublicationLocator?, page: String = "", from map: CastMapReturn? = nil) {
        visit = PlaceVisit(home: home, map: map)
        visitTurned = false
        visitPage = page
        withAnimation(.snappy) { visiting = true; canReturn = home != nil }
    }

    private func endVisit() {
        visit = nil
        withAnimation(.snappy) { visiting = false; canReturn = false }
    }

    /// The place left, for a moment after reading on elsewhere has made that the reader's place.
    private(set) var wayBack: PublicationLocator?
    @ObservationIgnored private var wayBackTimer: Task<Void, Never>?
    @ObservationIgnored private var wayBackChapter: String?
    /// It was left for another device's place, not by reading on here.
    private(set) var wayBackIsDevices = false
    private func keepWayBack(_ home: PublicationLocator?, fromDevice: Bool = false) {
        wayBackTimer?.cancel()
        if let home {
            wayBackIsDevices = fromDevice
            wayBackChapter = items.first { $0.resource.id == home.resourceId }.flatMap { sectionLabel(position: $0.position) }
        }
        withAnimation(.snappy) { wayBack = home }
        guard home != nil else { return }
        wayBackTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ReadingOn.wayBack * 1_000_000_000))
            if !Task.isCancelled { self?.keepWayBack(nil) }
        }
    }

    /// A passage named by what found it. False: this book has no such section.
    @discardableResult
    func look(up locator: PublicationLocator?, position: Int?, from map: CastMapReturn? = nil) -> Bool {
        let order = readingOrder.map(\.resource)
        // Imported again since: the section has a new id, and its file name finds it.
        let resource = order.first { $0.id == locator?.resourceId }?.id
            ?? locator?.href.flatMap { href in order.first { $0.href == href }?.id }
            ?? position.flatMap { pos in readingOrder.first { $0.position == pos }?.resource.id }
        guard let resource else { return false }
        look(at: resource, fragment: locator?.fragment, progression: locator?.progression ?? 0, quote: locator?.highlight, from: map)
        return true
    }

    /// Goes to one of the passages found, remembered for the steps on from it.
    func openFound(_ index: Int, from map: CastMapReturn? = nil) {
        guard let find, find.results.indices.contains(index) else { return }
        let result = find.results[index]
        if look(up: result.locator, position: result.position, from: map) { find.at = index }
    }

    /// Where the page is among the passages found, while it is one of them.
    var found: FindSteps? { visiting ? FindSteps(at: find?.at, count: find?.results.count ?? 0) : nil }

    /// The next passage found, or the one before; also after going back to the page being read.
    func stepFound(_ direction: Int) {
        guard let to = FindSteps(at: find?.at, count: find?.results.count ?? 0)?.result(direction) else { return }
        // The button took no keys, but the card the passage was picked in did: the next step may be a key's.
        if !keysTaken, !(UIResponder.first is UITextField) { focusPage?() }
        openFound(to)
    }

    /// Goes to a place to look something up, keeping the one the book is being read at.
    func look(at resource: String, fragment: String? = nil, progression: Double = 0, quote: String? = nil, from map: CastMapReturn? = nil) {
        find?.at = nil
        if map != nil { mapOnPage = false }
        if visit != nil {
            visit?.jumped(from: map)
        } else if let locator = locator ?? start {
            save()
            beginVisit(locator, page: pageKey(locator.resourceId, page, pageCount), from: map)
        }
        visitTurned = false
        userNavigated = true
        // The page is what was asked for, and with the controls gone the way back has the foot of it
        // to itself instead of lying over the last lines.
        chrome = false
        // The passage gone to is marked for a moment: a page is a lot of text to find it in.
        flashNext = quote?.isEmpty == false
        go(to: resource, fragment: fragment, progression: progression, quote: quote)
    }
    @ObservationIgnored private var flashNext = false
    /// Whether the page being gone to should mark its words; asked once.
    func takeFlash() -> Bool {
        defer { flashNext = false }
        return flashNext
    }

    /// Whether the book is being read somewhere: not at its very start, and not to its end.
    static func hasPlace(_ book: Publication) -> Bool { book.finished != true && (book.totalProgression ?? 0) > 0.005 }

    /// A chapter picked in the contents. Often only to look, so the page left can be gone back to;
    /// reading on there makes it the reader's place (see PlaceVisit).
    func choose(_ resource: String, fragment: String?) {
        let to = textFraction(resource: resource, progression: 0)
        if visit != nil || PlaceLogic.onlyLooks(finished: finished, from: progress, to: to) { look(at: resource, fragment: fragment) } else { pick(resource, fragment: fragment) }
    }

    /// Somewhere to read on, not something to look up, so it ends a look-up too.
    func pick(_ resource: String, fragment: String?) {
        if let visit {
            // The page left is the one being read, not the one looked up: only that may be saved.
            locator = visit.home
            lastSaved = Date()
            endVisit()
        }
        noteSkip(from: locator?.totalProgression, to: textFraction(resource: resource, progression: 0))
        userNavigated = true
        go(to: resource, fragment: fragment)
    }

    /// A note's number was tapped. From a note, the link back to its number is reading back to
    /// the page left, not another jump.
    func followNote(to resource: String, fragment: String?) {
        guard visit != nil else { return look(at: resource, fragment: fragment) }
        visit?.followedLink()
        userNavigated = true
        go(to: resource, fragment: fragment)
    }

    var backTitle: String {
        if endingWaits { return "Back to the Ending" }
        guard !visiting, let wayBack else { return ReadingOn.backTitle(chapter: nil, onShow: true) }
        return wayBackIsDevices ? PlaceLogic.backTitle(device: UIDevice.current.model)
            : ReadingOn.backTitle(chapter: wayBackChapter, onShow: wayBack.resourceId == currentResource)
    }

    /// Back to Your Page.
    func returnFromVisit() {
        guard let home = visit?.home ?? wayBack else { return }
        if endingWaits { endingWaits = false; endingRequests += 1 }
        mapToReopen = visit?.map
        if visit == nil { skipped = false }
        endVisit()
        userNavigated = true
        locator = home
        lastSaved = Date()
        go(to: home.resourceId, fragment: home.fragment, progression: home.progression ?? 0, quote: home.highlight)
    }

    /// Stay Here: the page on screen becomes the reader's place.
    func stayHere() {
        keepWayBack(nil)
        guard let visit else { return }
        endingWaits = false
        noteSkip(from: visit.home?.totalProgression, to: visit.landed)
        endVisit()
        // Chosen: another device's place arriving now is offered, not jumped to.
        userNavigated = true
        save()
    }

    // MARK: People

    /// Asks the page what is on it, set by the web view; and, for the tours, holds words on it.
    @ObservationIgnored var askPage: (() async -> PageSpan?)?
    @ObservationIgnored var holdWords: ((String) async -> Bool)?
    @ObservationIgnored private var bookText: BookText?

    /// Who is who around the page on screen.
    var people: BookPeople? {
        if let madePeople { return madePeople }
        guard let ai else { return nil }
        let made = BookPeople(ai: ai, label: { [weak self] in self?.sectionLabel(position: $0) }) { [weak self] in await self?.textAndSpot() }
        madePeople = made
        return made
    }
    @ObservationIgnored private var madePeople: BookPeople?

    private func textAndSpot() async -> BookPeople.Source? {
        guard !items.isEmpty else { return nil }
        let text = bookText ?? BookText(items: items, revision: revision)
        bookText = text
        let span = await askPage?()
        return BookPeople.Source(text: text, spot: spot(span))
    }

    /// How far the book has been read, and the page on screen. On a page only looked at, reading has
    /// come as far as the place left behind, and the chapter being read is that one's.
    private func spot(_ span: PageSpan?) -> ReadingSpot? {
        var page: ReadingSpot.Page?
        if let span, let on = items.first(where: { $0.resource.id == span.resource }) {
            page = ReadingSpot.Page(position: on.position, start: span.start, end: span.end)
        } else if let locator, let on = items.first(where: { $0.resource.id == locator.resourceId }) {
            // The page hasn't said: from its top, and no further than that.
            let top = PagePoint(fraction: locator.progression ?? 0, quote: locator.highlight)
            page = ReadingSpot.Page(position: on.position, start: top, end: top)
        }
        let read: (position: Int, end: PagePoint)
        if visit != nil {
            guard let home = visit?.home, let place = FindLogic.spot(book: nil, locator: home, in: items, revisionId: revision) else { return nil }
            read = (place.position, place.end)
        } else {
            guard let page else { return nil }
            read = (page.position, page.end)
        }
        guard let section = items.firstIndex(where: { $0.position == read.position }) else { return nil }
        let chapter = (visit == nil && section == currentIndex ? chapterIndex : chapters.chapter(section: section)).map { chapters.marks[$0] }
        return ReadingSpot(position: read.position, end: read.end, page: page,
                           chapter: chapter.map { items[$0.section].position } ?? read.position, chapterFragment: chapter?.fragment)
    }

    // MARK: Reading on two devices

    private enum RemoteCheck { case settled, pending, failed, offered }
    /// The server's place is being compared with this device's. Until that is settled nothing
    /// overwrites it: it may be further on, from another device.
    @ObservationIgnored private var remoteCheck = RemoteCheck.settled
    /// Where another device has read to since, offered rather than jumped to.
    private(set) var otherDevice: PublicationLocator?
    @ObservationIgnored private var turnsSinceOffer = 0 { didSet { if offerPassed != (turnsSinceOffer > 0) { offerPassed = turnsSinceOffer > 0 } } }
    /// The reader has read on past the offer.
    private(set) var offerPassed = false
    /// This device's place as the book opened.
    @ObservationIgnored private var opening: PublicationLocator?
    /// The server's place when last heard of, and the saves it never answered (see PlaceNote).
    /// A later place there than this one is another device's.
    @ObservationIgnored private var known: PublicationLocator?
    @ObservationIgnored private var unsure: [PublicationLocator] = []
    /// The place the server is known to hold right now, nil when it has none or hasn't said.
    @ObservationIgnored private var held: PublicationLocator?
    /// When the server was asked for what it last said: an answer can wait while the app is suspended.
    @ObservationIgnored private var heardAt = Date.distantPast
    /// The app was away while a check was under way, so its answer may be out of date.
    @ObservationIgnored private var askAgain = false
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var turns = TurnReports()
    /// When the first page appeared.
    @ObservationIgnored private var shownAt: Date?
    private(set) var isShown = false
    @ObservationIgnored private var leftAt: Date?
    @ObservationIgnored private var comingBack = ComingBack()

    /// Back on screen after something covered the whole reader.
    func appeared() {
        closed = false
        app.wordbank.page = self
        if remoteCheck == .failed { recheck() }
    }

    func pageShown() {
        let first = !isShown
        if shownAt == nil { shownAt = Date() }
        isShown = true
        if first { askNotes(); askTold() }
    }

    /// Nobody has moved the page since the book opened, so there is no reading to keep.
    private var untouched: Bool {
        guard !userNavigated, let opening, let locator else { return false }
        return locator.resourceId == opening.resourceId && abs((locator.progression ?? 0) - (opening.progression ?? 0)) < 0.02
    }

    func goToOtherDevice() {
        guard let place = otherDevice else { return }
        settleOffer()
        if visit != nil { endVisit() }
        userNavigated = true
        take(place)
        go(to: place.resourceId, fragment: place.fragment, progression: place.progression ?? 0, quote: place.highlight)
        askTold()
    }

    /// The server's place becomes this device's. It is there already, and may be further on by
    /// now, so it isn't sent back; nor is a late report from the page being left.
    private func take(_ place: PublicationLocator) {
        locator = place
        lastSent = place
        lastSaved = Date()
        keep(place)
    }

    func stayOnThisDevice() {
        settleOffer()
        // Sent even if this page was sent before: the server has the other device's place now.
        lastSent = nil
        if let visit {
            // Answered while looking something up: the place meant is the one to go back to.
            if let home = visit.home { keepAndSend(home) }
        } else {
            save()
        }
    }

    private func settleOffer() {
        // Answered: only a place saved after this one is worth asking about again.
        if let otherDevice { known = otherDevice }
        remoteCheck = .settled
        turnsSinceOffer = 0
        withAnimation(.snappy) { otherDevice = nil }
    }

    /// Where the other device is, in words: "Part 3 · 52%".
    var otherDeviceLabel: String {
        guard let place = otherDevice else { return "" }
        let section = items.first { $0.resource.id == place.resourceId }.flatMap { sectionLabel(position: $0.position) }
        let percent = place.totalProgression.map { "\(Int(($0 * 100).rounded()))%" }
        return [section, percent].compactMap { $0 }.joined(separator: " · ")
    }

    /// The app left the screen or came back with the book open. After a while away the book may
    /// have been read elsewhere, and the next page turn here would write over that.
    func sceneChanged(to phase: ScenePhase) {
        if phase != .active { save() }
        if phase == .background { leftAt = Date() }
        guard phase == .active, let left = leftAt else { return }
        leftAt = nil
        guard Date().timeIntervalSince(left) > (app.isUITesting ? 3 : 60), known != nil else { return }
        comingBack.cameBack(Date())
        if checking { askAgain = true; return }
        startRemoteCheck(opening: false)
    }

    /// The book is closing. Someone who read on past the offer has answered it.
    func closing() {
        if mapOnPage, let map = visit?.map { app.leftCastMap = (book.id, map) }
        if otherDevice != nil, turnsSinceOffer > 0 { stayOnThisDevice() } else { save() }
        // It would write over a later opening of this book.
        trailingSave?.cancel()
        closed = true
        turns.closed()
    }

    init(book: Publication, app: AppModel) { self.book = book; self.app = app }

    var currentResource: String? { locator?.resourceId }

    /// The book's AI tools (the recap, People), set when the reader opens.
    var ai: BookAISession?
    /// The book's Ask & Explain session, set when the reader opens.
    var ask: BookAskSession?
    /// Find in Book session, kept while the book stays open.
    var find: BookFindSession?
    /// Ask: the conversation, with the questions asked one by one.
    var asking: BookAsking? {
        guard let talk, let ask else { return nil }
        return BookAsking(talk: talk, ask: ask, ai: app.ai)
    }
    /// Ask and Explain, unless switched off or missing from the server.
    var offerAsk: Bool { ai?.offered == true && asking?.offered == true }
    var offerExplain: Bool { offers(.explain) && !(ask?.featureDisabled ?? false) }
    var offerWho: Bool { offers(.who) }
    var offerCatchUp: Bool {
        offers(.previously) || offers(.lost) || (offers(.series) && ai?.seriesState != SeriesState.none)
            || (offers(.openQuestions) && notebook?.questions?.hasAny == true)
    }
    /// The ending only for someone who has reached it; the server checks again.
    var offerAfterword: Bool { (offers(.afterword) || offers(.clues)) && (book.finished == true || ai?.reachedEnd == true || pastEnd) }
    private func offers(_ feature: AIFeature) -> Bool { (ai?.offered ?? false) && app.ai.on(feature) }

    /// Catch Up's scene and After the Last Page, kept while the book is open.
    var lost: BriefSession?
    var afterword: BriefSession?
    var clues: ClueSession?
    /// The page on screen was opened from the book's last screen, and back leads there again.
    private(set) var endingWaits = false
    var endingRequests = 0
    /// Whether that screen has anything on it.
    var hasEnding: Bool {
        ai?.offered ?? false ? EndingLogic.hasScreen(on: Set([AIFeature.afterword, .clues, .theories].filter(app.ai.on)), theories: theories?.items.count ?? 0,
                                                     hasNext: nextVolume != nil || app.shelves.shows(.nextRead)) : nextVolume != nil
    }
    func leaveEnding() { endingWaits = true }
    @ObservationIgnored private var lostPlace = ""
    @ObservationIgnored private var lostShown: Date?

    var offerTheories: Bool { offers(.theories) && theories != nil }
    var offerTimeline: Bool { offers(.timeline) && timeline?.isReady == true }
    var talk: TalkSession?
    var theories: TheorySession?
    var timeline: TimelineSession?
    var notebook: NotebookSession?
    private struct NotebookRound: Equatable { var section: Int; var finished: Bool }
    /// What the server was last asked at, knowing the place itself.
    @ObservationIgnored private var notebookAsked: NotebookRound?
    @ObservationIgnored private var notebookTried = false

    /// Shows them as far as the section being read, on or back, from what is here.
    func placeNotebook() {
        guard let notebook, let own = placePosition else { return }
        notebook.move(ai: app.ai, position: finished ? .max : own, revision: revision)
    }

    @discardableResult
    func loadNotebook(_ parts: [NotebookSession.Part] = NotebookSession.Part.allCases) async -> Bool {
        guard let notebook, let own = placePosition else { return true }
        return await notebook.load(parts, ai: app.ai, position: finished ? .max : own, revision: revision)
    }

    /// For Catch Up, which has them from this section already, unless they were still being written.
    func refreshQuestions() async {
        guard notebookAsked?.section != placePosition || notebook?.questions?.status != "ready" else { return }
        await loadNotebook([.questions])
    }

    /// The server tells as far as the place it has. Once that is in the section being read, what there is
    /// for it is asked for: one round for each section. `saved`: it has just answered a save.
    func askTold(saved: Bool = false) {
        let there = saved || remoteCheck == .settled && sending == nil ? held ?? known : nil
        let here = visit == nil ? locator : visit?.home
        let agrees = there != nil && there?.resourceId == here?.resourceId
        if agrees { askStops() }
        askNotebook(agrees: agrees)
    }

    private func askNotebook(agrees: Bool) {
        guard isShown, notebook != nil, let own = placePosition else { return }
        let round = NotebookRound(section: own, finished: finished)
        if agrees {
            guard round != notebookAsked else { return }
            notebookAsked = round
        } else {
            // Another device's place waits for an answer, or there is no connection: once, for what it has.
            guard !notebookTried, notebookAsked == nil, remoteCheck != .pending, sending == nil else { return }
        }
        notebookTried = true
        Task { [weak self] in
            guard let self, await !self.loadNotebook(), self.notebookAsked == round else { return }
            // No connection: with the next save.
            self.notebookAsked = nil
        }
    }

    /// The section the book is being read at: on a page only looked at, the one left behind.
    var placePosition: Int? {
        guard visiting else { return currentPosition }
        return visit?.home.flatMap { home in items.first { $0.resource.id == home.resourceId }?.position }
    }

    /// How far the AI tools may tell: the one place all of them are cut at, on a page only looked at
    /// too. Not known, nothing is told. Nil only while the book hasn't a page yet.
    var toldPosition: Int? { currentPosition == nil ? nil : placePosition ?? 0 }

    /// `moved`: another section, so what an earlier one had is put away until the new answer.
    func loadTimeline(moved: Bool = false) async {
        guard offers(.timeline), let timeline else { return }
        if moved { timeline.forget() }
        await timeline.load(position: finished ? .max : placePosition, revision: revision)
    }

    /// "Eighteen years earlier": this chapter opens elsewhere in time. Said at the foot until the
    /// page is turned.
    private(set) var openingLine: String?
    @ObservationIgnored private var openingReach = OpeningReach()
    @ObservationIgnored private var openingTimer: Task<Void, Never>?

    /// The place was saved: from a page or so into a section, the server knows when it is set.
    private func askOpening(_ saved: PublicationLocator) {
        guard visit == nil, !finished, offers(.timeline), let timeline, let item = items.first(where: { $0.resource.id == saved.resourceId }) else { return }
        let position = item.position, at = (saved.progression ?? 0) * Double(item.resource.textLength ?? 20_000)
        guard openingReach.next(position: position, at: at) else { return }
        Task { [weak self] in
            await self?.loadTimeline()
            guard let self, !self.closed else { return }
            guard timeline.error == nil else { return self.openingReach.missed() }
            guard self.visit == nil, self.currentPosition == position, let line = TimelineLogic.opening(timeline.timeline) else { return }
            self.openingReach.said(position)
            self.showOpening(line)
        }
    }

    private func showOpening(_ line: String) {
        openingTimer?.cancel()
        withAnimation(.easeInOut) { openingLine = line }
        // Scrolled text has no margin for it: there it lies over the page, and goes by itself.
        guard app.reader.mode != .paged else { return }
        openingTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if !Task.isCancelled { withAnimation(.easeInOut) { self?.openingLine = nil } }
        }
    }

    func putOpeningAway() {
        guard openingLine != nil else { return }
        openingTimer?.cancel()
        openingLine = nil
    }

    /// Asks about the page on screen. The server goes by the saved place too, so that goes first.
    func askWhereAmI() {
        guard let lost, let locator else { return }
        // The sheet is opening on an answer already asked for.
        let shown = lostShown
        lostShown = nil
        if let shown, Date().timeIntervalSince(shown) < 5 { return }
        if placeKey != lostPlace { lost.reset() } else if lost.brief != nil { return }
        lostPlace = placeKey
        save()
        let api = app.api, id = book.id
        // Only the reader's own place goes to the server, not one they came to look something up
        // at, nor one another device has read past.
        let sent = visit == nil && remoteCheck == .settled ? sending : nil
        lost.start {
            await sent?.value
            return try await api.lost(publicationId: id, resourceId: locator.resourceId, progression: locator.progression ?? 0)
        }
    }

    /// An explained scene from its notification.
    func showLost(_ id: String) {
        guard let lost else { return }
        let api = app.api
        lost.reset()
        lostPlace = placeKey
        lostShown = Date()
        lost.start { try await api.brief(id: id) }
    }

    func askAfterword() {
        save()
        afterword?.startAfterword(book.id)
    }

    /// One turn can pass through here twice (the tap, then the turn it starts).
    @ObservationIgnored private var lastTurn = Date.distantPast
    func notePageTurn() {
        turns.turned()
        movedOn = Date()
        comingBack.touched(Date())
        putOpeningAway()
        visit?.turned()
        if visit != nil, !visitTurned { visitTurned = true }
        // Turning pages while looking something up doesn't answer the other device's offer.
        guard visit == nil, otherDevice != nil, Date().timeIntervalSince(lastTurn) > 0.35 else { return }
        lastTurn = Date()
        turnsSinceOffer += 1
        if turnsSinceOffer >= 5 {
            stayOnThisDevice()
            say("Kept your page on this \(UIDevice.current.model)")
        }
    }

    /// A finger moved the page (scrolling mode).
    func noteScroll() {
        if !userNavigated { userNavigated = true }
        movedOn = Date()
        comingBack.touched(Date())
        visit?.turned()
        if visit != nil, !visitTurned { visitTurned = true }
        if visit == nil, otherDevice != nil { turnsSinceOffer = max(turnsSinceOffer, 1) }
    }

    // MARK: Keyboard

    /// Asked for with ⌘F; the view opens the panel.
    var findRequests = 0
    /// Asked for with a key: what the ••• menu or a button opens.
    var requestedPanel: BookAction?
    var settingsRequests = 0
    /// Closes the book, as its button does.
    @ObservationIgnored var close: (() -> Void)?
    /// Gives the page the keyboard, set by the web view.
    @ObservationIgnored var focusPage: (() -> Void)?
    /// Whether something over the page has the keys.
    var keysTaken: Bool { panelOpen || selection != nil || explainSelection != nil || whoSelection != nil || openedNote != nil || tappedHighlight != nil || picture != nil }

    /// The page is one only looked at, and the way back stands at its foot.
    var canGoBack: Bool { visiting && canReturn && otherDevice == nil && ai?.endOffer != true }

    /// Puts away the card at the foot of the page. Not the other device's: that one asks something, and
    /// the book can close without an answer.
    var cardToClose: (() -> Void)? {
        guard otherDevice == nil else { return nil }
        if ai?.endOffer != true, visiting || wayBack != nil { return nil }
        if let ai, ai.shownCard != .none { return { ai.dismissCard() } }
        if offerAsk, let asking, asking.unseen != nil { return { asking.dismissBanner() } }
        if offerExplain, let ask, ask.unseenExplanation != nil { return { ask.dismissExplainBanner() } }
        return nil
    }

    // MARK: The end

    private var markedFinished = false
    var finishing = false
    var finishError: String?
    var finished: Bool { markedFinished || (app.publications.first { $0.id == book.id } ?? book).finished == true || book.finished == true }
    var nextVolume: Publication? { SeriesLogic.next(after: book, in: app.publications) }

    func markFinished() async {
        guard !finishing else { return }
        finishing = true
        defer { finishing = false }
        do {
            try await app.setFinished(book.id, true)
            finishError = nil
            withAnimation(.snappy) { markedFinished = true }
        } catch {
            finishError = "Couldn't mark it as finished. \(error.localizedDescription)"
        }
    }

    /// The spine position of the section on screen.
    var currentPosition: Int? { currentIndex.map { items[$0].position } }

    /// The spine with any recaps, for the contents.
    var readingOrder: [PublicationReadingOrderItem] { items }

    /// Where the page is, to tell when the reader has moved on.
    var placeKey: String { "\(currentResource ?? "")|\(page ?? -1)" }

    /// The contents' name for a spine position: its own entry, or the entry it falls under.
    func sectionLabel(position: Int) -> String? {
        guard let i = items.firstIndex(where: { $0.position == position }) else { return nil }
        var titles: [String: String] = [:]
        func collect(_ list: [PublicationNavigationItem]) {
            for item in list {
                if let resource = item.resourceId, titles[resource] == nil { titles[resource] = item.title }
                collect(item.children ?? [])
            }
        }
        collect(navigation)
        for j in stride(from: i, through: 0, by: -1) {
            if let title = titles[items[j].resource.id] { return title }
        }
        return nil
    }

    private var currentIndex: Int? { currentResource.flatMap { r in items.firstIndex { $0.resource.id == r } } }

    // MARK: Chapters

    /// The chapters as the contents have them: the files of a book are often smaller, or larger.
    private(set) var chapters = BookChapters()
    /// The page on screen, against the chapters in its section.
    private var chapterReport: ChapterReport?
    /// The page within its chapter; nil when scrolling, or with the whole book laid out.
    private var chapterPlace: ChapterPlace?
    private struct ChapterPlace: Equatable { var page: Int; var count: Int }
    /// How far on a scene ends, as the page counts it for the text as it is set now.
    private var stopAhead: StopAhead?
    @ObservationIgnored private var chapterPages = ChapterPages()
    /// The last chapter of the story, where thanks or notes follow it.
    @ObservationIgnored private var storyEnd: Int?
    /// The chapter last read in, to notice the story ending; and when the reader last moved on by
    /// turning or scrolling rather than by jumping.
    @ObservationIgnored private var lastChapter: Int?
    @ObservationIgnored private var movedOn = Date.distantPast
    /// Read on into another section, which is still loading: however long that takes, its first
    /// page is where the reader turned to.
    @ObservationIgnored private var readingOn = false
    @ObservationIgnored private var storyEnded = false
    /// Past the story, so nothing is left to spoil. Not merely close to it: the last pages are
    /// where the ending is.
    private var pastEnd = false
    /// The book's last page is on screen, or the end of its text.
    private var onLastPage: Bool {
        guard currentIndex == items.count - 1, chapterIndex == chapters.marks.count - 1, let report = chapterReport else { return false }
        return report.last
    }
    /// A good part was jumped over in this opening (see PlaceLogic.skips).
    @ObservationIgnored private var skipped = false
    private func noteSkip(from: Double?, to: Double?) {
        if let to, PlaceLogic.skips(from: from ?? 0, to: to) { skipped = true }
    }
    private var isOver: Bool { storyEnd.map { end in (chapterIndex ?? -1) > end } ?? onLastPage }

    /// The reader turned from the story's last page into what the publisher put after it: the book
    /// is over for them here, not after the last advertisement.
    private func noticeStoryEnd() {
        guard visit == nil, let now = chapterIndex else { return }
        let before = lastChapter, turned = readingOn || Date().timeIntervalSince(movedOn) < 5
        lastChapter = now
        readingOn = false
        if pastEnd != isOver { pastEnd = isOver }
        guard let storyEnd, !storyEnded, before == storyEnd, now == storyEnd + 1, turned else { return }
        storyEnded = true
        ai?.offerEnd(place: placeKey)
    }

    /// The chapter on screen, among `chapters.marks`.
    private var chapterIndex: Int? { currentIndex.flatMap { chapters.chapter(section: $0, report: chapterReport) } }
    /// Its name, for the title in the controls, and its entry, for the contents.
    var chapterTitle: String? { chapterIndex.map { chapters.marks[$0].title } }
    var chapterEntry: String? { chapterIndex.map { chapters.marks[$0].id } }

    private func neighbour(_ direction: Int) -> Int? {
        guard currentIndex != nil else { return nil }
        let next = (chapterIndex ?? -1) + direction
        return chapters.marks.indices.contains(next) ? next : nil
    }
    func canMoveChapter(_ direction: Int) -> Bool { neighbour(direction) != nil }

    /// The previous and next buttons: the start of the neighbouring chapter. The page left is kept
    /// to go back to, unless its chapter was at its end anyway: then going on is reading on.
    func moveChapter(_ direction: Int) {
        guard let i = neighbour(direction) else { return }
        let mark = chapters.marks[i], home = visit?.home
        let on = isReadOnInto(i, mark.resource)
        if direction > 0, on, let currentIndex, chapters.ends(section: currentIndex, report: chapterReport) {
            movedOn = Date()
            pick(mark.resource, fragment: mark.fragment)
            readingOn = true
            if let home { keepWayBack(home) }
        } else {
            look(at: mark.resource, fragment: mark.fragment)
        }
    }

    /// What the button at the foot of a scrolled section says: the chapter it leads to, if one starts there.
    private func boundaryTitle(_ section: Int, otherwise: String) -> String {
        chapters.marks.first { $0.section == section }?.title ?? otherwise
    }

    private func setUpChapters() {
        chapters = BookChapters(navigation: navigation, order: items.map { ($0.resource.id, $0.navigationTitle) }) { [items] resource, fragment in
            items.first { $0.resource.id == resource }?.resource.contentHtml.map { BookChapters.isAtTop(fragment, of: $0) } ?? false
        }
        storyEnd = chapters.storyEnd(lengths: textLengths)
    }

    func load(palette: ReaderPalette, jump: PublicationLocator?, visit: Bool = false, castMap: CastMapReturn? = nil) async {
        let api = app.api, id = book.id
        // Never read on this device: the server's place is needed before a page can show, so it is
        // asked for along with the book, not after it.
        var place: (asked: Date, answer: Task<PublicationLocator?, Error>)?
        if jump == nil, app.store.read(PublicationLocator.self, key: "book-position:\(id)") == nil {
            place = (Date(), Task { try await api.publicationProgress(id) })
        }
        let package = await app.books.open(id)
        do {
            if let package, package.revisionId == book.activeRevisionId {
                use(package)
            } else {
                async let sheet = try? await api.publicationStyles(id)
                async let manifest = try? await api.publicationManifest(id)
                let content = try await api.allPublicationContent(id)
                items = content.items ?? []
                revision = content.revisionId
                totalTextLength = content.totalTextLength
                styles = await sheet ?? ""
                navigation = await manifest?.navigation ?? []
            }
        } catch {
            guard let package else { self.error = error.localizedDescription; return }
            use(package)
            offline = true
        }
        setUpChapters()
        func describe(_ l: PublicationLocator?) -> String {
            guard let l else { return "none" }
            return "\(l.resourceId)@\(String(format: "%.3f", l.progression ?? -1))[\(l.revisionId)]\(l.updatedAt == nil ? "" : "+t")"
        }
        if let asked = jump {
            let jump = PlaceLogic.inCopy(asked, items.map(\.resource))
            trace = "from=jump \(describe(jump))"
            locator = PublicationLocator(revisionId: revision, resourceId: jump.resourceId, fragment: jump.fragment,
                                         progression: jump.progression, highlight: jump.highlight)
            let skips = PlaceLogic.onlyLooks(finished: finished, from: book.totalProgression, to: textFraction(resource: jump.resourceId, progression: jump.progression ?? 0))
            if visit || skips {
                await visitFromOutside(skips: skips)
                if let castMap { self.visit?.jumped(from: castMap); mapOnPage = true }
            } else {
                noteSkip(from: book.totalProgression, to: textFraction(resource: jump.resourceId, progression: jump.progression ?? 0))
                // A chapter picked on the book's page. Another device's later place is offered, not written over.
                useNote(over: localPlace())
                if offline { remoteCheck = .failed } else { startRemoteCheck(opening: false) }
            }
        } else {
            let local = localPlace()
            trace = "from=\(local == nil ? "server" : "local") \(describe(local)) rev=\(revision)"
            if let local {
                // Open at this device's place straight away, as Books does; the server's
                // place (another device) is checked once the page is up.
                locator = local
                opening = local
                useNote(over: local)
                if offline { remoteCheck = .failed } else { startRemoteCheck(opening: true) }
            } else {
                // Never read here, or at a place this version of the book doesn't have: the server's
                // place is the only one, so wait for it.
                let progressStart = CFAbsoluteTimeGetCurrent()
                var unknown = offline
                if !offline {
                    let asked = place?.asked ?? Date()
                    do {
                        if let place { locator = try await place.answer.value } else { locator = try await api.publicationProgress(id) }
                        heardAt = asked
                    } catch { unknown = true }
                }
                if unknown {
                    // The server may hold a place this device has never seen. The book opens at its
                    // start, which must not be sent over it before that is known.
                    remoteCheck = .failed
                    opening = start
                }
                await MainActor.run { PerfProbe.shared.record("book.progress", CFAbsoluteTimeGetCurrent() - progressStart) }
                if let old = locator, old.revisionId != revision { locator = rebase(old) }
                known = locator ?? start
            }
        }
        if let resource = locator?.resourceId, let i = items.firstIndex(where: { $0.resource.id == resource }) { sectionIndex = i }
        trace += " go=\(describe(locator))"
        await MainActor.run { PerfProbe.shared.end("book.data"); PerfProbe.shared.begin("book.webkit") }
        render(palette: palette)
    }

    /// For the tours: where the book opened from, and whether the server's place was taken.
    var trace = ""
    /// Set when the reader turns a page or jumps; a late server position never overrides that.
    var userNavigated = false { didSet { if userNavigated { comingBack.touched(Date()) } } }

    /// The very start, as a place older than any other.
    private var start: PublicationLocator? {
        items.first.map {
            PublicationLocator(revisionId: revision, resourceId: $0.resource.id, href: $0.resource.href, progression: 0,
                               updatedAt: "1970-01-01T00:00:00Z")
        }
    }

    /// This device's saved place in this version of the book. Nil when there is none, or none that
    /// can be found in it.
    private func localPlace() -> PublicationLocator? {
        guard let stored = app.store.read(PublicationLocator.self, key: "book-position:\(book.id)") else { return nil }
        return stored.revisionId == revision ? stored : rebase(stored)
    }

    /// What is known of the server's place, from when this device's was last saved. Without a
    /// note (an older version saved it) the two are taken to have been the same.
    private func useNote(over local: PublicationLocator?) {
        let note = local == nil ? nil : app.store.read(PlaceNote.self, key: "book-place-note:\(book.id)")
        func here(_ place: PublicationLocator) -> PublicationLocator { place.revisionId == revision ? place : rebase(place) ?? place }
        known = (note?.known ?? local).map(here) ?? start
        unsure = (note?.unsure ?? []).map(here)
    }

    /// Opened at a search result or a saved word: the book's own place is what to go back to.
    /// `skips`: a good part of the book comes before it.
    private func visitFromOutside(skips: Bool) async {
        let local = localPlace()
        useNote(over: local)
        var home = local
        // A book with no place yet has none to keep, unless the first page is far from here.
        var found = true
        if home == nil {
            let asked = Date()
            do {
                home = try await app.api.publicationProgress(book.id)
                heardAt = asked
            } catch {
                found = book.totalProgression == nil
                // It may have one there all the same: asked again before anything is sent.
                remoteCheck = .failed
            }
        }
        if home == nil, found, skips { home = start }
        if let old = home, old.revisionId != revision { home = rebase(old) }
        // The server is told a rounded total near the end (see PlaceLogic.sent).
        if var place = home, (place.totalProgression ?? 1) > 0.988, windowed {
            place.totalProgression = textFraction(resource: place.resourceId, progression: place.progression ?? 0)
            home = place
        }
        if local == nil, let home { known = home }
        if local != nil, offline { remoteCheck = .failed }
        guard home != nil || local != nil || !found else { return }
        trace += " visit=\(home?.resourceId ?? "?")"
        beginVisit(home)
        if local != nil, !offline { startRemoteCheck(opening: true) }
    }

    private func startRemoteCheck(opening: Bool) {
        remoteCheck = .pending
        checking = true
        Task {
            await checkOtherDevice(opening: opening)
            comingBack.checked()
            checking = false
            if !closed { askTold() }
        }
    }

    /// The server couldn't be asked before. It is asked again before anything is sent over its place.
    private func recheck() {
        guard !checking, known != nil else { return }
        checking = true
        Task {
            await checkOtherDevice(opening: false)
            comingBack.checked()
            checking = false
            if !closed { askTold() }
        }
    }

    /// Compares the server's saved place with this device's (see PlaceLogic.remote). Right after
    /// opening, or coming back to the page as it was left, a later one is gone to; after that it is
    /// offered, so the page never jumps out from under someone who has started reading.
    private func checkOtherDevice(opening: Bool) async {
        var fetched: PublicationLocator?, asked = Date()
        askAgain = false
        do {
            fetched = try await app.api.publicationProgress(book.id)
            // The app was suspended while the answer was on its way.
            while askAgain || Date().timeIntervalSince(asked) > 60 {
                asked = Date()
                askAgain = false
                fetched = try await app.api.publicationProgress(book.id)
            }
        } catch {
            guard PlaceLogic.meansNoPlace(error) else {
                // Out of reach, restarting, or a Wi-Fi's sign-in page answering for it: kept here
                // only, and asked again at the next save.
                remoteCheck = .failed
                if !closed, visit == nil, !untouched, let locator { keep(locator) }
                // Closed while the check was on its way: what was read stays for the shelf to send.
                if closed, !untouched, app.store.read(PublicationLocator.self, key: "book-position:\(book.id)") != nil { app.placeWaits(book.id) }
                return
            }
        }
        heardAt = asked
        if let place = fetched, place.revisionId != revision { fetched = rebase(place) }
        guard let remote = fetched else {
            held = nil
            settle(sending: true)
            return
        }
        let base = known ?? remote
        let mine = (visit == nil ? locator : visit?.home) ?? base
        if PlaceLogic.date(remote.updatedAt) ?? .distantPast >= PlaceLogic.date(held?.updatedAt) ?? .distantPast { held = remote }
        func tolerance(_ place: PublicationLocator) -> Double {
            PlaceLogic.near(textLength: items.first { $0.resource.id == place.resourceId }?.resource.textLength)
        }
        let near = min(tolerance(remote), tolerance(base))
        // Come back to the page as it was left, with nothing open over it. Otherwise only just opened.
        let asFound = comingBack.asFound && !keysTaken
        let moved = comingBack.at == nil ? userNavigated || !opening : !asFound
        let choice = PlaceLogic.remote(remote, local: mine, known: base, unsure: unsure, moved: moved,
                                       shownFor: asFound ? nil : shownAt.map { Date().timeIntervalSince($0) }, near: near)
        if choice == .ignore {
            if PlaceLogic.date(remote.updatedAt) ?? .distantPast >= PlaceLogic.date(base.updatedAt) ?? .distantPast { known = remote }
            settle(sending: true)
            return
        }
        // Until it is answered, the shelf shows the later place.
        if let total = completed(remote).totalProgression { app.notePublicationProgress(book.id, total: total, atEnd: total >= 0.99) }
        // Closed while this was on its way. A later place elsewhere waits for the next opening, or
        // for this one if the book was only covered.
        if closed { remoteCheck = .failed; return }
        if visit != nil, visit?.home == nil || PlaceLogic.same(mine, base, near: near) {
            // Looking something up, with nothing read here since: the other device's place is the
            // one to go back to.
            visit?.home = remote
            // What was seen so far was measured against the old place.
            visit?.jumped()
            visitPage = ""
            withAnimation(.snappy) { canReturn = true }
            known = remote
            settle(sending: false)
            return
        }
        func through(_ place: PublicationLocator) -> Double? { textFraction(resource: place.resourceId, progression: place.progression ?? 0) }
        if choice == .adopt, visit == nil, PlaceLogic.mayAdopt(remote: through(remote), local: through(mine)) {
            trace += " adopted=\(remote.resourceId)@\(remote.progression ?? -1)"
            known = remote
            settle(sending: false)
            take(remote)
            go(to: remote.resourceId, fragment: remote.fragment, progression: remote.progression ?? 0, quote: remote.highlight)
            if asFound {
                keepWayBack(mine, fromDevice: true)
                say("Moved on to where your other device is")
            }
        } else {
            trace += " offered=\(remote.resourceId)@\(remote.progression ?? -1)"
            remoteCheck = .offered
            withAnimation(.snappy) { otherDevice = remote }
            save()
        }
    }

    /// The server's place is no obstacle any more: this device's may be sent.
    private func settle(sending: Bool) {
        if sending, closed, let locator, !isStored(locator) {
            // A later opening, or a look-up, has the say now.
            remoteCheck = .failed
            return
        }
        remoteCheck = .settled
        turnsSinceOffer = 0
        if otherDevice != nil { withAnimation(.snappy) { otherDevice = nil } }
        if sending { save() }
    }

    /// A place saved against an older revision of the book, moved onto this one by the
    /// section's file name; the fraction through it is kept. A section that is gone is found by
    /// how far through the book the place was.
    private func rebase(_ old: PublicationLocator) -> PublicationLocator? {
        if let item = items.first(where: { $0.resource.href == old.href && old.href != nil }) ?? items.first(where: { $0.resource.id == old.resourceId }) {
            // The old total was measured against other text.
            let total = windowed ? textFraction(resource: item.resource.id, progression: old.progression ?? 0) : nil
            return PublicationLocator(revisionId: revision, resourceId: item.resource.id, href: item.resource.href, progression: old.progression,
                                      totalProgression: total, highlight: old.highlight, updatedAt: old.updatedAt)
        }
        guard let total = old.totalProgression,
              let found = PlaceLogic.section(at: total, lengths: textLengths ?? items.map { _ in 1 }) else { return nil }
        return PublicationLocator(revisionId: revision, resourceId: items[found.index].resource.id, href: items[found.index].resource.href,
                                  progression: found.progression, totalProgression: windowed ? total : nil, updatedAt: old.updatedAt)
    }

    var windowed: Bool { !app.reader.wholeBook && items.count > 1 }
    /// Pulling down at the top of the section brings the one before it.
    var canPullBack: Bool { windowed && sectionIndex > 0 }

    /// Moves to the next or previous section when reading one section at a time.
    func boundary(_ direction: Int) {
        // Past the last page of the last section: the book is over.
        if direction > 0, !switching, !windowed || sectionIndex == items.count - 1 {
            save()
            ai?.offerEnd(place: placeKey)
            return
        }
        guard windowed, !switching else { return }
        let target = sectionIndex + direction
        guard items.indices.contains(target) else { return }
        switching = true
        // Also by the button under a section too short to be scrolled.
        visit?.turned()
        readingOn = true
        trailingSave?.cancel()
        save()
        chapterReport = nil
        chapterPlace = nil
        stopAhead = nil
        sectionIndex = target
        locator = PublicationLocator(revisionId: revision, resourceId: items[target].resource.id, progression: direction > 0 ? 0 : 1)
        if let lastPalette { render(palette: lastPalette) }
    }

    // MARK: Turning across a section's edge

    @ObservationIgnored private var edges = EdgePictures<UIImage>()
    @ObservationIgnored private var edgeRound = 0
    fileprivate func dropEdges() { edges.clear(); edgeRound += 1 }
    /// What the next page to load is covered with until it is ready; asked for once.
    @ObservationIgnored private var arriving: UIImage?
    func takeArriving() -> UIImage? {
        defer { arriving = nil }
        return arriving
    }

    /// Longer sections take too much memory and time to lay out a second time for a picture.
    private static let longestPictured = 300_000

    /// The section over that edge; nil at the ends of the book.
    private func over(_ direction: Int) -> Int? {
        guard windowed, !switching, items.indices.contains(sectionIndex + direction) else { return nil }
        return sectionIndex + direction
    }

    /// Whether there is anything over that edge.
    func hasSection(_ direction: Int) -> Bool { over(direction) != nil }

    func edgeStamp(size: CGSize, insets: UIEdgeInsets, dark: Bool) -> EdgeStamp {
        EdgeStamp(revision: revision, settings: app.reader, dark: dark,
                  frame: [size.width, size.height, insets.top, insets.bottom, insets.left, insets.right].map { Double($0) })
    }

    func edgePicture(_ direction: Int, stamp: EdgeStamp) -> UIImage? {
        over(direction).flatMap { edges.image(of: $0, direction: direction, stamp: stamp) }
    }

    /// A section to picture ahead of a turn: only from the page before an edge, or on it.
    struct EdgeWork {
        var direction: Int
        var section: Int
        var resource: String
        /// What was painted or thrown away while the picture was being taken makes it worthless.
        var round: Int
    }
    /// Asked at every report of the page's place, so it only looks; the page is written later.
    func edgeWork(stamp: EdgeStamp, not failed: Set<Int> = []) -> EdgeWork? {
        guard let page, let pageCount else { return nil }
        for direction in [1, -1] where !failed.contains(direction) && (direction > 0 ? page >= pageCount - 1 : page == 1) {
            guard let section = over(direction), edges.image(of: section, direction: direction, stamp: stamp) == nil,
                  (items[section].resource.textLength ?? 0) <= Self.longestPictured else { continue }
            return EdgeWork(direction: direction, section: section, resource: items[section].resource.id, round: edgeRound)
        }
        return nil
    }

    func edgeDocument(_ work: EdgeWork) -> (html: String, highlights: String, notes: String)? {
        guard let lastPalette, items.indices.contains(work.section) else { return nil }
        return (document(section: work.section, palette: lastPalette), highlightList, noteList([items[work.section]]))
    }

    func keepEdge(_ image: UIImage, for work: EdgeWork, stamp: EdgeStamp) {
        guard over(work.direction) == work.section, work.round == edgeRound else { return }
        edges.keep(image, of: work.section, direction: work.direction, stamp: stamp)
    }

    /// The picture has slid in: now the section behind it loads, under the same picture. The page
    /// left is the picture for turning back.
    func cross(_ direction: Int, showing image: UIImage?, leaving: UIImage?, stamp: EdgeStamp) {
        let left = sectionIndex
        arriving = image
        boundary(direction)
        guard sectionIndex != left else { arriving = nil; return }
        if image != nil { trace += " slid=\(left)>\(sectionIndex)" }
        edges.clear()
        if let leaving { edges.keep(leaving, of: left, direction: -direction, stamp: stamp) }
    }

    // MARK: Readouts

    private var textLengths: [Int]? {
        let lengths = items.map { $0.resource.textLength ?? 0 }
        return lengths.reduce(0, +) > 0 ? lengths : nil
    }

    /// Fraction through the whole book. In section mode the page only knows its own section.
    func bookFraction(resource: String, progression: Double, pageTotal: Double) -> Double {
        guard windowed else { return pageTotal }
        return textFraction(resource: resource, progression: progression) ?? pageTotal
    }

    /// From the end of what was only looked at, as turning the page there (see PlaceVisit).
    private func isReadOnInto(_ chapter: Int, _ resource: String) -> Bool {
        guard let visit else { return true }
        if let storyEnd, chapter > storyEnd { return false }
        guard let start = textFraction(resource: resource, progression: 0) else { return false }
        return visit.isPast(start, home: visit.home.flatMap { total(of: $0) })
    }

    /// How far through the book a place is, also one saved without that.
    private func total(of place: PublicationLocator) -> Double? {
        place.totalProgression ?? textFraction(resource: place.resourceId, progression: place.progression ?? 0)
    }

    /// The same from the lengths of the sections' text alone. Nil for a section the book doesn't have.
    private func textFraction(resource: String, progression: Double) -> Double? {
        guard let i = items.firstIndex(where: { $0.resource.id == resource }) else { return nil }
        if let lengths = textLengths {
            let before = lengths[..<i].reduce(0, +)
            return min(1, (Double(before) + progression * Double(lengths[i])) / Double(max(lengths.reduce(0, +), 1)))
        }
        return (Double(i) + progression) / Double(max(items.count, 1))
    }

    static let charsPerMinute = 1400.0

    static func minutes(_ m: Double) -> String {
        guard m.isFinite, m >= 1 else { return "less than a minute" }
        let whole = Int(m.rounded())
        if whole < 60 { return "\(whole) min" }
        return whole % 60 == 0 ? "\(whole / 60) hr" : "\(whole / 60) hr \(whole % 60) min"
    }

    var availableReadouts: [ReaderSettings.Readout] {
        var list: [ReaderSettings.Readout] = []
        if page != nil { list.append(.page) }
        list.append(.percent)
        if textLengths != nil { list += [.chapterTime, .bookTime] }
        return list
    }

    /// Nothing else is said at the foot of the page.
    private var footIsFree: Bool {
        isShown && !visiting && wayBack == nil && otherDevice == nil && notice == nil
            && ai?.card == nil && ai?.seriesOffer == nil && ai?.endOffer != true
            && ask?.unseen == nil && ask?.unseenExplanation == nil && talk?.unseen == nil
    }

    /// The chapter's place in time, before the pages left.
    var footOpening: String? { footIsFree ? openingLine : nil }

    /// Small at the foot of the page while the controls are away; nil where something else is said there.
    var footText: String? {
        guard footIsFree, app.reader.mode == .paged, app.reader.showProgress, page != nil else { return nil }
        return pagesLeft.map(PlaceLogic.pagesLeft) ?? readoutText(.page)
    }

    /// The pages after this one in its chapter; nil where that can't be told.
    private var pagesLeft: Int? {
        guard chapterIndex != nil else { return nil }
        if let chapterPlace { return chapterPlace.count - chapterPlace.page }
        // The whole book laid out: counted where the chapter's end is in this section.
        guard let report = chapterReport, let currentIndex else { return nil }
        var end = report
        end.last = true
        return chapters.ends(section: currentIndex, report: end) ? report.to - report.page - 1 : nil
    }

    /// Where a scene ends before the chapter does. Not on a page only looked at, nor before the page is
    /// in its place. Scrolled text has no margin to say it in: there it is with the controls only.
    var stopText: String? {
        guard isShown, !visiting, app.ai.on(.stops) else { return nil }
        // Without the chapter's end, the end of what is laid out of it: that is no further.
        let left = pagesLeft ?? chapterReport.map { $0.to - $0.page - 1 }
        return StopLogic.line(stopAhead, pagesLeft: left, scrolling: app.reader.mode == .scroll)
    }
    var footStop: String? { footIsFree && app.reader.mode == .paged ? stopText : nil }

    func readoutText(_ readout: ReaderSettings.Readout) -> String {
        let shown = availableReadouts.contains(readout) ? readout : (availableReadouts.first ?? .percent)
        switch shown {
        case .page:
            // Until the page is in its place the numbers are the last section's, or not final.
            guard isShown else { return "Page …" }
            if windowed, let chapterPlace {
                return PlaceLogic.pageReadout(page: chapterPlace.page, count: chapterPlace.count, chapter: chapterIndex != nil)
            }
            return PlaceLogic.pageReadout(page: page ?? 1, count: pageCount ?? 1, chapter: false)
        case .percent:
            return "\(Int((progress * 100).rounded()))%"
        case .chapterTime, .bookTime:
            guard let lengths = textLengths, let resource = currentResource,
                  let i = items.firstIndex(where: { $0.resource.id == resource }) else { return "\(Int(progress * 100))%" }
            let within = locator?.progression ?? 0
            if shown == .bookTime {
                let left = (1 - progress) * Double(totalTextLength ?? lengths.reduce(0, +))
                return Self.minutes(left / Self.charsPerMinute) + " left in book"
            }
            let left: Double
            if let report = chapterReport, report.to < report.count {
                // The next chapter starts further down in the same file.
                left = Double(report.to - report.page) / Double(max(report.count, 1)) * Double(lengths[i])
            } else {
                let end = chapters.marks.first { $0.section > i }?.section ?? items.count
                left = (1 - within) * Double(lengths[i]) + Double(lengths[min(i + 1, end)..<end].reduce(0, +))
            }
            return Self.minutes(left / Self.charsPerMinute) + " left in chapter"
        }
    }

    private func use(_ package: BookPackage) {
        items = package.content.items ?? []
        totalTextLength = package.content.totalTextLength
        revision = package.revisionId
        styles = package.styles
        navigation = package.navigation
    }

    /// A theme change: swap the page's colours in place, without reloading or moving.
    func recolour(palette: ReaderPalette) {
        lastPalette = palette
        guard let css = try? String(data: JSONEncoder().encode(BookHTML.colours(palette)), encoding: .utf8) else { return render(palette: palette) }
        run("document.getElementById('nv-colours').textContent = \(css);")
    }

    /// Another size, font or margin: set anew on the open page, which stays in sight.
    func restyle() { run("restyle(\(BookHTML.js(BookHTML.textStyle(app.reader, tablet: app.isPad))))") }

    /// The page's process has died: the document again, as things are set now.
    func renderAgain() { if let lastPalette { render(palette: lastPalette) } }

    func render(palette: ReaderPalette) {
        lastPalette = palette
        isShown = false
        documentToken += 1
        // The section follows the place, not the other way round: with the whole book in one document
        // nothing moves sectionIndex, and switching to one section at a time would open the old one.
        if windowed, let resource = locator?.resourceId, let i = items.firstIndex(where: { $0.resource.id == resource }) { sectionIndex = i }
        let made = document(section: sectionIndex, palette: palette, token: documentToken)
        html = made
        // One web view shows section after section. How pages turn is built into it, so another way
        // of turning is another view; so is every section with Curl, whose pictures are of one section.
        let s = app.reader
        let curl = s.mode == .paged && s.turn == .curl
        viewID = [s.mode.rawValue, s.turn.rawValue, "\(s.swipe)", "\(s.rightToLeft)", curl ? "\(made.hashValue)" : ""].joined(separator: "|")
    }
    /// The web view the document belongs in; the same one while this stays the same.
    private(set) var viewID = ""
    /// Identifies each rendered HTML document so a late message from an earlier one is ignored.
    private(set) var documentToken = 0
    /// The single section expected in windowed mode; nil when the whole book is in one document.
    var expectedResource: String? { windowed && items.indices.contains(sectionIndex) ? items[sectionIndex].resource.id : nil }

    private func document(section: Int, palette: ReaderPalette, token: Int = 0) -> String {
        let shown = windowed && items.indices.contains(section) ? [items[section]] : items
        return BookHTML.document(items: shown, revision: revision, settings: app.reader, palette: palette, publisherCSS: styles, language: book.language,
                                 previous: windowed && section > 0 ? "Go Back" : nil,
                                 next: windowed && section < items.count - 1 ? boundaryTitle(section + 1, otherwise: "Read On") : nil,
                                 chapters: chapters.marks, token: token, tablet: app.isPad)
    }

    func report(resource: String, progression: Double, total: Double, page: Int?, count: Int?, quote: String? = nil, screen: Double = 0,
                chapter: ChapterReport? = nil, stop: StopAhead? = nil) {
        // The place was saved as the book closed: of what comes later only the page of a turn that was under way.
        guard turns.counts() else { return }
        // One section is loaded at a time: a report about another one is from the page being
        // replaced (it can still fire while the next section loads) and would show its page number.
        if windowed, items.indices.contains(sectionIndex), resource != items[sectionIndex].resource.id { return }
        let total = bookFraction(resource: resource, progression: progression, pageTotal: total)
        // Each write re-renders the views reading it, so only changes are written.
        if abs(progress - total) >= 0.001 { progress = total }
        if !closed, self.page != page || abs((locator?.progression ?? 0) - progression) > 0.0001 { ScreenAwake.touched(on: app.reader.keepAwake) }
        if self.page != page { self.page = page }
        if pageCount != count { pageCount = count }
        note(chapter, in: resource)
        if stopAhead != stop { stopAhead = stop }
        let href = items.first { $0.resource.id == resource }?.resource.href
        locator = PublicationLocator(revisionId: revision, resourceId: resource, href: href, progression: progression, totalProgression: total,
                                     highlight: quote?.isEmpty == false ? quote : nil)
        noticeStoryEnd()
        if visit != nil {
            let samePage = page != nil && pageKey(resource, page, count) == visitPage
            var here = total, home = visit?.home?.totalProgression
            if home == nil, let place = visit?.home {
                // Without a total for home, both are placed by the sections' lengths.
                home = textFraction(resource: place.resourceId, progression: place.progression ?? 0)
                here = textFraction(resource: resource, progression: progression) ?? total
            }
            var height = screen
            if windowed, let top = textFraction(resource: resource, progression: 0), let end = textFraction(resource: resource, progression: 1) {
                height *= end - top
            }
            var into = false
            if let now = items.firstIndex(where: { $0.resource.id == resource }) {
                into = visit?.crossed(into: now, total: here, home: home) ?? false
            }
            if visit?.reached(here, home: home, samePage: samePage, screen: height) != true {
                // What the publisher put after the story isn't read on into.
                let after = chapterIndex.flatMap { now in storyEnd.map { now > $0 } } ?? false
                guard visit?.readOn == true || into, !after else { return }
                noteSkip(from: home, to: visit?.landed)
                keepWayBack(visit?.home)
                let skipped = PlaceLogic.skips(from: home ?? 0, to: visit?.landed ?? 0)
                say(skipped ? "Your place is here now. What comes before it counts as read." : "Your place is here now")
            }
            endVisit()
        }
        // At most one save every few seconds while pages turn, and always one for the
        // last turn: a run of turns followed by leaving the app used to lose the last pages.
        trailingSave?.cancel()
        // Turned to as the book closed: there is no later.
        if closed {
            save()
            app.readerClosed += 1
            return
        }
        guard Date().timeIntervalSince(lastSaved) > 4 else {
            trailingSave = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if !Task.isCancelled { self?.save() }
            }
            return
        }
        save()
    }
    @ObservationIgnored private var trailingSave: Task<Void, Never>?

    private func note(_ chapter: ChapterReport?, in resource: String) {
        if chapterReport != chapter { chapterReport = chapter }
        var place: ChapterPlace?
        if windowed, page != nil, let chapter, let i = items.firstIndex(where: { $0.resource.id == resource }) {
            chapterPages.note(section: i, chapter)
            let found = chapterPages.place(section: i, chapter, in: chapters, lengths: textLengths)
            place = ChapterPlace(page: found.page, count: found.count)
        }
        if chapterPlace != place { chapterPlace = place }
    }

    /// Keeps the page on screen as the reader's place, here and on the server. Not while they are
    /// only looking something up, and not over another device's later place (see RemoteCheck).
    func save() {
        guard visit == nil, let locator, locator != lastSent else { return }
        if remoteCheck != .settled, untouched { return }
        // The screen can stay on for hours while the book is read elsewhere.
        if remoteCheck == .settled, known != nil, Date().timeIntervalSince(heardAt) > 300 { remoteCheck = .failed }
        keepAndSend(locator)
    }

    /// The page on screen is the book's end, and this is that page (not one being gone back to).
    private func isAtEnd(_ place: PublicationLocator) -> Bool { visit == nil && isOver && !skipped && place.resourceId == currentResource }

    private func keepAndSend(_ place: PublicationLocator) {
        lastSaved = Date()
        keep(place)
        // Opened with no connection, nothing is tried from here at all: it is sent from the shelf later.
        if remoteCheck == .failed { app.placeWaits(book.id); recheck() }
        guard remoteCheck == .settled else { return }
        lastSent = place
        // Sent again, a place the server holds would count as read later than it was.
        if sending == nil, let held, PlaceLogic.same(held, place, near: 0.0005) { return askTold() }
        var sent = completed(place)
        sent.totalProgression = sent.totalProgression.map { PlaceLogic.sent($0, atEnd: isAtEnd(place)) }
        send(sent)
    }

    /// The save on its way. One at a time: two together can arrive in either order, and the
    /// earlier page would stand.
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var waiting: PublicationLocator?

    private func send(_ place: PublicationLocator) {
        guard sending == nil else { waiting = place; return }
        let api = app.api, id = book.id
        // Holds on to the model: the last page is often sent as the book closes.
        sending = Task {
            var next: PublicationLocator? = place
            while let now = next {
                next = nil
                unsure = Array((unsure + [now]).suffix(3))
                if isStored(now) { writeNote() }
                let asked = Date()
                do {
                    let saved = try await api.savePublicationProgress(id, now)
                    heardAt = asked
                    // The ones before it were sent before it, so none of them stands any more.
                    unsure = []
                    known = now
                    known?.updatedAt = saved?.updatedAt ?? ISO8601DateFormatter().string(from: Date())
                    held = known
                    if !closed || isStored(now) { writeNote() }
                    if isStored(now) { app.placeSettled(id) }
                    if !closed { askNotes(); askTold(saved: true); askOpening(now) }
                } catch {
                    // Another device may have read on by the time it gets through, so the server is
                    // asked first.
                    lastSent = nil
                    held = nil
                    // Sent from the shelf once the server can be reached, if it still holds what this device knew.
                    if isStored(now) { app.placeWaits(id) }
                    if remoteCheck == .settled { remoteCheck = .failed }
                    if waiting != nil { recheck() }
                    waiting = nil
                }
                if let later = waiting {
                    waiting = nil
                    if remoteCheck == .settled, !closed || isStored(later) { next = later } else { lastSent = nil }
                }
            }
            sending = nil
        }
    }

    /// Saves a place on this device, with what is known of the server's: a later one there is
    /// asked about when the book is next opened, never taken over what was read here.
    private func keep(_ locator: PublicationLocator) {
        var stored = completed(locator)
        if remoteCheck != .offered, let total = stored.totalProgression { app.notePublicationProgress(book.id, total: total, atEnd: isAtEnd(locator)) }
        stored.updatedAt = ISO8601DateFormatter().string(from: Date())
        if let total = stored.totalProgression { keepOffline(total) }
        app.store.write(stored, key: "book-position:\(book.id)")
        // Which of the chapters in its section, for the contents on the book's page.
        if visit == nil, let chapterEntry, currentResource == locator.resourceId { app.store.write(chapterEntry, key: "book-chapter:\(book.id)") }
        writeNote()
    }

    private func writeNote() {
        app.store.write(PlaceNote(known: known, unsure: unsure), key: "book-place-note:\(book.id)")
    }

    /// A place jumped to has no file name or total until the page reports itself. Without them it
    /// can't be found again in a new version of the book.
    private func completed(_ place: PublicationLocator) -> PublicationLocator {
        var place = place
        place.updatedAt = nil
        if place.href == nil { place.href = items.first { $0.resource.id == place.resourceId }?.resource.href }
        if place.totalProgression == nil { place.totalProgression = textFraction(resource: place.resourceId, progression: place.progression ?? 0) }
        return place
    }

    /// Asked at every saved page, so also when the Wi-Fi comes back or the book has a new version.
    private func keepOffline(_ total: Double) {
        guard BookOfflineState.of(book, in: app.books)
            .keepsItself(on: app.keepBooksOffline, begun: total > 0.005, finished: finished, declined: app.books.declined.contains(book.id)),
            isShown, BackgroundRefresh.onWiFi || app.isUITesting, Date().timeIntervalSince(keptAt) > 60 else { return }
        keptAt = Date()
        app.books.download(book, unasked: true)
    }
    @ObservationIgnored private var keptAt = Date.distantPast

    /// Whether this device's saved place is this one, not one from a later opening.
    private func isStored(_ place: PublicationLocator) -> Bool {
        let stored = app.store.read(PublicationLocator.self, key: "book-position:\(book.id)")
        return stored?.resourceId == place.resourceId && stored?.progression == place.progression
    }

    /// Set by the web view once it exists; scripts before that wait for the page to load.
    @ObservationIgnored var runner: ((String) -> Void)?
    /// The web view currently on screen. A replaced one can still fire a late scroll
    /// report while it is torn down, and that must not overwrite the new page's state.
    @ObservationIgnored var activeView: ObjectIdentifier?

    func run(_ script: String) {
        if let runner { runner(script) } else { command = Command(token: (command?.token ?? 0) + 1, script: script) }
    }

    func go(to resource: String, fragment: String? = nil, progression: Double = 0, quote: String? = nil) {
        readingOn = false
        if wayBack != nil { keepWayBack(nil) }
        if windowed, let i = items.firstIndex(where: { $0.resource.id == resource }), i != sectionIndex {
            // Another section: load it, and the page goes to the locator once it has loaded.
            trailingSave?.cancel()
            save()
            chapterReport = nil
            chapterPlace = nil
            stopAhead = nil
            sectionIndex = i
            locator = PublicationLocator(revisionId: revision, resourceId: resource, fragment: fragment, progression: progression, highlight: quote)
            if let lastPalette { render(palette: lastPalette) }
            return
        }
        run("goTo(\(BookHTML.js(resource)), \(BookHTML.js(fragment ?? "")), \(progression), \(BookHTML.js(quote ?? "")), \(takeFlash()))")
    }

    func paintHighlights() {
        run("paintHighlights(\(highlightList))")
    }

    private var highlightList: String {
        let here = SavedPassages.placed(app.wordbank.highlights(in: book.id), in: items.map(\.resource))
        let list = here.compactMap { (e: WordbankEntry) -> [String: String]? in
            guard let resource = e.resourceId else { return nil }
            return ["id": e.id.uuidString, "resource": resource, "text": e.quoteHighlight ?? e.word, "before": e.quoteBefore ?? "",
                    "after": e.quoteAfter ?? "", "progression": e.progression.map { "\($0)" } ?? ""]
        }
        return (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    // MARK: Margin notes

    /// The book's notes, set when the reader opens; nil where they are switched off.
    var margin: MarginNotesSession?
    /// The one open beside its mark.
    var openedNote: OpenNote?
    /// The page has marks a finger can mean.
    @ObservationIgnored private(set) var hasNotes = false

    func paintNotes() {
        guard margin != nil else { return }
        let list = noteList(windowed && items.indices.contains(sectionIndex) ? [items[sectionIndex]] : items)
        hasNotes = list != "[]"
        run("paintNotes(\(list))")
    }

    /// The marks to draw in these sections. The page leaves out what it can't find exactly once.
    private func noteList(_ shown: [PublicationReadingOrderItem]) -> String {
        guard let margin, app.ai.on(.marginNotes) else { return "[]" }
        let list = shown.flatMap { item in margin.notes(in: item.position).map { ["id": $0.id, "resource": item.resource.id, "anchor": $0.anchor] } }
        return (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    /// More have come, one was hidden, or they were switched on or off.
    func notesChanged() {
        dropEdges()
        paintNotes()
    }

    func openNote(_ id: String, mark: CGRect?, words: CGRect?) {
        guard let note = margin?.note(id) else { return }
        if panelOpen { closePanels += 1; run("unmarkSelection()"); return }
        openedNote = OpenNote(note: note, mark: mark, words: words)
    }

    /// The iPad was turned, or the text set anew, under a card that hangs from words on the page: it goes
    /// with them, and away where they are on another page now.
    func heldMoved(words: CGRect?, mark: CGRect?) {
        if let old = whoSelection?.rect, old != words {
            if words == nil { whoSelection = nil } else { whoSelection?.rect = words }
        }
        if let old = selection?.rect, old != words {
            if words == nil { selection = nil } else { selection?.rect = words }
        }
        if let old = openedNote, old.words != words || old.mark != mark {
            if let words, let mark { openedNote?.words = words; openedNote?.mark = mark } else { openedNote = nil }
        }
    }

    /// The place was saved, or the book has just opened: the server tells as far as that.
    private func askNotes() {
        guard let margin, visit == nil, app.ai.on(.marginNotes), let locator, let item = items.first(where: { $0.resource.id == locator.resourceId }) else { return }
        let position = item.position, progression = locator.progression ?? 0, length = item.resource.textLength
        Task { [weak self] in
            if await margin.reach(position: position, progression: progression, length: length) { self?.notesChanged() }
        }
    }

    // MARK: Good places to stop

    var stops: StopsSession?

    func paintStops() {
        guard let stops else { return }
        let sections = windowed && items.indices.contains(sectionIndex) ? [items[sectionIndex]] : items
        run(stops.script(for: app.ai.on(.stops) ? sections : []))
    }

    /// The server has the place in this section (`askTold`), or they were switched on.
    func askStops() {
        guard let stops, visit == nil, app.ai.on(.stops), let position = currentPosition else { return }
        Task { [weak self] in
            if await stops.reach(position: position) { self?.paintStops() }
        }
    }

    /// The page has looked for the ones that just came, and is still where it was.
    func stopsFound(_ stop: StopAhead?, in resource: String) {
        guard resource == currentResource, stopAhead != stop else { return }
        stopAhead = stop
    }

    func saveHighlight(_ s: BookSelection) {
        app.wordbank.add(WordbankEntry(kind: .passage, word: s.text, sentence: s.sentence, publicationId: book.id,
                                       publicationTitle: book.title, resourceId: s.resource, progression: s.progression,
                                       quoteBefore: s.before, quoteHighlight: s.text, quoteAfter: s.after, createdAt: Date(),
                                       href: href(of: s.resource)))
        // Pictures taken before don't have it.
        dropEdges()
        paintHighlights()
    }

    func saveWord(_ result: LookupResult, from s: BookSelection) {
        app.wordbank.add(WordbankEntry(kind: .word, word: s.text.trimmingCharacters(in: .whitespacesAndNewlines), lemma: result.matched,
                                       sentence: s.sentence, publicationId: book.id, publicationTitle: book.title,
                                       resourceId: s.resource, progression: s.progression, quoteBefore: s.before,
                                       quoteHighlight: s.text, quoteAfter: s.after, createdAt: Date(),
                                       href: href(of: s.resource)))
    }

    private func href(of resource: String) -> String? { items.first { $0.resource.id == resource }?.resource.href }

    func removeHighlight(_ entry: WordbankEntry) {
        app.wordbank.delete(entry.id)
        dropEdges()
        run("unpaint(\(BookHTML.js(entry.id.uuidString)))")
    }
}

extension BookReaderModel: ShowsHighlights {
    func highlightsChanged(gone: [UUID]) {
        dropEdges()
        for id in gone { run("unpaint(\(BookHTML.js(id.uuidString)))") }
        paintHighlights()
    }
}

// MARK: HTML

enum BookHTML {
    static func escapeAttr(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
    }

    /// A JSON string literal, safe to splice into a script.
    static func js(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
            .replacingOccurrences(of: "</", with: "<\\/")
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

    /// The least room for the status bar.
    /// On iPad the top inset goes with the status bar, and that goes with the reader's controls:
    /// at least its height, always, or the text would move and its pages change with them.
    private static func topInset(_ tablet: Bool) -> Int { tablet ? 32 : 20 }

    /// What the reader sets about the text, in a style element of its own: another size, font or
    /// margin is swapped in on the open page, which keeps its place by its words.
    static func textStyle(_ settings: ReaderSettings, tablet: Bool) -> String {
        let family: String = {
            switch settings.font {
            case .literata: return "Literata, Georgia, serif"
            case .atkinson: return "'Atkinson Hyperlegible', -apple-system, sans-serif"
            case .newYork: return "ui-serif, Georgia, serif"
            case .system: return "-apple-system, system-ui, sans-serif"
            }
        }()
        let m = Int(settings.margin)
        let least = topInset(tablet)
        // --w is the text column: a fraction of the screen per orientation, minus margins,
        // and never wider than the readable width (an iPad line would otherwise run past 110 characters).
        let readable = Int(settings.readableWidth)
        let upright = settings.lineLength == nil ? settings.widthPortrait : 1, flat = settings.lineLength == nil ? settings.widthLandscape : 1
        let widths = """
        :root { --w: min(calc(\(Int(upright * 100))vw - \(2 * m)px), \(readable)px); }
        @media (orientation: landscape) { :root { --w: min(calc(\(Int(flat * 100))vw - \(2 * m)px), \(readable)px); } }
        """
        // Columns step exactly one screen: column + gap = 100vw. A spread puts two columns on a screen.
        let spread = settings.mode == .paged && settings.twoPages ? """
        @media (orientation: landscape) and (min-width: 900px) {
          body { padding: calc(max(env(safe-area-inset-top), \(least)px) + 56px) \(m)px calc(env(safe-area-inset-bottom) + 28px) !important; column-width: calc((100vw - \(4 * m)px) / 2) !important; column-gap: \(2 * m)px !important; }
        }
        """ : ""
        return """
        body { font-family: \(family) !important; font-size: \(Int(settings.fontSize))px !important;
               line-height: \(settings.lineSpacing) !important; text-align: \(settings.justify ? "justify" : "start");
               letter-spacing: \(settings.letterSpacing)px; }
        p { margin: 0 0 \(settings.paragraphSpacing)em; }
        \(widths)
        \(spread)
        """
    }

    static func document(items: [PublicationReadingOrderItem], revision: String, settings: ReaderSettings, palette: ReaderPalette,
                         publisherCSS: String, language: String? = nil, previous: String? = nil, next: String? = nil, chapters: [BookChapters.Mark] = [], token: Int = 0,
                         tablet: Bool = false) -> String {
        let paged = settings.mode == .paged
        let least = topInset(tablet)
        let sections = items.map { item in
            "<section class=\"nv-section\" data-resource=\"\(escapeAttr(item.resource.id))\">\(item.resource.contentHtml ?? "")</section>"
        }.joined(separator: "\n")
        // Publisher CSS is kept but placed under ours for colour and size, so themes still apply.
        let safePublisher = publisherCSS.replacingOccurrences(of: "</style", with: "")
        let layout = paged ? """
        html { height: 100%; overflow: hidden; }
        body { will-change: transform; }
        body { margin: 0; height: 100vh; box-sizing: border-box;
               padding: calc(max(env(safe-area-inset-top), \(least)px) + 56px) calc((100vw - var(--w)) / 2) calc(env(safe-area-inset-bottom) + 36px);
               column-width: var(--w); column-gap: calc(100vw - var(--w)); column-fill: auto; }
        .nv-section + .nv-section { break-before: column; }
        img, svg { max-height: calc(100vh - 140px) !important; object-fit: contain; }
        """ : """
        body { margin: 0 auto; width: var(--w); padding: calc(max(env(safe-area-inset-top), \(least)px) + 64px) 0 calc(env(safe-area-inset-bottom) + 96px); }
        .nv-section + .nv-section { border-top: 1px solid; margin-top: 2em; padding-top: 2em; }
        .nv-nav { display: block; width: 100%; margin: 2.5em 0; padding: 0.9em; border-radius: 12px; border: 1px solid;
                  font: inherit; font-size: 0.85em; color: inherit; background: transparent; }
        """
        let nav = paged ? ("", "") : (
            previous.map { "<button class=\"nv-nav\" onclick=\"post({type:'boundary',dir:-1})\">\(escapeAttr($0))</button>" } ?? "",
            next.map { "<button class=\"nv-nav\" onclick=\"post({type:'boundary',dir:1})\">\(escapeAttr($0))</button>" } ?? "")
        let shown = Set(items.map(\.resource.id))
        let marks = chapters.enumerated().filter { shown.contains($0.element.resource) }
            .map { "{i:\($0.offset),r:\(js($0.element.resource)),f:\(js($0.element.fragment ?? ""))}" }.joined(separator: ",")
        let lang = HTMLLanguage.tag(language)
        let langAttr = lang.map { " lang=\"\(escapeAttr($0))\"" } ?? ""
        let hyphens = lang != nil ? "hyphens: auto; -webkit-hyphens: auto;" : "hyphens: none; -webkit-hyphens: none;"
        return """
        <!DOCTYPE html><html\(langAttr) class="\(paged ? "paged" : "scroll")"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover">
        <style>\(safePublisher)</style>
        <style>
        \(fontFaces)
        :root { --inset-top: env(safe-area-inset-top, 0px); --inset-bottom: env(safe-area-inset-bottom, 0px); }
        html { -webkit-text-size-adjust: 100%; }
        body { \(hyphens) }
        body * { color: inherit !important; background-color: transparent !important; }
        \(layout)
        img, svg { max-width: 100% !important; height: auto !important; -webkit-touch-callout: none; -webkit-user-select: none; user-select: none; }
        a { color: inherit !important; text-decoration: none; -webkit-tap-highlight-color: transparent; }
        </style>
        <style id="nv-text">\(textStyle(settings, tablet: tablet))</style>
        <style id="nv-colours">\(colours(palette))</style>
        <style>
        mark.nv-hl { background-color: \(hex(UIColor(named: "AccentColor") ?? .systemPurple))55 !important; border-radius: 2px; }
        #nv-notes { position: absolute; left: 0; top: 0; width: 0; height: 0; }
        .nv-note { position: absolute; margin: 0; padding: 0; border: 0; height: 44px; background: none; -webkit-appearance: none; -webkit-tap-highlight-color: transparent;
                   -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; }
        .nv-note::after { content: ''; position: absolute; top: 18.5px; left: var(--dot); width: 7px; height: 7px; border-radius: 50%;
                          background-color: \(hex(UIColor(named: "AccentColor") ?? .systemPurple))99; }
        ::highlight(nv-cited), ::highlight(nv-held) { background-color: \(hex(UIColor(named: "AccentColor") ?? .systemPurple))40; }
        </style></head><body>
        \(nav.0)
        \(sections)
        \(nav.1)
        <script>
        const marks = [\(marks)];
        \(script(paged: paged, token: token))
        \(dragScript(enabled: paged && settings.swipe && settings.turn == .none && !settings.rightToLeft))
        </script>
        </body></html>
        """
    }

    // Everything the native side calls lives here. A position is a resource id plus a
    // fraction through it, which survives font and layout changes.
    /// Page turning that follows the finger, as the chapter reader's pager does: the
    /// pages are one strip of columns, so dragging the strip shows the next page beside
    /// this one, and letting go settles on whichever page is nearer or flicked toward.
    private static func dragScript(enabled: Bool) -> String {
        guard enabled else { return "" }
        return """
        (function () {
          let sx = 0, sy = 0, t0 = 0, decided = false, dragging = false, base = 0, lastX = 0, lastT = 0, v = 0;
          const hasSelection = () => { const s = window.getSelection(); return s && !s.isCollapsed; };
          document.addEventListener('touchstart', e => {
            if (e.touches.length !== 1) {
              // A second finger cancels a drag in progress: settle back on this page, as a cancelled drag does.
              if (dragging) {
                dragging = false;
                document.body.style.transition = 'transform 0.25s cubic-bezier(0.2, 0.9, 0.3, 1)';
                setTimeout(() => { document.body.style.transition = ''; }, 300);
                scrollToPage(page, true);
              }
              decided = true; return;
            }
            sx = lastX = e.touches[0].clientX; sy = e.touches[0].clientY; t0 = lastT = performance.now();
            decided = false; dragging = false; v = 0;
          }, { passive: true });
          document.addEventListener('touchmove', e => {
            const x = e.touches[0].clientX, dx = x - sx, dy = e.touches[0].clientY - sy;
            if (!decided) {
              if (Math.abs(dx) < 8 && Math.abs(dy) < 8) return;
              decided = true;
              dragging = Math.abs(dx) > Math.abs(dy) && !hasSelection();
              if (dragging) { document.body.style.transition = 'none'; base = -page * W(); post({ type: 'dragTurn' }); }
            }
            if (!dragging) return;
            e.preventDefault();
            const now = performance.now();
            if (now > lastT) { v = (x - lastX) / (now - lastT); lastX = x; lastT = now; }
            // Past the first or last page of the section the strip gives, as a scroll view does.
            const atStart = page === 0 && dx > 0, atEnd = page === pageCount() - 1 && dx < 0;
            const shift = atStart || atEnd ? dx / 3 : dx;
            document.body.style.transform = 'translateX(' + (base + shift) + 'px)';
          }, { passive: false });
          const end = e => {
            // Taken over by the system: not the reader's turn, however far it had come.
            const cancelled = e.type === 'touchcancel';
            if (!dragging) return;
            dragging = false;
            const dx = (e.changedTouches[0] ? e.changedTouches[0].clientX : lastX) - sx;
            let dir = 0;
            if (cancelled) dir = 0;
            else if (dx < -W() / 2 || (v < -0.3 && dx < 0)) dir = 1;
            else if (dx > W() / 2 || (v > 0.3 && dx > 0)) dir = -1;
            // The settle always animates, as the chapter pager's does, Instant included.
            document.body.style.transition = 'transform 0.25s cubic-bezier(0.2, 0.9, 0.3, 1)';
            setTimeout(() => { document.body.style.transition = ''; }, 300);
            const p = page + dir;
            if (dir !== 0) post({ type: 'turned' });
            if (dir !== 0 && (p < 0 || p >= pageCount())) { scrollToPage(page, true); post({ type: 'boundary', dir }); return; }
            scrollToPage(p, true);
          };
          document.addEventListener('touchend', end);
          document.addEventListener('touchcancel', end);
        })();
        """
    }

    /// The theme's colours, in their own style element so a theme change swaps just these.
    static func colours(_ palette: ReaderPalette) -> String {
        "body { background: \(hex(palette.background)) !important; color: \(hex(palette.text)) !important; } "
            + ".nv-section + .nv-section, .nv-nav { border-color: \(hex(palette.element)) !important; }"
    }

    /// Finds the copy of selected words that was selected. Pure, so it is tested on its own.
    /// The selection says a paragraph's end as line breaks and the page may not, so white space
    /// doesn't count. Of several copies the one with the same words before it is right, then after
    /// it, then the nearest to where it was: `progression` is the top of its page, `screen` a page's length.
    static let copyScript = """
        function copyOf(text, words, before, after, progression, screen) {
          const skip = /[\\s\\u00ad\\u200b]/, bare = t => Array.from({ length: (t || '').length }, (_, i) => t[i]).filter(c => !skip.test(c)).join('');
          const at = []; let all = '';
          for (let i = 0; i < text.length; i++) if (!skip.test(text[i])) { at.push(i); all += text[i]; }
          const w = bare(words), b = bare(before), a = bare(after);
          if (!w) return null;
          let best = null;
          for (let i = all.indexOf(w); i >= 0; i = all.indexOf(w, i + 1)) {
            let left = 0; while (left < b.length && left < i && b[b.length - 1 - left] === all[i - 1 - left]) left++;
            let right = 0; while (right < a.length && a[right] === all[i + w.length + right]) right++;
            const f = i / all.length, far = isFinite(progression) ? Math.max(progression - f, f - progression - screen, 0) : 0;
            if (!best || left > best.left || (left === best.left && (right > best.right || (right === best.right && far < best.far))))
              best = { left, right, far, from: at[i], to: at[i + w.length - 1] + 1 };
          }
          return best;
        }
    """

    private static func script(paged: Bool, token: Int) -> String {
        """
        const paged = \(paged);
        const docToken = \(token);
        const W = () => window.innerWidth;
        function sections() { return Array.from(document.querySelectorAll('.nv-section')); }
        function firstResource() { const s = sections()[0]; return s ? s.dataset.resource : ''; }
        // Paged mode never scrolls: the body is shifted by whole screens, so the page on
        // screen is exactly `page`, and positions are document x = rect.left + page * W.
        let page = 0;
        let placed = false;
        function translate() {
          const t = getComputedStyle(document.body).transform;
          return t && t !== 'none' ? new DOMMatrixReadOnly(t).m41 : 0;
        }
        // Exact even mid-animation: the live translate is read back, not assumed.
        function docX(rect) { return rect.left - (paged ? translate() : -window.scrollX); }
        function pageCount() {
          const secs = sections(); if (!secs.length) return 1;
          const right = docX(secs[secs.length - 1].getBoundingClientRect()) + secs[secs.length - 1].getBoundingClientRect().width;
          return Math.max(1, Math.ceil((right - 2) / W()));
        }
        function sectionStartPage(s) { return Math.floor((docX(s.getBoundingClientRect()) + 1) / W()); }
        function sectionEndPage(secs, i) { return i + 1 < secs.length ? sectionStartPage(secs[i + 1]) : pageCount(); }
        // The screen's insets as the page knows them. They reach it on their own, after the document
        // does, and until then its columns are taller and its pages fewer.
        function insets() {
          const root = getComputedStyle(document.documentElement);
          return ['--inset-top', '--inset-bottom'].map(n => parseFloat(root.getPropertyValue(n)) || 0);
        }
        function post(m) { window.webkit.messageHandlers.reader.postMessage(m); }
        // The words at the top of the reading area: switching between paged and scroll,
        // or reopening, lands on this text rather than on an estimate from a fraction.
        function topQuote() {
          const xs = [W() / 2, W() * 0.3, W() * 0.7];
          // Paged text starts below the body's top padding; nothing to hit above it.
          const top = paged ? Math.max(0, parseFloat(getComputedStyle(document.body).paddingTop) - 4) : 30;
          for (let y = top; y < window.innerHeight * 0.5; y += 6) {
            for (const x of xs) {
              const r = document.caretRangeFromPoint(x, y);
              if (!r || r.startContainer.nodeType !== 3) continue;
              const n = r.startContainer; let i = r.startOffset;
              if (i >= n.data.length) continue;
              const probe = document.createRange(); probe.setStart(n, i); probe.setEnd(n, i + 1);
              const b = probe.getBoundingClientRect();
              if (b.left < 0 || b.right > W() || b.bottom < y - 40 || b.top > y + 40) continue;
              while (i > 0 && !/\\s/.test(n.data[i - 1])) i--;
              const q = n.data.slice(i, i + 48);
              if (q.trim().length >= 12) { topAt = { node: n, index: i }; return q; }
            }
          }
          topAt = null;
          return '';
        }
        // Where topQuote's words start, for textFraction.
        let topAt = null, goTrace = '';
        // How far through a section's text a point is, by characters: the same whatever the
        // layout, so it tells apart copies of the same words before and after fonts reflow the page.
        function textFraction(section, node, index) {
          const walker = document.createTreeWalker(section, NodeFilter.SHOW_TEXT);
          let before = -1, total = 0, n;
          while ((n = walker.nextNode())) { if (n === node) before = total + index; total += n.data.length; }
          return before < 0 || total === 0 ? null : before / total;
        }
        // The words at the top of the page when last located, to hold the place through a reflow.
        let lastQuote = '', lastResource = '';
        // The exact words a reopen or jump went to. Until the reader moves, positions report
        // these words rather than whatever starts the page: fonts arriving after the first
        // layout reflow the text, and the page's first words before the reflow are earlier
        // text, so holding onto them landed a page back (and saved that, drifting further).
        let held = null, lastFraction = null;
        // Scrolling: how far down the screen those words were. Null: where goTo puts them.
        let lastTop = null;
        function heldFor(resource) { return held && held.quote && held.resource === resource ? held : null; }
        // The words at the top of a section's page, and how far through the section they are.
        function placeIn(section, fallback) {
          const h = heldFor(section.dataset.resource);
          if (h) return { q: h.quote, within: h.fraction ?? fallback };
          const q = topQuote();
          const f = topAt ? textFraction(section, topAt.node, topAt.index) : null;
          return { q, within: f ?? fallback };
        }
        // The chapter on screen and its pages within the section, counted from the section's first.
        function chapterIn(s, p, start, end) {
          const y = window.scrollY + 120;
          const at = marks.filter(m => m.r === s.dataset.resource).map(m => {
            let e = null;
            if (m.f) { try { e = s.querySelector('#' + CSS.escape(m.f)); } catch (x) {} }
            const r = (e || s).getBoundingClientRect();
            if (!paged) return { i: m.i, p: e ? r.top + window.scrollY : s.offsetTop };
            return { i: m.i, p: e ? Math.min(Math.max(Math.floor((docX(r) + 1) / W()), start), end - 1) : start };
          }).sort((a, b) => a.p - b.p || a.i - b.i);
          const here = at.filter(m => m.p <= (paged ? p : y)).pop();
          const next = at.find(m => m.p > (paged ? p : y));
          if (!paged) {
            const end = next ? next.p : s.getBoundingClientRect().bottom + window.scrollY;
            return { mark: here ? here.i : -1, last: end <= window.scrollY + window.innerHeight, end };
          }
          return { last: p >= (next ? next.p : end) - 1, mark: here ? here.i : -1, page: p - start, from: here ? here.p - start : 0, to: (next ? next.p : end) - start, count: end - start,
                   lead: at.length ? at[0].p - start : end - start, tail: at.length ? end - at[at.length - 1].p : end - start };
        }
        function locate() {
          const secs = sections(); if (!secs.length) return;
          if (paged) {
            const p = page, n = pageCount();
            notesHere();
            let i = 0; for (let k = 0; k < secs.length; k++) { if (sectionStartPage(secs[k]) <= p) i = k; else break; }
            const start = sectionStartPage(secs[i]), end = sectionEndPage(secs, i);
            const place = placeIn(secs[i], Math.min(Math.max((p - start) / Math.max(end - start, 1), 0), 1));
            const q = place.q, within = place.within;
            lastQuote = q; lastResource = secs[i].dataset.resource; lastFraction = within;
            post({ type: 'position', token: docToken, resource: secs[i].dataset.resource, progression: within, total: n > 1 ? p / (n - 1) : 1, page: p + 1, count: n, quote: q, chapter: chapterIn(secs[i], p, start, end), stop: stopAhead(secs[i], 0),
                   debug: 'starts=' + secs.map(sectionStartPage).join(',') + ' tx=' + Math.round(translate()) + ' w=' + W() + ' sw=' + document.body.scrollWidth
                          + ' h=' + window.innerHeight + ' insets=' + insets().join(',') + ' text=' + Math.round(secs[i].offsetHeight)
                          + ' fonts=' + Array.from(document.fonts || []).filter(f => f.status === 'loaded').length + ' reflows=' + reflows + ' notes=' + notes.filter(n => Math.floor((n.e.offsetLeft + 1) / W()) === p).length
                          + ' ' + goTrace + ' moves=' + moves.join('>') + ' held=' + (held ? 1 : 0) + ' top=' + topQuote().slice(0, 24) });
          } else {
            const y = window.scrollY + 80; let current = secs[0];
            for (const s of secs) { if (s.offsetTop <= y) current = s; else break; }
            const place = placeIn(current, Math.min(Math.max((y - current.offsetTop) / Math.max(current.offsetHeight, 1), 0), 1));
            const within = place.within;
            const total = Math.min(Math.max(window.scrollY / Math.max(document.body.scrollHeight - window.innerHeight, 1), 0), 1);
            const q = place.q; lastQuote = q; lastResource = current.dataset.resource; lastFraction = within;
            lastTop = null;
            if (q && topAt && !heldFor(current.dataset.resource)) {
              const r = document.createRange(); r.setStart(topAt.node, topAt.index); lastTop = startRect(r).top;
            }
            const chapter = chapterIn(current, 0, 0, 1);
            post({ type: 'position', token: docToken, resource: current.dataset.resource, progression: within, total, quote: q, chapter, stop: stopAhead(current, chapter.end),
                   screen: Math.min(window.innerHeight / Math.max(document.body.scrollHeight - window.innerHeight, 1), 1) });
          }
        }
        let pending = null;
        window.addEventListener('scroll', () => { if (!placed || pending) return; pending = setTimeout(() => { pending = null; locate(); }, 200); });
        // For the tours: the last few page moves and where they came from.
        let moves = [];
        function noteMove(what) { moves.push(what); if (moves.length > 5) moves.shift(); }
        function scrollToPage(p, animate) {
          noteMove((scrollToPage.caller && scrollToPage.caller.name || '?') + ':' + p + '/' + pageCount());
          page = Math.max(0, Math.min(p, pageCount() - 1));
          const body = document.body;
          if (!animate) { body.style.transition = 'none'; }
          body.style.transform = 'translateX(' + (-page * W()) + 'px)';
          if (!animate) { void body.offsetWidth; body.style.transition = ''; }
          locate();
        }
        // For the native curl: move a page without animation; false at a section edge.
        function stepQuiet(dir) {
          held = null;
          const p = page + dir;
          if (!paged || p < 0 || p >= pageCount()) return false;
          scrollToPage(p, false);
          return true;
        }
        // For the curl's pictures: move a page and say nothing; the curl steps back at once.
        let peeked = 0;
        function peekStep(dir) {
          const p = page + dir;
          if (!paged || p < 0 || p >= pageCount()) return false;
          page = p; peeked += dir;
          const body = document.body;
          body.style.transition = 'none';
          body.style.transform = 'translateX(' + (-page * W()) + 'px)';
          void body.offsetWidth; body.style.transition = '';
          return true;
        }
        // Whether that way lies another section, or nothing. Only a page that is laid out can say.
        function atEdge(dir) {
          const p = page + dir;
          return paged && sections().length > 0 && (p < 0 || p >= pageCount());
        }
        // The turn a peek was for has happened: now it counts.
        function keepPeek() { peeked = 0; held = null; locate(); }
        // Back to the page the pictures started from, whatever happened to the page count
        // meanwhile. A count the app doesn't know about is reported.
        function peekBack(expected) {
          const n = pageCount();
          page = Math.max(0, Math.min(page - peeked, n - 1)); peeked = 0;
          const body = document.body;
          body.style.transition = 'none';
          body.style.transform = 'translateX(' + (-page * W()) + 'px)';
          void body.offsetWidth; body.style.transition = '';
          if (n !== expected) locate();
          return n === expected;
        }
        // The up and down keys when scrolling.
        function nudge(dir) { held = null; window.scrollBy(0, dir * 120); }
        function turn(dir) {
          held = null;
          if (!paged) { window.scrollBy(0, dir * (window.innerHeight - 120)); return; }
          const p = page + dir;
          // Past either end of the section: the app loads the neighbouring one.
          if (p < 0 || p >= pageCount()) { post({ type: 'boundary', dir }); return; }
          scrollToPage(p, true);
        }
        // A section's text as one string, and the nodes it comes from: words run on over italics,
        // links and highlights, each a node of its own.
        function textOf(section) {
          const walker = document.createTreeWalker(section, NodeFilter.SHOW_TEXT);
          const parts = []; let text = '', n;
          while ((n = walker.nextNode())) { parts.push({ node: n, at: text.length }); text += n.data; }
          return { text, parts };
        }
        // Where the characters from `from` up to `to` are, node by node.
        function piecesOf(whole, from, to) {
          const found = [];
          for (const p of whole.parts) {
            const a = Math.max(from - p.at, 0), b = Math.min(to - p.at, p.node.data.length);
            if (a < b) found.push({ node: p.node, from: a, to: b });
          }
          return found;
        }
        \(copyScript)
        // Every place the words appear in a section. The top of a page is often the short end
        // of a paragraph ("he said."), which can appear more than once.
        function quoteRanges(section, quote) {
          const found = [];
          if (!quote) return found;
          const whole = textOf(section);
          for (let i = whole.text.indexOf(quote); i >= 0; i = whole.text.indexOf(quote, i + 1)) {
            const pieces = piecesOf(whole, i, i + quote.length), last = pieces[pieces.length - 1];
            const r = document.createRange(); r.setStart(pieces[0].node, pieces[0].from); r.setEnd(last.node, last.to);
            found.push({ range: r, fraction: i / whole.text.length });
          }
          return found;
        }
        // Where a run of words starts, from the box of its first character. The box of the whole
        // run is off by a page in WebKit's paged columns (a reopen landed a page short); a single
        // character's box is right, as topQuote finds when it reads the top of the page.
        function startRect(r) {
          const probe = document.createRange();
          probe.setStart(r.startContainer, r.startOffset);
          if (r.startContainer.nodeType === 3) probe.setEnd(r.startContainer, Math.min(r.startOffset + 1, r.startContainer.data.length));
          else probe.collapse(true);
          const rects = probe.getClientRects();
          return rects.length ? rects[0] : r.getBoundingClientRect();
        }
        function pageOfRange(r) { return Math.floor((docX(startRect(r)) + 1) / W()); }
        function yOfRange(r) { return startRect(r).top + window.scrollY; }
        // The copy of the words nearest where the place should be: by how far through the text
        // it is when that's known, otherwise by page (or height when scrolling).
        function nearestQuote(section, quote, page, y, fraction) {
          let best = null, bestDistance = Infinity;
          for (const m of quoteRanges(section, quote)) {
            const d = fraction != null ? Math.abs(m.fraction - fraction)
                    : paged ? Math.abs(pageOfRange(m.range) - page) : Math.abs(yOfRange(m.range) - y);
            if (d < bestDistance) { bestDistance = d; best = m.range; }
          }
          return best;
        }
        // The words someone came to see, marked for a few seconds. Painted by the browser: the text
        // itself isn't touched, so nothing moves.
        let flashTimer = 0;
        function flash(range) {
          if (!window.Highlight || !CSS.highlights) return;
          clearTimeout(flashTimer);
          CSS.highlights.set('nv-cited', new Highlight(range));
          flashTimer = setTimeout(() => CSS.highlights.delete('nv-cited'), 4500);
        }
        function startLocate() {
          placed = true;
          clearTimeout(reflowTimer); reflowTimer = null;
          locate();
        }
        function goTo(resource, fragment, progression, quote, mark) {
          // A turn under way is off: there is no page to put back.
          peeked = 0;
          placed = true;
          clearTimeout(reflowTimer); reflowTimer = null;
          const s = document.querySelector('.nv-section[data-resource="' + CSS.escape(resource) + '"]');
          if (!s) { locate(); return; }
          let target = null;
          if (fragment) { try { target = s.querySelector('#' + CSS.escape(fragment)); } catch (e) {} }
          let estimatePage = 0, estimateY = 0;
          if (paged) {
            const secs = sections(), i = secs.indexOf(s), start = sectionStartPage(s), end = sectionEndPage(secs, i);
            estimatePage = Math.min(Math.max(end - 1, start), start + Math.round(progression * (end - start)));
          } else {
            estimateY = s.offsetTop + s.offsetHeight * progression;
          }
          // A saved place's progression is how far through the section's text its words are.
          const range = target ? null : nearestQuote(s, quote, estimatePage, estimateY, progression);
          const anchor = target || range;
          if (mark && range) flash(range);
          goTrace = 'q=' + (quote ? quote.slice(0, 12) : '-') + ' copies=' + quoteRanges(s, quote).map(m => m.fraction.toFixed(3) + '@p' + pageOfRange(m.range)).join(',')
                    + ' found=' + (range ? 1 : 0) + ' est=' + estimatePage;
          // Going back opens a section at its end. What's held is the end itself, not the words
          // there: when the fonts arrive the text grows, and those words are then a page or two early.
          held = range ? { resource, quote, fraction: progression, range, until: performance.now() + 4000 }
               : !target && progression >= 1 ? { resource, end: true, until: performance.now() + 4000 } : null;
          if (paged) {
            let p;
            if (anchor) p = target ? Math.floor((docX(target.getBoundingClientRect()) + 1) / W()) : pageOfRange(range);
            else {
              const secs = sections(), i = secs.indexOf(s), start = sectionStartPage(s), end = sectionEndPage(secs, i);
              // Progression is where the page starts within the section, as locate() reports it.
              p = Math.min(Math.max(end - 1, start), start + Math.round(progression * (end - start)));
            }
            scrollToPage(p);
          } else {
            const y = anchor ? (range ? startRect(range) : anchor.getBoundingClientRect()).top + window.scrollY - 90 : s.offsetTop + s.offsetHeight * progression - 80;
            window.scrollTo(0, Math.max(0, y)); locate();
          }
          if (held) requestAnimationFrame(holdTick);
        }
        // The last page of a section, or the bottom when scrolling.
        function toEnd(resource) {
          const secs = sections(), i = secs.findIndex(s => s.dataset.resource === resource);
          if (i < 0) return;
          if (paged) {
            const p = Math.max(sectionEndPage(secs, i) - 1, sectionStartPage(secs[i]));
            if (p !== page) scrollToPage(p, false);
          } else {
            const y = Math.max(0, secs[i].offsetTop + secs[i].offsetHeight - window.innerHeight + 80);
            if (Math.abs(y - window.scrollY) > 2) { window.scrollTo(0, y); locate(); }
          }
        }
        // For a few seconds after a reopen the text can still settle (fonts, styles, the
        // controls' insets), and not every settle sends an event. Each frame, the page follows
        // the held words until they stop moving or the reader moves.
        function holdTick() {
          if (!held) return;
          // An end is held only while the page settles. After that the page keeps its place by
          // its words, or a later reflow would pull someone who has moved on back to the end.
          if (performance.now() > held.until) { if (held.end) held = null; return; }
          // The curl is photographing the neighbouring pages; it comes straight back.
          if (peeked !== 0) { requestAnimationFrame(holdTick); return; }
          if (held.end) {
            toEnd(held.resource);
          } else if (paged) {
            const p = pageOfRange(held.range);
            if (p !== page && p >= 0 && p < pageCount()) scrollToPage(p, false);
          } else {
            const y = Math.max(0, startRect(held.range).top + window.scrollY - 90);
            if (Math.abs(y - window.scrollY) > 2) { window.scrollTo(0, y); locate(); }
          }
          requestAnimationFrame(holdTick);
        }
        function selectionInfo() {
          const sel = window.getSelection(); if (!sel || sel.rangeCount === 0) return null;
          const text = sel.toString(); if (!text.trim()) return null;
          const range = sel.getRangeAt(0);
          const el = range.startContainer.nodeType === 1 ? range.startContainer : range.startContainer.parentElement;
          const section = el.closest('.nv-section'); if (!section) return null;
          const block = el.closest('p,li,blockquote,h1,h2,h3,h4,h5,h6,dd,td') || section;
          const pre = document.createRange(); pre.setStart(block, 0); pre.setEnd(range.startContainer, range.startOffset);
          const full = block.textContent, idx = pre.toString().length;
          const before = full.slice(Math.max(0, idx - 40), idx), after = full.slice(idx + text.length, idx + text.length + 40);
          let a = idx; while (a > 0 && !/[.!?\\u2026]/.test(full[a - 1])) a--;
          let b = idx + text.length; while (b < full.length && !/[.!?\\u2026]/.test(full[b])) b++;
          const sentence = full.slice(a, Math.min(full.length, b + 1)).trim();
          let progression = 0;
          if (paged) {
            const secs = sections(), i = secs.indexOf(section), start = sectionStartPage(section), end = sectionEndPage(secs, i);
            progression = Math.min(Math.max((page - start) / Math.max(end - start, 1), 0), 1);
          } else {
            progression = Math.min(Math.max((range.getBoundingClientRect().top + window.scrollY - section.offsetTop) / Math.max(section.offsetHeight, 1), 0), 1);
          }
          return { text, sentence, before, after, resource: section.dataset.resource, progression, rect: boxOf(range) };
        }
        // The words' box on the screen, line by line: one box around them all is off by a page in
        // paged columns.
        function boxOf(range) {
          const seen = r => r.width > 0 && r.right > 0 && r.left < W() && r.bottom > 0 && r.top < window.innerHeight;
          let lines = Array.from(range.getClientRects()).filter(seen);
          if (!lines.length) lines = [startRect(range)].filter(seen);
          if (!lines.length) return null;
          const x = Math.min(...lines.map(r => r.left)), y = Math.min(...lines.map(r => r.top));
          return [x, y, Math.max(...lines.map(r => r.right)) - x, Math.max(...lines.map(r => r.bottom)) - y];
        }
        // The words a card is about stay marked while it is open. Painted, as in flash.
        let heldWords = null, heldNote = null;
        function markWords(range, note) {
          heldWords = range; heldNote = note;
          if (window.Highlight && CSS.highlights) CSS.highlights.set('nv-held', new Highlight(range));
        }
        function markSelection() {
          const sel = window.getSelection(); if (sel && sel.rangeCount) markWords(sel.getRangeAt(0).cloneRange(), null);
        }
        function unmarkSelection() { heldWords = heldNote = null; if (window.Highlight && CSS.highlights) CSS.highlights.delete('nv-held'); }
        // The text was laid out anew under an open card: its words stand elsewhere now, or on another page.
        function heldMoved() {
          if (heldWords) post({ type: 'held', rect: boxOf(heldWords), mark: heldNote && heldNote.isConnected ? dotOf(heldNote) : null });
        }
        // The page on screen: how far through its section's text it begins and ends, and the words
        // there. What is looked up on the device goes by it, and stops where it ends.
        function pageSpan() {
          const secs = sections(), s = secs.find(x => x.dataset.resource === lastResource) || secs[0];
          if (!s) return null;
          const whole = textOf(s), total = whole.text.length;
          if (!total) return null;
          const probe = document.createRange(), space = /[\\s\\u00ad\\u200b]/;
          const part = i => {
            let lo = 0, hi = whole.parts.length - 1;
            while (lo < hi) { const m = (lo + hi + 1) >> 1; if (whole.parts[m].at <= i) lo = m; else hi = m - 1; }
            return whole.parts[lo];
          };
          // Before the screen (-1), on it, or after it, going by the next letter there is.
          const side = i => {
            for (; i < total; i++) {
              if (space.test(whole.text[i])) continue;
              const p = part(i); probe.setStart(p.node, i - p.at); probe.setEnd(p.node, i - p.at + 1);
              const b = probe.getClientRects()[0];
              if (!b || !b.height) continue;
              if (paged) { const at = Math.floor((docX(b) + 1) / W()); return at < page ? -1 : at > page ? 1 : 0; }
              return b.bottom < 0 ? -1 : b.top >= window.innerHeight ? 1 : 0;
            }
            return 1;
          };
          const first = least => {
            let lo = 0, hi = total;
            while (lo < hi) { const m = (lo + hi) >> 1; if (side(m) >= least) hi = m; else lo = m + 1; }
            return lo;
          };
          let from = first(0); const to = first(1);
          while (from < to && space.test(whole.text[from])) from++;
          if (to <= from) return null;
          const a = part(from), z = part(to - 1);
          return { resource: s.dataset.resource, from: from / total, to: to / total,
                   start: a.node.data.slice(from - a.at, from - a.at + 48), end: z.node.data.slice(Math.max(0, to - z.at - 48), to - z.at) };
        }
        // For the tours, which can't hold a word reliably: selects the words where they stand on the page.
        function selectWords(words) {
          for (const s of sections()) for (const m of quoteRanges(s, words)) {
            if (!(paged ? pageOfRange(m.range) === page : boxOf(m.range))) continue;
            const sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(m.range);
            return true;
          }
          return false;
        }
        function paintHighlights(list) {
          for (const h of list) {
            if (document.querySelector('mark[data-id="' + h.id + '"]')) continue;
            const s = document.querySelector('.nv-section[data-resource="' + CSS.escape(h.resource) + '"]');
            if (!s) continue;
            const whole = textOf(s), secs = paged ? sections() : [], i = secs.indexOf(s);
            const screen = paged ? 1 / Math.max(sectionEndPage(secs, i) - sectionStartPage(s), 1) : 0;
            const copy = copyOf(whole.text, h.text, h.before, h.after, parseFloat(h.progression), screen);
            if (!copy) continue;
            // A mark around each node's part: one around them all would tear paragraphs apart.
            for (const p of piecesOf(whole, copy.from, copy.to)) {
              if (!p.node.data.slice(p.from, p.to).trim()) continue;
              const r = document.createRange(); r.setStart(p.node, p.from); r.setEnd(p.node, p.to);
              const mark = document.createElement('mark'); mark.className = 'nv-hl'; mark.dataset.id = h.id;
              try { r.surroundContents(mark); } catch (e) {}
            }
            // The words being held may have moved into a mark.
            if (held && held.range) held.range = nearestQuote(s, held.quote, page, window.scrollY, held.fraction) || held.range;
          }
        }
        function unpaint(id) {
          document.querySelectorAll('mark[data-id="' + id + '"]').forEach(m => {
            const parent = m.parentNode; while (m.firstChild) parent.insertBefore(m.firstChild, m); parent.removeChild(m); parent.normalize();
          });
        }
        // The native side needs to know about a selection (taps and page drags must leave it alone)
        // and about a finger on a highlight (its tap must not also turn the page).
        let lastSel = false, lastSelText = '', onNothing = false;
        // Held where nothing is written, under the last line for one, the system brings its menu up all
        // the same, with nothing marked. The native side hears of it at the touch, before the menu.
        const nothingNear = (x, y) => {
          for (const dy of [0, -24, 24, -48, 48]) for (const at of [x, innerWidth / 4, innerWidth / 2, innerWidth * 3 / 4]) {
            const e = document.elementFromPoint(at, y + dy);
            if (e && (/^(img|image|svg|video|a)$/i.test(e.tagName) || [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim()))) return false;
          }
          return true;
        };
        // Told at every touch: after a new chapter the native side may still have the last page's answer.
        const setNothing = on => { onNothing = on; post({ type: 'nothingHeld', on }); };
        document.addEventListener('touchstart', e => {
          const t = e.touches[0];
          setNothing(e.touches.length === 1 && !lastSel && nothingNear(t.clientX, t.clientY));
        }, { passive: true, capture: true });
        document.addEventListener('pointerdown', e => { if (e.pointerType === 'mouse') setNothing(false); }, true);
        document.addEventListener('selectionchange', () => {
          const s = window.getSelection();
          if (onNothing && !lastSel && s && !s.isCollapsed) { s.removeAllRanges(); return; }
          const on = !!(s && !s.isCollapsed);
          const text = on ? s.toString().slice(0, 120) : '';
          if (on !== lastSel || text !== lastSelText) { lastSel = on; lastSelText = text; post({ type: 'selection', active: on, text }); }
        });
        let hlDown = false;
        document.addEventListener('touchstart', (e) => {
          hlDown = !!(e.touches.length === 1 && e.target.closest && e.target.closest('mark.nv-hl, .nv-note'));
          if (hlDown) post({ type: 'highlightTouch', down: true });
        }, { passive: true, capture: true });
        const hlUp = () => { if (hlDown) { hlDown = false; post({ type: 'highlightTouch', down: false }); } };
        document.addEventListener('touchend', hlUp, true);
        document.addEventListener('touchcancel', hlUp, true);
        document.addEventListener('click', (e) => {
          const note = e.target.closest && e.target.closest('.nv-note');
          if (note) { e.stopPropagation(); noteTapped(note, e.detail ? e.clientY : note.getBoundingClientRect().top + 22); return; }
          const m = e.target.closest && e.target.closest('mark.nv-hl');
          if (m) { e.stopPropagation(); post({ type: 'highlight', id: m.dataset.id }); }
        }, true);
        // A picture opens on the whole screen when it is tapped twice or held. The native side hears
        // of a finger on one at once, as its first tap must not turn the page before the second.
        const openable = t => {
          if (!t.closest || t.closest('a[href]')) return null;
          const svg = t.closest('svg'), e = t.tagName === 'IMG' ? t : svg ? svg.querySelector('image') : null;
          if (!e) return null;
          const b = e.getBoundingClientRect(); if (b.width < 80 || b.height < 80) return null;
          const src = e.tagName === 'IMG' ? e.currentSrc || e.src : e.getAttribute('href') || e.getAttribute('xlink:href');
          return src ? { e, src: new URL(src, document.baseURI).href, alt: e.getAttribute('alt') || e.getAttribute('aria-label') || '' } : null;
        };
        let picture = null, pictureTimer = 0, pictureTap = null, pictureTwice = false, pictureX = 0, pictureY = 0;
        // Held, a picture also has WebKit select the nearest words: not when it is the picture that was
        // meant, or they stay selected behind it and hold up every tap after.
        const selecting = () => { const s = window.getSelection(); return !!(s && !s.isCollapsed); };
        let onPicture = false;
        document.addEventListener('selectstart', e => { if (onPicture) e.preventDefault(); });
        const letPictureGo = () => { clearTimeout(pictureTimer); picture = null; };
        const openPicture = p => { letPictureGo(); pictureTap = null; window.getSelection().removeAllRanges(); post({ type: 'picture', src: p.src, alt: p.alt }); };
        // A mouse's two clicks come further apart than a finger's two taps.
        const pictureDown = (target, at, now, within = 460) => {
          letPictureGo(); onPicture = false;
          const p = openable(target); if (!p) { pictureTap = null; return; }
          // A hold while words are selected belongs to them.
          const held = selecting(); onPicture = !held;
          picture = p; pictureX = at.clientX; pictureY = at.clientY;
          // The second of two by when it comes down: a mouse's button can stay down for longer than a tap.
          // When that was, not when a busy page came to hear of it.
          pictureTwice = !!pictureTap && pictureTap.e === p.e && now - pictureTap.at < within;
          post({ type: 'pictureTouch', twice: pictureTwice, mouse: within > 460 });
          if (!held) pictureTimer = setTimeout(() => openPicture(p), 500);
        };
        // The second of two that turns into something else: the first was a tap by itself after all.
        // Told once the fingers are off, so that it never acts under a drag or a pinch still going on.
        let pictureNotOwed = false;
        const dropPicture = () => { if (picture && pictureTwice) pictureNotOwed = true; pictureTwice = false; pictureTap = null; letPictureGo(); };
        const settleDropped = e => { if (pictureNotOwed && !(e.touches && e.touches.length)) { pictureNotOwed = false; post({ type: 'pictureNot' }); } };
        const pictureMove = at => { if (picture && Math.hypot(at.clientX - pictureX, at.clientY - pictureY) > 10) dropPicture(); };
        const pictureUp = now => {
          const p = picture; letPictureGo(); if (!p) return;
          if (pictureTwice) openPicture(p); else pictureTap = { e: p.e, at: now };
        };
        document.addEventListener('touchstart', e => {
          if (e.touches.length === 1) pictureDown(e.target, e.touches[0], e.timeStamp); else { dropPicture(); onPicture = false; }
        }, { passive: true, capture: true });
        document.addEventListener('touchmove', e => pictureMove(e.touches[0]), { passive: true, capture: true });
        document.addEventListener('touchend', e => { pictureUp(e.timeStamp); settleDropped(e); }, true);
        document.addEventListener('touchcancel', e => { dropPicture(); settleDropped(e); }, true);
        // A mouse or a trackpad touches nothing: its clicks come as these.
        const mouse = work => e => { if (e.pointerType === 'mouse' && e.isPrimary) work(e); };
        document.addEventListener('pointerdown', mouse(e => { if (e.button === 0) pictureDown(e.target, e, e.timeStamp, 650); else letPictureGo(); }), true);
        document.addEventListener('pointermove', mouse(pictureMove), true);
        document.addEventListener('pointerup', mouse(e => { pictureUp(e.timeStamp); settleDropped(e); }), true);
        document.addEventListener('pointercancel', mouse(e => { dropPicture(); settleDropped(e); }), true);
        // Fonts and images arriving, or a rotation, reflow the text: the same page number
        // would then show different words, so the place is found again by its text.
        function keepPlace() { holdPlace(); placeNotes(); heldMoved(); }
        // Margin notes: a dot beside the line, in the margin and outside the text's flow, so nothing
        // moves and no page is added. Drawn in the page, so it turns with it.
        let notes = [];
        const noteBox = document.createElement('div'); noteBox.id = 'nv-notes'; document.body.appendChild(noteBox);
        // Where the words stand, when they stand there once and only once. More than once, it is the place
        // nearest to `near`, how far through the text they should be, if no other is nearly as close.
        function onlyOnce(section, words, whole, bare, near) {
          const skip = /[\\s\\u00ad\\u200b]/, w = Array.from({ length: words.length }, (_, i) => words[i]).filter(c => !skip.test(c)).join('');
          const found = [];
          if (w) for (let i = bare.text.indexOf(w); i >= 0; i = bare.text.indexOf(w, i + 1)) found.push(i);
          if (found.length > 1 && typeof near === 'number') {
            const off = i => Math.abs(i / bare.text.length - near);
            found.sort((a, b) => off(a) - off(b));
            if (off(found[0]) * 2 < off(found[1])) found.length = 1;
          }
          if (found.length !== 1) return null;
          const i = found[0];
          const pieces = piecesOf(whole, bare.at[i], bare.at[i + w.length - 1] + 1); if (!pieces.length) return null;
          const last = pieces[pieces.length - 1], r = document.createRange();
          r.setStart(pieces[0].node, pieces[0].from); r.setEnd(last.node, last.to);
          return r;
        }
        // A section's text without its white space, and where each character of that stands.
        function bareOf(whole) {
          const skip = /[\\s\\u00ad\\u200b]/, bare = { text: '', at: [] };
          for (let i = 0; i < whole.text.length; i++) if (!skip.test(whole.text[i])) { bare.at.push(i); bare.text += whole.text[i]; }
          return bare;
        }
        // Where scenes end, found by their last words. Nothing of it is drawn: only how far on the next
        // one is goes to the app.
        let stops = [];
        function setStops(list) {
          stops = [];
          for (const s of sections()) {
            const mine = list.filter(t => t.resource === s.dataset.resource); if (!mine.length) continue;
            const whole = textOf(s), bare = bareOf(whole);
            for (const t of mine) { const range = onlyOnce(s, t.anchor, whole, bare, t.at); if (range) stops.push({ s, range }); }
          }
          const s = sections().find(s => s.dataset.resource === lastResource);
          if (placed && s && peeked === 0) post({ type: 'stops', token: docToken, resource: lastResource, stop: stopAhead(s, paged ? 0 : chapterIn(s, 0, 0, 1).end) });
        }
        // The box of a run's last character, as startRect has its first.
        function endRect(r) {
          const n = r.endContainer, to = r.endOffset;
          if (r.collapsed || n.nodeType !== 3 || to < 1) return null;
          const probe = document.createRange(); probe.setStart(n, to - 1); probe.setEnd(n, to);
          const rects = probe.getClientRects();
          return rects.length && rects[rects.length - 1].height ? rects[rects.length - 1] : null;
        }
        // How many screens on the next scene ends, 0 for this one, and when scrolling also the chapter,
        // which ends at `end`. Nothing while the text may still move: the number would be of other pages.
        function stopAhead(s, end) {
          if (!stops.length || reflowTimer || (document.fonts && document.fonts.status === 'loading') || Array.from(s.querySelectorAll('img')).some(i => !i.complete)) return null;
          const screens = y => Math.max(0, Math.ceil((y - window.innerHeight) / Math.max(window.innerHeight - 120, 1)));
          let ahead = -1;
          for (const t of stops) {
            const r = t.s === s ? endRect(t.range) : null; if (!r) continue;
            // Scrolled by when its last line is among the first on the screen.
            const n = paged ? Math.floor((docX(r) + 1) / W()) - page : r.bottom < 120 ? -1 : screens(r.bottom);
            if (n >= 0 && (ahead < 0 || n < ahead)) ahead = n;
          }
          if (ahead < 0) return null;
          return paged ? { ahead } : { ahead, end: screens(end - window.scrollY) };
        }
        function paintNotes(list) {
          noteBox.textContent = ''; notes = [];
          for (const s of sections()) {
            const mine = list.filter(n => n.resource === s.dataset.resource); if (!mine.length) continue;
            const whole = textOf(s), bare = bareOf(whole);
            for (const n of mine) {
              const range = onlyOnce(s, n.anchor, whole, bare); if (!range) continue;
              const e = document.createElement('button'); e.className = 'nv-note'; e.dataset.id = n.id; e.setAttribute('aria-label', 'Note on ' + n.anchor);
              noteBox.appendChild(e); notes.push({ e, range, id: n.id });
            }
          }
          placeNotes();
        }
        function placeNotes() {
          if (!notes.length) return;
          const pad = paged ? parseFloat(getComputedStyle(document.body).paddingLeft) || 0 : (window.innerWidth - document.body.clientWidth) / 2;
          const looks = getComputedStyle(document.body), taken = [];
          // A spread puts two columns on a screen, with one margin on the left and one on the right.
          const spread = paged && (parseFloat(looks.columnWidth) || W()) + (parseFloat(looks.columnGap) || 0) < W() - 1;
          // Close to the text; the whole margin takes the tap where it is narrow, and no part of the text does.
          const away = Math.min(pad / 2, 16), wide = pad >= 44 ? 44 : Math.max(pad, 28);
          for (const n of notes) {
            const r = startRect(n.range); n.p = -1; if (!r || !r.height) { n.e.hidden = true; continue; }
            const x = paged ? docX(r) : r.left, p = paged ? Math.floor((x + 1) / W()) : 0;
            n.p = p;
            const left = spread && x - p * W() < W() / 2 - 1;
            let y = r.top + r.height / 2 + (paged ? 0 : window.scrollY);
            while (taken.some(t => t.p === p && t.left === left && Math.abs(t.y - y) < 14)) y += 14;
            taken.push({ p, left, y });
            n.e.hidden = false; n.e.style.width = wide + 'px'; n.e.style.top = (y - 22) + 'px';
            const text = left ? p * W() + pad : (p + 1) * W() - pad;
            const from = pad >= 44 ? (left ? text - wide : text) : left ? p * W() : (p + 1) * W() - wide;
            n.e.style.left = from + 'px';
            n.e.style.setProperty('--dot', (text + (left ? -away : away) - 3.5 - from) + 'px');
          }
          notesHere();
        }
        // VoiceOver hears of the marks on this page only, not of all those before and after it.
        function notesHere() {
          if (paged) for (const n of notes) n.e.setAttribute('aria-hidden', n.p === page ? 'false' : 'true');
        }
        // Whether a tap there means a mark. In a narrow margin a mark has little room beside the text, so
        // a tap (not a hold, which is the word's) counts up to 44 points in from the edge, and opens it here.
        function noteAt(x, y) {
          const e = document.elementFromPoint(x, y);
          if (e && e.closest && e.closest('.nv-note')) return true;
          if (e && e.closest && e.closest('a[href], mark.nv-hl')) return false;
          const n = notes.find(n => {
            if (n.e.hidden || paged && n.p !== page) return false;
            const b = n.e.getBoundingClientRect(), left = b.left < window.innerWidth / 2;
            return Math.abs(b.top + 22 - y) <= 22 && (left ? x >= b.left && x <= b.left + 44 : x <= b.right && x >= b.right - 44);
          });
          if (n) noteTapped(n.e, y);
          return !!n;
        }
        function noteTapped(e, y) {
          // Two on neighbouring lines share their room: the nearer dot is the one meant.
          const at = e => e.getBoundingClientRect(), left = at(e).left;
          const n = notes.filter(n => !n.e.hidden && Math.abs(at(n.e).left - left) < 1)
            .sort((a, b) => Math.abs(at(a.e).top + 22 - y) - Math.abs(at(b.e).top + 22 - y))[0];
          if (!n) return;
          e = n.e;
          markWords(n.range, e);
          post({ type: 'note', id: n.id, mark: dotOf(e), rect: boxOf(n.range) });
        }
        function dotOf(e) {
          const b = e.getBoundingClientRect(), dot = parseFloat(e.style.getPropertyValue('--dot'));
          return [b.left + dot, b.top + 18.5, 7, 7];
        }
        function holdPlace() {
          if (!placed) return;
          if (peeked !== 0) { reflowed(); return; }
          if (held && held.end) {
            if (performance.now() <= held.until) { toEnd(held.resource); locate(); return; }
            held = null;
          }
          const s = lastQuote ? document.querySelector('.nv-section[data-resource="' + CSS.escape(lastResource) + '"]') : null;
          const r = s ? nearestQuote(s, lastQuote, page, window.scrollY, lastFraction) : null;
          if (!r) { if (paged) scrollToPage(page, false); locate(); return; }
          if (paged) {
            // Until the reader moves, these stay the words looked for: the ones that begin this page
            // come before them, and after several reflows the page would be found earlier and earlier.
            if (!held) held = { resource: lastResource, quote: lastQuote, fraction: lastFraction, range: r, until: 0 };
            scrollToPage(pageOfRange(r), false);
          } else {
            const y = Math.max(0, startRect(r).top + window.scrollY - (lastTop ?? 90));
            if (Math.abs(y - window.scrollY) > 1) window.scrollTo(0, y);
          }
          locate();
        }
        // The reader's text settings changed.
        function restyle(css) { document.getElementById('nv-text').textContent = css; keepPlace(); }
        let reflowTimer = null;
        let reflows = 0;
        function reflowed() { clearTimeout(reflowTimer); reflowTimer = setTimeout(() => { reflowTimer = null; keepPlace(); }, 80); }
        window.addEventListener('resize', reflowed);
        // Insets have no event of their own, and nor has every other settling of the text: whenever
        // the columns or the text in them change size, the pages are counted again.
        if (paged && window.ResizeObserver) {
          const sizes = new ResizeObserver(() => { reflows++; reflowed(); });
          sizes.observe(document.body); sections().forEach(s => sizes.observe(s));
        }
        // A finger moving the page (a drag turn, a scroll) lets go of the held place.
        document.addEventListener('touchmove', () => { held = null; }, { passive: true, capture: true });
        // So does a trackpad or a keyboard.
        document.addEventListener('wheel', () => { held = null; }, { passive: true, capture: true });
        document.addEventListener('keydown', () => { held = null; }, { capture: true });
        // Whether the link just tapped is a note's number in the text: the reader looks at the
        // note and comes back, where a contents link is somewhere to go on reading.
        let lastLinkNote = false;
        document.addEventListener('click', (e) => {
          const a = e.target.closest && e.target.closest('a[href]'); if (!a) return;
          const t = a.textContent.trim(), block = a.closest('p,li,div,td,dd') || a.parentElement;
          lastLinkNote = /noteref/.test((a.getAttribute('epub:type') || '') + ' ' + (a.getAttribute('role') || ''))
            || !!(a.closest('sup') || a.querySelector('sup'))
            || (/^[\\[(]?(\\d{1,3}|[*†‡§]+)[\\])]?$/.test(t) && block.textContent.trim().length > t.length + 20)
            // A link inside a sentence is an aside too ("see chapter 4"). A contents list is one link a line.
            || (block.textContent.trim().length > t.length + 40 && block.querySelectorAll('a[href]').length < 4);
        }, true);
        if (document.fonts) { document.fonts.ready.then(reflowed); document.fonts.addEventListener('loadingdone', reflowed); }
        // Many books link each chapter's heading back to their contents page. A tap there is meant
        // for the page, so a link that is a whole heading, or the whole first line of a chapter,
        // is plain text. A contents page is all such links and keeps them.
        const squash = t => t.replace(/\\s+/g, '');
        sections().forEach(s => {
          const long = s.textContent.length > 1000, start = squash(s.textContent).slice(0, 200);
          const whole = new Map();
          s.querySelectorAll('a[href*="/resources/"]').forEach(a => {
            const b = a.closest('h1,h2,h3,h4,h5,h6') || (long ? a.closest('p,div') : null);
            if (!b || whole.has(b)) return;
            const text = squash(b.textContent), links = Array.from(b.querySelectorAll('a[href]'));
            const heading = /^H[1-6]$/.test(b.tagName);
            if (text && squash(links.map(l => l.textContent).join('')) === text && (heading || start.includes(text))) whole.set(b, links);
          });
          if (whole.size <= 3) whole.forEach(links => links.forEach(l => l.removeAttribute('href')));
        });
        // Keep the reader's words in place immediately when a late picture arrives so a shown
        // page never visibly shifts while waiting for a reflow timer.
        document.querySelectorAll('img').forEach(img => {
          if (!img.complete) img.addEventListener('load', () => {
            if (placed && peeked === 0) { clearTimeout(reflowTimer); reflowTimer = null; keepPlace(); }
            else reflowed();
          });
        });
        const frames = () => Promise.race([new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))), new Promise(r => setTimeout(r, 400))]);
        // What the page has to have before its place can be found: the fonts it is set in, or its
        // pages would be counted in another font. Laying the text out is what asks for them, so
        // that comes first. (document.fonts.ready also waits for every picture.) Pictures get a
        // moment; one still on its way from the server keeps the shown words in place.
        async function settled(pictureWait) {
          const within = (p, ms) => Promise.race([p, new Promise(r => setTimeout(r, ms))]);
          const fonts = async () => {
            for (let i = 0; i < 3 && document.fonts; i++) {
              void document.body.offsetWidth;
              const coming = Array.from(document.fonts).filter(f => f.status === 'loading');
              if (!coming.length) return;
              await Promise.all(coming.map(f => f.loaded.catch(() => null)));
            }
          };
          const late = Array.from(document.images).filter(i => !i.complete);
          const pictures = Promise.all(late.map(i => new Promise(r => { i.addEventListener('load', r); i.addEventListener('error', r); })));
          await frames();
          await Promise.all([within(fonts(), 2000), within(pictures, pictureWait ?? 600)]);
        }
        // Found; if the text moved meanwhile, found again before anyone sees it.
        async function inPlace() {
          for (let i = 0; i < 5; i++) {
            await frames(); keepPlace();
            const n = reflows, pages = paged ? pageCount() : 0;
            await frames();
            if (n === reflows && (!paged || pages === pageCount())) return;
          }
        }
        post({ type: 'ready', token: docToken, resource: firstResource() });
        """
    }
}

/// A web view started before it is needed. Starting WebKit is most of the wait for a book's first
/// page (its processes are launched with the first web view), so one is started when a book's page
/// opens, or at the latest while the book itself is being fetched. Let go of when no book follows.
@MainActor
final class BookWebWarm {
    static let shared = BookWebWarm()
    private var web: BookWKWebView?
    private var expiry: Task<Void, Never>?

    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BookWebWarm.shared.drop() }
        }
    }

    private func drop() {
        expiry?.cancel()
        web?.stopLoading()
        web = nil
    }

    private func make(_ api: APIClient, _ root: URL) -> BookWKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(BookAssetHandler(api: api, packageRoot: root), forURLScheme: "novelette-book")
        return BookWKWebView(frame: .zero, configuration: config)
    }

    func prepare(_ app: AppModel) {
        if web == nil {
            let made = make(app.api, app.books.assetRoot)
            // From the same address as the books, so the process is kept for them.
            made.loadHTMLString("<!DOCTYPE html><html><body></body></html>", baseURL: BookWebView.base)
            web = made
        }
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            if !Task.isCancelled { self?.web = nil }
        }
    }

    func take(_ api: APIClient, _ root: URL) -> BookWKWebView {
        let ready = web
        drop()
        return ready ?? make(api, root)
    }
}

// MARK: Reader view

struct BookReaderView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    let request: BookRequest
    @State private var model: BookReaderModel?
    @State private var showContents = false
    @State private var showSettings = false
    @State private var showWho = false
    @State private var showCatchUp = false
    @State private var showAsk = false
    @State private var showFind = false
    @State private var showAfterword = false
    /// What to Read Next, from the end card.
    @State private var showNextRead = false
    @State private var tool: BookTool?
    @State private var timelineSection: Int?
    @State private var castMap: CastMapSource?
    @State private var showCastMap = false
    /// The Cast Map as it was left for a page, until the look-up it led to takes it.
    @State private var leftMap: CastMapReturn?
    /// Whether the menu has the Cast Map: never changed while the menu is open.
    @State private var mapInMenu = false
    @State private var pageSize = CGSize.zero
    @State private var barWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .footnote) private var hundred: CGFloat = 100
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPad full screen: the settings, a name's card and a margin note are popovers where they were asked for.
    private var wide: Bool { sizeClass == .regular }

    private var palette: ReaderPalette { app.reader.palette(systemDark: scheme == .dark) }

    private var controlsShown: Bool {
        // The controls stay while the settings are open, since their popover hangs from them.
        (model?.chrome ?? true) || model?.html == nil || (wide && showSettings)
    }

    /// At a page that isn't kept, with margins to say so in; scrolled text has it with the buttons.
    private var justLooking: Bool {
        guard let model, app.reader.mode == .paged else { return false }
        return model.visiting && !model.visitTurned && (model.canReturn || model.wayBack != nil)
    }

    private var showsProgressLine: Bool {
        app.reader.mode == .scroll ? app.reader.scrollProgress : app.reader.pagedProgressBar
    }

    var body: some View {
        sheets(keyboard(behaviour(bars)))
    }

    private func keyboard(_ content: some View) -> some View {
        content
            // The page has the keyboard again once whatever was over it has gone.
            .onChange(of: panelOpen) { _, open in
                if !open { Task { try? await Task.sleep(nanoseconds: 600_000_000); if !panelOpen { model?.focusPage?() } } }
            }
            .onChange(of: model?.requestedPanel) { _, panel in
                guard let panel, let model else { return }
                model.requestedPanel = nil
                performInReader(panel, model)
            }
            .onChange(of: model?.settingsRequests ?? 0) { _, n in
                guard n > 0, let model else { return }
                // On iPad they hang from their button, which has to be there first.
                let shown = model.chrome
                model.chrome = true
                Task { if !shown { try? await Task.sleep(nanoseconds: 400_000_000) }; if !panelOpen { showSettings = true } }
            }
            .onChange(of: model?.findRequests ?? 0) { _, n in if n > 0, model?.html != nil { showFind = true } }
            .onChange(of: model?.endingRequests ?? 0) { _, n in
                // Once the page gone back to is under it again.
                if n > 0 { Task { try? await Task.sleep(nanoseconds: 700_000_000); if !panelOpen { showAfterword = true } } }
            }
            .onChange(of: model?.mapToReopen) { _, map in
                guard let map else { return }
                model?.mapToReopen = nil
                // Once the page gone back to is there again.
                Task { try? await Task.sleep(nanoseconds: 700_000_000); if !panelOpen { openCastMap(restore: map) } }
            }
            .onChange(of: model?.askRequests ?? 0) { _, n in if n > 0, askOffered { showAsk = true } }
            .onChange(of: model?.requestedTool) { _, next in if let next { tool = next; model?.requestedTool = nil } }
    }

    private var bars: some View {
        NavigationStack {
            layers
                .modifier(ReaderTitle(title: request.book.title, detail: model?.chapterTitle,
                                      offline: model?.offline == true, looking: justLooking, palette: palette))
                .toolbar { toolbar }
                .readerBars(palette, visible: controlsShown)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        // The system's own animation for the bars coming and going.
        .animation(.default, value: controlsShown)
    }

    private var layers: some View {
        ZStack {
            Color(palette.background).ignoresSafeArea()
            page
            probe
            if !controlsShown, let model, showsProgressLine {
                BookProgressLine(model: model, palette: palette)
            }
            if !controlsShown, let model { BookFoot(model: model, palette: palette, timeline: { tool = .timeline }) }
            cards
        }
    }

    /// Over the foot of the page, one at a time.
    @ViewBuilder private var cards: some View {
        if let model, model.otherDevice != nil {
            OtherDeviceCard(place: model.otherDeviceLabel, go: { model.goToOtherDevice() }, stay: { model.stayOnThisDevice() },
                            compact: model.offerPassed)
                .readerPanelScheme(palette)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let model, model.visiting || (model.wayBack != nil && model.notice == nil), model.ai?.endOffer != true {
            // Before the other cards: it is what says this page isn't being kept.
            AskReturnPill(back: model.canReturn || model.wayBack != nil ? { model.returnFromVisit() } : nil, stay: { model.stayHere() },
                          compact: model.visitTurned || !model.visiting, backTitle: model.backTitle, inMargin: app.reader.mode == .paged,
                          found: wide ? model.found : nil, step: { model.stepFound($0) })
                .readerPanelScheme(palette)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            if justLooking, !controlsShown {
                JustLooking(palette: palette)
            }
        } else if let notice = model?.notice {
            PageNotice(text: notice).readerPanelScheme(palette).transition(.opacity)
        } else if model?.isShown == true, let ai = model?.ai, let card = ai.card {
            PreviouslyCard(previously: card, back: ai.back, who: ai.who, attribution: RecapLogic.attribution(card.model),
                           more: { _ = ai.dismissCard(); showCatchUp = true }, person: { name in ai.dismissCard(); model?.whoIs(name: name) },
                           close: { _ = ai.dismissCard() })
                .readerPanelScheme(palette)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if model?.isShown == true, let ai = model?.ai, let offer = ai.seriesOffer {
            SeriesOfferCard(recap: offer, neverRead: ai.neverRead, read: { _ = ai.dismissCard(); showCatchUp = true },
                            close: { _ = ai.dismissCard() })
                .readerPanelScheme(palette)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let model, let ai = model.ai, ai.endOffer {
            EndCard(model: model, more: model.hasEnding, next: SeriesLogic.nextVolume(after: model.book, in: app.publications),
                    picks: app.shelves.shows(.nextRead), loaded: app.publicationsLoaded, openNext: { endingDoors(model).open($0) }, openPicks: { showNextRead = true }, read: { _ = ai.dismissCard(); showAfterword = true }, leave: close, close: { _ = ai.dismissCard() })
                .readerPanelScheme(palette)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if askOffered, let asking = model?.asking, let unseen = asking.unseen {
            AskAnswerBanner(question: unseen, view: { asking.dismissBanner(); showAsk = true }, close: { asking.closeBanner() })
            .readerPanelScheme(palette)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let model, model.offerExplain, let ask = model.ask, let ready = ask.unseenExplanation {
            AskAnswerBanner(title: "Your explanation is ready", question: ready.selection.text,
                            view: { ask.dismissExplainBanner(); model.explain(ready.selection) }, close: { ask.closeExplainBanner() })
                .readerPanelScheme(palette)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var askOffered: Bool { model?.offerAsk == true }

    @ViewBuilder private var page: some View {
        if let model, let html = model.html {
            BookWebView(html: html, model: model, api: app.api, packageRoot: app.books.assetRoot, offerExplain: model.offerExplain, offerWho: model.offerWho)
                .popover(item: Binding(get: { wide ? model.whoSelection : nil }, set: { model.whoSelection = $0 }),
                         attachmentAnchor: heldAnchor(model.whoSelection)) { selection in
                    personCard(selection, model)
                }
                .modifier(NotePopover(model: model, wide: wide, card: noteCard))
                .modifier(LookupPopover(words: Binding(get: { model.selection }, set: { model.selection = $0 }), wide: wide, palette: palette, model: model))
                .modifier(FindPopover(shown: $showFind, wide: wide, page: pageSize) { findPanel })
                .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
                // The low sheet on iPhone comes up over the foot of the page: words there move clear of it.
                .offset(y: -lift(model.whoSelection?.rect ?? model.openedNote?.words))
                .ignoresSafeArea()
                .animation(reduceMotion ? nil : .snappy, value: model.whoSelection)
                .animation(reduceMotion ? nil : .snappy, value: model.openedNote)
                .id(model.viewID)
        } else {
            waiting
        }
    }

    // MARK: The card of a name held in the text

    private func personCard(_ selection: BookSelection, _ model: BookReaderModel) -> some View {
        Group {
            if let people = model.people {
                WhoIsThisCard(words: selection.text, people: people, doors: heldDoors(selection, model), popover: wide).closesByDrag(wide)
            }
        }
        .readerPanelScheme(palette)
        .readerSheetSurface(palette)
    }

    private func noteCard(_ open: OpenNote, _ model: BookReaderModel) -> some View {
        MarginNoteCard(open: open, label: { model.sectionLabel(position: $0) }, popover: wide,
                       jump: { place, position in model.openedNote = nil; jumpTo(locator: place, position: position) },
                       hide: { model.openedNote = nil; model.margin?.hide(open.note); model.notesChanged() })
            .closesByDrag(wide)
            .readerPanelScheme(palette)
            .readerSheetSurface(palette)
    }

    private func heldDoors(_ selection: BookSelection, _ model: BookReaderModel) -> PersonDoors {
        PersonDoors(jump: { place, position in model.whoSelection = nil; jumpTo(locator: place, position: position) },
                    map: app.ai.on(.connections) ? { name in model.afterCard { openCastMap(on: name) } } : nil,
                    mentions: { card in model.afterCard { findMentions(of: card) } },
                    ask: model.offerAsk ? { question in model.afterCard { model.ask(question) } } : nil,
                    explain: model.offerExplain ? { model.explainInstead(selection) } : nil)
    }

    /// The same from a panel of the reader: that goes first.
    private func panelDoors(_ model: BookReaderModel, close: @escaping () -> Void) -> PersonDoors {
        /// Nothing opens while the panel before it is still going.
        func after(_ work: @escaping @MainActor () -> Void) {
            close()
            Task { @MainActor in try? await Task.sleep(nanoseconds: 650_000_000); work() }
        }
        return PersonDoors(jump: { place, position in close(); jumpTo(locator: place, position: position) },
                           map: app.ai.on(.connections) ? { name in after { openCastMap(on: name) } } : nil,
                           mentions: { card in after { findMentions(of: card) } },
                           ask: model.offerAsk ? { question in after { model.ask(question) } } : nil,
                           onMapLeave: { leftMap = $0 })
    }

    /// From the book's last screen: a passage and back, or on to another book.
    private func endingDoors(_ model: BookReaderModel) -> EndingDoors {
        EndingDoors(jump: { place, position in
            showAfterword = false
            jumpTo(locator: place, position: position)
            model.leaveEnding()
        }, open: { next in
            (showAfterword, showNextRead) = (false, false)
            model.save()
            // The other book can't come up while this sheet is still going.
            Task { try? await Task.sleep(nanoseconds: 600_000_000); app.open(book: next) }
        }, leave: {
            showAfterword = false
            close()
        })
    }

    private func findMentions(of card: PersonCard) {
        guard let model, let people = model.people, let find = model.find else { leftMap = nil; return }
        find.look(for: card.name)
        showFind = true
        Task { await find.show(people.mentions(of: card), of: card.name) }
    }

    /// Beside the words, on whichever side the system finds room: never over them.
    private func heldAnchor(_ selection: BookSelection?) -> PopoverAttachmentAnchor {
        guard let words = selection?.rect else { return .point(.center) }
        return .rect(.rect(words.insetBy(dx: 0, dy: -2)))
    }

    private static let cardHeight: CGFloat = 340
    private func lift(_ words: CGRect?) -> CGFloat {
        guard !wide, let words, pageSize.height > 0 else { return 0 }
        // The sheet's own height, and the strip under it by the home indicator.
        let top = pageSize.height - Self.cardHeight - 40
        // Never so far that the words go off the top.
        return min(max(0, words.maxY + 20 - top), max(0, words.minY - 70))
    }

    private var waiting: some View {
        Group { loadingOrFailed }.background { ReaderCloseKeys(close: close) }
    }

    @ViewBuilder private var loadingOrFailed: some View {
        if let error = model?.error {
            ContentUnavailableView {
                Label("Couldn't open the book", systemImage: "book.closed")
            } description: { Text(error) } actions: {
                Button("Try Again") { Task { await load() } }
                Button("Close", action: close)
            }
        } else {
            ProgressView().tint(Color(palette.secondary)).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// For the tours, as the chapter reader's reader.state.
    @ViewBuilder private var probe: some View {
        if let model {
            let label: String = "Page \(model.page ?? 1) of \(model.pageCount ?? 1)"
            Text(" ").font(.system(size: 1)).frame(width: 1, height: 1)
                .accessibilityLabel(label)
                .accessibilityValue(model.trace + " | " + model.debug + (model.isShown ? " shown=1" : "") + heldWords(model))
                .accessibilityIdentifier("book.page")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
        }
    }

    /// For the tours: where the words are that the open card hangs from.
    private func heldWords(_ model: BookReaderModel) -> String {
        guard let r = model.whoSelection?.rect ?? model.selection?.rect ?? model.openedNote?.words else { return "" }
        return " word=" + [r.minX, r.minY, r.width, r.height].map { "\(Int($0))" }.joined(separator: ",") + ";"
    }

    private func behaviour(_ content: some View) -> some View {
        let themeScheme: ColorScheme? = app.reader.theme == .system ? nil : (palette.isDark ? .dark : .light)
        let chromeOn: Bool = model?.chrome ?? true
        return content
            .statusBarHidden(!controlsShown)
            .onChange(of: controlsShown, initial: true) { _, shown in ReaderSwipeClose.barsShown = shown }
            .preferredColorScheme(themeScheme)
            .task { await load() }
            // A panel closing, or the page arriving, starts the wait again.
            .task(id: [chromeOn, panelOpen, model?.html != nil]) { await autoHide() }
            .onChange(of: bookPanelOpen) { _, open in
                model?.panelOpen = open
                // The settings on iPad are a popover, which doesn't say when it has gone: a moment for that.
                if !open && wide { Task { await PopoverGone.wait(); model?.presentPending() } }
            }
            .onChange(of: model?.closePanels ?? 0) { _, _ in showSettings = false; showContents = false; showWho = false }
            // The AI tools follow the reader's section; reading on puts the Previously card away.
            .onChange(of: [model?.currentPosition, model?.toldPosition]) { old, now in
                if now[0] != old[0] { model?.putOpeningAway() }
                // Not the page: one only looked at tells no more than the place left behind.
                let position = now[1]
                guard position != old[1] else { return }
                if let model { model.ai?.moved(to: position, revision: model.revision) }
                // The book's page tells from it, offline, what is safe to show.
                if position != nil, let model, let own = model.placePosition {
                    app.store.write(own, key: "book-section:\(request.book.id)")
                    if own != timelineSection {
                        let back = own < (timelineSection ?? 0)
                        timelineSection = own
                        Task { await model.loadTimeline(moved: back) }
                    }
                }
            }
            .onChange(of: model?.userNavigated ?? false) { _, moved in if moved { model?.ai?.dismissCard() } }
            .onChange(of: model?.chrome ?? false) { _, shown in
                mapInMenu = model?.ai?.mapped ?? false
                guard shown, let model else { return }
                model.ai?.retryIfFailed()
                // Who is on this page, so that People opens with them in place.
                if model.offerWho { Task { await model.people?.look() } }
            }
            // The server's answer can come after the controls: the menu has it from its next opening on.
            .task(id: model?.ai?.mapped) {
                while ReaderAutoHide.menuOpen, !Task.isCancelled { try? await Task.sleep(nanoseconds: 300_000_000) }
                if !Task.isCancelled { mapInMenu = model?.ai?.mapped ?? false }
            }
            .onChange(of: model?.placeKey) { _, place in if let place { model?.ai?.pageChanged(to: place) } }
            .onAppear {
                ScreenAwake.touched(on: app.reader.keepAwake)
                model?.appeared()
                model?.ask?.reopen()
                model?.talk?.reopen()
                model?.theories?.reopen()
            }
            // Closed by the button or by the system's swipe down: either way the place is kept here.
            .onDisappear {
                // Only covered (a picture is full screen): what is open here goes on.
                if ReaderHostingController.isOpen(request.id) { model?.save(); return }
                ScreenAwake.release()
                model?.ask?.close()
                model?.talk?.close()
                model?.theories?.close()
                model?.closing()
                app.readerClosed += 1
            }
            .onChange(of: app.answerToShow) { _, _ in showRequestedAnswer() }
            // Leaving the app (home, app switcher) keeps the place even if the app is then closed.
            // The phase from the app model: the book is hosted by UIKit (see ReaderPresenter).
            .onChange(of: app.scenePhase) { _, phase in model?.sceneChanged(to: phase) }
            .onChange(of: app.reader) { old, new in settingsChanged(old, new) }
            .onChange(of: self.scheme) { _, _ in if let model, model.html != nil { model.recolour(palette: palette) } }
    }

    /// A notification about an answer in this book was tapped: the answer opens over the page.
    private func showRequestedAnswer() {
        guard let model, model.html != nil, let event = app.answerToShow, event.publicationId == request.book.id else { return }
        app.answerToShow = nil
        Task {
            if panelOpen {
                (showSettings, showContents, showWho, showCatchUp, showAsk) = (false, false, false, false, false)
                (showFind, showAfterword, tool) = (false, false, nil)
                showNextRead = false
                showCastMap = false
                (model.selection, model.explainSelection, model.whoSelection, model.tappedHighlight) = (nil, nil, nil, nil)
                model.openedNote = nil
                // One sheet can't open while another is still going.
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            switch event.type {
            case "ask" where model.offerAsk, "talk" where model.offerAsk: model.asking?.dismissBanner(); showAsk = true
            case "theory" where model.offerTheories: tool = .theories
            case "afterword" where model.offerAfterword: showAfterword = true
            case "lost" where app.ai.on(.lost): model.showLost(event.id); showCatchUp = true
            case "explain" where model.offerExplain:
                guard let found = try? await app.api.explanation(id: event.id) else { return }
                let resource = model.readingOrder.first { $0.position == found.position }?.resource.id
                let selection = BookSelection(text: found.selectedText, sentence: found.selectedText, before: "", after: "",
                                              resource: resource ?? model.currentResource ?? "", progression: 0)
                model.ask?.take(found, for: selection)
                model.explain(selection)
            default: break
            }
        }
    }

    /// Clears the request that presents the book, the same path the system's swipe down takes.
    private func close() {
        model?.save()
        app.bookRequest = nil
    }

    /// Controls hide themselves after a while unless a sheet is open, as in the chapter reader.
    private func autoHide() async {
        guard let model, model.chrome, model.html != nil, app.reader.autoHide > 0, !panelOpen else { return }
        if await ReaderAutoHide.wait(app.reader.autoHide), !panelOpen { model.chrome = false }
    }

    private var bookPanelOpen: Bool {
        showSettings || showContents || showWho || showCatchUp || showAsk || showFind || showAfterword || showNextRead || showCastMap || tool != nil
    }

    private var panelOpen: Bool {
        bookPanelOpen || model?.explainSelection != nil || model?.whoSelection != nil || model?.openedNote != nil || model?.selection != nil || model?.tappedHighlight != nil
    }

    /// The footer readout is not layout; everything else re-renders the page.
    private func settingsChanged(_ old: ReaderSettings, _ new: ReaderSettings) {
        guard let model, model.html != nil else { return }
        let change = old.bookChange(to: new)
        if change.page { return rerender() }
        if change.colours { model.recolour(palette: palette) }
        if change.text { model.restyle() }
    }

    private func sheets(_ content: some View) -> some View {
        content
            .sheet(isPresented: $showContents, onDismiss: { model?.presentPending() }) {
                contentsPanel.readerPanelScheme(palette).readerSheetSurface(palette)
            }
            .sheet(isPresented: Binding(get: { showSettings && !wide }, set: { showSettings = $0 }), onDismiss: { model?.presentPending() }) {
                ReaderSettingsSheet(books: true, page: pageSize, done: { showSettings = false })
                    .readerPanelPresentation()
                    .readerPanelScheme(palette)
                    .readerSheetSurface(palette)
            }
            .sheet(isPresented: $showWho, onDismiss: { model?.presentPending() }) {
                whoPanel.readerPanelScheme(palette).readerSheetSurface(palette)
            }
            .sheet(isPresented: $showAsk, onDismiss: { model?.askDraft = nil; model?.presentPending() }) {
                if let asking = model?.asking {
                    AskView(asking: asking, people: model?.people, sectionLabel: { model?.sectionLabel(position: $0) }, jump: { jumpToCitation($0) },
                            suggested: model?.askDraft,
                            isTheorySaved: { text in model?.theories.map { TheoryLogic.contains(text, in: $0.items) } ?? false },
                            saveAsTheory: (model?.offerTheories == true && model?.finished != true) ? { text in
                                guard let theories = model?.theories else { return }
                                theories.draft = TheoryLogic.prefill(text)
                                model?.queueTool(.theories)
                                showAsk = false
                            } : nil)
                    .task { if let theories = model?.theories, model?.offerTheories == true, model?.finished != true, !theories.loaded { await theories.load() } }
                    .readerPanelScheme(palette)
                    .readerSheetSurface(palette)
                    // It answers as far as the server knows the book was read.
                    .onAppear { model?.save() }
                }
            }
            .onChange(of: showFind) { _, open in if !open, wide { leftMap = nil } }
            .sheet(isPresented: Binding(get: { showFind && !wide }, set: { showFind = $0 }), onDismiss: {
                // Gone into the popover of a window made wider, it isn't closed.
                if !showFind { leftMap = nil }
                model?.presentPending()
            }) { findPanel }
            .sheet(item: Binding(get: { model?.explainSelection }, set: { model?.explainSelection = $0 }), onDismiss: { model?.presentPending() }) { selection in
                if let ask = model?.ask {
                    ExplainSheet(selection: selection, session: ask, who: model?.ai?.who, readerUpto: model?.placePosition, people: model?.people,
                                 doors: model.map { model in panelDoors(model) { model.explainSelection = nil } },
                                 askMore: model?.offerAsk == true ? { draft in model?.askMore(draft) } : nil)
                        .readerPanelScheme(palette)
                        .readerSheetSurface(palette)
                }
            }
            .modifier(BriefSheets(model: model, palette: palette, showCatchUp: $showCatchUp, showAfterword: $showAfterword,
                                  doors: model.map { panelDoors($0) { showCatchUp = false } }, ending: model.map(endingDoors)))
            .sheet(isPresented: $showNextRead, onDismiss: { model?.presentPending() }) {
                if let model {
                    NextReadSheet(openBook: { endingDoors(model).open($0) })
                        .environment(app)
                        .readerPanelScheme(palette)
                        .readerSheetSurface(palette)
                }
            }
            .modifier(HeldNameSheet(model: model, wide: wide, height: Self.cardHeight, card: personCard))
            .modifier(NoteSheet(model: model, wide: wide, height: Self.cardHeight, on: app.ai.on(.marginNotes), card: noteCard))
            .modifier(ToolSheets(model: model, palette: palette, tool: $tool, jump: { jumpTo(locator: $0, position: $1) }))
            .modifier(NotebookFollows(model: model))
            .castMap(isPresented: $showCastMap, source: castMap, people: model?.people, doors: model.map { panelDoors($0) { showCastMap = false } }, onLeave: { leftMap = $0 })
            .modifier(BookPictureCover(model: model, palette: palette))
            .environment(\.readerSurface, Color(palette.background))
            .environment(\.readerCard, Color(palette.element))
            .onChange(of: model?.selection == nil) { _, gone in if gone { model?.run("unmarkSelection()") } }
            .sheet(item: Binding(get: { wide ? nil : model?.selection }, set: { model?.selection = $0 })) { selection in
                WordLookupSheet(selection: selection, model: model).readerPanelScheme(palette).readerSheetSurface(palette)
            }
            .sheet(item: Binding(get: { model?.tappedHighlight }, set: { model?.tappedHighlight = $0 })) { entry in
                HighlightSheet(entry: entry) { model?.removeHighlight(entry) }.readerPanelScheme(palette).readerSheetSurface(palette)
            }
    }

    private func load() async {
        // Timings for the UI tours: where the wait before the first page goes.
        PerfProbe.shared.begin("book.open"); PerfProbe.shared.begin("book.data")
        // When the book was last read, here or on another device, before this visit saves anything.
        let lastRead = RecapLogic.latest([app.store.read(PublicationLocator.self, key: "book-position:\(request.book.id)")?.updatedAt,
                                          request.book.lastReadAt])
        BookWebWarm.shared.prepare(app)
        let m = BookReaderModel(book: request.book, app: app)
        let ai = BookAISession(bookId: request.book.id, service: app.ai, api: app.api, store: app.store)
        let ask = BookAskSession(bookId: request.book.id, service: app.ai, api: app.api, store: app.store)
        m.ai = ai
        m.ask = ask
        m.find = BookFindSession(publicationId: request.book.id, api: app.api)
        m.margin = MarginNotesSession(bookId: request.book.id, api: app.api, store: app.store)
        m.lost = BriefSession(kind: .lost, key: nil, api: app.api, store: app.store)
        m.afterword = .afterword(request.book.id, app: app)
        m.clues = ClueSession(bookId: request.book.id, api: app.api, store: app.store)
        m.talk = TalkSession(bookId: request.book.id, api: app.api, store: app.store) { [weak m] in (m?.placePosition, m?.finished ?? false) }
        m.theories = TheorySession(bookId: request.book.id, finished: m.finished, api: app.api, store: app.store)
        m.timeline = TimelineSession(bookId: request.book.id, api: app.api, store: app.store)
        m.notebook = NotebookSession(bookId: request.book.id, api: app.api, store: app.store)
        m.stops = StopsSession(bookId: request.book.id, api: app.api, store: app.store)
        model = m
        m.close = { close() }
        await m.load(palette: palette, jump: request.jump, visit: request.visit, castMap: request.castMap)
        // No page to open an answer over: not one that turns up over another book later.
        if m.html == nil, app.answerToShow?.publicationId == request.book.id { app.answerToShow = nil }
        ai.opened(position: m.toldPosition, revision: m.revision,
                  back: CatchUpLogic.away(lastRead: lastRead, jumped: request.jump != nil),
                  neverRead: request.jump == nil && CatchUpLogic.neverRead(lastRead: lastRead, progress: request.book.totalProgression, finished: request.book.finished == true),
                  stillAtStart: { [weak m] in m.map { !$0.userNavigated } ?? false })
        AnswersOnScreen.announced = { [weak ask, weak m] id in ask?.announces(id) == true || m?.talk?.announces(id) == true }
        showRequestedAnswer()
        Task { await ask.resume() }
        Task {
            // On a first launch the server hasn't said yet what it has.
            await app.ai.refreshStatus()
            if m.timeline?.timeline == nil { await m.loadTimeline() }
            if m.offerAsk { await m.talk?.resume() }
            if m.offerTheories { await m.theories?.resume() }
        }
        // For the tours: the card a selected name opens, as the simulator can't select one reliably.
        if let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-whoDemo"), i + 1 < ProcessInfo.processInfo.arguments.count {
            let name = ProcessInfo.processInfo.arguments[i + 1]
            while !Task.isCancelled, ai.whoState == .loading || !m.isShown { try? await Task.sleep(nanoseconds: 200_000_000) }
            // The words on the page, as if held; a name that isn't there opens by itself.
            if await m.holdWords?(name) != true {
                m.whoIs(name: name)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-explainDemo") {
            await app.ai.refreshStatus()
            if m.offerExplain {
                let sampleText = "The map was still warm when Wren unrolled it across the counting-house table, and the ink of the northern quarter had not yet stopped smoking."
                m.explainSelection = BookSelection(
                    text: sampleText, sentence: sampleText, before: "", after: "",
                    resource: m.currentResource ?? "res-1", progression: m.locator?.progression ?? 0.3
                )
            }
        }
    }

    /// Settings changes rebuild the page and return to the same place.
    private func rerender() {
        guard let model, model.html != nil else { return }
        model.save()
        model.render(palette: palette)
    }

    private var toolbar: ReaderToolbar {
        let model = self.model
        let ids = ReaderToolbar.IDs(close: "book.close", contents: "book.contents", settings: "book.settings",
                                    previous: "book.prev", next: "book.next")
        let noContents: Bool = model?.navigation.isEmpty ?? true
        let canPrevious: Bool = model?.canMoveChapter(-1) ?? false
        let canNext: Bool = model?.canMoveChapter(1) ?? false
        let catchUp: Bool = model?.offerCatchUp == true
        let people: Bool = wide && model.map { BookActions.offers(.who, readerFacts($0)) } == true
        let thumb: ReaderBar.Fit? = wide ? ReaderBar.fit(width: barWidth, tools: ReaderToolbar.toolCount(catchUp: catchUp, people: people, more: model != nil), text: hundred / 100) : nil
        return ReaderToolbar(
            palette: palette, ids: ids, contentsDisabled: noContents,
            readout: AnyView(BookReadout(model: model, palette: palette, readout: app.reader.readout, tap: cycleReadout)),
            canGoPrevious: canPrevious, canGoNext: canNext,
            close: close,
            contents: { showContents = true },
            settings: { showSettings = true },
            previous: { model?.moveChapter(-1) },
            next: { model?.moveChapter(1) },
            chapterButtons: true,
            popovers: wide ? .init(
                settingsShown: $showSettings,
                settings: { AnyView(ReaderSettingsSheet(books: true, page: pageSize).environment(app)) }) : nil,
            catchUp: catchUp ? { showCatchUp = true } : nil,
            people: people ? { showWho = true } : nil,
            more: aiMenu, thumb: thumb)
    }

    /// The book's ••• menu after the settings: the same as on its page (BookActions), for the
    /// place on screen.
    private var aiMenu: ReaderToolbar.More? {
        guard let model else { return nil }
        let ai = model.ai
        return ReaderToolbar.More(
            id: "book.more",
            items: {
                AnyView(BookActionsMenu(sections: BookActions.sections(readerFacts(model)), credit: ai?.menuCredit,
                                        detail: { readerDetail($0, model) },
                                        perform: { performInReader($0, model) }))
            })
    }

    /// What the menu needs to know, for the reader's own place.
    private func readerFacts(_ model: BookReaderModel) -> BookActionFacts {
        let offered = model.ai?.offered ?? false
        var ai = Set(AIFeature.allCases.filter { offered && app.ai.on($0) })
        if !askOffered { ai.subtract(AIFeature.ask.together) }
        if !model.offerTheories { ai.remove(.theories) }
        return BookActionFacts(context: .reader, ai: ai, started: true, finished: model.finished, atEnd: model.offerAfterword,
                               inSeries: model.ai.map { $0.seriesState != .none } ?? false, hasContents: !model.navigation.isEmpty,
                               timelineReady: model.offerTimeline, world: WorldLogic.offer(model.notebook?.world), hasQuestions: model.notebook?.questions?.hasAny == true,
                               mapReady: mapInMenu, newExplanation: model.offerExplain && model.ask?.newExplanation != nil,
                               offline: BookOfflineState.of(model.book, in: app.books))
    }

    private func readerDetail(_ action: BookAction, _ model: BookReaderModel) -> String? {
        switch action {
        case .ask: return model.asking?.hasNew == true ? "New answer" : nil
        case .world: return WorldLogic.offer(model.notebook?.world) == .writing ? "Being written" : nil
        case .explanation: return "New"
        default: return nil
        }
    }

    private func performInReader(_ action: BookAction, _ model: BookReaderModel) {
        switch action {
        case .goTo: showContents = true
        case .find: showFind = true
        case .catchUp: showCatchUp = true
        case .who: showWho = true
        case .castMap: openCastMap()
        case .ask: showAsk = true
        case .afterword: showAfterword = true
        case .theories, .timeline, .world: tool = BookTool(action)
        case .explanation: if let asked = model.ask?.newExplanation { model.explain(asked) }
        case .finish: Task { await model.markFinished() }
        case .download, .updateOffline, .retryOffline: app.books.download(model.book)
        case .cancelOffline: app.books.cancel(model.book.id)
        case .removeOffline: app.books.remove(model.book.id)
        // The book's page has these (BookActions leaves them out here).
        case .read, .unfinish, .startOver, .similar: break
        }
    }

    private func openCastMap(on person: String? = nil, restore: CastMapReturn? = nil) {
        guard let model, let ai = model.ai else { return }
        Task {
            guard var source = await ai.mapSource(start: person, label: { model.sectionLabel(position: $0) }) else {
                castMap = nil
                if restore == nil { model.say("No connections to map so far") }
                return
            }
            guard !panelOpen else { return }
            source.restore = restore
            castMap = source
            showCastMap = true
        }
    }

    private func jumpToCitation(_ citation: BookAnswer.Citation) {
        jumpTo(locator: citation.locator, position: citation.position)
    }

    private func jumpTo(locator: PublicationLocator?, position: Int?) {
        let map = leftMap
        leftMap = nil
        model?.look(up: locator, position: position, from: map)
    }

    @ViewBuilder private var whoPanel: some View {
        if let model, let ai = model.ai, let people = model.people {
            PeopleView(ai: ai, people: people, doors: panelDoors(model) { showWho = false }, mapped: app.ai.on(.connections))
        }
    }

    @ViewBuilder private var findPanel: some View {
        if let model, let find = model.find {
            BookFindView(session: find, sectionLabel: { model.sectionLabel(position: $0) }, popover: wide) { result in
                let map = leftMap
                leftMap = nil
                if let index = find.results.firstIndex(of: result) { model.openFound(index, from: map) }
            }
            .readerPanelScheme(palette)
            .readerSheetSurface(palette)
        }
    }

    /// Recaps are of sections before the reader's place, or of all once the book is finished.
    private var recapsBefore: Int? {
        guard let model else { return nil }
        return model.finished ? Int.max : (model.toldPosition ?? 0)
    }

    private var bookHighlights: BookHighlights {
        let resources: [PublicationResource] = model?.readingOrder.map(\.resource) ?? []
        return BookHighlights(book: request.book.id, resources: resources, open: { showContents = false; jumpTo(locator: $0, position: nil) },
                              remove: { model?.removeHighlight($0) })
    }

    private var contentsPanel: some View {
        let order: [PublicationReadingOrderItem] = app.ai.on(.previously) ? (model?.readingOrder ?? []) : []
        return ContentsSheet(items: model?.navigation ?? [], current: model?.chapterEntry, order: order, recapsBefore: recapsBefore,
                             highlights: bookHighlights) { item in
            showContents = false
            if let resource = item.resourceId { model?.choose(resource, fragment: item.fragment) }
        }
    }

    /// Tapping the readout cycles page, percentage and time left.
    private func cycleReadout() {
        guard let options = model?.availableReadouts, !options.isEmpty else { return }
        let at = options.firstIndex(of: app.reader.readout) ?? -1
        app.reader.readout = options[(at + 1) % options.count]
    }
}

/// The card of a name held in the text, on iPhone: a low sheet, pulled up for more. (On iPad it is a
/// popover beside the words, which hangs from the page itself.)
private struct HeldNameSheet<Card: View>: ViewModifier {
    let model: BookReaderModel?
    let wide: Bool
    let height: CGFloat
    let card: (BookSelection, BookReaderModel) -> Card

    func body(content: Content) -> some View {
        content
            .onChange(of: model?.whoSelection == nil) { _, gone in
                guard gone, let model else { return }
                model.run("unmarkSelection()")
                // A popover doesn't say when it has gone.
                if wide { Task { await PopoverGone.wait(); model.presentPending() } }
            }
            .sheet(item: Binding(get: { wide ? nil : model?.whoSelection }, set: { model?.whoSelection = $0 }), onDismiss: { model?.presentPending() }) { selection in
                if let model {
                    card(selection, model)
                        .presentationDetents([.height(height), .large])
                        .presentationDragIndicator(.visible)
                }
            }
    }
}

/// The reader's newer AI sheets, apart from the others so the type checker can keep up.
private struct BriefSheets: ViewModifier {
    @Environment(AppModel.self) private var app
    let model: BookReaderModel?
    let palette: ReaderPalette
    @Binding var showCatchUp: Bool
    @Binding var showAfterword: Bool
    let doors: PersonDoors?
    let ending: EndingDoors?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showCatchUp, onDismiss: { model?.presentPending() }) {
                if let model, let ai = model.ai, let doors {
                    CatchUpView(session: ai, series: ai.series, lost: model.lost, ask: { model.askWhereAmI() }, order: model.readingOrder, label: { model.sectionLabel(position: $0) },
                                people: model.people, doors: doors, notebook: model.notebook, begun: !ai.neverRead || model.userNavigated)
                        .environment(app)
                        .task { await model.refreshQuestions() }
                        .readerPanelScheme(palette)
                        .readerSheetSurface(palette)
                }
            }
            .sheet(isPresented: $showAfterword, onDismiss: { model?.presentPending() }) {
                if let model, let ending {
                    EndingView(book: model.book, finished: model.finished, finish: { await model.markFinished() }, ending: model.afterword,
                               start: { model.askAfterword() }, clues: model.clues, theories: model.offerTheories ? model.theories : nil,
                               label: { model.sectionLabel(position: $0) }, doors: ending)
                        .environment(app)
                        .readerPanelScheme(palette)
                        .readerSheetSurface(palette)
                }
            }
    }
}

/// My Theories and Timeline over the page.
private struct ToolSheets: ViewModifier {
    let model: BookReaderModel?
    let palette: ReaderPalette
    @Binding var tool: BookTool?
    let jump: (PublicationLocator?, Int?) -> Void

    func body(content: Content) -> some View {
        content.sheet(item: $tool, onDismiss: { model?.presentPending() }) { tool in
            sheet(tool)
                .readerPanelScheme(palette)
                .readerSheetSurface(palette)
                // Each speaks of the book as far as the server knows it was read.
                .onAppear { model?.save() }
        }
    }

    @ViewBuilder private func sheet(_ tool: BookTool) -> some View {
        if let model {
            switch tool {
            case .theories:
                if let theories = model.theories {
                    BookTheoriesView(session: theories, sectionLabel: { model.sectionLabel(position: $0) }, jump: jump)
                }
            case .timeline:
                if let timeline = model.timeline {
                    BookTimelineView(session: timeline, reload: { await model.loadTimeline() },
                                     show: { event in
                                         if let resource = event.resourceId { model.look(at: resource) } else { jump(nil, event.position) }
                                     },
                                     who: model.ai?.who,
                                     upto: model.finished ? .max : model.placePosition)
                }
            case .world:
                if let notebook = model.notebook {
                    BookWorldView(session: notebook, label: { model.sectionLabel(position: $0) }, reload: { await model.loadNotebook([.world]) }, jump: { self.tool = nil; jump($0, $1) })
                }
            }
        }
    }
}

/// The same from the book's page.
private struct DetailTools: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var tool: BookTool?
    let theories: TheorySession?
    let timeline: TimelineSession?
    let notebook: NotebookSession?
    let label: (Int) -> String?
    let look: (PublicationLocator?, Int?) -> Void
    let loadTimeline: () async -> Void
    let loadNotebook: ([NotebookSession.Part]) async -> Void
    /// Changes with the book's place, and what is told goes with that.
    let place: String
    let who: PublicationWho?
    let upto: Int?
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $tool, onDismiss: onDismiss) { tool in
                switch tool {
                case .theories:
                    if let theories { BookTheoriesView(session: theories, sectionLabel: label, jump: look) }
                case .timeline:
                    if let timeline {
                        BookTimelineView(session: timeline, reload: loadTimeline, show: { event in
                            look(event.resourceId.map { PublicationLocator(revisionId: "", resourceId: $0, progression: 0) }, event.position)
                        }, who: who, upto: upto)
                    }
                case .world:
                    if let notebook { BookWorldView(session: notebook, label: label, reload: { await loadNotebook([.world]) }, jump: { self.tool = nil; look($0, $1) }) }
                }
            }
            .task(id: "\(place) \(notebook != nil) \(app.ai.on(.world)) \(app.ai.on(.openQuestions))") { await loadNotebook(NotebookSession.Part.allCases) }
    }
}

/// The reader's AI sheets from the book's page, for its saved place: Catch Up, People, Ask and
/// Find in Book. A passage they point at opens the book there as a
/// look-up, so the saved place stays.
private struct DetailAISheets: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var showCatchUp: Bool
    @Binding var showWho: Bool
    @Binding var showAsk: Bool
    @Binding var showFind: Bool
    let ai: BookAISession?
    let asking: BookAsking?
    let lost: BriefSession?
    let find: BookFindSession?
    let label: (Int) -> String?
    let look: (PublicationLocator?, Int?) -> Void
    let askLost: () -> Void
    let series: SeriesRecap?
    let openVolume: (String) -> Void
    let order: [PublicationReadingOrderItem]
    let begun: Bool
    let people: BookPeople?
    let doors: PersonDoors
    let notebook: NotebookSession?
    @Binding var askDraft: String?
    let isTheorySaved: (String) -> Bool
    let saveAsTheory: ((String) -> Void)?
    let loadTheories: () -> Void
    let onFindDismiss: () -> Void
    let onAskDismiss: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showCatchUp) {
                if let ai {
                    CatchUpView(session: ai, series: series, lost: lost, ask: askLost, order: order, label: label, people: people, doors: doors, notebook: notebook, begun: begun, openVolume: openVolume).environment(app)
                }
            }
            .sheet(isPresented: $showWho) {
                if let ai, let people { PeopleView(ai: ai, people: people, doors: doors, mapped: app.ai.on(.connections)) }
            }
            .sheet(isPresented: $showAsk, onDismiss: { askDraft = nil; onAskDismiss() }) {
                if let asking {
                    AskView(asking: asking, people: people, sectionLabel: label, jump: { citation in
                        showAsk = false
                        look(citation.locator, citation.position)
                    }, suggested: askDraft, isTheorySaved: isTheorySaved, saveAsTheory: saveAsTheory)
                    .task { loadTheories() }
                }
            }
            .sheet(isPresented: $showFind, onDismiss: onFindDismiss) {
                if let find {
                    BookFindView(session: find, sectionLabel: label) { result in
                        showFind = false
                        look(result.locator, result.position)
                    }
                    .environment(app)
                }
            }
    }
}

/// The book's readout (page, percentage or time left) in its own body, so a new position
/// redraws the readout rather than the whole reader.
private struct BookReadout: View {
    let model: BookReaderModel?
    let palette: ReaderPalette
    let readout: ReaderSettings.Readout
    let tap: () -> Void

    var body: some View {
        ReaderReadout(palette: palette, text: model?.readoutText(readout) ?? "", id: "book.progress", detail: model?.stopText, tap: tap)
    }
}

/// The pages left in the chapter, and to a good place to stop, in the margin under the text; first,
/// where a chapter opens elsewhere in time, when it is.
private struct BookFoot: View {
    let model: BookReaderModel
    let palette: ReaderPalette
    let timeline: () -> Void

    var body: some View {
        if let line = model.footOpening {
            opening(line).transition(.opacity)
        } else if model.footText != nil || model.footStop != nil {
            PageFootLine(left: model.footText, stop: model.footStop)
                .font(.caption2.monospacedDigit())
                // The margin it sits in doesn't grow with the text size.
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .foregroundStyle(Color(palette.secondary))
                .lineLimit(1)
                .padding(.bottom, 8)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder private func opening(_ line: String) -> some View {
        let paged = model.app.reader.mode == .paged
        Button(action: timeline) {
            HStack(spacing: 4) {
                Image(systemName: BookAction.timeline.icon)
                Text(line).lineLimit(1)
                Text("· Timeline").lineLimit(1).layoutPriority(1)
            }
            .font(paged ? .caption2.weight(.medium) : .footnote.weight(.medium))
            .foregroundStyle(paged ? Color(palette.secondary) : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, paged ? 0 : 9)
            .background { if !paged { Color.clear.glassSurface(in: Capsule()) } }
            .padding(.bottom, paged ? 8 : 4)
            // A full-size target, most of it in the margin.
            .frame(minHeight: 44, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(...(paged ? DynamicTypeSize.xLarge : .accessibility2))
        .padding(.horizontal, 24)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("This chapter opens elsewhere in time: \(line)")
        .accessibilityHint("Opens the Timeline")
        .accessibilityAction { timeline() }
        .accessibilityIdentifier("book.opening")
        .readerPanelScheme(palette)
    }
}

/// Reads the progress in its own body, as the readout does.
private struct BookProgressLine: View {
    let model: BookReaderModel
    let palette: ReaderPalette
    var body: some View { ReaderProgressLine(palette: palette, progress: model.progress) }
}

/// A WKWebView whose text selection menu offers Define, Highlight, and Explain (when AI is offered).
final class BookWKWebView: WKWebView, FindsWords {
    var onMenu: ((String) -> Void)?
    var offerExplain = false
    var offerWho = false
    /// The words selected, as the page tells: a moment after they are, when the menu may be up already.
    var selectedText = "" {
        didSet {
            guard offerWho, WhoLogic.looksLikeName(selectedText) != WhoLogic.looksLikeName(oldValue) else { return }
            UIMenuSystem.context.setNeedsRebuild()
        }
    }

    // MARK: Keyboard

    enum Key { case page(Int), line(Int), chapter(Int), find, found(Int), escape, close, contents, settings, people, size(Double) }
    var onKey: ((Key) -> Void)?
    var keysTaken: () -> Bool = { true }
    /// What there is to reach in this book, the passages found to step through among it.
    var has: () -> (found: Bool, contents: Bool, people: Bool) = { (false, false, false) }
    var rightToLeft = false
    var onWindowOrSize: (() -> Void)?

    /// Taps on the page. On the view around it, not on itself: WebKit holds back every recogniser on
    /// a web view until its own double tap is ruled out, and the second of two quick taps was lost.
    var pageTap: UITapGestureRecognizer?
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        guard let pageTap else { return }
        if let superview { superview.addGestureRecognizer(pageTap) } else { pageTap.view?.removeGestureRecognizer(pageTap) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onWindowOrSize?() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil, bounds.width >= 1 { onWindowOrSize?() }
    }

    /// The chapter reader's keys (see ReaderKeyController), and ⌘F for Find in Book.
    override var keyCommands: [UIKeyCommand]? {
        guard !keysTaken() else { return nil }
        let forward = rightToLeft ? UIKeyCommand.inputLeftArrow : UIKeyCommand.inputRightArrow
        let back = rightToLeft ? UIKeyCommand.inputRightArrow : UIKeyCommand.inputLeftArrow
        var commands = [
            UIKeyCommand(title: "Next Page", action: #selector(keyNextPage), input: forward),
            UIKeyCommand(title: "Previous Page", action: #selector(keyPreviousPage), input: back),
            UIKeyCommand(action: #selector(keyNextPage), input: " "),
            UIKeyCommand(action: #selector(keyPreviousPage), input: " ", modifierFlags: .shift),
            UIKeyCommand(action: #selector(keyNextPage), input: UIKeyCommand.inputPageDown),
            UIKeyCommand(action: #selector(keyPreviousPage), input: UIKeyCommand.inputPageUp),
            UIKeyCommand(action: #selector(keyDown), input: UIKeyCommand.inputDownArrow),
            UIKeyCommand(action: #selector(keyUp), input: UIKeyCommand.inputUpArrow),
            UIKeyCommand(title: "Next Chapter", action: #selector(keyNextSection), input: forward, modifierFlags: .command),
            UIKeyCommand(title: "Previous Chapter", action: #selector(keyPreviousSection), input: back, modifierFlags: .command),
            UIKeyCommand(title: "Find in Book", action: #selector(keyFind), input: "f", modifierFlags: .command),
            UIKeyCommand(title: "Close", action: #selector(keyClose), input: "[", modifierFlags: .command),
            UIKeyCommand(action: #selector(keyClose), input: "w", modifierFlags: .command),
            UIKeyCommand(action: #selector(keyEscape), input: UIKeyCommand.inputEscape),
        ]
        let has = self.has()
        commands += ReaderPanelKeys.commands(contents: has.contents ? "Contents" : nil, #selector(keyContents), settings: #selector(keySettings),
                                             larger: #selector(keyLarger), smaller: #selector(keySmaller))
        if has.people { commands.append(UIKeyCommand(title: "People", action: #selector(keyPeople), input: "p", modifierFlags: [.command, .shift])) }
        if has.found {
            commands += [UIKeyCommand(title: "Next Result", action: #selector(keyNextFound), input: "g", modifierFlags: .command),
                         UIKeyCommand(title: "Previous Result", action: #selector(keyPreviousFound), input: "g", modifierFlags: [.command, .shift])]
        }
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func keyContents() { onKey?(.contents) }
    @objc private func keySettings() { onKey?(.settings) }
    @objc private func keyLarger() { onKey?(.size(1)) }
    @objc private func keySmaller() { onKey?(.size(-1)) }
    @objc private func keyPeople() { onKey?(.people) }
    @objc private func keyNextFound() { onKey?(.found(1)) }
    @objc private func keyPreviousFound() { onKey?(.found(-1)) }
    @objc private func keyNextPage() { onKey?(.page(1)) }
    @objc private func keyPreviousPage() { onKey?(.page(-1)) }
    @objc private func keyDown() { onKey?(.line(1)) }
    @objc private func keyUp() { onKey?(.line(-1)) }
    @objc private func keyNextSection() { onKey?(.chapter(1)) }
    @objc private func keyPreviousSection() { onKey?(.chapter(-1)) }
    @objc private func keyFind() { PerfProbe.shared.key("book find"); onKey?(.find) }
    var canFind: Bool { !keysTaken() }
    /// ⌘F as the system's own Find (see AppDelegate).
    override func find(_ sender: Any?) { if !keysTaken() { keyFind() } }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.find(_:)) { return !keysTaken() }
        return super.canPerformAction(action, withSender: sender)
    }
    @objc private func keyEscape() { onKey?(.escape) }
    @objc private func keyClose() { PerfProbe.shared.key("book close"); onKey?(.close) }

    /// The page lays itself out from the screen's insets (env(safe-area-inset-*)), not the
    /// reader's bars: they come and go over the page and must not reflow the book.
    /// Nor does something over the whole screen, which takes the page out of its window for a while.
    override var safeAreaInsets: UIEdgeInsets {
        if let window { windowInsets = window.safeAreaInsets }
        return windowInsets ?? super.safeAreaInsets
    }
    private var windowInsets: UIEdgeInsets?

    /// The finger is where nothing is written: no menu for it.
    var nothingHeld = false

    override func buildMenu(with builder: UIMenuBuilder) {
        if builder.system == .main {
            super.buildMenu(with: builder)
            return
        }
        if nothingHeld {
            builder.replaceChildren(ofMenu: .root) { _ in [] }
            return
        }
        let define = UIAction(title: "Define", image: UIImage(systemName: "character.book.closed")) { [weak self] _ in self?.onMenu?("define") }
        let highlight = UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak self] _ in self?.onMenu?("highlight") }
        var children = [define, highlight]
        if offerExplain {
            let explain = UIAction(title: "Explain", image: UIImage(systemName: "sparkles")) { [weak self] _ in self?.onMenu?("explain") }
            children.append(explain)
        }
        if offerWho {
            let who = UIAction(title: "Who Is This?", image: UIImage(systemName: "person.crop.circle.badge.questionmark")) { [weak self] _ in self?.onMenu?("who") }
            if WhoLogic.looksLikeName(selectedText) {
                children.insert(who, at: 0)
            } else {
                children.append(who)
            }
        }
        let menu = UIMenu(title: "", options: .displayInline, children: children)
        if builder.menu(for: .standardEdit) != nil {
            builder.insertSibling(menu, beforeMenu: .standardEdit)
        } else {
            builder.insertChild(menu, atStartOfMenu: .root)
        }
        super.buildMenu(with: builder)
        if EditMenu.onlyOurs, builder.menu(for: .lookup) != nil {
            builder.replaceChildren(ofMenu: .lookup) { EditMenu.withoutLookUp($0) }
        }
    }
}

struct BookWebView: UIViewRepresentable {
    static let base = URL(string: "novelette-book://book/")
    let html: String
    let model: BookReaderModel
    let api: APIClient
    let packageRoot: URL
    let offerExplain: Bool
    let offerWho: Bool

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let web = BookWebWarm.shared.take(api, packageRoot)
        web.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
        web.configuration.userContentController.add(WeakHandler(context.coordinator), name: "reader")
        web.offerExplain = offerExplain
        web.offerWho = offerWho
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        let settings = model.app.reader
        let paged = settings.mode == .paged
        // Paged books never scroll: the page shifts whole screens, and swipes turn pages.
        web.scrollView.isScrollEnabled = !paged
        web.scrollView.showsHorizontalScrollIndicator = false
        web.scrollView.bounces = !paged
        // Slide is the page stack, as in the chapter reader; Instant follows the finger in the
        // page itself; Curl is UIKit's curl over pictures (BookCurl); right-to-left Instant turns on a swipe.
        if paged && settings.swipe && settings.turn == .none && settings.rightToLeft {
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.swiped(_:)))
                swipe.direction = direction
                swipe.delegate = context.coordinator
                web.addGestureRecognizer(swipe)
            }
        }
        ReaderSwipeClose.pages.add(web)
        if paged && settings.swipe && settings.turn == .slide {
            context.coordinator.setUpStack(on: web)
        }
        if paged && settings.turn == .curl {
            context.coordinator.setUpCurl(on: web, gestures: settings.swipe)
        }
        web.navigationDelegate = context.coordinator
        web.accessibilityIdentifier = "book.web"
        let coordinator = context.coordinator
        ReaderSwipeClose.owner = { [weak coordinator] in coordinator?.dragOwner ?? .nobody }
        web.onMenu = { [weak web] action in
            guard let web else { return }
            coordinator.selectionAction(action, web: web)
        }
        web.rightToLeft = paged && settings.rightToLeft
        web.keysTaken = { [weak model = self.model] in model?.keysTaken ?? true }
        web.has = { [weak model = self.model] in
            guard let model else { return (false, false, false) }
            let steps = model.find.flatMap { FindSteps(at: $0.at, count: $0.results.count) }
            return (steps != nil, !model.navigation.isEmpty, model.offerWho)
        }
        web.onKey = { [weak coordinator] in coordinator?.pressed($0) }
        web.onWindowOrSize = { [weak coordinator, weak web] in
            guard let web else { return }
            coordinator?.retryPlacementIfNeeded(web)
        }
        model.focusPage = { [weak web] in
            guard let web, web.window != nil else { return }
            web.becomeFirstResponder()
        }
        let tap = PageTapRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = coordinator
        web.pageTap = tap
        coordinator.web = web
        model.activeView = ObjectIdentifier(coordinator)
        coordinator.observeOverscroll(web.scrollView)
        model.runner = { [weak web, weak coordinator] script in
            guard let web, let coordinator else { return }
            coordinator.bookCurl?.invalidate()
            if coordinator.loaded { web.evaluateJavaScript(script) } else { coordinator.queued.append(script) }
        }
        model.askPage = { [weak coordinator] in await coordinator?.pageSpan() }
        model.holdWords = { [weak coordinator] in await coordinator?.hold($0) ?? false }
        coordinator.show(html, in: web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        if let bookWeb = web as? BookWKWebView, bookWeb.offerExplain != offerExplain {
            bookWeb.offerExplain = offerExplain
        }
        if let bookWeb = web as? BookWKWebView, bookWeb.offerWho != offerWho { bookWeb.offerWho = offerWho }
        // Another section, or other settings: into the same web view, whose process is running.
        if context.coordinator.html != html { context.coordinator.show(html, in: web) }
        if let command = model.command, command.token != context.coordinator.lastCommand {
            context.coordinator.lastCommand = command.token
            context.coordinator.bookCurl?.invalidate()
            if context.coordinator.loaded { web.evaluateJavaScript(command.script) } else { context.coordinator.queued.append(command.script) }
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        if let bookWeb = web as? BookWKWebView { bookWeb.onWindowOrSize = nil }
        web.stopLoading()
        coordinator.tearDown()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
    }

    /// WKUserContentController retains its handlers; this breaks the cycle.
    final class WeakHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(_ target: WKScriptMessageHandler?) { self.target = target }
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(c, didReceive: message)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, UIGestureRecognizerDelegate {
        let model: BookReaderModel
        weak var web: WKWebView?
        var lastCommand = 0
        var loaded: Bool { gate.loaded }
        private var placed: Bool { gate.placed }
        var queued: [String] = []
        private var lastHighlightTap = Date.distantPast
        /// A finger is down on a highlight; its tap belongs to the highlight sheet.
        private var highlightDown = false
        /// A finger came down on a picture; a tap there waits to see whether it is the first of two.
        private var pictureTouched = Date.distantPast
        private var pictureByMouse = false
        private var pictureOpened = Date.distantPast
        /// A tap on a picture has turned the page: a second one right after it is another turn.
        private var turnedOnPicture = Date.distantPast
        private var pictureTap: Task<Void, Never>?
        /// Where that tap was, until it has been acted on.
        private var firstPictureTap: CGPoint?
        /// Kept from the page's selection reports so taps and drags can be decided without a JS round trip.
        private var hasSelection = false
        private var selectionClearedAt = Date.distantPast
        /// The document, kept to load it again if the web content process dies.
        private(set) var html = ""
        /// Gates `ready` and `position` messages across reused loads and before settled layout.
        private var gate = BookWebGate()
        private var round: Int { gate.round }
        private var loading: WKNavigation?
        /// The page a turn over the section's edge slid in, beside the web view.
        private var slidIn: UIView?
        private var offsetObservation: NSKeyValueObservation?
        private var placingTask: Task<Void, Never>?

        init(model: BookReaderModel) { self.model = model }

        func tearDown() {
            placingTask?.cancel()
            placingTask = nil
            gate.invalidate()
            offsetObservation?.invalidate()
            offsetObservation = nil
            slidIn?.removeFromSuperview()
            slidIn = nil
            cover?.removeFromSuperview()
            cover = nil
        }

        /// Only a finger pulling counts: a fling that bounces at the end must not jump a section.
        /// Pulling past either end of a section loads the neighbouring one.
        func observeOverscroll(_ scroll: UIScrollView) {
            offsetObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                let offset = scroll.contentOffset
                let size = scroll.contentSize
                let bounds = scroll.bounds.size
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated {
                    // Scrolling on is reading on: the Previously card goes.
                    // Except the offer at the very end, which pulling past the last line brings up.
                    let atEnd = self?.model.ai?.endOffer == true && offset.y >= size.height - bounds.height - 1
                    if scroll.isTracking, !atEnd { self?.model.ai?.dismissCard() }
                    // Dragging, not tracking: a trackpad scrolls without touching.
                    if let self, scroll.isDragging, self.model.app.reader.mode != .paged { self.model.noteScroll() }
                    guard let self, self.placed, self.model.activeView == ObjectIdentifier(self), self.model.windowed, !self.model.switching, scroll.isTracking else { return }
                    if self.model.app.reader.mode != .paged {
                        if offset.y > size.height - bounds.height + 90 { self.model.boundary(1) }
                        else if offset.y < -90 { self.model.boundary(-1) }
                    }
                }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String,
                  model.activeView == ObjectIdentifier(self), gate.committed else { return }
            switch type {
            case "ready":
                if let web, gate.beginPlacing(fromReady: true, resource: body["resource"] as? String,
                                              token: (body["token"] as? NSNumber)?.intValue) {
                    place(web, round: gate.round)
                }
            case "position":
                guard let resource = body["resource"] as? String,
                      (web?.bounds.width ?? 0) >= 1,
                      gate.acceptsPosition(resource: resource, token: (body["token"] as? NSNumber)?.intValue) else { return }
                if let d = (body["debug"] as? String).map({ $0 + " taps=\(taps)" }), d != model.debug { model.debug = d }
                PerfProbe.shared.end("book.firstReport"); PerfProbe.shared.end("book.open")
                if let page = (body["page"] as? NSNumber)?.intValue, let count = (body["count"] as? NSNumber)?.intValue {
                    bookCurl?.noted(page: page, count: count)
                }
                model.report(resource: resource, progression: (body["progression"] as? NSNumber)?.doubleValue ?? 0,
                             total: (body["total"] as? NSNumber)?.doubleValue ?? 0,
                             page: (body["page"] as? NSNumber)?.intValue, count: (body["count"] as? NSNumber)?.intValue,
                             quote: body["quote"] as? String, screen: (body["screen"] as? NSNumber)?.doubleValue ?? 0,
                             chapter: (body["chapter"] as? [String: Any]).map(Self.chapter), stop: Self.stop(body["stop"]))
                pictureEdges()
            case "stops":
                guard let resource = body["resource"] as? String,
                      gate.acceptsPosition(resource: resource, token: (body["token"] as? NSNumber)?.intValue) else { return }
                model.stopsFound(Self.stop(body["stop"]), in: resource)
            case "boundary":
                guard placed else { return }
                model.boundary((body["dir"] as? NSNumber)?.intValue ?? 1)
            case "dragTurn":
                // The drag turns the page itself: a picture's first tap isn't acted on after it.
                firstPictureTap = nil
                guard placed else { return }
                // A finger drags the page; it may still let go of it.
                model.userNavigated = true
                if model.chrome { model.chrome = false }
            case "turned":
                guard placed else { return }
                model.notePageTurn()
            case "selection":
                (web as? BookWKWebView)?.selectedText = (body["text"] as? String) ?? ""
                setSelection((body["active"] as? Bool) ?? false)
            case "nothingHeld":
                (web as? BookWKWebView)?.nothingHeld = (body["on"] as? Bool) ?? false
            case "highlightTouch":
                highlightDown = (body["down"] as? Bool) ?? false
                if !highlightDown { lastHighlightTap = Date() }
            case "highlight":
                lastHighlightTap = Date()
                if let id = body["id"] as? String, let entry = model.app.wordbank.entries.first(where: { $0.id.uuidString == id }) {
                    model.showHighlight(entry)
                }
            case "note":
                lastHighlightTap = Date()
                if let id = body["id"] as? String { model.openNote(id, mark: Self.rect(body["mark"]), words: Self.rect(body["rect"])) }
            case "held": model.heldMoved(words: Self.rect(body["rect"]), mark: Self.rect(body["mark"]))
            case "pictureTouch":
                pictureTouched = Date()
                pictureByMouse = (body["mouse"] as? Bool) == true
                // The tap before it was the first of two, however long this one stays down.
                if (body["twice"] as? Bool) == true { pictureTap?.cancel() } else { firstPictureTap = nil }
            case "pictureNot":
                pictureTap?.cancel()
                guard placed, let point = firstPictureTap else { return }
                firstPictureTap = nil
                act(at: point)
            case "picture":
                guard placed, !model.panelOpen, model.picture == nil, let src = body["src"] as? String,
                      Date().timeIntervalSince(turnedOnPicture) > 0.55 else { return }
                pictureTap?.cancel()
                firstPictureTap = nil
                pictureOpened = Date()
                model.picture = BookPicture(src: src, alt: body["alt"] as? String ?? "")
            default: break
            }
        }

        private static func stop(_ body: Any?) -> StopAhead? {
            guard let body = body as? [String: Any], let ahead = (body["ahead"] as? NSNumber)?.intValue else { return nil }
            return StopAhead(ahead: ahead, chapterEnd: (body["end"] as? NSNumber)?.intValue)
        }

        private static func chapter(_ body: [String: Any]) -> ChapterReport {
            func n(_ key: String, _ missing: Int) -> Int { (body[key] as? NSNumber)?.intValue ?? missing }
            let mark = n("mark", -1)
            return ChapterReport(mark: mark < 0 ? nil : mark, page: n("page", 0), from: n("from", 0), to: n("to", 1), count: n("count", 1),
                                 lead: n("lead", 1), tail: n("tail", 1), last: (body["last"] as? Bool) ?? false)
        }

        /// While text is selected the page turns and curl stay off, so dragging a handle can't turn a page.
        /// What a drag down on the page is, when it isn't to close the book.
        var dragOwner: ReaderSwipeClose.Owner {
            if hasSelection { return .words }
            return model.app.reader.mode == .scroll && model.canPullBack ? .earlierText : .nobody
        }

        private func setSelection(_ on: Bool) {
            if hasSelection && !on { selectionClearedAt = Date() }
            hasSelection = on
            if !on { (web as? BookWKWebView)?.selectedText = "" }
            stack?.pan.isEnabled = !on
            bookCurl?.setSelectionActive(on)
        }

        /// Shows the page again and frees the reader after a load that went wrong.
        private func recover(_ web: WKWebView) {
            model.switching = false
            revealPage()
        }

        private var cover: UIView?

        /// A plain sheet in the page colour over the web view; it lets touches through.
        func coverPage(_ web: WKWebView) {
            // A turn across a section's edge has just slid this page's picture in: it stays up.
            let picture = model.takeArriving().map { UIImageView(image: $0) }
            let sheet = picture ?? cover ?? UIView()
            if let cover, cover !== sheet { cover.removeFromSuperview() }
            sheet.isUserInteractionEnabled = false
            sheet.backgroundColor = model.app.reader.palette(systemDark: web.traitCollection.userInterfaceStyle == .dark).background
            sheet.frame = web.bounds
            sheet.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            sheet.alpha = 1
            web.addSubview(sheet)
            cover = sheet
        }

        func revealPage() {
            guard let sheet = cover else { return }
            cover = nil
            UIView.animate(withDuration: 0.15, animations: { sheet.alpha = 0 }) { _ in sheet.removeFromSuperview() }
        }

        /// Loads a document over whatever the web view shows.
        func show(_ html: String, in web: WKWebView) {
            self.html = html
            queued = []
            edgeFailures = [:]
            picturing = false
            // A finger still pulling the last section's end would pull the next one along too.
            if model.app.reader.mode != .paged {
                web.scrollView.setContentOffset(web.scrollView.contentOffset, animated: false)
                web.scrollView.panGestureRecognizer.isEnabled = false
                web.scrollView.panGestureRecognizer.isEnabled = true
            }
            start(web)
        }

        private func start(_ web: WKWebView) {
            placingTask?.cancel()
            placingTask = nil
            pictureTap?.cancel()
            gate.start(resource: model.expectedResource, token: model.documentToken)
            setSelection(false)
            highlightDown = false
            // Covered until the page is at its place: otherwise the first page shows, then jumps.
            // A cover, not alpha 0: a transparent view takes no touches, so the book couldn't be
            // swiped closed (the system's swipe down) while a part was loading.
            coverPage(web)
            // The cover shows the same picture. Left there, it would lie over the next turn.
            slidIn?.removeFromSuperview()
            slidIn = nil
            loading = web.loadHTMLString(html, baseURL: BookWebView.base)
        }

        // Only the document asked for last: one it replaced ends as "cancelled".
        func webView(_ web: WKWebView, didCommit navigation: WKNavigation!) {
            if navigation === loading { gate.commit() }
        }

        func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if navigation === loading, gate.placing != gate.round { recover(web) }
        }

        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if navigation === loading { recover(web) }
        }

        /// The web content process was killed (usually memory): load the book again, with the text
        /// and colours as they are by now; it then returns to the saved place.
        func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
            model.switching = false
            guard !html.isEmpty else { recover(web); return }
            coverPage(web)
            model.renderAgain()
        }

        /// Normally the page has said it is ready long before: this waits for every picture.
        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            if navigation === loading {
                gate.commit()
                if gate.beginPlacing(fromReady: false, resource: nil, token: nil) { place(web, round: gate.round) }
            }
        }

        /// The text is there: finds the reader's place in it, then shows the page.
        private func place(_ web: WKWebView, round: Int) {
            placingTask?.cancel()
            placingTask = Task { [weak self, weak web] in
                guard let self, let web, !Task.isCancelled, round == self.gate.round else { return }
                PerfProbe.shared.end("book.webkit"); PerfProbe.shared.begin("book.firstReport")
                // Its pages can only be counted at the size they will have.
                for _ in 0..<100 where web.window == nil || web.bounds.width < 1 {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    guard !Task.isCancelled, round == self.gate.round else { return }
                }
                if web.window == nil || web.bounds.width < 1 {
                    self.gate.markNeedsRetry()
                }
                let pictureWait = self.cover is UIImageView ? 2000 : 600
                _ = try? await web.callAsyncJavaScript("await settled(wait); return true;", arguments: ["wait": pictureWait], in: nil, contentWorld: .page)
                // Nor before it knows the screen's insets, which are sent to it apart from the document.
                for _ in 0..<100 {
                    guard !Task.isCancelled, round == self.gate.round else { return }
                    let known = (try? await web.callAsyncJavaScript("return insets();", arguments: [:], in: nil, contentWorld: .page)) as? [Double]
                    if BookWebGate.knows(known, top: web.safeAreaInsets.top, bottom: web.safeAreaInsets.bottom) { break }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                guard !Task.isCancelled, round == self.gate.round else { return }
                self.gate.markLoaded()
                self.model.switching = false
                if let l = self.model.locator {
                    _ = try? await web.evaluateJavaScript("goTo(\(BookHTML.js(l.resourceId)), \(BookHTML.js(l.fragment ?? "")), \(l.progression ?? 0), \(BookHTML.js(l.highlight ?? "")), \(self.model.takeFlash()))")
                } else {
                    _ = try? await web.evaluateJavaScript("startLocate()")
                }
                guard !Task.isCancelled, round == self.gate.round else { return }
                self.gate.markPlaced()
                self.model.paintHighlights()
                self.model.paintNotes()
                self.model.paintStops()
                let waiting = self.queued
                self.queued = []
                for script in waiting { _ = try? await web.evaluateJavaScript(script) }
                _ = try? await web.callAsyncJavaScript("await inPlace(); return true;", arguments: [:], in: nil, contentWorld: .page)
                guard !Task.isCancelled, round == self.gate.round else { return }
                // Once uncovered, a late picture keeps the shown words in place instead of jumping to the end.
                _ = try? await web.evaluateJavaScript("if (held && held.end) { held = null; } true;")
                guard !Task.isCancelled, round == self.gate.round else { return }
                self.revealPage()
                self.model.pageShown()
                // Opened right at an edge: its first report came before it was in place.
                self.pictureEdges()
                // The keyboard's keys go to the page, unless a panel is open over it.
                if self.model.activeView == ObjectIdentifier(self), !self.model.keysTaken { self.model.focusPage?() }
            }
        }

        func retryPlacementIfNeeded(_ web: WKWebView) {
            guard web.window != nil, web.bounds.width >= 1, gate.beginRetryPlacement() else { return }
            place(web, round: gate.round)
        }

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Only the initial document load. Internal links jump within the book instead.
            if action.navigationType == .linkActivated, let url = action.request.url {
                followLink(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }

        private func followLink(_ url: URL) {
            // Resolved links point at /api/v1/publications/{id}/resources/{rid}#fragment.
            let parts = url.path.split(separator: "/")
            let target: String?
            if let i = parts.firstIndex(of: "resources"), i + 1 < parts.count { target = String(parts[i + 1]) }
            else { target = url.fragment == nil ? nil : model.currentResource }
            guard let target else {
                // Out of the book: the web, or a letter to the publisher.
                let web = ["http", "https"].contains(url.scheme ?? "") && url.host != nil && url.host != URL(string: model.app.credentials.baseURL)?.host
                if web || url.scheme == "mailto" { UIApplication.shared.open(url) }
                return
            }
            Task {
                let note = (try? await web?.evaluateJavaScript("lastLinkNote")) as? Bool ?? false
                if note || model.visiting { model.followNote(to: target, fragment: url.fragment) }
                else { model.pick(target, fragment: url.fragment) }
            }
        }

        func selectionAction(_ action: String, web: WKWebView) {
            Task {
                guard let info = (try? await web.evaluateJavaScript("selectionInfo()")) as? [String: Any],
                      let text = info["text"] as? String, let resource = info["resource"] as? String else { return }
                let selection = BookSelection(text: text, sentence: info["sentence"] as? String ?? text,
                                              before: info["before"] as? String ?? "", after: info["after"] as? String ?? "",
                                              resource: resource, progression: (info["progression"] as? NSNumber)?.doubleValue ?? 0,
                                              rect: Self.rect(info["rect"]))
                // Marked while a card stands beside them.
                if action == "who" || (action == "define" && EditMenu.onlyOurs) { _ = try? await web.evaluateJavaScript("markSelection(); true") }
                switch action {
                case "highlight": model.saveHighlight(selection)
                case "explain": model.explain(selection)
                case "who": model.whoIs(selection)
                default: model.lookUp(selection)
                }
                _ = try? await web.evaluateJavaScript("window.getSelection().removeAllRanges()")
            }
        }

        private static func rect(_ value: Any?) -> CGRect? {
            guard let n = value as? [Double], n.count == 4 else { return nil }
            return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }

        /// The page on screen, in its section's text (see pageSpan in the page's script).
        func pageSpan() async -> PageSpan? {
            guard loaded, let web, let body = (try? await web.evaluateJavaScript("pageSpan()")) as? [String: Any],
                  let resource = body["resource"] as? String, let from = body["from"] as? Double, let to = body["to"] as? Double else { return nil }
            return PageSpan(resource: resource, start: PagePoint(fraction: from, quote: body["start"] as? String),
                            end: PagePoint(fraction: to, quote: body["end"] as? String))
        }

        /// For the tours: Who Is This? on words of the page, as if they were held.
        func hold(_ words: String) async -> Bool {
            guard let web, (try? await web.evaluateJavaScript("selectWords(\(BookHTML.js(words)))")) as? Bool == true else { return false }
            selectionAction("who", web: web)
            return true
        }

        /// A leftward swipe reads forward, or backward when reading right to left.
        @objc func swiped(_ swipe: UISwipeGestureRecognizer) {
            guard let web else { return }
            let forward = (swipe.direction == .left) != model.app.reader.rightToLeft
            turnPage(forward ? 1 : -1)
        }

        /// A key on a hardware keyboard, handled as the tap or button that does the same.
        func pressed(_ key: BookWKWebView.Key) {
            switch key {
            case .close: model.close?()
            case .escape:
                let card = model.cardToClose
                switch PageEscape.first(words: hasSelection, look: model.canGoBack, card: card != nil) {
                case .words: web?.evaluateJavaScript("window.getSelection().removeAllRanges()", completionHandler: nil)
                case .look: model.returnFromVisit()
                case .card: card?()
                case .close: model.close?()
                }
            case .find: model.findRequests += 1
            case .found(let dir):
                PerfProbe.shared.key("book found \(dir)")
                model.stepFound(dir)
            case .contents: model.requestedPanel = .goTo
            case .people: model.requestedPanel = .who
            case .settings: model.settingsRequests += 1
            case .size(let step): model.app.reader.fontSize = model.app.reader.fontSize(stepped: step)
            case .chapter(let dir): model.moveChapter(dir)
            case .page(let dir), .line(let dir):
                guard loaded, !model.switching else { return }
                model.ai?.dismissCard()
                if case .line = key, model.app.reader.mode != .paged {
                    model.userNavigated = true
                    model.notePageTurn()
                    if model.chrome { model.chrome = false }
                    web?.evaluateJavaScript("nudge(\(dir))", completionHandler: nil)
                } else {
                    turnPage(dir)
                }
            }
        }

        /// Around the page there are also the pictures of a turn; a tap counts only on the page itself.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let web = web as? BookWKWebView, g === web.pageTap else { return true }
            return touch.view?.isDescendant(of: web) ?? false
        }

        /// With text selected only taps run (they clear the selection); swipes would turn the page.
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            !(hasSelection && !(g is UITapGestureRecognizer))
        }

        /// Turns a page: Slide and Instant are drawn by the page itself, Curl by UIKit,
        /// the same page curl the chapter reader uses.
        func turnPage(_ dir: Int) {
            guard let web else { return }
            model.userNavigated = true
            // Turning hides the controls, as in the chapter reader.
            if model.chrome { model.chrome = false }
            let settings = model.app.reader
            if settings.mode == .paged, settings.turn == .curl {
                if curling || bookCurl?.turning == true { waitingCurls.add(forward: dir > 0); return }
                // Curl and Slide count the turn themselves, once it has happened.
                if bookCurl?.turn(dir) != true { Task { await curl(dir, in: web) } }
            } else if settings.mode == .paged, settings.turn == .slide {
                if stack == nil { setUpStack(on: web) }
                stack?.animateTurn(forward: dir > 0)
            } else {
                model.notePageTurn()
                web.evaluateJavaScript("turn(\(dir))")
            }
        }

        // MARK: Curl

        private(set) var bookCurl: BookCurl?
        /// Taps during a curl. UIKit's curl can't be hurried, so they are turned without one after it.
        private var waitingCurls = PendingTurns()

        private func turnWaiting() {
            while let forward = waitingCurls.next() {
                model.notePageTurn()
                web?.evaluateJavaScript("turn(\(forward ? 1 : -1))", completionHandler: nil)
            }
        }

        func setUpCurl(on web: WKWebView, gestures: Bool) {
            let made = BookCurl(web: web, gestures: gestures)
            made.rightToLeft = model.app.reader.rightToLeft
            made.background = { [weak self, weak web] in
                guard let self else { return .systemBackground }
                return self.model.app.reader.palette(systemDark: web?.traitCollection.userInterfaceStyle == .dark).background
            }
            made.step = { [weak self, weak web] dir in
                guard let self, let web else { return false }
                return await self.stepQuietly(dir, in: web)
            }
            made.boundary = { [weak self] dir in self?.model.boundary(dir) }
            made.began = { [weak self] in
                guard let self else { return }
                self.model.userNavigated = true
                if self.model.chrome { self.model.chrome = false }
            }
            made.turned = { [weak self] in self?.model.notePageTurn() }
            made.landed = { [weak self] in self?.turnWaiting() }
            bookCurl = made
        }

        // MARK: Slide

        private var stack: PageStack?

        func setUpStack(on web: WKWebView) {
            let made = stack ?? PageStack(host: web)
            made.rightToLeft = model.app.reader.rightToLeft
            // WebKit's own touch handling runs alongside, as it does for the other page gestures.
            made.simultaneous = true
            made.begin = { [weak self, weak web] forward in
                guard let self, let web else { return nil }
                return await self.beginStackTurn(forward: forward, web: web)
            }
            // The turn before may have gone over a section's edge: the next one is of the page there.
            made.ready = { [weak self] in
                for _ in 0..<200 {
                    guard let self, self.web?.window != nil, !(self.placed && !self.model.switching && self.model.isShown) else { return }
                    try? await Task.sleep(nanoseconds: 30_000_000)
                }
            }
            stack = made
        }

        /// Moves the page on a page without animation and waits until it has drawn.
        private func stepQuietly(_ dir: Int, in web: WKWebView) async -> Bool {
            (try? await web.callAsyncJavaScript(
                "if (!stepQuiet(dir)) return false; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true;",
                arguments: ["dir": dir], in: nil, contentWorld: .page)) as? Bool ?? false
        }

        private func picture(of web: WKWebView) async -> UIImageView? {
            guard let image = try? await web.takeSnapshot(configuration: nil) else { return nil }
            let view = UIImageView(image: image)
            view.frame = web.bounds
            view.backgroundColor = model.app.reader.palette(systemDark: web.traitCollection.userInterfaceStyle == .dark).background
            return view
        }

        /// The web page can't stack, so pictures of the pages do: forward, a picture of this
        /// page covers the web view, which moves on underneath, and the picture slides off.
        /// Back, the web view moves back under that cover and a picture of the previous page
        /// slides in over it. Either way the live page is in place when the pictures go.
        ///
        /// The pictures sit beside the web view, above it in its superview, never inside it:
        /// a picture of the web view taken on a device includes its subviews, so a cover inside
        /// it made the "previous page" a picture of the cover, and the current page slid in.
        private func beginStackTurn(forward: Bool, web: WKWebView) async -> PageStack.Turn? {
            let dir = forward ? 1 : -1
            model.userNavigated = true
            if model.chrome { model.chrome = false }
            // Still finding its place: it can't say where its edges are yet.
            guard placed, !model.switching else { return nil }
            // The last turn's picture may still lie over the page, which is there by now.
            self.cover?.removeFromSuperview()
            self.cover = nil
            let round = self.round
            guard let host = web.superview, let cover = await picture(of: web), round == self.round else { return nil }
            cover.frame = web.frame
            host.insertSubview(cover, aboveSubview: web)
            // Unseen and unsaid: the page reports the new place only once the turn has happened. One
            // let go of must leave no trace, neither in the saved place nor on the server.
            switch await BookPageStep.peek(dir, in: web) {
            case .moved: break
            case .edge:
                guard round == self.round else { cover.removeFromSuperview(); return nil }
                return edgeTurn(dir, cover: cover, web: web, host: host)
            case .failed:
                _ = try? await web.evaluateJavaScript("peekBack(pageCount())")
                cover.removeFromSuperview()
                return nil
            }
            guard round == self.round else { cover.removeFromSuperview(); return nil }
            let keep = { [weak self, weak web] in
                // A jump took the page elsewhere while it turned: nothing of this one is left to keep.
                guard let self, self.round == round else { return }
                self.model.notePageTurn()
                web?.evaluateJavaScript("keepPeek()", completionHandler: nil)
            }
            let undo: (@escaping () -> Void) -> Void = { [weak self, weak web] then in
                guard let web, self?.round == round else { then(); return }
                Task {
                    _ = try? await web.callAsyncJavaScript(
                        "peekBack(pageCount()); await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true;",
                        arguments: [:], in: nil, contentWorld: .page)
                    then()
                }
            }
            if forward {
                return PageStack.Turn(moving: cover, outgoing: true) { [weak self] turned in
                    if turned { keep(); cover.removeFromSuperview() }
                    else { undo { cover.removeFromSuperview(); self?.pictureEdges() } }
                }
            }
            // The picture of the previous page must not be this page again. If WebKit hands
            // back the old frame, wait a frame and look again.
            var arriving = await picture(of: web)
            for _ in 0..<4 {
                guard round == self.round else { cover.removeFromSuperview(); return nil }
                guard let shown = arriving?.image, let old = cover.image, Self.samePicture(shown, old) else { break }
                _ = try? await web.callAsyncJavaScript("await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));",
                                                       arguments: [:], in: nil, contentWorld: .page)
                arriving = await picture(of: web)
            }
            guard round == self.round else { cover.removeFromSuperview(); return nil }
            // Still the same picture: no slide rather than the wrong page; the live page is already back.
            guard let arriving, let shown = arriving.image, let old = cover.image, !Self.samePicture(shown, old) else {
                keep()
                cover.removeFromSuperview()
                return nil
            }
            arriving.frame = web.frame
            let width = web.bounds.width
            arriving.transform = CGAffineTransform(translationX: model.app.reader.rightToLeft ? width : -width, y: 0)
            host.insertSubview(arriving, aboveSubview: cover)
            return PageStack.Turn(moving: arriving, outgoing: false) { [weak self] turned in
                let clear = { arriving.removeFromSuperview(); cover.removeFromSuperview() }
                if turned { keep(); clear() } else { undo { clear(); self?.pictureEdges() } }
            }
        }

        private func edgeStamp(_ web: WKWebView) -> EdgeStamp {
            model.edgeStamp(size: web.bounds.size, insets: web.safeAreaInsets, dark: web.traitCollection.userInterfaceStyle == .dark)
        }

        /// A turn over the section's edge, between two pictures: this page's and the one waiting
        /// there, or a plain one while there is none. The live page stays as it is under them, so
        /// letting go puts everything back.
        private func edgeTurn(_ dir: Int, cover: UIImageView, web: WKWebView, host: UIView) -> PageStack.Turn {
            let stamp = edgeStamp(web)
            let image = model.edgePicture(dir, stamp: stamp)
            let page = UIImageView(image: image)
            guard model.hasSection(dir) else {
                // The ends of the book. Past the last page the end card comes up.
                page.frame = web.frame
                page.backgroundColor = cover.backgroundColor
                host.insertSubview(page, belowSubview: cover)
                return PageStack.Turn(moving: cover, outgoing: dir > 0, stops: true) { [weak self] turned in
                    cover.removeFromSuperview()
                    page.removeFromSuperview()
                    guard let self else { return }
                    guard turned else { self.pictureEdges(); return }
                    self.model.notePageTurn()
                    self.model.boundary(dir)
                }
            }
            page.frame = web.frame
            page.backgroundColor = cover.backgroundColor
            if dir > 0 {
                host.insertSubview(page, belowSubview: cover)
            } else {
                let width = web.bounds.width
                page.transform = CGAffineTransform(translationX: model.app.reader.rightToLeft ? width : -width, y: 0)
                host.insertSubview(page, aboveSubview: cover)
            }
            let leaving = cover.image
            return PageStack.Turn(moving: dir > 0 ? cover : page, outgoing: dir > 0) { [weak self] turned in
                cover.removeFromSuperview()
                guard let self else { page.removeFromSuperview(); return }
                guard turned else {
                    page.removeFromSuperview()
                    self.pictureEdges()
                    return
                }
                self.model.notePageTurn()
                self.slidIn = page
                self.model.cross(dir, showing: image, leaving: leaving, stamp: stamp)
                // The new page comes with the same picture over it; this one goes with the old page.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { page.removeFromSuperview() }
            }
        }

        private var picturing = false
        /// How often an edge's picture didn't come out. Tried once more, and then not at every page after
        /// that: only once the page has another shape, or another section is open.
        private var edgeFailures: [Int: Int] = [:]
        private var failedEdges: Set<Int> { Set(edgeFailures.filter { $0.value > 1 }.keys) }
        private var failedStamp: EdgeStamp?

        /// Near a section's edge, and once the page has been still for a moment, the neighbouring
        /// section is laid out unseen behind the page, pictured at that edge, and thrown away.
        private func pictureEdges() {
            let settings = model.app.reader
            guard !picturing, placed, settings.mode == .paged, settings.turn == .slide, model.windowed, let web, web.window != nil else { return }
            let now = edgeStamp(web)
            if failedStamp != now { edgeFailures = [:] }
            guard model.edgeWork(stamp: now, not: failedEdges) != nil else { return }
            picturing = true
            let round = self.round
            Task { [weak self] in
                defer { if let self, self.round == round { self.picturing = false } }
                // Each edge, twice at most: a section can be a single page.
                for _ in 0..<4 {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    // With the controls up the page has other insets than when it is turned.
                    guard let self, self.round == round, let web = self.web, web.window != nil, let host = web.superview, !self.model.chrome, !self.model.switching,
                          self.stack?.isBusy != true, UIApplication.shared.applicationState == .active else { return }
                    let stamp = self.edgeStamp(web)
                    if self.failedStamp != stamp { self.edgeFailures = [:] }
                    guard let work = self.model.edgeWork(stamp: stamp, not: self.failedEdges) else { return }
                    let image = await self.picture(of: work, behind: web, in: host)
                    guard self.round == round else { return }
                    guard let image else {
                        // Given up because the reader moved on or the bars came up: that says nothing.
                        guard !self.model.switching, web.window != nil, self.edgeStamp(web) == stamp else { return }
                        self.failedStamp = stamp
                        self.edgeFailures[work.direction, default: 0] += 1
                        continue
                    }
                    guard self.web === web, self.edgeStamp(web) == stamp else { return }
                    self.model.keepEdge(image, for: work, stamp: stamp)
                }
            }
        }

        private func picture(of work: BookReaderModel.EdgeWork, behind web: WKWebView, in host: UIView) async -> UIImage? {
            guard let document = model.edgeDocument(work) else { return nil }
            let config = WKWebViewConfiguration()
            config.setURLSchemeHandler(BookAssetHandler(api: model.app.api, packageRoot: model.app.books.assetRoot), forURLScheme: "novelette-book")
            // It reports its place like any page. Nobody listens.
            config.userContentController.add(WeakHandler(nil), name: "reader")
            let spare = WKWebView(frame: web.frame, configuration: config)
            spare.isOpaque = false
            spare.backgroundColor = .clear
            spare.scrollView.contentInsetAdjustmentBehavior = .never
            spare.scrollView.isScrollEnabled = false
            spare.isUserInteractionEnabled = false
            spare.accessibilityElementsHidden = true
            host.insertSubview(spare, belowSubview: web)
            defer {
                spare.stopLoading()
                config.userContentController.removeScriptMessageHandler(forName: "reader")
                spare.removeFromSuperview()
            }
            let round = self.round
            spare.loadHTMLString(document.html, baseURL: BookWebView.base)
            var ready = false
            for _ in 0..<60 where !ready {
                try? await Task.sleep(nanoseconds: 100_000_000)
                // Turned on or left meanwhile: the memory is wanted back.
                guard web.window != nil, !model.switching, round == self.round else { return nil }
                ready = (try? await spare.evaluateJavaScript("document.readyState === 'complete' && typeof goTo === 'function'")) as? Bool ?? false
            }
            guard ready else { return nil }
            _ = try? await spare.evaluateJavaScript("goTo(\(BookHTML.js(work.resource)), '', \(work.direction > 0 ? 0 : 1), ''); paintHighlights(\(document.highlights)); paintNotes(\(document.notes)); true")
            _ = try? await spare.callAsyncJavaScript(
                "const late = new Promise(r => setTimeout(r, 2000)); await Promise.race([document.fonts ? document.fonts.ready : late, late]); await new Promise(r => setTimeout(r, 250)); return true;",
                arguments: [:], in: nil, contentWorld: .page)
            guard web.window != nil, spare.frame == web.frame, spare.safeAreaInsets == web.safeAreaInsets,
                  let image = try? await spare.takeSnapshot(configuration: nil), !Self.isBlank(image) else { return nil }
            return image
        }

        /// One flat colour: a page that hadn't drawn yet.
        static func isBlank(_ image: UIImage) -> Bool {
            guard let shades = thumb(image), let first = shades.first else { return true }
            return shades.allSatisfy { $0 == first }
        }

        /// Two pictures of the web view show the same page: compared as small grey thumbnails,
        /// which any change of page (different lines of text) tells apart.
        static func samePicture(_ a: UIImage, _ b: UIImage) -> Bool {
            guard let x = thumb(a), let y = thumb(b) else { return false }
            return x == y
        }

        private static func thumb(_ image: UIImage) -> [UInt8]? {
            guard let cg = image.cgImage else { return nil }
            let side = 48
            var bytes = [UInt8](repeating: 0, count: side * side)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                              bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                context.interpolationQuality = .low
                context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
                return true
            }
            return drawn ? bytes : nil
        }

        private var curling = false
        private var curlPager: UIPageViewController?

        /// The web page can't curl, so the curl runs over pictures of the two pages:
        /// snapshot this page, cover the web view with it, move the web view on a page
        /// unseen, snapshot that, and curl from one picture to the other. Then the live
        /// page underneath is uncovered, already in place.
        private func curl(_ dir: Int, in web: WKWebView) async {
            guard !curling, let host = web.superview else { return }
            curling = true
            defer { if curlPager == nil { curling = false; turnWaiting() } }
            model.notePageTurn()
            guard let before = try? await web.takeSnapshot(configuration: nil) else {
                web.evaluateJavaScript("turn(\(dir))", completionHandler: nil); return
            }
            let background = model.app.reader.palette(systemDark: web.traitCollection.userInterfaceStyle == .dark).background
            let cover = UIImageView(image: before)
            cover.backgroundColor = background
            cover.frame = web.frame
            host.insertSubview(cover, aboveSubview: web)
            let moved = (try? await web.callAsyncJavaScript(
                "if (!stepQuiet(dir)) return false; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return true;",
                arguments: ["dir": dir], in: nil, contentWorld: .page)) as? Bool ?? false
            guard moved, let after = try? await web.takeSnapshot(configuration: nil) else {
                // At a section edge the next section loads instead; that has its own transition.
                cover.removeFromSuperview()
                // Moved but not pictured: it is there already.
                if !moved { web.evaluateJavaScript("turn(\(dir))", completionHandler: nil) }
                return
            }
            let pager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
            pager.isDoubleSided = false
            pager.view.frame = web.frame
            pager.view.isUserInteractionEnabled = false
            pager.setViewControllers([SnapshotPage(before, background: background)], direction: .forward, animated: false)
            host.insertSubview(pager.view, aboveSubview: cover)
            cover.removeFromSuperview()
            curlPager = pager
            let forward = (dir > 0) != model.app.reader.rightToLeft
            pager.setViewControllers([SnapshotPage(after, background: background)], direction: forward ? .forward : .reverse, animated: true) { [weak self] _ in
                pager.view.removeFromSuperview()
                self?.curlPager = nil
                self?.curling = false
                self?.turnWaiting()
            }
        }

        /// For the tours: how many taps came through.
        private var taps = 0

        @objc func tapped(_ tap: PageTapRecognizer) {
            taps += 1
            let press = PageTap.press(heldFor: tap.heldFor)
            guard press != .hold, let web, !highlightDown, Date().timeIntervalSince(lastHighlightTap) > 0.4 else { return }
            // A tap with a selection only clears it (WebKit does that); the selection report can
            // land just before or after this tap, so a just-cleared selection counts too.
            if hasSelection || Date().timeIntervalSince(selectionClearedAt) < 0.35 { return }
            guard model.picture == nil, Date().timeIntervalSince(pictureOpened) > 0.6 else { return }
            let p = tap.location(in: web)
            let point = CGPoint(x: p.x / max(web.bounds.width, 1), y: p.y / max(web.bounds.height, 1))
            let picture = Date().timeIntervalSince(pictureTouched) < 0.5
            guard press == .slow, loaded else { return tapped(at: point, in: web, picture: picture) }
            Task { [weak self, weak web] in
                // Whatever the hold started reaches the page before the question does.
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard let web else { return }
                let selected = (try? await web.evaluateJavaScript("(() => { const s = getSelection(); return !!s && !s.isCollapsed; })()")) as? Bool
                // A picture may have opened meanwhile, from this very tap: the page under it stays.
                guard let self, selected != true, !self.hasSelection, !self.highlightDown,
                      Date().timeIntervalSince(self.lastHighlightTap) > 0.4,
                      self.model.picture == nil, Date().timeIntervalSince(self.pictureOpened) > 0.6 else { return }
                self.tapped(at: point, in: web, picture: picture)
            }
        }

        private func tapped(at point: CGPoint, in web: WKWebView, picture: Bool) {
            guard model.hasNotes, loaded else { return tapped(at: point, picture: picture) }
            // The page tells of a finger on a mark by itself, but a busy page only after the tap has
            // turned it. Asked, it answers in a moment.
            web.evaluateJavaScript("noteAt(\(point.x * web.bounds.width), \(point.y * web.bounds.height))") { [weak self] hit, _ in
                if (hit as? Bool) != true { self?.tapped(at: point, picture: picture) }
            }
        }

        private func tapped(at point: CGPoint, picture: Bool) {
            let answer = answerTo(point)
            let turns = !model.panelOpen && (answer.then == .next || answer.then == .previous)
            guard picture, PageTap.waits(onPictureAt: point.x, turns: turns) else {
                if picture { turnedOnPicture = Date() }
                return act(at: point)
            }
            pictureTap?.cancel()
            firstPictureTap = point
            // Longer than the page waits for the second of two, or one that comes late would count as neither.
            let wait: UInt64 = pictureByMouse ? 720_000_000 : 500_000_000
            pictureTap = Task { [weak self] in
                try? await Task.sleep(nanoseconds: wait)
                if !Task.isCancelled { self?.firstPictureTap = nil; self?.act(at: point) }
            }
        }

        private func answerTo(_ point: CGPoint) -> PageTap.Answer {
            let settings = model.app.reader
            let zone: TapZones.Action = settings.mode == .paged ? TapZones.action(at: point, settings) : .chrome
            return PageTap.answer(zone, card: model.ai?.shownCard ?? .none, controls: model.chrome)
        }

        private func act(at point: CGPoint) {
            if model.panelOpen { model.closePanels += 1; return }
            let answer = answerTo(point)
            if answer.closesCard { model.ai?.dismissCard() }
            // The bars animate themselves (the reader's .animation), as the chapter reader's do.
            switch answer.then {
            case .previous?: turnPage(-1)
            case .next?: turnPage(1)
            case .chrome?: model.chrome.toggle()
            case nil: break
            }
        }

        nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

// MARK: Sheets

/// One still page for the book curl.
final class SnapshotPage: UIViewController {
    private let image: UIImage
    private let background: UIColor
    init(_ image: UIImage, background: UIColor) {
        self.image = image
        self.background = background
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func loadView() {
        let view = UIImageView(image: image)
        view.contentMode = .scaleToFill
        view.backgroundColor = background
        self.view = view
    }
}
