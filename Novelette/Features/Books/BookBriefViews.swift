import SwiftUI

// Catch Up's scene, "After the Last Page" and "What to Read Next": one tap asks the server for a
// text, which arrives in its sheet.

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

    var body: some View {
        if let message = session.message {
            ContentUnavailableView {
                Label("Nothing to Show", systemImage: session.error?.isOffline == true ? "wifi.exclamationmark" : "sparkles")
            } description: {
                Text(message).accessibilityIdentifier("brief.error")
            } actions: {
                if session.error != .status(403) {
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

// MARK: Pieces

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
                        ForEach(brief.books ?? []) { pick in NextPickRow(pick: pick) { dismiss(); openBook?($0) } }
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
}

/// A book of one's own the comparison speaks for, and why.
struct NextPickRow: View {
    @Environment(AppModel.self) private var app
    let pick: BookBrief.Pick
    let open: (Publication) -> Void

    var body: some View {
        let book = app.shelves.book(pick.publicationId)
        Button { if let book { open(book) } } label: {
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
                .foregroundStyle(Color.primary)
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
