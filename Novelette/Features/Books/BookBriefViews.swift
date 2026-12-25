import SwiftUI

// "I'm Lost", "After the Last Page" and "What to Read Next": one tap asks the server for a text,
// which arrives in its sheet; and "Who Is This?", the card for a name selected in a book.

/// One of the three texts: asked for, waited on, and kept while its book (or the shelf) is open.
@MainActor
@Observable
final class BriefSession {
    let kind: BriefKind
    private let api: APIClient
    private let store: OfflineStore
    /// Where the last text is kept, so it opens at once and offline. nil keeps none.
    private let key: String?

    private(set) var brief: BookBrief?
    private(set) var working = false
    private(set) var error: APIError?
    private(set) var message: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(kind: BriefKind, key: String?, api: APIClient, store: OfflineStore) {
        self.kind = kind
        self.key = key
        self.api = api
        self.store = store
    }

    /// Asks. A text already here stays on screen until the new one is written.
    func start(_ submit: @escaping @MainActor () async throws -> BookBrief) {
        guard !working else { return }
        if brief == nil, let key { brief = store.read(BookBrief.self, key: key) }
        working = true
        error = nil
        message = nil
        task = Task { [weak self] in await self?.run(submit) }
    }

    static func afterword(_ bookId: String, app: AppModel) -> BriefSession {
        BriefSession(kind: .afterword, key: "brief-afterword:\(bookId)", api: app.api, store: app.store)
    }

    func startAfterword(_ bookId: String) {
        let api = self.api
        start { try await api.afterword(publicationId: bookId) }
    }

    func reset() {
        task?.cancel()
        task = nil
        brief = nil
        working = false
        error = nil
        message = nil
    }

    private func run(_ submit: @escaping @MainActor () async throws -> BookBrief) async {
        defer { if !Task.isCancelled { working = false } }
        do {
            var latest = try await submit()
            let limit = Date().addingTimeInterval(600)
            while AskLogic.isPending(latest.status), !Task.isCancelled, Date() < limit {
                await api.live.wait(for: latest.id, polling: 2)
                guard !Task.isCancelled else { return }
                do { latest = try await api.brief(id: latest.id) } catch let e as APIError where !e.isOffline {
                    throw e
                } catch {}
            }
            guard !Task.isCancelled else { return }
            guard latest.isDone else {
                message = BriefLogic.message(for: .status(500), kind: kind)
                return
            }
            withAnimation(.snappy) { brief = latest }
            if let key { store.write(latest, key: key) }
        } catch let e as APIError {
            guard !Task.isCancelled else { return }
            error = e
            message = BriefLogic.message(for: e, kind: kind)
            // The server took it back (no longer finished, turned off): the kept copy goes too.
            if e == .status(409) || e == .status(403) { brief = nil }
        } catch {}
    }
}

/// The text in its parts, or that it is being written, or why there is none.
struct BriefSheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: BriefSession
    let start: () -> Void
    /// Offered when the server says the book isn't finished: the reader may say it is.
    var markFinished: (() -> Void)? = nil
    /// The reader's own theories, under the ending.
    var theories: AfterwordTheories? = nil

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if let parts = session.brief?.parts, !parts.isEmpty {
                        ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                            Section {
                                ForEach(Array(BriefLogic.lines(part.text).enumerated()), id: \.offset) { _, line in
                                    BriefLineView(line: line)
                                }
                            } header: {
                                Text(part.title).textCase(nil).accessibilityIdentifier("brief.part.\(index)")
                            } footer: {
                                if index == parts.count - 1, let brief = session.brief { BriefFooter(brief: brief, kind: session.kind) }
                            }
                        }
                        if let theories { theories }
                    }
                }
                .readerCards()
            }
            // The ending has been told: how the theories turned out may be too.
            .task(id: session.brief != nil) {
                if session.brief != nil { await theories?.session.openedAfterTheEnd() }
            }
            .accessibilityIdentifier("brief.list")
            .overlay { if session.brief == nil { BriefStatus(session: session, start: start, markFinished: markFinished) } }
            .readerSurfaceInside()
            .navigationTitle(session.kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("brief.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .answersOnScreen(session.kind.serverName)
        .onAppear(perform: start)
    }
}

struct BriefLineView: View {
    let line: BriefLogic.Line

