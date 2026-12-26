import SwiftUI

// Ask: one conversation about the book that reads like Messages, about what has been read so far.
// Every answer carries its passages, and what was asked before stays in it by its date.

/// One book's conversation. The server keeps it for every device; this one keeps a copy to read
/// offline, along with the words not sent yet.
@MainActor
@Observable
final class TalkSession {
    let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    /// The reader's place, for what the kept copy may show.
    private let place: () -> (position: Int?, finished: Bool)

    private struct Saved: Codable { var turns: [TalkTurn]; var finished: Bool }

    private(set) var turns: [TalkTurn] = []
    private(set) var hidden = 0
    private(set) var finished = false
    private(set) var full = false
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var loadError: String?
    private(set) var sending = false
    private(set) var sendError: String?
    /// The server hasn't the conversation (an older one, or its AI is off).
    private(set) var missing = false
    var draft = AskDraft() { didSet { if draft != oldValue { sendError = nil; store.write(draft, key: draftKey) } } }
    /// An answer that arrived with the conversation closed, for the banner over the page.
    private(set) var unseen: TalkTurn?
    /// The entry a passage was opened from: coming back, the conversation is there again.
    @ObservationIgnored var left: String?

    @ObservationIgnored private var open = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var sent: Set<String> = []
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var bannerTimer: Task<Void, Never>?
    @ObservationIgnored private var glance = AnswerGlance()

    init(bookId: String, api: APIClient, store: OfflineStore, place: @escaping () -> (position: Int?, finished: Bool)) {
        self.bookId = bookId
        self.api = api
        self.store = store
        self.place = place
        draft = keptDraft
        finished = place().finished
    }

    private var draftKey: String { "ask-draft:\(bookId)" }
    /// With the words kept from when it was Talk About the Book.
    private var keptDraft: AskDraft {
        store.read(AskDraft.self, key: draftKey) ?? AskDraft(store.read(String.self, key: "talk-draft:\(bookId)") ?? "")
    }

    var waiting: Bool { turns.contains(where: \.isPending) }
    /// Where the reader is now, for what may be shown.
    var placeNow: (position: Int?, finished: Bool) { place() }

    /// Asked here and not looked at since. Kept across launches: an answer stays new until the
    /// conversation is opened, however long the banner was missed for.
    private(set) var unread: [String] = []
    private var unreadKey: String { "talk-unread:\(bookId)" }
    var hasNew: Bool { turns.contains { unread.contains($0.id) && $0.isDone } }

    /// Read from the disk each time: the book's page and its reader each have a session.
    private func markUnread(_ change: (inout [String]) -> Void) {
        let before = store.read([String].self, key: unreadKey) ?? []
        unread = before
        change(&unread)
        if unread != before { store.write(unread, key: unreadKey) }
    }

    /// With the conversation open, everything that has settled has been seen.
    private func markSeen() {
        guard open else { return }
        let settled = Set(turns.filter { !$0.isPending }.map(\.id))
        markUnread { $0.removeAll(where: settled.contains) }
    }

    /// The banner's close button: read enough of it to say no.
    func closeBanner() {
        if let id = unseen?.id { markUnread { $0.removeAll { $0 == id } } }
        dismissBanner()
    }

    func setOpen(_ now: Bool) {
        open = now
        guard now else {
            draft.closed()
            if let id = glance.closed(), !closed, let turn = turns.first(where: { $0.id == id && $0.isDone }) {
                markUnread { if !$0.contains(id) { $0.append(id) } }
                announce(turn)
            }
            return
        }
        missing = false
        dismissBanner()
        markSeen()
        // Watch from close up: the slower wait of a closed sheet may have just begun.
        poller?.cancel()
        poller = nil
        Task { await load() }
    }

    /// The book is open: an answer still being written when it was closed is waited for, and one
    /// that came meanwhile is told of.
    func resume() async {
        markUnread { _ in }
        let saved = store.read(Saved.self, key: "talk:\(bookId)")
        guard !unread.isEmpty || saved?.turns.contains(where: \.isPending) == true else { return }
        await load()
        guard loaded, !closed, !open else { return }
        // Put away with the place, or deleted elsewhere.
        let here = Set(turns.map(\.id))
        markUnread { $0.removeAll { !here.contains($0) } }
        if let answered = turns.last(where: { unread.contains($0.id) && $0.isDone }) { announce(answered) }
    }

