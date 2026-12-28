import SwiftUI

// What the book has explained of its world, on a sheet of its own, and what it has left open, which is
// where a returning reader looks: in Catch Up, with all of it a tap further. Everything here is told as
// far as the book has been read, and opens the page that told it. The rules are in Core/BookNotebook.swift.

/// One book's world and questions: from the kept copy at once, then as the server has them. All of it is
/// shown as far as the place says that was last given (`move`), and no answer changes that.
@MainActor
@Observable
final class NotebookSession {
    enum Part: String, CaseIterable {
        case world, questions
        var feature: AIFeature { self == .world ? .world : .openQuestions }
    }

    private let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private var worldShelf = ToldShelf<BookWorld>()
    private var questionShelf = ToldShelf<BookQuestions>()
    private var worldOff = false
    /// The server couldn't be asked for the world just now, and nothing is kept.
    private(set) var failed = false
    /// It answered, only not with the world: signed out there, or in trouble of its own.
    private(set) var refused = false
    /// The newest request of each; an answer to an older one comes too late.
    @ObservationIgnored private var asked: [Part: Int] = [:]
    @ObservationIgnored private var worldOnItsWay = 0

    var world: BookWorld? { worldShelf.shown }
    var questions: BookQuestions? { questionShelf.shown }
    /// Switched off, here or there, or a server without it.
    var worldGone: Bool { worldOff || worldShelf.gone }

    init(bookId: String, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.api = api
        self.store = store
    }

    /// To this place, on or back, from what is on this device. See `ToldShelf.move`.
    func move(ai: BookAIService, position: Int?, revision: String) {
        let off = !ai.on(.world)
        if worldOff != off { worldOff = off }
        if off, failed { failed = false }
        move(.world, \.worldShelf, on: !off, position: position, revision: revision)
        move(.questions, \.questionShelf, on: ai.on(.openQuestions), position: position, revision: revision)
    }

    private func move<Value: ToldSoFar & Equatable>(_ part: Part, _ shelf: ReferenceWritableKeyPath<NotebookSession, ToldShelf<Value>>,
                                                    on: Bool, position: Int?, revision: String) {
        var next = ToldShelf<Value>()
        if on {
            next = self[keyPath: shelf]
            next.move(to: position) {
                let kept = store.read(KeptTold<Value>.self, key: Self.key(part, bookId))
                return kept?.revision == revision ? kept?.value : nil
            }
        } else {
            asked[part, default: 0] += 1
        }
        if self[keyPath: shelf] != next { self[keyPath: shelf] = next }
    }

    /// Asks the server for `parts`. False when it couldn't be reached.
    @discardableResult
    func load(_ parts: [Part] = Part.allCases, ai: BookAIService, position: Int?, revision: String) async -> Bool {
        move(ai: ai, position: position, revision: revision)
        let api = self.api, id = bookId
        var reached = true
        for part in parts where ai.on(part.feature) {
            switch part {
            case .world: reached = await ask(part, \.worldShelf, revision: revision) { try await api.world(id) } && reached
            case .questions: reached = await ask(part, \.questionShelf, revision: revision) { try await api.questions(id) } && reached
            }
        }
        return reached
    }

    private func ask<Value: ToldSoFar & Equatable>(_ part: Part, _ shelf: ReferenceWritableKeyPath<NotebookSession, ToldShelf<Value>>,
                                                   revision: String, _ get: () async throws -> Value) async -> Bool {
        let request = (asked[part] ?? 0) + 1
        asked[part] = request
        if part == .world { worldOnItsWay += 1 }
        defer { if part == .world { worldOnItsWay -= 1 } }
        var answer: Value?, trouble: APIError?
        do { answer = try await get() } catch { trouble = error as? APIError }
        guard asked[part] == request else { return true }
        // As it is now: the place may have moved while the answer was on its way.
        var next = self[keyPath: shelf]
        if let answer {
            next.take(answer)
            store.write(KeptTold(revision: revision, value: answer), key: Self.key(part, bookId))
        } else if trouble?.isNotOffered == true {
            next.leave()
        }
        if self[keyPath: shelf] != next { withAnimation(.snappy) { self[keyPath: shelf] = next } }
        if part == .world {
            let now = answer == nil && world == nil && !worldGone
            if failed != now { failed = now }
            let answered = now && trouble != nil && trouble?.isUnreachable == false && trouble != .timedOut
            if refused != answered { refused = answered }
        }
        return trouble?.isUnreachable != true
    }

    /// The world has been asked for and hasn't been answered.
    var asking: Bool { worldOnItsWay > 0 }

