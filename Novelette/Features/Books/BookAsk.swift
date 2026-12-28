import SwiftUI

// Questions asked one by one, and "Explain": asynchronous Q&A and passage explanations powered by
// the server's model, always bounded to what the reader has already read.

/// One open book's single questions and explanations: the questions asked before Ask was a
/// conversation, and those asked where it can't go on (BookAsking). Polls while reading goes on.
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
    /// Set if the server answers 501; hides Explain, and the single questions, for this session.
    private(set) var featureDisabled = false
    struct UnseenExplanation: Equatable {
        let selection: BookSelection
        let explanation: BookExplanation
    }

    /// An answer that finished while the sheet was closed, driving the unobtrusive banner.
    private(set) var unseen: BookAnswer? = nil
    /// An explanation that finished after the reader closed its sheet.
    private(set) var unseenExplanation: UnseenExplanation? = nil
    /// The passage of one nobody has opened yet, for the menu. Kept across launches, as `unread` is:
    /// asked for again, the server has it ready.
    private(set) var newExplanation: BookSelection?
    private var newExplanationKey: String { "explain-unread:\(bookId)" }

    private func setNewExplanation(_ selection: BookSelection?) {
        guard newExplanation != selection else { return }
        newExplanation = selection
        if let selection { store.write(selection, key: newExplanationKey) } else { store.remove(folder: "cache", key: newExplanationKey) }
    }

    private(set) var explanations: [String: BookExplanation] = [:]
    private(set) var explanationErrors: [String: String] = [:]

    @ObservationIgnored private var sheetOpen = false
    @ObservationIgnored private var openExplainKey: String?
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var bannerTimer: Task<Void, Never>?
    @ObservationIgnored private var explainBannerTimer: Task<Void, Never>?
    @ObservationIgnored private var glance = AnswerGlance()
    @ObservationIgnored private var explainGlance = AnswerGlance()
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
    private var keptKey: String { "asks:\(bookId)" }

    /// An answer nobody has opened yet, for the menu.
    var hasNewAnswer: Bool { items.contains { unread.contains($0.id) && $0.status.lowercased() == "done" } }

    /// Called when the book opens: picks unanswered questions up again, and shows the banner for
    /// an answer not opened yet. Asks the server nothing when there is none.
    func resume() async {
        unread = store.read([String].self, key: unreadKey) ?? []
        if newExplanation == nil { newExplanation = store.read(BookSelection.self, key: newExplanationKey) }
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
            dismissBanner()
            markSeen()
            loadHistoryIfNeeded()
            // Switch from background cadence (15 s) to foreground cadence (5 s) right away.
            if items.contains(where: { AskLogic.isPending($0.status) }) {
                poller?.cancel()
                poller = nil
                ensurePolling()
            }
        } else if let id = glance.closed(), !closed, let answer = items.first(where: { $0.id == id }) {
            if !unread.contains(id) { setUnread(unread + [id]) }
            showBanner(for: answer)
        }
    }

    /// The answer waited for is in: told of over the page, unless the sheet shows it.
    private func came(_ answer: BookAnswer) {
        guard !closed else { return }
        if sheetOpen { glance.came(answer.id) } else { showBanner(for: answer) }
    }

    func loadHistoryIfNeeded() {
        guard !historyLoaded, !loadingHistory, !closed else { return }
        // What this device kept, until the server has been asked, and where it can't be.
        if items.isEmpty { items = AskLogic.sorted(store.read([BookAnswer].self, key: keptKey) ?? []) }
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
            if let asked = newExplanation, explainKey(asked) == key { setNewExplanation(nil) }
            if let unseen = unseenExplanation, explainKey(unseen.selection) == key {
                dismissExplainBanner()
            }
        } else if openExplainKey == key {
            openExplainKey = nil
            if explainGlance.closed() == key, !closed, let explanation = explanations[key] { showExplainBanner(for: selection, explanation: explanation) }
        }
    }

    /// The banner's close button: read enough of it to say no.
    func closeExplainBanner() {
        setNewExplanation(nil)
        dismissExplainBanner()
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
            let waited = AskLogic.isPending(current.status)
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
            if !Task.isCancelled, !closed, current.status.lowercased() == "done" {
                if openExplainKey != key { showExplainBanner(for: selection, explanation: current) } else if waited { explainGlance.came(key) }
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
        setNewExplanation(selection)
        withAnimation(.snappy) { unseenExplanation = UnseenExplanation(selection: selection, explanation: explanation) }
        explainBannerTimer = Task { [weak self] in
            guard await AskAnswerBanner.hasStayed() else { return }
            withAnimation(.snappy) { self?.unseenExplanation = nil }
        }
    }

    private func mergeFetched(_ fetched: [BookAnswer]) {
        let awaited = Set(items.filter { AskLogic.isPending($0.status) }.map(\.id))
        var byId: [String: BookAnswer] = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        for item in fetched {
            if let existing = byId[item.id], !AskLogic.isPending(existing.status), AskLogic.isPending(item.status) {
                continue
            }
            byId[item.id] = item
        }
        items = AskLogic.sorted(Array(byId.values))
        store.write(items, key: keptKey)
        markSeen()
        if let answered = items.last(where: { awaited.contains($0.id) && $0.status.lowercased() == "done" }) { came(answered) }
    }

    private func upsert(_ answer: BookAnswer) {
        if let idx = items.firstIndex(where: { $0.id == answer.id }) {
            items[idx] = answer
        } else {
            items.append(answer)
        }
        items = AskLogic.sorted(items)
        store.write(items, key: keptKey)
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
                        if wasPending && updated.status.lowercased() == "done" { self.came(updated) }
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
            guard await AskAnswerBanner.hasStayed() else { return }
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
        .toolSheet()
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

    /// Eight seconds have gone by, and it may go: false when it was put away meanwhile, and with
    /// VoiceOver or Switch Control, where it takes longer to get to and stays until it is closed.
    @MainActor static func hasStayed() async -> Bool {
        try? await Task.sleep(nanoseconds: 8_000_000_000)
        return !Task.isCancelled && !UIAccessibility.isVoiceOverRunning && !UIAccessibility.isSwitchControlRunning
    }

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
        .onAppear { UIAccessibility.post(notification: .announcement, argument: title) }
    }
}

