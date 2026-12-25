import SwiftUI

// "Talk About the Book": a conversation that reads like Messages, about what has been read so far.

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
    var draft = "" { didSet { if draft != oldValue { sendError = nil; store.write(draft, key: "talk-draft:\(bookId)") } } }
    /// An answer that arrived with the conversation closed, for the banner over the page.
    private(set) var unseen: TalkTurn?
    /// The turn a passage was opened from: coming back, the conversation is there again.
    @ObservationIgnored var left: String?

    @ObservationIgnored private var open = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var sent: Set<String> = []
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var bannerTimer: Task<Void, Never>?

    init(bookId: String, api: APIClient, store: OfflineStore, place: @escaping () -> (position: Int?, finished: Bool)) {
        self.bookId = bookId
        self.api = api
        self.store = store
        self.place = place
        draft = store.read(String.self, key: "talk-draft:\(bookId)") ?? ""
        finished = place().finished
    }

    var waiting: Bool { turns.contains(where: \.isPending) }

    func setOpen(_ now: Bool) {
        open = now
        guard now else { return }
        dismissBanner()
        // Watch from close up: the slower wait of a closed sheet may have just begun.
        poller?.cancel()
        poller = nil
        Task { await load() }
    }

    /// The book is open: an answer still being written when it was closed is waited for.
    func resume() async {
        if let saved = store.read(Saved.self, key: "talk:\(bookId)"), saved.turns.contains(where: \.isPending) { await load() }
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
        } catch {
            loadError = TalkLogic.message(for: (error as? APIError) ?? .status(500))
        }
        poll()
    }

    /// `sentBefore`: what had been said when the list was asked for. One of those missing from it
    /// is held back or gone, not late.
    private func apply(_ thread: TalkThread, sentBefore: Set<String>) {
        turns = TalkLogic.merge(thread.turns ?? [], here: turns, sentSince: sent.subtracting(sentBefore))
        hidden = thread.hidden ?? 0
        finished = thread.finished ?? false
        full = TalkLogic.full(thread)
        keep()
    }

    private func keep() { store.write(Saved(turns: turns, finished: finished), key: "talk:\(bookId)") }

    func send() async {
        guard let question = AskLogic.validate(draft), !sending, !waiting, !closed else { return }
        sending = true
        sendError = nil
        defer { sending = false }
        do {
            let turn = try await api.say(publicationId: bookId, question: question)
            guard !closed else { return }
            sent.insert(turn.id)
            left = nil
            withAnimation(.snappy) { turns.append(turn) }
            if AskLogic.validate(draft) == question { draft = "" }
            keep()
            poll()
        } catch is CancellationError {
        } catch {
            sendError = TalkLogic.message(for: (error as? APIError) ?? .status(500))
        }
    }

    func retry(_ turn: TalkTurn) async {
        do {
            replace(try await api.retryTalk(id: turn.id))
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
        draft = store.read(String.self, key: "talk-draft:\(bookId)") ?? ""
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
                    if latest.isDone, !self.open { self.announce(latest) }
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

    private func announce(_ turn: TalkTurn) {
        bannerTimer?.cancel()
        withAnimation(.snappy) { unseen = turn }
        bannerTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { self?.unseen = nil }
        }
    }
}