    /// Said in place of a spinner that nobody will end.
    func nothingCame() {
        guard world == nil, !worldGone, !asking, !failed else { return }
        refused = false
        failed = true
    }

    /// Another start: what was here could be from further on.
    func forget() {
        for part in Part.allCases { asked[part, default: 0] += 1 }
        worldShelf = ToldShelf()
        questionShelf = ToldShelf()
        failed = false
    }

    nonisolated private static func key(_ part: Part, _ id: String) -> String { "\(part.rawValue):\(id)" }

    /// With the book's download, so they are there without a connection.
    nonisolated static func keep(_ parts: [Part], of id: String, revision: String, api: APIClient, store: OfflineStore) async {
        if parts.contains(.world), let world = try? await api.world(id) {
            store.write(KeptTold(revision: revision, value: world), key: key(.world, id))
        }
        if parts.contains(.questions), let questions = try? await api.questions(id) {
            store.write(KeptTold(revision: revision, value: questions), key: key(.questions, id))
        }
    }
}

private extension APIError {
    /// Switched off there, or a server without it: nothing to try again for.
    var isNotOffered: Bool { [.status(403), .status(404), .status(501)].contains(self) }
}

// MARK: How this world works

struct BookWorldView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: NotebookSession
    let label: (Int) -> String?
    let reload: () async -> Void
    /// Shows where the book tells it.
    let jump: (PublicationLocator?, Int?) -> Void

    @State private var query = ""
    @State private var searchOpen = false
    @State private var topic: WorldLogic.Topic?
    /// The entries whose earlier versions are unfolded.
    @State private var unfolded: Set<String> = []
    @State private var width: CGFloat = 0

    var body: some View {
        let all = WorldLogic.shown(session.world), topics = WorldLogic.groups(all).map(\.topic)
        // A search is of all of them, whatever was picked before it.
        let searching = !WorldLogic.blank(query)
        let chosen: WorldLogic.Topic? = searching ? nil : topics.first { $0 == topic }
        let groups = WorldLogic.groups(all, query: query).filter { chosen == nil || $0.topic == chosen }
        NavigationStack {
            List {
                Group {
                    if session.world?.status == "writing", !all.isEmpty { Section { writing } }
                    // Not before the width is known: one column would turn into two.
                    if width > 0 { sections(groups) }
                }
                .readerCards()
            }
            .accessibilityIdentifier("world.list")
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .readerSurfaceInside()
            .overlay {
                if all.isEmpty { empty } else if groups.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if topics.count > 1, all.count > 6, !searching { filter(topics, chosen).readerFieldBar() }
            }
            .searchable(text: $query, isPresented: $searchOpen, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search This World")
            .sheetSearchedByKey($searchOpen)
            .navigationTitle(BookAction.world.title(started: true))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("world.done")
                }
            }
            .task {
                await reload()
                // Still being written: looked for again while this is open.
                while session.world?.status == "writing", !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    if !Task.isCancelled { await reload() }
                }
            }
        }
        // At half height there would be room for one entry.
        .toolSheet(half: false)
        .presentationDragIndicator(.visible)
    }

    private func sections(_ groups: [WorldLogic.Group]) -> some View {
        let columns = NotebookLogic.columns(width: width, largeText: typeSize.isAccessibilitySize)
        return ForEach(groups) { group in
            Section {
                ForEach(NotebookLogic.rows(group.entries, columns: columns), id: \.first?.id) { row in
                    SideBySide(items: row, columns: columns) { entry($0) }
                }
            } header: {
                Text(group.topic.title).textCase(nil).accessibilityIdentifier("world.topic.\(group.id)")
            } footer: {
                if group.id == groups.last?.id { footnote }
            }
        }
    }

    private func entry(_ entry: BookWorld.Entry) -> some View {
        let before = WorldLogic.earlier(entry), open = unfolded.contains(entry.id)
        return VStack(alignment: .leading, spacing: 4) {
            Text(entry.name).font(.headline).accessibilityAddTraits(.isHeader)
            Text(entry.text).font(.body).lineSpacing(2).textSelection(.enabled)
            // The text above can be selected, and the button below is as tall as this one: it keeps off both.
            ToldPlace(lead: "Told in", spot: entry.told, label: label, id: "world.\(entry.id).told", over: (8, before.isEmpty ? 14 : 0), jump: jump)
            if !before.isEmpty {
                Button {
                    withAnimation(.snappy) { if open { unfolded.remove(entry.id) } else { unfolded.insert(entry.id) } }
                } label: {
                    HStack(spacing: 6) {
                        Text(WorldLogic.earlierTitle(before.count)).font(.subheadline)
                        Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.weight(.semibold))
                    }
                    // In a button `.secondary` is a pale tint, too pale on sepia.
                    .foregroundStyle(Color.quietText)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .padding(.bottom, -8)
                .accessibilityValue(open ? "Shown" : "Hidden")
                .accessibilityIdentifier("world.\(entry.id).earlier")
                if open {
                    ForEach(Array(before.enumerated()), id: \.offset) { i, version in
                        VStack(alignment: .leading, spacing: 2) {
                            if let name = WorldLogic.oldName(version, of: entry) {
                                Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.quietText)
                            }
                            Text(version.text).font(.subheadline).foregroundStyle(Color.quietText)
                            ToldPlace(lead: "Told in", spot: version.told, label: label, id: "world.\(entry.id).earlier.\(i)", over: (12, 8), jump: jump)
                        }
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) { Capsule().fill(Color.secondary.opacity(0.3)).frame(width: 2) }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("world.entry.\(entry.id)")
    }

    private func filter(_ topics: [WorldLogic.Topic], _ chosen: WorldLogic.Topic?) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                FilterChip(title: "All", active: chosen == nil, id: "world.filter.all") { withAnimation(.snappy) { topic = nil } }
                ForEach(topics) { one in
                    FilterChip(title: one.title, active: chosen == one, id: "world.filter.\(one.rawValue)") {
                        withAnimation(.snappy) { topic = chosen == one ? nil : one }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("world.filter")
    }

    private var writing: some View {
        Text("More is being written.").font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("world.writing")
    }

    private var footnote: some View {
        Text("Only from what you've read. " + RecapLogic.attribution(session.world?.model) + ". AI can make mistakes.").accessibilityIdentifier("world.model")
    }

    @ViewBuilder private var empty: some View {
        if session.world?.status == "writing" {
            Text("This is being written. It comes in here by itself.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .accessibilityIdentifier("world.writing")
        } else if session.world != nil {
            ContentUnavailableView("Nothing Explained Yet", systemImage: BookAction.world.icon,
                                   description: Text("What the book tells of its world comes in here as you finish chapters."))
        } else if session.worldGone {
            ContentUnavailableView("Not Available", systemImage: BookAction.world.icon,
                                   description: Text("It is switched off, or this server doesn't have it."))
        } else if session.failed {
            ContentUnavailableView {
                Label("Can't Show This Now", systemImage: "wifi.exclamationmark")
            } description: {
                Text(session.refused ? "The server couldn't give an answer for this page, and nothing is saved here." : "The server can't be reached, and nothing for this page is saved here.")
                    .accessibilityIdentifier("world.error")
            } actions: {
                Button("Try Again") { Task { await reload() } }.glassButton().accessibilityIdentifier("world.retry")
            }
        } else {
            // Whoever was asking may have been overtaken: still here after a while, it asks itself. Not while
            // an answer is on its way, which a newer question would only throw away.
            ProgressView().task {
                var tries = 0
                while (try? await Task.sleep(nanoseconds: 4_000_000_000)) != nil {
                    guard !session.asking else { continue }
                    await reload()
                    tries += 1
                    // Nothing could even be asked: the place is still waiting for a connection.
                    if tries == 3 { session.nothingCame() }
                }
            }
        }
    }
}

// MARK: Still open

/// Catch Up's part of it: the newest questions, and the way to all of them.
struct OpenQuestions: View {
    let questions: BookQuestions
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        Section {
            if questions.stillOpen.isEmpty {
                Text("Nothing is open right now.").font(.subheadline).foregroundStyle(.secondary)
            }
            if questions.endsOpen { LeftOpenLine(count: questions.stillOpen.count).listRowSeparator(.hidden, edges: .bottom) }
            ForEach(questions.stillOpen.prefix(QuestionLogic.first)) { QuestionRow(question: $0, label: label, jump: jump) }
            if let more = QuestionLogic.more(questions) {
                NavigationLink {
                    AllQuestions(questions: questions, label: label, jump: jump)
                } label: {
                    Text(more).frame(minHeight: 28)
                }
                .accessibilityIdentifier("questions.all")
            }
        } header: {
            Text(CatchUpLogic.Part.open.title).textCase(nil).accessibilityIdentifier("catchup.open")
        } footer: {
            Text((questions.endsOpen ? "What the book asked, and never answered. " : "What the book has asked so far, and not answered. ") + RecapLogic.attribution(questions.model) + ".")
        }
    }
}

private struct AllQuestions: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let questions: BookQuestions
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void
    @State private var unfolded = false
    @State private var width: CGFloat = 0

    var body: some View {
        let columns = NotebookLogic.columns(width: width, largeText: typeSize.isAccessibilitySize)
        let open = questions.stillOpen, settled = questions.settled
        List {
            Group {
                if width > 0, !open.isEmpty {
                    Section {
                        ForEach(NotebookLogic.rows(open, columns: columns), id: \.first?.id) { row in
                            SideBySide(items: row, columns: columns) { QuestionRow(question: $0, label: label, jump: jump) }
                        }
                    } header: {
                        if questions.endsOpen { LeftOpenLine(count: open.count).textCase(nil) }
                    } footer: {
                        if settled.isEmpty { footnote }
                    }
                }
                if width > 0, !settled.isEmpty {
                    Section {
                        if unfolded || open.isEmpty {
                            ForEach(NotebookLogic.rows(settled, columns: columns), id: \.first?.id) { row in
                                SideBySide(items: row, columns: columns) { AnsweredRow(question: $0, label: label, jump: jump) }
                            }
                        }
                    } header: {
                        if open.isEmpty { Text("Answered").textCase(nil) } else { fold(settled.count) }
                    } footer: {
                        footnote
                    }
                }
            }
            .readerCards()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .readerSurfaceInside()
        .navigationTitle(CatchUpLogic.Part.open.title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("questions.list")
    }

    private var footnote: some View {
        Text("Only from what you've read. " + RecapLogic.attribution(questions.model) + ". AI can make mistakes.")
    }

    private func fold(_ count: Int) -> some View {
        Button {
            withAnimation(.snappy) { unfolded.toggle() }
        } label: {
            HStack(spacing: 8) {
                Text("Answered").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text("\(count)").font(.caption).foregroundStyle(.secondary)
                Image(systemName: unfolded ? "chevron.down" : "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityValue(unfolded ? "Shown" : "Hidden")
        .accessibilityIdentifier("questions.answered")
    }
}

/// Over questions of a finished book that it ends without answering.
private struct LeftOpenLine: View {
    let count: Int

    var body: some View {
        Text(QuestionLogic.leftTitle(count))
            .font(.footnote)
            .foregroundStyle(Color.quietText)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("questions.left")
    }
}

private struct QuestionRow: View {
    let question: BookQuestions.Open
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(question.text).font(.body)
            ToldPlace(lead: "Raised in", spot: question.raised, label: label, id: "question.\(question.id).raised", jump: jump)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question.\(question.id)")
    }
}

private struct AnsweredRow: View {
    let question: BookQuestions.Answered
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 2) {
                Text(question.text).font(.subheadline.weight(.semibold))
                Text(question.answer).font(.body)
            }
            // Beside each other where both names fit, else close under each other: the first takes its
            // tap area from above it, the second from below.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) {
                    answered().fixedSize(horizontal: true, vertical: false)
                    raised().fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 0) {
                    answered(reach: (22, 5), over: (22, 0))
                    raised(reach: (9, 18), over: (0, 18))
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("question.\(question.id)")
    }

    private func answered(reach: ToldPlace.Edges = (14, 14), over: ToldPlace.Edges = (14, 14)) -> ToldPlace {
        ToldPlace(lead: "Answered in", spot: question.answeredAt, label: label, id: "question.\(question.id).answered", reach: reach, over: over, jump: jump)
    }
    private func raised(reach: ToldPlace.Edges = (14, 14), over: ToldPlace.Edges = (14, 14)) -> ToldPlace {
        ToldPlace(lead: "Raised in", spot: question.raised, label: label, id: "question.\(question.id).raised", reach: reach, over: over, jump: jump)
    }
}

// MARK: Pieces

private extension Color {
    /// Second to the text beside it, and still easy to read on every page colour.
    static let quietText = Color.primary.opacity(0.72)
}

/// Where the book says it: opens the page there, with the way back. A small line with a tap area of
/// 44 points: `reach` is how far that goes beyond the line, and `over` how much of it lies over what is
/// around, taking no room of its own.
private struct ToldPlace: View {
    typealias Edges = (top: CGFloat, bottom: CGFloat)
    let lead: String
    let spot: BookClues.Spot
    let label: (Int) -> String?
    let id: String
    var reach: Edges = (14, 14)
    var over: Edges = (14, 14)
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        Button { jump(spot.locator, spot.position) } label: {
            HStack(spacing: 5) {
                Text(name.map { "\(lead) \($0)" } ?? "Show the Passage").multilineTextAlignment(.leading)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
            }
            .font(.footnote)
            .foregroundStyle(Color.accentColor)
            .padding(.top, reach.top)
            .padding(.bottom, reach.bottom)
            .contentShape(Rectangle())
        }
        // Each place of a row is a button of its own.
        .buttonStyle(.borderless)
        .padding(.top, -over.top)
        .padding(.bottom, -over.bottom)
        .accessibilityHint("Opens the passage. Your place is kept.")
        .accessibilityIdentifier(id)
    }

    private var name: String? {
        let own = spot.section?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return own.isEmpty ? label(spot.position) : own
    }
}

/// One row of a list with as many entries as it has columns, all as wide.
private struct SideBySide<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let columns: Int
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            ForEach(items) { content($0).frame(maxWidth: .infinity, alignment: .topLeading) }
            ForEach(0..<max(0, columns - items.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1).accessibilityHidden(true) }
        }
    }
}

