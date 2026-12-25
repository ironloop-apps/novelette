import SwiftUI

// "Ask the Book" and "Explain" in the book reader: asynchronous Q&A and passage explanations
// powered by the server's local model, always bounded to what the reader has already read.

/// One open book's Ask and Explain state: loads earlier questions once when needed, submits new
/// ones, polls pending requests while reading continues, and tracks the unseen-answer banner.
@MainActor
@Observable
final class BookAskSession {
    let bookId: String
    let service: BookAIService
    private let api: APIClient
    private let store: OfflineStore

    private(set) var items: [BookAnswer] = []
    private(set) var loadingHistory = false
    private(set) var historyLoaded = false
    private(set) var historyError: String? = nil
    private(set) var submitting = false
    private(set) var submitError: String? = nil
    /// Set if the server answers 501; hides both Ask the Book and Explain for this session.
    private(set) var featureDisabled = false
    struct UnseenExplanation: Equatable {
        let selection: BookSelection
        let explanation: BookExplanation
    }

    /// An answer that finished while the sheet was closed, driving the unobtrusive banner.
    private(set) var unseen: BookAnswer? = nil
    /// An explanation that finished after the reader closed its sheet.
    private(set) var unseenExplanation: UnseenExplanation? = nil

    /// The answer left for a passage it points at: coming back, the sheet opens there. Not once a
    /// newer one has come.
    @ObservationIgnored var left: String?

    private(set) var explanations: [String: BookExplanation] = [:]
    private(set) var explanationErrors: [String: String] = [:]

    @ObservationIgnored private var sheetOpen = false
    @ObservationIgnored private var openExplainKey: String?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var bannerTimer: Task<Void, Never>?
    @ObservationIgnored private var explainBannerTimer: Task<Void, Never>?
    @ObservationIgnored private var explanationTasks: [String: Task<Void, Never>] = [:]

    init(bookId: String, service: BookAIService, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.service = service
        self.api = api
        self.store = store
    }

    /// Asked here and not looked at since: still being answered, or answered while reading went
    /// on or the book was shut. Kept across launches, so an answer stays new until it is opened,
    /// however long the banner was missed for.
    private(set) var unread: [String] = []
    private var unreadKey: String { "ask-unread:\(bookId)" }

    /// An answer nobody has opened yet, for the menu.
    var hasNewAnswer: Bool { items.contains { unread.contains($0.id) && $0.status.lowercased() == "done" } }

    /// Called when the book opens: picks unanswered questions up again, and shows the banner for
    /// an answer not opened yet. Asks the server nothing when there is none.
    func resume() async {
        unread = store.read([String].self, key: unreadKey) ?? []
        guard !unread.isEmpty else { return }
        await reloadHistory()
        guard historyLoaded, !closed, !sheetOpen else { return }
        if let answered = items.last(where: { unread.contains($0.id) && $0.status.lowercased() == "done" }) {
            showBanner(for: answered)
        }
    }

    private func setUnread(_ ids: [String]) {
        guard ids != unread else { return }
        unread = ids
        store.write(ids, key: unreadKey)
    }

    /// With the sheet open, everything that has settled has been seen.
    private func markSeen() {
        guard sheetOpen else { return }
        let settled = Set(items.filter { !AskLogic.isPending($0.status) }.map(\.id))
        setUnread(unread.filter { !settled.contains($0) })
    }

    /// The banner's close button: read enough of it to say no.
    func closeBanner() {
        if let id = unseen?.id { setUnread(unread.filter { $0 != id }) }
        dismissBanner()
    }

    func setSheetOpen(_ open: Bool) {
        guard sheetOpen != open else { return }
        sheetOpen = open
        if open {
            if hasNewAnswer { left = nil }
            dismissBanner()
            markSeen()
            loadHistoryIfNeeded()
            // Switch from background cadence (15 s) to foreground cadence (5 s) right away.
            if items.contains(where: { AskLogic.isPending($0.status) }) {
                poller?.cancel()
                poller = nil
                ensurePolling()
            }
        }
    }