    var body: some View {
        Group {
            switch line {
            case .paragraph(let text): Text(text)
            case .item(nil, let text): Text(text)
            case .item(let lead?, let text):
                VStack(alignment: .leading, spacing: 2) {
                    Text(lead).font(.headline)
                    Text(text).font(.subheadline)
                }
            }
        }
        .lineSpacing(3)
        .textSelection(.enabled)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("brief.line")
    }
}

struct BriefFooter: View {
    let brief: BookBrief
    let kind: BriefKind

    var body: some View {
        Text("\(BriefLogic.attribution(brief)). \(kind.basis)")
            .accessibilityIdentifier("brief.model")
    }
}

/// While there is no text yet: a spinner with what is happening, or the reason and what to do.
struct BriefStatus: View {
    let session: BriefSession
    let start: () -> Void
    var markFinished: (() -> Void)? = nil

    var body: some View {
        if let message = session.message {
            ContentUnavailableView {
                Label(session.error == .status(409) && session.kind == .afterword ? "Not Finished Yet" : "Nothing to Show",
                      systemImage: session.error?.isOffline == true ? "wifi.exclamationmark" : "sparkles")
            } description: {
                Text(message).accessibilityIdentifier("brief.error")
            } actions: {
                if session.error == .status(409), let markFinished {
                    Button("Mark as Finished", action: markFinished).glassButton().accessibilityIdentifier("brief.finish")
                } else if session.error != .status(403) {
                    Button("Try Again", action: start).glassButton().accessibilityIdentifier("brief.retry")
                }
            }
        } else {
            VStack(spacing: 12) {
                ProgressView()
                Text(session.kind.working).font(.subheadline)
                Text("Usually under a minute.").font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding()
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("brief.working")
        }
    }
}

// MARK: After the last page

/// On a finished book's page.
struct AfterwordRow: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: "text.book.closed")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(BriefKind.afterword.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                    Text("The ending explained, and the hints along the way").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bookdetail.afterword")
    }
}

/// Over the last page when the reader turns past it: mark the book finished, go on to the next
/// volume, and After the Last Page where that is on. Nothing of the ending is told until asked.
struct EndCard: View {
    let model: BookReaderModel
    let read: () -> Void
    let next: (Publication) -> Void
    /// What to Read Next, where no next volume is waiting; nil when it isn't offered.
    var choose: (() -> Void)? = nil
    let leave: () -> Void
    let close: () -> Void

    var body: some View {
        let nextPick = SeriesLogic.nextVolume(after: model.book, in: model.app.publications)
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("The End", systemImage: "text.book.closed").font(.headline)
                    Spacer()
                    CardCloseButton(id: "afterword.close", action: close)
                }
                if model.finished {
                    Label("Finished", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                        .accessibilityIdentifier("end.finished")
                } else {
                    wide("Mark as Finished", id: "end.finish") { Task { await model.markFinished() } }
                        .glassProminentButton()
                        .disabled(model.finishing)
                    if let error = model.finishError {
                        Text(error).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("end.error")
                    }
                }
                if let nextPick {
                    if let missing = nextPick.missingNotice {
                        Text(missing)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("end.next.missing")
                    }
                    wide(nextPick.buttonTitle, id: "end.next") { next(nextPick.book) }.glassButton()
                } else if let choose {
                    wide(BriefKind.nextRead.title, id: "end.choose", action: choose).glassButton()
                }
                if model.offerAfterword {
                    Text("The ending explained, the hints that led to it, and what's left open.")
                        .font(.footnote).foregroundStyle(.secondary)
                    wide(BriefKind.afterword.title, id: "afterword.read", action: read).glassButton()
                }
                wide("Close the Book", id: "end.close", action: leave).glassButton()
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: 620, alignment: .leading)
            .glassSurface(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("afterword.offer")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func wide(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 2)
        }
        .accessibilityIdentifier(id)
    }
}

/// The close button of a card over the page: a small circle with a full-size target around it.
struct CardCloseButton: View {
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.footnote.weight(.semibold))
                .frame(width: 30, height: 30)
                .glassSurface(in: Circle(), interactive: true)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier(id)
    }
}

// MARK: What to read next