/// Over the text of a page with margins, where only the controls' bar is otherwise.
struct JustLooking: View {
    static let words = "Just looking · your place is kept"
    let palette: ReaderPalette

    var body: some View {
        Text(Self.words)
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color(palette.secondary))
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
            .accessibilityIdentifier("ask.looking")
            .transition(.opacity)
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
    /// Over a chapter's page, whose number stands in the middle of the margin under the text: the
    /// buttons stand on either side of it, no higher than that margin.
    var besideNumber = false
    /// The page has margins: the buttons keep to the one under the text from the start, and what they are
    /// about is said in the one over it (`JustLooking`), so that neither lies on what was looked up.
    var inMargin = false
    /// The page is one of several found: the others are a tap away, on iPad.
    var found: FindSteps? = nil
    var step: (Int) -> Void = { _ in }
    @State private var room: CGFloat = 20
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if besideNumber { beside } else { over }
    }

    private var beside: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                sides("Read On From Here")
                sides("Read On")
                sides("Read On", short: true)
            }
            .padding(.horizontal, 12)
            // Their middle on the number's line, which PagedReaderController draws 19 points over the
            // home indicator's room, or over 12 points where there is none.
            .padding(.bottom, room > 0 ? -3 : 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { room = $0 }
    }

    /// Both as wide as the wider one, so what is between them is the middle.
    private func sides(_ on: String, short: Bool = false) -> some View {
        EvenSides(gap: 88) {
            if let back {
                slim(back, id: "ask.back") {
                    if short { Image(systemName: "arrow.uturn.backward") } else { Label(backTitle, systemImage: "arrow.uturn.backward") }
                }
                .accessibilityLabel(backTitle)
            } else {
                Color.clear.frame(width: 0, height: 0)
            }
            slim(stay, id: "ask.stay") { Text(on) }.accessibilityLabel("Read On From Here")
        }
        // The margin is as high as it is at any text size.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func slim(_ action: @escaping () -> Void, id: String, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .glassSurface(in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var over: some View {
        let low = compact || inMargin
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            if back != nil, !low {
                Text(JustLooking.words)
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassSurface(in: Capsule())
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("ask.looking")
            }
            Group {
                if !size.isAccessibilitySize {
                    HStack(spacing: 8) { both }
                } else if low {
                    // In the page's margin, which is as high as it is at any text size.
                    HStack(spacing: 8) { both }.dynamicTypeSize(.xLarge)
                } else {
                    // One over the other where the words are too long for a line.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { both }
                        VStack(spacing: 8) { both }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, low ? 0 : 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var both: some View {
        if let back {
            pill(back, id: "ask.back") { Label(backTitle, systemImage: "arrow.uturn.backward") }
        }
        if let found { steps(found) }
        pill(stay, id: "ask.stay") { Text("Read On From Here") }
    }

    private func steps(_ found: FindSteps) -> some View {
        HStack(spacing: 0) {
            stepButton("chevron.up", "Previous Result", id: "find.previous", to: found.result(-1), by: -1)
            Text(found.title).font(.footnote.weight(.semibold).monospacedDigit()).lineLimit(1).fixedSize()
                .accessibilityLabel("Result \(found.title)")
                .accessibilityIdentifier("find.at")
            stepButton("chevron.down", "Next Result", id: "find.next", to: found.result(1), by: 1)
        }
        .glassSurface(in: Capsule(), interactive: true)
    }

    private func stepButton(_ icon: String, _ title: String, id: String, to: Int?, by direction: Int) -> some View {
        Button { step(direction) } label: {
            Image(systemName: icon).font(.footnote.weight(.semibold))
                .opacity(to == nil ? 0.3 : 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(to == nil)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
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

/// Two views on either side of the middle, `gap` apart, each against it.
private struct EvenSides: Layout {
    var gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: 2 * (sizes.map(\.width).max() ?? 0) + gap, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: CGPoint(x: bounds.midX - gap / 2, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.midX + gap / 2, y: bounds.midY), anchor: .leading, proposal: .unspecified)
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