    func loadHistoryIfNeeded() {
        guard !historyLoaded, !loadingHistory, !closed else { return }
        Task { await reloadHistory() }
    }

    func reloadHistory() async {
        guard !loadingHistory, !closed else { return }
        loadingHistory = true
        historyError = nil
        defer { loadingHistory = false }
        do {
            let fetched = try await api.answers(publicationId: bookId)
            guard !closed else { return }
            mergeFetched(fetched)
            historyLoaded = true
            if items.contains(where: { AskLogic.isPending($0.status) }) { ensurePolling() }
        } catch is CancellationError {
        } catch APIError.status(501) {
            featureDisabled = true
            historyLoaded = true
        } catch {
            historyError = errorMessage(for: error)
        }
    }

    @discardableResult
    func submit(_ question: String) async -> Bool {
        guard let valid = AskLogic.validate(question), !submitting, !closed else { return false }
        submitting = true
        submitError = nil
        defer { submitting = false }
        do {
            let answer = try await api.ask(publicationId: bookId, question: valid)
            guard !closed else { return false }
            left = nil
            setUnread(unread + [answer.id])
            upsert(answer)
            if AskLogic.isPending(answer.status) {
                ensurePolling()
            } else if !sheetOpen && answer.status.lowercased() == "done" {
                showBanner(for: answer)
            }
            return true
        } catch is CancellationError {
            return false
        } catch APIError.status(501) {
            featureDisabled = true
            return false
        } catch {
            submitError = errorMessage(for: error)
            return false
        }
    }

    func retry(_ failedItem: BookAnswer) async {
        guard !submitting, !closed else { return }
        submitting = true
        submitError = nil
        defer { submitting = false }
        do {
            let answer = try await api.ask(publicationId: bookId, question: failedItem.question)
            guard !closed else { return }
            items.removeAll { $0.id == failedItem.id }
            left = nil
            setUnread(unread.filter { $0 != failedItem.id } + [answer.id])
            upsert(answer)
            if AskLogic.isPending(answer.status) {
                ensurePolling()
            } else if !sheetOpen && answer.status.lowercased() == "done" {
                showBanner(for: answer)
            }
        } catch is CancellationError {
        } catch APIError.status(501) {
            featureDisabled = true
        } catch {
            submitError = errorMessage(for: error)
        }
    }

    func clearSubmitError() {
        submitError = nil
    }

    func dismissBanner() {
        bannerTimer?.cancel()
        bannerTimer = nil
        if unseen != nil {
            withAnimation(.snappy) { unseen = nil }
        }
    }

    // MARK: Explain

    func explanation(for selection: BookSelection) -> BookExplanation? {
        explanations[explainKey(selection)]
    }

    func explanationError(for selection: BookSelection) -> String? {
        explanationErrors[explainKey(selection)]
    }

    func explain(_ selection: BookSelection) {
        let clamped = AskLogic.clampSelection(selection.text)
        guard !clamped.isEmpty, !closed else { return }
        let key = explainKey(selection)
        guard explanationTasks[key] == nil else { return }
        // Opened again, or from its notification: it is here already.
        if let here = explanations[key], here.status.lowercased() == "done" { return }
        explanationErrors[key] = nil
        let resource = selection.resource
        let progression = selection.progression
        explanationTasks[key] = Task { [weak self] in
            await self?.runExplain(key: key, selection: selection, text: clamped, resource: resource, progression: progression)
        }
    }

    /// An explanation fetched for its notification, kept for the sheet that shows it.
    func take(_ explanation: BookExplanation, for selection: BookSelection) {
        explanations[explainKey(selection)] = explanation
    }

    func setExplainOpen(_ selection: BookSelection, open: Bool) {
        let key = explainKey(selection)
        if open {
            openExplainKey = key
            if let unseen = unseenExplanation, explainKey(unseen.selection) == key {
                dismissExplainBanner()
            }
        } else if openExplainKey == key {
            openExplainKey = nil
        }
    }

    func dismissExplainBanner() {
        explainBannerTimer?.cancel()
        explainBannerTimer = nil
        if unseenExplanation != nil {
            withAnimation(.snappy) { unseenExplanation = nil }
        }
    }