    func load() async {
        guard !loading, !closed else { return }
        loading = true
        defer { loading = false }
        let here = place(), before = sent
        // What this device kept goes no further than the place it is at now, from the start: the
        // book may have been started over since.
        let kept = turns.isEmpty ? store.read(Saved.self, key: "talk:\(bookId)")?.turns ?? [] : turns
        let shown = TalkLogic.visible(kept, position: here.position, finished: here.finished)
        if shown != turns { turns = shown }
        do {
            apply(try await api.talk(publicationId: bookId), sentBefore: before)
            loaded = true
            loadError = nil
        } catch is CancellationError {
        } catch APIError.status(let code) where code == 404 || code == 501 {
            (missing, loadError) = (true, nil)
        } catch {
            loadError = TalkLogic.message(for: (error as? APIError) ?? .status(500))
        }
        poll()
    }

    /// `sentBefore`: what had been said when the list was asked for. One of those missing from it
    /// is held back or gone, not late.
    private func apply(_ thread: TalkThread, sentBefore: Set<String>) {
        let awaited = Set(turns.filter(\.isPending).map(\.id))
        turns = TalkLogic.merge(thread.turns ?? [], here: turns, sentSince: sent.subtracting(sentBefore))
        hidden = thread.hidden ?? 0
        finished = thread.finished ?? false
        full = TalkLogic.full(thread)
        keep()
        markSeen()
        // The list brought it before the next look at the question did.
        if let answered = turns.last(where: { awaited.contains($0.id) && $0.isDone }) { came(answered) }
    }

    private func keep() { store.write(Saved(turns: turns, finished: finished), key: "talk:\(bookId)") }