struct NextReadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    var openBook: ((Publication) -> Void)? = nil

    var body: some View {
        let session = app.shelves.nextRead
        NavigationStack {
            List {
                Group {
                if let brief = session.brief {
                    if session.working {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("Finding other suggestions…").font(.subheadline).foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("next.working")
                        }
                    } else if let message = session.message {
                        Section { Text(message).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("next.error") }
                    }
                    if let verdict = brief.parts?.first {
                        Section(verdict.title) { Text(verdict.text).accessibilityIdentifier("next.verdict") }
                    }
                    Section {
                        ForEach(brief.books ?? []) { pick in row(pick) }
                    } footer: {
                        BriefFooter(brief: brief, kind: .nextRead)
                    }
                }
                }
                .readerCards()
            }
            .accessibilityIdentifier("next.list")
            .overlay { if session.brief == nil { BriefStatus(session: session, start: { app.shelves.compareNext() }) } }
            .answersOnScreen(BriefKind.nextRead.serverName)
            .navigationTitle(BriefKind.nextRead.title)
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { app.shelves.compareNext(again: true) } label: { Label("New Suggestions", systemImage: "arrow.clockwise") }
                        .disabled(session.working || session.brief == nil)
                        .accessibilityIdentifier("next.again")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("next.done")
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { app.shelves.compareNext() }
    }

    private func row(_ pick: BookBrief.Pick) -> some View {
        let book = app.shelves.book(pick.publicationId)
        return Button {
            guard let book else { return }
            dismiss()
            openBook?(book)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Color.clear.frame(width: 64, height: 96)
                    .overlay { CoverImage(url: book?.cover ?? pick.cover, title: pick.title) }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(pick.title).font(.headline)
                    let meta = [pick.author, BriefLogic.readingTime(pick.estHours)].compactMap { $0 }.joined(separator: " · ")
                    if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary) }
                    Text(pick.why).font(.subheadline)
                    if let caution = pick.caution, !caution.isEmpty {
                        Label(caution, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .accessibilityIdentifier("next.book.\(pick.publicationId)")
    }
}

// MARK: New recommendations