    /// Whether the banner over the page will say that this one is answered.
    func announces(_ id: String) -> Bool {
        !closed && (
            items.contains { $0.id == id && AskLogic.isPending($0.status) }
                // Only while it is being waited for: shut and opened again, the book has let it go.
                || explanations.contains { $0.value.id == id && AskLogic.isPending($0.value.status) && explanationTasks[$0.key] != nil }
        )
    }

    func retryExplain(_ selection: BookSelection) {
        let key = explainKey(selection)
        explanationTasks[key]?.cancel()
        explanationTasks[key] = nil
        explanations[key] = nil
        explanationErrors[key] = nil
        explain(selection)
    }

    func close() {
        closed = true
        poller?.cancel()
        poller = nil
        bannerTimer?.cancel()
        bannerTimer = nil
        explainBannerTimer?.cancel()
        explainBannerTimer = nil
        for task in explanationTasks.values { task.cancel() }
        explanationTasks.removeAll()
    }

    /// The book is on screen again.
    func reopen() {
        guard closed else { return }
        closed = false
        ensurePolling()
    }

    // MARK: Private

    private func explainKey(_ selection: BookSelection) -> String {
        "\(selection.resource)|\(AskLogic.clampSelection(selection.text))"
    }

    private func runExplain(key: String, selection: BookSelection, text: String, resource: String, progression: Double) async {
        defer { explanationTasks[key] = nil }
        do {
            var current = try await api.explain(publicationId: bookId, text: text, resourceId: resource, progression: progression)
            guard !Task.isCancelled, !closed else { return }
            explanations[key] = current
            while AskLogic.isPending(current.status), !Task.isCancelled, !closed {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, !closed else { break }
                do {
                    let updated = try await api.explanation(id: current.id)
                    explanations[key] = updated
                    current = updated
                } catch is CancellationError {
                    break
                } catch APIError.status(501) {
                    featureDisabled = true
                    break
                } catch {
                    // Keep polling after a transient failure.
                }
            }
            if !Task.isCancelled, !closed, current.status.lowercased() == "done", openExplainKey != key {
                showExplainBanner(for: selection, explanation: current)
            }
        } catch is CancellationError {
        } catch APIError.status(501) {
            featureDisabled = true
        } catch {
            explanationErrors[key] = errorMessage(for: error)
        }
    }

    private func showExplainBanner(for selection: BookSelection, explanation: BookExplanation) {
        explainBannerTimer?.cancel()
        withAnimation(.snappy) { unseenExplanation = UnseenExplanation(selection: selection, explanation: explanation) }
        explainBannerTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { self?.unseenExplanation = nil }
        }
    }

    private func mergeFetched(_ fetched: [BookAnswer]) {
        var byId: [String: BookAnswer] = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        for item in fetched {
            if let existing = byId[item.id], !AskLogic.isPending(existing.status), AskLogic.isPending(item.status) {
                continue
            }
            byId[item.id] = item
        }
        items = AskLogic.sorted(Array(byId.values))
        markSeen()
    }

    private func upsert(_ answer: BookAnswer) {
        if let idx = items.firstIndex(where: { $0.id == answer.id }) {
            items[idx] = answer
        } else {
            items.append(answer)
        }
        items = AskLogic.sorted(items)
        markSeen()
    }

    private func ensurePolling() {
        guard poller == nil || poller?.isCancelled == true, !closed else { return }
        poller = Task { [weak self] in
            var patience = AnswerPatience()
            while !Task.isCancelled {
                guard let self, !self.closed else { break }
                guard self.items.contains(where: { AskLogic.isPending($0.status) }) else { break }
                try? await Task.sleep(nanoseconds: UInt64(patience.wait(self.sheetOpen ? 5 : 15) * 1_000_000_000))
                guard !Task.isCancelled, !self.closed else { break }
                let pending = self.items.filter { AskLogic.isPending($0.status) }
                guard !pending.isEmpty else { break }
                for item in pending {
                    guard !Task.isCancelled, !self.closed else { break }
                    do {
                        let updated = try await self.api.answer(id: item.id)
                        patience.reached()
                        let wasPending = AskLogic.isPending(item.status)
                        self.upsert(updated)
                        if wasPending && updated.status.lowercased() == "done" && !self.sheetOpen {
                            self.showBanner(for: updated)
                        }
                    } catch is CancellationError {
                        return
                    } catch APIError.status(501) {
                        self.featureDisabled = true
                        return
                    } catch {
                        // Out of reach: asked again, less often.
                        patience.missed()
                        break
                    }
                }
            }
            // A cancelled poller has been replaced already: leave its successor alone.
            if !Task.isCancelled { self?.poller = nil }
        }
    }

    private func showBanner(for answer: BookAnswer) {
        bannerTimer?.cancel()
        withAnimation(.snappy) { unseen = answer }
        bannerTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.snappy) { self?.unseen = nil }
        }
    }

    private func errorMessage(for error: Error) -> String {
        switch error as? APIError {
        case .status(let code)?: return AskLogic.errorMessage(status: code)
        case .network?: return "Can't connect right now."
        case .unauthorized?: return "Unauthorized — check the API key in Settings."
        default: return "Couldn't answer right now."
        }
    }
}