    func send() async {
        guard let question = AskLogic.validate(draft.text), !sending, !waiting, !closed else { return }
        sending = true
        sendError = nil
        defer { sending = false }
        do {
            let turn = try await api.say(publicationId: bookId, question: question)
            guard !closed else { return }
            sent.insert(turn.id)
            left = nil
            markUnread { $0.append(turn.id) }
            withAnimation(.snappy) { turns.append(turn) }
            wasSent(question)
            keep()
            poll()
        } catch is CancellationError {
        } catch {
            sendError = TalkLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    /// The field's words are on their way: whatever was typed since stays.
    func wasSent(_ question: String) {
        if AskLogic.validate(draft.text) == question { draft.sent() }
    }

    func retry(_ turn: TalkTurn) async {
        do {
            replace(try await api.retryTalk(id: turn.id))
            markUnread { if !$0.contains(turn.id) { $0.append(turn.id) } }
            poll()
        } catch {
            sendError = TalkLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    func delete(_ turn: TalkTurn) async {
        do {
            try await api.deleteTalkTurn(id: turn.id)
            sent.remove(turn.id)
            withAnimation(.snappy) { turns.removeAll { $0.id == turn.id } }
            full = false
            keep()
        } catch {
            sendError = TalkLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    func startOver() async {
        do {
            try await api.deleteTalk(publicationId: bookId)
            sent = []
            left = nil
            withAnimation(.snappy) { turns = [] }
            hidden = 0
            full = false
            keep()
        } catch {
            sendError = TalkLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    /// Whether the banner over the page will say that this one is answered.
    func announces(_ id: String) -> Bool { !closed && turns.contains { $0.id == id && $0.isPending } }

    func dismissBanner() {
        bannerTimer?.cancel()
        if unseen != nil { withAnimation(.snappy) { unseen = nil } }
    }

    /// The book is on screen again.
    func reopen() {
        guard closed else { return }
        closed = false
        // Written on from the book's page or from the reader, whichever was open last.
        draft = keptDraft
        markUnread { _ in }
        poll()
    }

    func close() {
        closed = true
        poller?.cancel()
        poller = nil
        bannerTimer?.cancel()
    }

    private func replace(_ turn: TalkTurn) {
        guard let i = turns.firstIndex(where: { $0.id == turn.id }) else { return }
        withAnimation(.snappy) { turns[i] = turn }
        keep()
        markSeen()
    }

    /// Asks after the answer until it is in: often while the conversation shows, now and then after.
    private func poll() {
        guard poller == nil, waiting, !closed else { return }
        poller = Task { [weak self] in
            var patience = AnswerPatience()
            while !Task.isCancelled {
                guard let self, let turn = self.turns.first(where: \.isPending) else { break }
                try? await Task.sleep(nanoseconds: UInt64(patience.wait(self.open ? 3 : 10) * 1_000_000_000))
                guard !Task.isCancelled, !self.closed else { return }
                do {
                    let latest = try await self.api.talkTurn(id: turn.id)
                    guard !Task.isCancelled else { return }
                    patience.reached()
                    if latest != turn { self.replace(latest) }
                    if latest.isDone { self.came(latest) }
                } catch APIError.status(let code) where code == 409 || code == 404 {
                    // Put away (the book was started over) or deleted on another device.
                    self.sent.remove(turn.id)
                    self.turns.removeAll { $0.id == turn.id }
                    self.keep()
                } catch { patience.missed() }
            }
            if !Task.isCancelled { self?.poller = nil }
        }
    }

    /// The answer waited for is in: told of over the page, unless the conversation shows it.
    private func came(_ turn: TalkTurn) {
        guard !closed else { return }
        if open { glance.came(turn.id) } else { announce(turn) }
    }

    private func announce(_ turn: TalkTurn) {
        bannerTimer?.cancel()
        withAnimation(.snappy) { unseen = turn }
        bannerTimer = Task { [weak self] in
            guard await AskAnswerBanner.hasStayed() else { return }
            withAnimation(.snappy) { self?.unseen = nil }
        }
    }
}

/// The conversation and the questions asked one by one, as one: what the sheet shows, what the
/// menu and the banner tell of, and which way the next question goes.
@MainActor
struct BookAsking {
    let talk: TalkSession
    let ask: BookAskSession
    let ai: BookAIService

    private var talks: Bool { ai.on(.talk) && !talk.missing }
    private var asks: Bool { ai.on(.ask) && !ask.featureDisabled }
    var offered: Bool { talks || asks }
    var way: AskThreadLogic.Way? { AskThreadLogic.way(talks: talks, asks: asks, full: talk.full, pending: talk.waiting) }
    var canRetryQuestions: Bool { asks }

    private var shown: (questions: [BookAnswer], held: Int) {
        let here = talk.placeNow
        return AskThreadLogic.shown(ask.items, position: here.position, finished: here.finished)
    }

    func content() -> (entries: [AskEntry], hidden: Int) {
        let mine = shown
        return (AskThreadLogic.entries(turns: talk.turns, questions: mine.questions), talk.hidden + mine.held)
    }

    var hasNew: Bool { talk.hasNew || ask.hasNewAnswer }
    /// The question whose answer came with the sheet closed.
    var unseen: String? { (talk.unseen?.question ?? ask.unseen?.question).flatMap { offered ? $0 : nil } }
    func closeBanner() { talk.closeBanner(); ask.closeBanner() }
    func dismissBanner() { talk.dismissBanner(); ask.dismissBanner() }

    func setOpen(_ open: Bool) {
        if open, hasNew { talk.left = nil }
        talk.setOpen(open)
        ask.setSheetOpen(open)
    }

    var loading: Bool { (!talk.loaded && !talk.missing && talk.loadError == nil) || (!ask.historyLoaded && ask.historyError == nil) }
    var loadError: String? { talk.loadError ?? ask.historyError }
    func reload() async {
        await talk.load()
        if !ask.historyLoaded { await ask.reloadHistory() }
    }

    var busy: Bool { talk.sending || ask.submitting || (way == .conversation && talk.waiting) }
    var sendError: String? { talk.sendError ?? ask.submitError }

    func send() async {
        switch way {
        case .conversation: await talk.send()
        case .single:
            guard let question = AskLogic.validate(talk.draft.text) else { return }
            talk.left = nil
            if await ask.submit(question) { talk.wasSent(question) }
        case nil: break
        }
    }

    func retry(_ entry: AskEntry) async {
        switch entry.kind {
        case .turn: await talk.retry(entry.turn)
        case .question:
            guard let item = ask.items.first(where: { $0.id == entry.turn.id }) else { return }
            await ask.retry(item)
        }
    }
}

struct AskView: View {
    @Environment(\.dismiss) private var dismiss
    let asking: BookAsking
    /// Who the ways to begin name.
    let people: BookPeople?
    let sectionLabel: (Int) -> String?
    let jump: (BookAnswer.Citation) -> Void
    /// A question brought along, to send as it is or change.
    var suggested: String? = nil
    var isTheorySaved: ((String) -> Bool)? = nil
    var saveAsTheory: ((String) -> Void)? = nil
    @FocusState private var typing: Bool
    @State private var confirmDelete = false

    private var session: TalkSession { asking.talk }

    var body: some View {
        let (entries, hidden) = asking.content()
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !entries.isEmpty { notes(entries, hidden: hidden) }
                        turns(entries)
                        if let last = entries.last, !last.turn.isPending { AskStarters(session: session, starters: starters, pick: pick) }
                        Color.clear.frame(height: 1).id("ask.end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("ask.list")
                .overlay { if entries.isEmpty { empty(hidden: hidden) } }
                .safeAreaInset(edge: .bottom, spacing: 0) { AskField(asking: asking, typing: $typing) }
                .onAppear {
                    asking.setOpen(true)
                    if let suggested { session.draft.bring(suggested) }
                    // Where they were, if they left to look at a passage; else the latest question.
                    if let target = session.left ?? entries.last?.id { proxy.scrollTo(target, anchor: .top) }
                }
                .onDisappear { asking.setOpen(false) }
                .onChange(of: entries.last) { _, last in
                    guard session.left == nil, let id = last?.id else { return }
                    withAnimation(.snappy) { proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: entries.count) { before, now in
                    // Older questions came in above: stay where they opened it.
                    guard now > before, let id = session.left ?? entries.last?.id else { return }
                    proxy.scrollTo(id, anchor: .top)
                }
                .onChange(of: typing) { _, now in
                    guard now else { return }
                    session.left = nil
                    withAnimation(.snappy) { proxy.scrollTo("ask.end", anchor: .bottom) }
                }
            }
            .themedBackground()
            .navigationTitle("Ask")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { confirmDelete = true } label: { Label("Delete Conversation", systemImage: "trash") }
                        .disabled(session.turns.isEmpty && session.hidden == 0)
                        .accessibilityIdentifier("ask.delete")
                        .confirmationDialog("Delete this conversation?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete Conversation", role: .destructive) { Task { await session.startOver() } }
                        } message: {
                            Text(AskThreadLogic.deleteLine(questions: !asking.ask.items.isEmpty))
                        }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("ask.done")
                }
            }
        }
        // Who is in this chapter, for the ways to begin.
        .task { await people?.look() }
        .toolSheet()
        .answersOnScreen("talk")
        .answersOnScreen("ask")
    }

    private func turns(_ entries: [AskEntry]) -> some View {
        let all = entries.map(\.turn)
        return ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
            VStack(alignment: .leading, spacing: 8) {
                if let heading = TalkLogic.heading(all, at: index) {
                    Text(heading)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 6)
                }
                AskTurnView(turn: entry.turn, index: index, chips: CitationChips.chips(entry.turn.citations ?? [], label: sectionLabel),
                            open: { open($0, in: entry) },
                            retry: retry(entry), delete: delete(entry),
                            saveAsTheory: saveAsTheory.map { save in { save(entry.turn.question) } },
                            theorySaved: isTheorySaved?(entry.turn.question) ?? false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ask.item.\(index)")
            .id(entry.id)
        }
    }

    private func retry(_ entry: AskEntry) -> (() -> Void)? {
        guard entry.kind == .turn || asking.canRetryQuestions else { return nil }
        return { Task { await asking.retry(entry) } }
    }

    /// The server keeps the questions asked on their own.
    private func delete(_ entry: AskEntry) -> (() -> Void)? {
        guard entry.kind == .turn else { return nil }
        return { Task { await session.delete(entry.turn) } }
    }

    /// At the top of the conversation: what it knows, and what is being held back.
    private func notes(_ entries: [AskEntry], hidden: Int) -> some View {
        VStack(spacing: 6) {
            Text(AskThreadLogic.promise(finished: session.finished)).accessibilityIdentifier("ask.promise")
            if let line = TalkLogic.hiddenLine(hidden) { Text(line).accessibilityIdentifier("ask.hidden") }
            Text("\(AskLogic.attribution(entries.last { $0.turn.model != nil }?.turn.model)). It can make mistakes.")
            if asking.loadError != nil {
                Label("Not up to date: this is the copy kept on this device", systemImage: "wifi.exclamationmark").accessibilityIdentifier("ask.offline")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
    }

    private var starters: [String] {
        AskThreadLogic.starters(people: people.map { AskThreadLogic.chapterPeople($0.known, here: $0.here) } ?? [], finished: session.finished)
    }

    private func pick(_ starter: String) {
        session.draft.text = starter
        typing = true
    }

    @ViewBuilder private func empty(hidden: Int) -> some View {
        if asking.loading {
            ProgressView()
        } else {
            GeometryReader { proxy in
                ScrollView {
                    if let error = asking.loadError {
                        ContentUnavailableView {
                            Label("Can't Open the Conversation", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error).accessibilityIdentifier("ask.failed")
                        } actions: {
                            Button("Try Again") { Task { await asking.reload() } }.glassButton().accessibilityIdentifier("ask.reload")
                        }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    } else {
                        ContentUnavailableView {
                            Label("Ask", systemImage: BookAction.ask.icon)
                        } description: {
                            Text([AskThreadLogic.promise(finished: session.finished), TalkLogic.hiddenLine(hidden)].compactMap { $0 }.joined(separator: "\n\n"))
                                .accessibilityIdentifier("ask.promise")
                        } actions: {
                            if asking.way != nil {
                                VStack(spacing: 8) {
                                    ForEach(Array(starters.enumerated()), id: \.offset) { index, starter in
                                        Button(starter) { pick(starter) }
                                            .multilineTextAlignment(.center)
                                            .glassButton()
                                            .accessibilityIdentifier("ask.starter.\(index)")
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private func open(_ number: Int, in entry: AskEntry) {
        guard let cite = entry.turn.citations?.first(where: { $0.number == number }) else { return }
        session.left = entry.id
        dismiss()
        jump(cite)
    }
}

/// Under the last answer, while nothing is being typed: ways to go on, about who is in this chapter.
private struct AskStarters: View {
    let session: TalkSession
    let starters: [String]
    let pick: (String) -> Void

    var body: some View {
        if session.draft.text.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(starters.enumerated()), id: \.offset) { index, starter in
                    Button { pick(starter) } label: {
                        Text(starter)
                            .font(.subheadline)
                            .foregroundStyle(Color.accentColor)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.secondary.opacity(0.35)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("ask.starter.\(index)")
                }
            }
            .padding(.top, 8)
        }
    }
}

/// The field in its own body: a letter typed redraws this, not the conversation.
private struct AskField: View {
    let asking: BookAsking
    var typing: FocusState<Bool>.Binding

    var body: some View {
        @Bindable var session = asking.talk
        if let way = asking.way {
            VStack(spacing: 0) {
                if way == .single, session.full || session.waiting {
                    Text(session.full ? "This conversation is full. A question from here on stands on its own."
                         : "Asked now, a question stands on its own: the last answer is still on its way.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal)
                        .padding(.top, 8)
                        .readerFieldBar()
                        .accessibilityIdentifier(session.full ? "ask.full" : "ask.alone")
                }
                ToolField(prompt: "Ask about what you've read", text: $session.draft.text, limit: TalkLogic.maxLength,
                          busy: asking.busy, error: asking.sendError, id: "ask", focus: typing) {
                    Task { await asking.send() }
                }
            }
            .onChange(of: session.draft.text) { _, _ in if asking.ask.submitError != nil { asking.ask.clearSubmitError() } }
        } else {
            Text(session.full ? "This conversation is full. Delete it to start a new one." : AskLogic.errorMessage(status: 501))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding()
                .readerFieldBar()
                .accessibilityIdentifier(session.full ? "ask.full" : "ask.off")
        }
    }
}

/// The reader's words on the right, the answer on the left.
private struct AskTurnView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let turn: TalkTurn
    let index: Int
    let chips: [CitationChips.Chip]
    let open: (Int) -> Void
    let retry: (() -> Void)?
    let delete: (() -> Void)?
    var saveAsTheory: (() -> Void)? = nil
    var theorySaved: Bool = false
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeTriggered = false
    /// The words opened to select part of them, as Messages' "Select Text" does.
    @State private var selecting: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .trailing) {
                if saveAsTheory != nil, !theorySaved, swipeOffset < -4 {
                    Image(systemName: "lightbulb")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.orange)
                        .padding(.trailing, 8)
                        .opacity(min(1, Double(-swipeOffset / 44)))
                }
                bubble(Color.accentColor) {
                    Text(turn.question).foregroundStyle(.white)
                }
                .offset(x: swipeOffset)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 20)
                        .onChanged { value in
                            guard let saveAsTheory, !theorySaved else { return }
                            let dx = value.translation.width, dy = value.translation.height
                            guard dx < 0, abs(dx) > abs(dy) * 1.5 else { return }
                            swipeOffset = max(dx, -72)
                            if dx <= -56, !swipeTriggered {
                                swipeTriggered = true
                                saveAsTheory()
                            }
                        }
                        .onEnded { _ in
                            withAnimation(.snappy) { swipeOffset = 0 }
                            swipeTriggered = false
                        }
                )
            }
            .contextMenu { menu(copy: turn.question, select: turn.question, own: true) }
            .padding(.leading, 48)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("You: \(turn.question)")
            .accessibilityIdentifier("ask.question.\(index)")
            answer
                .padding(.trailing, 32)
        }
        .sheet(isPresented: Binding(get: { selecting != nil }, set: { if !$0 { selecting = nil } })) {
            SelectTextSheet(text: selecting ?? "")
        }
    }

    @ViewBuilder private var answer: some View {
        if turn.isPending {
            bubble(Color.secondary.opacity(0.16)) { TalkDots() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Thinking. You can keep reading.")
                .accessibilityIdentifier("ask.pending")
            Text("You can keep reading meanwhile.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        } else if turn.isDone {
            bubble(Color.secondary.opacity(0.16)) {
                CitedText(segments: AskLogic.segments(answer: turn.answer ?? "", citations: turn.citations ?? []), jump: open)
            }
            .contextMenu {
                menu(copy: turn.answer ?? "", select: AskThreadLogic.selectable(answer: turn.answer ?? "", citations: turn.citations ?? []), own: false)
            }
            .accessibilityIdentifier("ask.answer.\(index)")
            if !chips.isEmpty { CitationChips(chips: chips, id: "ask", jump: open) }
        } else {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Not answered", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                    if let retry { Button("Try Again", action: retry).glassButton().accessibilityIdentifier("ask.retry") }
                }
            } else {
                HStack(spacing: 10) {
                    Label("Not answered", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                    if let retry { Button("Try Again", action: retry).glassButton().accessibilityIdentifier("ask.retry") }
                }
            }
        }
    }

    @ViewBuilder private func menu(copy text: String, select: String, own: Bool) -> some View {
        Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
        Button { selecting = select } label: { Label("Select Text", systemImage: "text.cursor") }
        if own, let saveAsTheory {
            if theorySaved {
                Button {} label: { Label("Saved as Theory", systemImage: "lightbulb.fill") }
                    .disabled(true)
            } else {
                Button(action: saveAsTheory) { Label("Save as Theory", systemImage: "lightbulb") }
            }
        }
        if let delete { Button(role: .destructive, action: delete) { Label("Delete Question and Answer", systemImage: "trash") } }
    }

    private func bubble(_ fill: Color, @ViewBuilder content: () -> some View) -> some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(fill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// The three dots of somebody typing; still with Reduce Motion.
private struct TalkDots: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var lit = 0

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(Color.secondary).frame(width: 8, height: 8).opacity(still || lit == i ? 0.9 : 0.35)
            }
        }
        .frame(height: 20)
        .task {
            while !still, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                withAnimation(.easeInOut(duration: 0.3)) { lit = (lit + 1) % 3 }
            }
        }
    }
}