/// The request for a new set of recommendations: kept on the shelves, so leaving the page or
/// closing the app doesn't lose it (the server goes on, and says how it went).
@MainActor
@Observable
final class RecommendationsRefresher {
    private let api: APIClient
    private(set) var latest: RecommendationsRefresh?
    private(set) var working = false
    private(set) var message: String?
    /// A new list has arrived.
    @ObservationIgnored var arrived: (() async -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(api: APIClient) { self.api = api }

    var updatedLine: String? { RefreshLogic.updated(latest?.updatedAt) }

    func start() {
        guard !working else { return }
        working = true
        message = nil
        task = Task { [weak self] in
            guard let self else { return }
            do { await self.follow(try await self.api.refreshRecommendations()) } catch {
                guard !Task.isCancelled else { return }
                self.message = RefreshLogic.message(for: (error as? APIError) ?? .status(500))
                self.working = false
            }
        }
    }

    /// Picks up a request still under way, here or from another device.
    func check() async {
        guard !working, let state = try? await api.recommendationsRefresh(), !working else { return }
        latest = state
        guard state.isWorking else { return }
        working = true
        task = Task { [weak self] in await self?.follow(state) }
    }

    func reset() {
        task?.cancel()
        task = nil
        latest = nil
        working = false
        message = nil
    }

    private func follow(_ first: RecommendationsRefresh) async {
        var state = first
        let limit = Date().addingTimeInterval(900)
        while state.isWorking, Date() < limit {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            if let next = try? await api.recommendationsRefresh() { state = next }
        }
        guard !Task.isCancelled else { return }
        latest = state
        if state.state == "done" { await arrived?() } else { message = RefreshLogic.failed }
        guard !Task.isCancelled else { return }
        withAnimation(.snappy) { working = false }
    }
}

/// "New Picks" at the top of the recommendations page.
struct RecommendationsRefreshRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let refresher: RecommendationsRefresher

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    statusText
                    actionControl
                }
            } else {
                HStack(spacing: 10) {
                    statusText
                    Spacer(minLength: 8)
                    actionControl
                }
            }
            if let message = refresher.message {
                Text(message).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("discover.refresh.error")
            }
        }
        .padding(.vertical, 2)
    }

    private var statusText: some View {
        VStack(alignment: .leading, spacing: 2) {
            if refresher.working {
                Text("Choosing new books…").font(.subheadline.weight(.medium))
                Text("You can leave this page.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(refresher.updatedLine ?? "Picked for you").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("discover.updated")
    }

    @ViewBuilder private var actionControl: some View {
        if refresher.working {
            ProgressView().accessibilityIdentifier("discover.working")
        } else {
            Button {
                refresher.start()
            } label: {
                Text("New Picks")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderless)
            .accessibilityIdentifier("discover.refresh")
        }
    }
}

// MARK: Who is this?

/// The card for a name selected in the book: who that is, from the parts already read. Works
/// from what the book loaded when it opened, so it needs no connection.
struct WhoIsThisSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selection: BookSelection
    let ai: BookAISession
    /// The contents' name for a spine position.
    let label: (Int) -> String?
    var surface: Color? = nil
    /// For someone the list doesn't have yet; nil where these aren't offered.
    var explainThis: (() -> Void)? = nil
    var ask: (() -> Void)? = nil
    /// Room for someone new: a few lines and the two buttons under them.
    private static let low = PresentationDetent.height(380)
    @State private var detent = low

    var body: some View {
        let match = WhoLogic.find(selection.text, in: ai.who?.items ?? [])
        NavigationStack {
            List {
                Group {
                    if ai.whoState == .ready, case .found(let people) = match {
                        Section {
                            ForEach(people, id: \.name) { person in card(person) }
                        } header: {
                            if people.count > 1 { Text("It could be any of these").textCase(nil) }
                        } footer: {
                            Text("Only from the chapters you've finished. \(RecapLogic.attribution(ai.who?.model)); it can make mistakes.")
                        }
                    }
                }
                .readerCards()
            }
            .accessibilityIdentifier("whois.list")
            .overlay {
                if ai.whoState != .ready || !isFound(match) {
                    let words = explain(match)
                    ContentUnavailableView {
                        Label(words.title, systemImage: "person.crop.circle.badge.questionmark")
                    } description: {
                        Text(words.text).accessibilityIdentifier("whois.unknown")
                    } actions: {
                        if canAskInstead(match) {
                            HStack(spacing: 10) {
                                if let explainThis {
                                    Button("Explain This", action: explainThis).glassButton().accessibilityIdentifier("whois.explain")
                                }
                                if let ask {
                                    Button("Ask the Book", action: ask).glassButton().accessibilityIdentifier("whois.ask")
                                }
                            }
                        }
                    }
                }
            }
            .readerSurfaceInside()
            .navigationTitle("Who Is This?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("whois.done")
                }
            }
            .task { await ai.loadRelations() }
        }
        .presentationDetents([Self.low, .large], selection: $detent)
    }

    private func isFound(_ match: WhoLogic.Match) -> Bool {
        if case .found = match { return true }
        return false
    }

    /// Someone new in this chapter, or a book whose first one isn't finished.
    private func canAskInstead(_ match: WhoLogic.Match) -> Bool {
        match == .unknown && (ai.whoState == .ready || ai.whoState == .nothingRead || ai.whoState == .notYet)
    }

    private func explain(_ match: WhoLogic.Match) -> (title: String, text: String) {
        switch ai.whoState {
        case .loading: return ("Looking…", "The names in this book are loading.")
        case .offline: return ("Can't Look This Up", "The names haven't been saved on this device yet, and you can't connect right now.")
        case .failed: return ("Can't Look This Up", "The names couldn't be loaded right now.")
        case .nothingRead: return ("Too Early to Say", "Names are gathered from the chapters you've finished, and you're still in the first.")
        case .notYet: return ("Not Written Yet", "The names in this book are still being gathered.")
        case .ready:
            if match == .notAName { return ("No Name Selected", "Select just a name and try again.") }
            return ("Someone New", WhoLogic.notMet(selection.text))
        }
    }

    private func card(_ person: PublicationWho.Item) -> some View {
        Group {
            VStack(alignment: .leading, spacing: 4) {
                Text(person.name).font(.title3.weight(.semibold))
                if let description = person.description, !description.isEmpty { Text(description).font(.body) }
                if let line = RecapLogic.appearanceLine(person, label: label) {
                    Text(line).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("whois.person.\(person.name)")
            if let relations = ai.relations, RelationsLogic.hasConnections(for: person.name, in: relations) {
                NavigationLink {
                    CharacterConnectionsView(person: person.name, relations: relations, label: label, surface: surface)
                        .onAppear { detent = .large }
                } label: {
                    Label("Connections", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .accessibilityIdentifier("whois.connections.\(person.name)")
            }
        }
    }
}