// MARK: Ask the Book sheet

/// Sheet for asking questions about the book up to the reader's saved place and jumping to
/// cited passages.
struct AskBookView: View {
    @Environment(\.dismiss) private var dismiss
    let session: BookAskSession
    let sectionLabel: (Int) -> String?
    let onJump: (BookAnswer.Citation) -> Void
    /// A question brought along, to send as it is or change.
    var suggested: String? = nil
    var isTheorySaved: ((String) -> Bool)? = nil
    var saveAsTheory: ((String) -> Void)? = nil

    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    private static let examples = [
        "What has happened so far?",
        "Who is involved in this chapter?",
        "Why does this moment matter?",
    ]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Group {
                        if !session.items.isEmpty {
                            Section {
                                ForEach(Array(session.items.enumerated()), id: \.element.id) { index, item in
                                    itemRow(item, index: index)
                                        .id(item.id)
                                }
                            } footer: {
                                footer
                            }
                        }
                    }
                    .readerCards()
                }
                .scrollDismissesKeyboard(.interactively)
                .overlay { emptyOrStatusOverlay }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !session.featureDisabled { inputBar }
                }
                .onChange(of: session.items.last?.id) { _, lastId in
                    if session.left == nil { scrollToStart(proxy: proxy, id: lastId) }
                }
                .onChange(of: session.items.last?.status) { _, _ in
                    if session.left == nil { scrollToStart(proxy: proxy, id: session.items.last?.id) }
                }
                .onAppear {
                    session.setSheetOpen(true)
                    if let suggested, draft.isEmpty { draft = suggested }
                    scrollToStart(proxy: proxy, id: session.left ?? session.items.last?.id, animated: false)
                }
                .onDisappear {
                    session.setSheetOpen(false)
                }
            }
            .readerSurfaceInside()
            .navigationTitle("Ask the Book")
            .navigationBarTitleDisplayMode(.inline)
            .answersOnScreen("ask")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("ask.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var emptyOrStatusOverlay: some View {
        if session.featureDisabled {
            ContentUnavailableView(
                "Ask the Book Unavailable",
                systemImage: "text.bubble",
                description: Text(AskLogic.errorMessage(status: 501))
            )
        } else if session.loadingHistory && session.items.isEmpty {
            ProgressView()
        } else if let error = session.historyError, session.items.isEmpty {
            GeometryReader { proxy in
                ScrollView {
                    ContentUnavailableView {
                        Label("Couldn't Load Questions", systemImage: "text.bubble")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { Task { await session.reloadHistory() } }
                            .glassButton()
                            .accessibilityIdentifier("ask.retry")
                    }
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        } else if session.items.isEmpty {
            GeometryReader { proxy in
                ScrollView {
                    ContentUnavailableView {
                        Label("Ask the Book", systemImage: "text.bubble")
                    } description: {
                        Text("One question, one answer, with the passages it comes from. Only from what you've read.")
                    } actions: {
                        VStack(spacing: 8) {
                            ForEach(Array(Self.examples.enumerated()), id: \.offset) { index, example in
                                Button(example) {
                                    draft = example
                                    session.clearSubmitError()
                                    fieldFocused = true
                                }
                                .multilineTextAlignment(.center)
                                .glassButton()
                                .accessibilityIdentifier("ask.example.\(index)")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private func itemRow(_ item: BookAnswer, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.question)
                .font(.body.weight(.semibold))
                .contextMenu {
                    Button { UIPasteboard.general.string = item.question } label: { Label("Copy", systemImage: "doc.on.doc") }
                    if let saveAsTheory {
                        if isTheorySaved?(item.question) == true {
                            Button {} label: { Label("Saved as Theory", systemImage: "lightbulb.fill") }
                                .disabled(true)
                        } else {
                            Button { saveAsTheory(item.question) } label: { Label("Save as Theory", systemImage: "lightbulb") }
                        }
                    }
                }
            if AskLogic.isPending(item.status) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Usually a few minutes. You can keep reading.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("ask.pending")
            } else if item.status.lowercased() == "failed" {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Couldn't answer this one.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Try Again") {
                        Task { await session.retry(item) }
                    }
                    .glassButton()
                    .accessibilityIdentifier("ask.retry")
                }
            } else {
                let citations = item.citations ?? []
                let answerText = item.answer ?? ""
                if !answerText.isEmpty {
                    Text(attributedAnswer(answerText, citations: citations))
                        .font(.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .environment(\.openURL, OpenURLAction { url in
                            guard url.scheme == "novelette-cite",
                                  let host = url.host,
                                  let number = Int(host),
                                  let cite = citations.first(where: { $0.number == number }) else {
                                return .systemAction
                            }
                            jump(to: cite, in: item)
                            return .handled
                        })
                }
                if !citations.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            ForEach(Array(citations.enumerated()), id: \.offset) { _, cite in
                                Button {
                                    jump(to: cite, in: item)
                                } label: {
                                    HStack(spacing: 5) {
                                        Text("\(cite.number)")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.18), in: Capsule())
                                        Text(sourceLabel(for: cite))
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("ask.cite.\(cite.number)")
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ask.item.\(index)")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let saveAsTheory, isTheorySaved?(item.question) != true {
                Button { saveAsTheory(item.question) } label: {
                    Label("Save as Theory", systemImage: "lightbulb")
                }
                .tint(.orange)
            }
        }
    }

    private var footer: some View {
        let modelName = session.items.last(where: { $0.model != nil })?.model
        return Text("\(AskLogic.attribution(modelName)). Answers use only what you've read. AI can make mistakes.")
    }

    private var inputBar: some View {
        let trimmedCount = draft.trimmingCharacters(in: .whitespacesAndNewlines).count
        let canSend = AskLogic.validate(draft) != nil && !session.submitting
        return VStack(spacing: 6) {
            if let error = session.submitError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("ask.error")
            }
            if trimmedCount > AskLogic.maxQuestionLength {
                Text("\(trimmedCount)/\(AskLogic.maxQuestionLength) characters")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: 8) {
                TextField("Ask about what you've read", text: $draft)
                    .submitLabel(.send)
                    .onSubmit { send() }
                    .onChange(of: draft) { _, _ in
                        if session.submitError != nil { session.clearSubmitError() }
                    }
                    .focused($fieldFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityIdentifier("ask.field")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!canSend)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("ask.send")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .readerFieldBar()
    }

    private func send() {
        let question = draft
        guard AskLogic.validate(question) != nil, !session.submitting else { return }
        Task {
            if await session.submit(question) {
                draft = ""
            }
        }
    }

    private func jump(to citation: BookAnswer.Citation, in item: BookAnswer) {
        session.left = item.id
        onJump(citation)
        dismiss()
    }

    private func sourceLabel(for cite: BookAnswer.Citation) -> String {
        if let label = cite.sectionLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        if let pos = cite.position, let label = sectionLabel(pos), !label.isEmpty {
            return label
        }
        return "Passage \(cite.number)"
    }

    private func attributedAnswer(_ answer: String, citations: [BookAnswer.Citation]) -> AttributedString {
        var result = AttributedString()
        for segment in AskLogic.segments(answer: answer, citations: citations) {
            switch segment {
            case .text(let s):
                result.append(AttributedString(s))
            case .citation(let number):
                var badge = AttributedString("[\(number)]")
                badge.font = .footnote.weight(.semibold)
                badge.foregroundColor = .accentColor
                if let url = URL(string: "novelette-cite://\(number)") {
                    badge.link = url
                }
                result.append(badge)
            }
        }
        return result
    }

    private func scrollToStart(proxy: ScrollViewProxy, id: String?, animated: Bool = true) {
        guard let id else { return }
        if animated {
            withAnimation(.snappy) { proxy.scrollTo(id, anchor: .top) }
        } else {
            proxy.scrollTo(id, anchor: .top)
        }
    }
}

// MARK: Explain sheet

/// Explains a selected passage in context without spoilers; closing the sheet leaves any
/// in-flight request running so reopening shows the result.
struct ExplainSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selection: BookSelection
    let session: BookAskSession
    var who: PublicationWho? = nil
    var readerUpto: Int? = nil
    /// The people named in the passage open their cards.
    var people: BookPeople? = nil
    var doors: PersonDoors? = nil
    var askMore: ((String) -> Void)? = nil

    var body: some View {
        let passage = AskLogic.clampSelection(selection.text)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.accentColor.opacity(0.6))
                            .frame(width: 3)
                        Text("“\(passage)”")
                            .font(.callout.italic())
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    content(passage: passage)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .readerSurfaceInside()
            .navigationTitle("Explain")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("explain.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            session.setExplainOpen(selection, open: true)
            session.explain(selection)
        }
        // For the cards of the people in the passage.
        .task {
            await people?.look()
            await people?.ai.loadRelations()
        }
        .onDisappear { session.setExplainOpen(selection, open: false) }
        .answersOnScreen("explain")
    }

    @ViewBuilder
    private func content(passage: String) -> some View {
        if session.featureDisabled {
            Text(AskLogic.errorMessage(status: 501))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if let error = session.explanationError(for: selection) {
            VStack(alignment: .leading, spacing: 10) {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Try Again") {
                    session.retryExplain(selection)
                }
                .glassButton()
                .controlSize(.small)
                .accessibilityIdentifier("explain.retry")
            }
        } else if let item = session.explanation(for: selection) {
            if AskLogic.isPending(item.status) {
                pendingView(passage: passage)
            } else if item.status.lowercased() == "failed" {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Couldn't explain this passage.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Try Again") {
                        session.retryExplain(selection)
                    }
                    .glassButton()
                    .controlSize(.small)
                    .accessibilityIdentifier("explain.retry")
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text(item.explanation ?? "")
                        .font(.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("explain.text")
                    let modelName = item.model
                    let prefix = RecapLogic.modelName(modelName).map { "Explained by AI · \($0)" } ?? "Explained by AI"
                    Text("\(prefix) · Answers use only what you've read. AI can make mistakes.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let askMore {
                        Button {
                            askMore(AskLogic.draftWithPassage(passage))
                        } label: {
                            Label("Ask More", systemImage: "text.bubble")
                        }
                        .glassButton()
                        .padding(.top, 4)
                        .accessibilityIdentifier("explain.askMore")
                    }
                }
            }
        } else {
            pendingView(passage: passage)
        }
    }

    private func knownPeople(in passage: String) -> [PublicationWho.Item] {
        guard let who, let items = who.items, !items.isEmpty else { return [] }
        let limit = readerUpto.map { min(who.upto, $0) } ?? who.upto
        return WhoLogic.mentioned(in: passage, from: items, upto: limit, includeGroups: false)
    }

    @ViewBuilder private func knownPerson(_ person: PublicationWho.Item) -> some View {
        if let people, let doors {
            NavigationLink { PersonPage(name: person.name, people: people, doors: doors) } label: { knownRow(person, leads: true) }
                .buttonStyle(.plain)
                .accessibilityIdentifier("explain.known.\(person.name)")
        } else {
            knownRow(person, leads: false).accessibilityIdentifier("explain.known.\(person.name)")
        }
    }

    private func knownRow(_ person: PublicationWho.Item, leads: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(person.name)
                    .font(.subheadline.weight(.semibold))
                if let description = person.description, !description.isEmpty {
                    Text(description)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if leads { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
        }
        .foregroundStyle(Color.primary)
        .padding(12)
        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func pendingView(passage: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Usually a few minutes. You can keep reading.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            let people = knownPeople(in: passage)
            if !people.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("People in This Passage")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(people, id: \.name) { person in knownPerson(person) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("explain.known")
            }
        }
    }
}

// MARK: Page overlays

/// Quiet banner at the foot of the page when an answer finishes while the Ask sheet is closed.
/// The transparent spacer above it passes page-turn taps straight through.
struct AskAnswerBanner: View {
    var title: String = "Your question is answered"
    let question: String
    let view: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Image(systemName: "text.bubble.fill")
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(question)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("View", action: view)
                    .glassProminentButton()
                    .accessibilityIdentifier("ask.banner.view")
                CardCloseButton(id: "ask.banner.close", action: close)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 620)
            .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("ask.banner")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Shown while the page is somewhere the reader only came to look (a citation, a search result,
/// a saved word, a note): back to their own page, or read on from here.
struct AskReturnPill: View {
    /// Nil when their page couldn't be fetched.
    let back: (() -> Void)?
    let stay: () -> Void
    /// Reading here by now: only the buttons, down in the page's margin.
    var compact = false
    var backTitle = "Back to Your Page"

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if back != nil, !compact {
                Text("Just looking · your place is kept")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassSurface(in: Capsule())
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("ask.looking")
            }
            HStack(spacing: 8) {
                if let back {
                    pill(back, id: "ask.back") { Label(backTitle, systemImage: "arrow.uturn.backward") }
                }
                pill(stay, id: "ask.stay") { Text("Read On From Here") }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, compact ? 0 : 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func pill(_ action: @escaping () -> Void, id: String, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassSurface(in: Capsule(), interactive: true)
        .accessibilityIdentifier(id)
    }
}

/// The book was read further on another device after this one had its page up: asked, not jumped.
struct OtherDeviceCard: View {
    let place: String
    let go: () -> Void
    let stay: () -> Void
    /// The reader has read on past it: still there, but out of the text's way.
    var compact = false

    var body: some View {
        if compact { small } else { full }
    }

    private var small: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Button(action: go) {
                    Label(place.isEmpty ? "Go to Your Other Device's Page" : "Go to \(place)", systemImage: "ipad.and.iphone")
                        .font(.footnote.weight(.semibold)).lineLimit(1)
                        .padding(.leading, 14).frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("otherdevice.go")
                Button(action: stay) {
                    Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Stay Here")
                .accessibilityIdentifier("otherdevice.stay")
            }
            .buttonStyle(.plain)
            .glassSurface(in: Capsule(), interactive: true)
            .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var full: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                Label("Continue From Your Other Device?", systemImage: "ipad.and.iphone").font(.headline)
                Text(place.isEmpty ? "You've read this book there since." : "You've read this book there since, up to \(place).")
                    .font(.callout)
                HStack(spacing: 10) {
                    Button(action: stay) { Text("Stay Here").frame(maxWidth: .infinity).padding(.vertical, 2) }
                        .glassButton()
                        .accessibilityIdentifier("otherdevice.stay")
                    Button(action: go) { Text("Go There").frame(maxWidth: .infinity).padding(.vertical, 2) }
                        .glassProminentButton()
                        .accessibilityIdentifier("otherdevice.go")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .frame(maxWidth: 620, alignment: .leading)
            .glassSurface(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("otherdevice.card")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