struct BookTalkView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var session: TalkSession
    let sectionLabel: (Int) -> String?
    let jump: (BookAnswer.Citation) -> Void
    var isTheorySaved: ((String) -> Bool)? = nil
    var saveAsTheory: ((String) -> Void)? = nil
    @FocusState private var typing: Bool
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !session.turns.isEmpty { notes }
                        ForEach(Array(session.turns.enumerated()), id: \.element.id) { index, turn in
                            VStack(alignment: .leading, spacing: 8) {
                                if let heading = TalkLogic.heading(session.turns, at: index) {
                                    Text(heading)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.top, 6)
                                }
                                TalkTurnView(turn: turn, index: index, chips: CitationChips.chips(turn.citations ?? [], label: sectionLabel),
                                             open: { open($0, in: turn) }, retry: { Task { await session.retry(turn) } },
                                             delete: { Task { await session.delete(turn) } },
                                             saveAsTheory: saveAsTheory.map { save in { save(turn.question) } },
                                             theorySaved: isTheorySaved?(turn.question) ?? false)
                            }
                            .id(turn.id)
                        }
                        Color.clear.frame(height: 1).id("talk.end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("talk.list")
                .overlay { if session.turns.isEmpty { empty } }
                .safeAreaInset(edge: .bottom, spacing: 0) { field }
                .onAppear {
                    session.setOpen(true)
                    // Where they were, if they left to look at a passage; else the latest turn from its question.
                    if let target = session.left ?? session.turns.last?.id {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
                .onDisappear { session.setOpen(false) }
                .onChange(of: session.turns.last) { _, last in
                    guard session.left == nil, let id = last?.id else { return }
                    withAnimation(.snappy) { proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: typing) { _, now in
                    guard now else { return }
                    session.left = nil
                    withAnimation(.snappy) { proxy.scrollTo("talk.end", anchor: .bottom) }
                }
            }
            .themedBackground()
            .navigationTitle("Talk About the Book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { confirmDelete = true } label: { Label("Delete Conversation", systemImage: "trash") }
                        .disabled(session.turns.isEmpty && session.hidden == 0)
                        .accessibilityIdentifier("talk.delete")
                        .confirmationDialog("Delete this conversation?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete Conversation", role: .destructive) { Task { await session.startOver() } }
                        } message: {
                            Text("It goes from all your devices.")
                        }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("talk.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .answersOnScreen("talk")
    }

    /// At the top of the conversation: what it knows, and what is being held back.
    private var notes: some View {
        VStack(spacing: 6) {
            Text(TalkLogic.promise(finished: session.finished)).accessibilityIdentifier("talk.promise")
            if let line = TalkLogic.hiddenLine(session.hidden) { Text(line).accessibilityIdentifier("talk.hidden") }
            Text(attribution)
            if session.loadError != nil {
                Label("Offline: this is the copy kept on this device", systemImage: "wifi.exclamationmark").accessibilityIdentifier("talk.offline")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
    }

    private var attribution: String {
        let name = RecapLogic.modelName(session.turns.last { $0.model != nil }?.model)
        return (name.map { "You're talking to AI · \($0)." } ?? "You're talking to AI.") + " It can make mistakes."
    }

    @ViewBuilder private var empty: some View {
        if !session.loaded, session.loadError == nil {
            ProgressView()
        } else {
            GeometryReader { proxy in
                ScrollView {
                    if !session.loaded, let error = session.loadError {
                        ContentUnavailableView {
                            Label("Can't Open the Conversation", systemImage: "wifi.exclamationmark")
                        } description: {
                            Text(error).accessibilityIdentifier("talk.failed")
                        } actions: {
                            Button("Try Again") { Task { await session.load() } }.glassButton().accessibilityIdentifier("talk.reload")
                        }
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    } else {
                        ContentUnavailableView {
                            Label("Talk About the Book", systemImage: "bubble.left.and.bubble.right")
                        } description: {
                            Text([TalkLogic.promise(finished: session.finished), TalkLogic.hiddenLine(session.hidden)].compactMap { $0 }.joined(separator: "\n\n"))
                                .accessibilityIdentifier("talk.promise")
                        } actions: {
                            VStack(spacing: 8) {
                                ForEach(Array(TalkLogic.starters(finished: session.finished).enumerated()), id: \.offset) { index, starter in
                                    Button(starter) {
                                        session.draft = starter
                                        typing = true
                                    }
                                    .multilineTextAlignment(.center)
                                    .glassButton()
                                    .accessibilityIdentifier("talk.starter.\(index)")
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

    @ViewBuilder private var field: some View {
        if session.full {
            Text("This conversation is full. Delete it to start a new one.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding()
                .readerFieldBar()
                .accessibilityIdentifier("talk.full")
        } else {
            ToolField(prompt: "Say something about the book", text: $session.draft, limit: TalkLogic.maxLength,
                      busy: session.sending || session.waiting, error: session.sendError, id: "talk", focus: $typing) {
                Task { await session.send() }
            }
        }
    }

    private func open(_ number: Int, in turn: TalkTurn) {
        guard let cite = turn.citations?.first(where: { $0.number == number }) else { return }
        session.left = turn.id
        dismiss()
        jump(cite)
    }
}

/// The reader's words on the right, the answer on the left.
private struct TalkTurnView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let turn: TalkTurn
    let index: Int
    let chips: [CitationChips.Chip]
    let open: (Int) -> Void
    let retry: () -> Void
    let delete: () -> Void
    var saveAsTheory: (() -> Void)? = nil
    var theorySaved: Bool = false
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeTriggered = false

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
            .contextMenu { menu(copy: turn.question, own: true) }
            .padding(.leading, 48)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("You: \(turn.question)")
            .accessibilityIdentifier("talk.question.\(index)")
            answer
                .padding(.trailing, 32)
        }
    }

    @ViewBuilder private var answer: some View {
        if turn.isPending {
            bubble(Color.secondary.opacity(0.16)) { TalkDots() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Thinking. You can keep reading.")
                .accessibilityIdentifier("talk.pending")
        } else if turn.isDone {
            bubble(Color.secondary.opacity(0.16)) {
                CitedText(segments: AskLogic.segments(answer: turn.answer ?? "", citations: turn.citations ?? []), jump: open)
            }
            .contextMenu { menu(copy: turn.answer ?? "", own: false) }
            .accessibilityIdentifier("talk.answer.\(index)")
            if !chips.isEmpty { CitationChips(chips: chips, id: "talk.\(index)", jump: open) }
        } else {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Not answered", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                    Button("Try Again", action: retry).glassButton().accessibilityIdentifier("talk.retry")
                }
            } else {
                HStack(spacing: 10) {
                    Label("Not answered", systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.secondary)
                    Button("Try Again", action: retry).glassButton().accessibilityIdentifier("talk.retry")
                }
            }
        }
    }

    @ViewBuilder private func menu(copy text: String, own: Bool) -> some View {
        Button { UIPasteboard.general.string = text } label: { Label("Copy", systemImage: "doc.on.doc") }
        if own, let saveAsTheory {
            if theorySaved {
                Button {} label: { Label("Saved as Theory", systemImage: "lightbulb.fill") }
                    .disabled(true)
            } else {
                Button(action: saveAsTheory) { Label("Save as Theory", systemImage: "lightbulb") }
            }
        }
        Button(role: .destructive, action: delete) { Label("Delete Question and Answer", systemImage: "trash") }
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