// MARK: Good places to stop

/// One open book's scene ends: from this device at once, the rest as reading goes on.
@MainActor
final class StopsSession {
    private let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private var shelf: SceneStopShelf
    private var reach = StopReach()

    init(bookId: String, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.api = api
        self.store = store
        shelf = store.read(SceneStopShelf.self, key: Self.key(bookId)) ?? SceneStopShelf()
    }

    nonisolated private static func key(_ id: String) -> String { "stops:\(id)" }

    /// The server has the place in this section, and answers for that. True when there are others than before.
    func reach(position: Int) async -> Bool {
        guard reach.next(position: position, has: shelf.has(position)) else { return false }
        do {
            let fresh = try await api.stops(bookId)
            var now = shelf
            now.take(fresh, reading: position)
            guard now != shelf else { return false }
            shelf = now
            store.write(now, key: Self.key(bookId))
            return true
        } catch {
            // Only without a connection is it worth asking again with the next page. Any other trouble,
            // or a server without them, waits its time.
            if (error as? APIError)?.isUnreachable == true { reach.missed() }
            return false
        }
    }

    /// For the page's script, which alone gets to see the words.
    func script(for sections: [PublicationReadingOrderItem]) -> String {
        let list = sections.flatMap { item in
            shelf.stops.filter { $0.position == item.position }.map { stop -> [String: Any] in
                var one: [String: Any] = ["resource": item.resource.id, "anchor": stop.anchor]
                if let at = stop.fraction(of: item.resource.textLength) { one["at"] = at }
                return one
            }
        }
        let json = (try? JSONSerialization.data(withJSONObject: list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return "setStops(\(json))"
    }

    /// With the book's download.
    nonisolated static func keep(_ id: String, api: APIClient, store: OfflineStore) async {
        guard let stops = try? await api.stops(id), !stops.isEmpty else { return }
        store.write(SceneStopShelf(all: stops), key: key(id))
    }
}

/// What the page's foot says while the controls are away: the pages left, and a good place to stop
/// before that.
struct PageFootLine: View {
    let left: String?
    let stop: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                pages
                if left != nil, stop != nil { Text("·").accessibilityHidden(true) }
                place
            }
            // No room for both: the nearer of the two.
            if stop != nil { place } else { pages }
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var pages: some View {
        if let left { Text(left).lineLimit(1).fixedSize().accessibilityIdentifier("book.pagesLeft") }
    }

    @ViewBuilder private var place: some View {
        if let stop { Text(stop).lineLimit(1).fixedSize().accessibilityIdentifier("book.stop") }
    }
}

// MARK: Following the reader

/// Keeps both up with the open book. What is shown goes with the place at once; the server is asked as the
/// book opens and when it has the place in a new section (`askTold`), and here as soon as one is switched on.
struct NotebookFollows: ViewModifier {
    @Environment(AppModel.self) private var app
    let model: BookReaderModel?

    func body(content: Content) -> some View {
        content
            .task(id: "\(model?.placePosition ?? -1) \(model?.finished == true) \(app.ai.on(.world)) \(app.ai.on(.openQuestions))") {
                model?.placeNotebook()
            }
            .onChange(of: model?.finished == true) { _, _ in model?.askTold() }
            .onChange(of: app.ai.on(.world)) { _, on in switched(.world, on) }
            .onChange(of: app.ai.on(.openQuestions)) { _, on in switched(.questions, on) }
            .onChange(of: app.ai.on(.stops)) { _, on in
                // Off, the page stops looking for them.
                model?.paintStops()
                // Only once the server has the place too (see askTold).
                if on { model?.askTold() }
            }
    }

    private func switched(_ part: NotebookSession.Part, _ on: Bool) {
        guard on, let model, model.isShown else { return }
        Task { await model.loadNotebook([part]) }
    }
}
