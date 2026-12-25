import SwiftUI

// "Before You Start", on the page of a book nobody has opened yet.

@MainActor
@Observable
final class BeforeSession {
    let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private(set) var before: BookBefore?
    private(set) var message: String?
    private(set) var offline = false
    private(set) var working = false
    /// The server has no such thing (too old, or no AI): there is nothing to offer.
    private(set) var unsupported = false

    init(bookId: String, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.api = api
        self.store = store
        before = store.read(BookBefore.self, key: "ai-before:\(bookId)")
    }

    /// For the row: what is there already, with nothing asked for.
    func look() async {
        do {
            take(try await api.before(publicationId: bookId, write: false))
            unsupported = false
        } catch APIError.status(let code) where code == 404 || code == 501 {
            unsupported = before == nil
        } catch {}
    }

    /// The sheet is open: has it written if it isn't, and waits for it.
    func open() async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            var latest = try await api.before(publicationId: bookId, write: before?.isReady != true)
            let limit = Date().addingTimeInterval(600)
            while latest.isWriting, Date() < limit {
                take(latest)
                try await Task.sleep(nanoseconds: 3_000_000_000)
                do { latest = try await api.before(publicationId: bookId, write: false) } catch let e as APIError where e.isOffline {}
            }
            take(latest)
            if !latest.isReady { message = BeforeLogic.failed }
        } catch is CancellationError {
        } catch {
            let failure = (error as? APIError) ?? .status(500)
            offline = failure.isOffline
            message = BeforeLogic.message(for: failure)
        }
    }

    private func take(_ found: BookBefore) {
        // A written one is never replaced by the news that it is being written again.
        guard found.isReady || before?.isReady != true else { return }
        before = found
        offline = false
        store.write(found, key: "ai-before:\(bookId)")
    }
}

struct BookBeforeView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let session: BeforeSession
    let openBook: (String) -> Void
    let read: () -> Void
    @State private var showNotes = false

    var body: some View {
        NavigationStack {
            List {
                if let before = session.before {
                    if before.isReady { kind(before) } else { waiting }
                    facts(before)
                    series(before)
                    if before.isReady { notes(before) }
                }
            }
            .refreshable { await session.open() }
            .accessibilityIdentifier("before.list")
            .overlay { if session.before == nil { nothing } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    dismiss()
                    read()
                } label: {
                    Label("Start Reading", systemImage: "book.fill").frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .glassProminentButton()
                .frame(maxWidth: 420)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .accessibilityIdentifier("before.read")
                // On a bar of its own, or the small print shows around it until scrolled away.
                .frame(maxWidth: .infinity)
                .readerFieldBar()
            }
            .themedBackground()
            .navigationTitle("Before You Start")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("before.done")
                }
            }
            .task { await session.open() }
        }
        .presentationDetents([.medium, .large])
    }

    private func kind(_ before: BookBefore) -> some View {
        Section {
            Text(before.kind ?? "").lineSpacing(3).textSelection(.enabled).accessibilityIdentifier("before.kind")
        } header: {
            Text(title).textCase(nil)
        }
    }

    private var waiting: some View {
        Section {
            if let message = session.message {
                VStack(alignment: .leading, spacing: 8) {
                    Text(message).foregroundStyle(.secondary).accessibilityIdentifier("before.error")
                    Button("Try Again") { Task { await session.open() } }.glassButton().accessibilityIdentifier("before.retry")
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Looking at how it opens…").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("before.working")
            }
        }
    }

    @ViewBuilder private func facts(_ before: BookBefore) -> some View {
        let demand = BeforeLogic.demand(before.demand), time = BriefLogic.readingTime(before.hours)
        if demand != nil || time != nil {
            Section {
                if let demand {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(demand, systemImage: "gauge.with.needle").font(.headline)
                        if let why = before.why, !why.isEmpty { Text(why).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("before.demand")
                }
                if let time {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(time, systemImage: "clock").font(.headline)
                        Text("At the pace you usually read").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("before.time")
                }
            }
        }
    }

    @ViewBuilder private func series(_ before: BookBefore) -> some View {
        if let place = BeforeLogic.place(before) {
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    Label(place, systemImage: "books.vertical").font(.headline)
                    if let order = BeforeLogic.order(before) { Text(order).font(.subheadline).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("before.series")
                ForEach(before.earlier ?? [], id: \.publicationId) { earlier in
                    Button {
                        dismiss()
                        openBook(earlier.publicationId)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(earlier.title).foregroundStyle(Color.primary)
                                Text(earlier.finished == true ? "Finished" : "Not finished").font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if earlier.finished == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("before.earlier.\(earlier.publicationId)")
                }
            }
        }
    }

    /// Behind a tap: some readers want to know, and some take a content note for a spoiler.
    private func notes(_ before: BookBefore) -> some View {
        Section {
            if showNotes {
                let notes = before.contentNotes ?? []
                if notes.isEmpty { Text("None that the description or the opening shows.").accessibilityIdentifier("before.notes") }
                ForEach(notes, id: \.self) { note in
                    Text(note.capitalizedFirst).accessibilityIdentifier("before.note")
                }
            } else {
                Button { withAnimation(.snappy) { showNotes = true } } label: {
                    Label("Show Content Notes", systemImage: "eye.slash")
                }
                .accessibilityIdentifier("before.notes.show")
            }
        } footer: {
            let name = RecapLogic.modelName(before.model)
            Text((showNotes ? "The book may hold more than these. " : "")
                 + (name.map { "Written by AI · \($0)" } ?? "Written by AI")
                 + " from the description, the tags and the opening pages, so it can't give anything away. AI can make mistakes.")
                .accessibilityIdentifier("before.model")
        }
    }

    @ViewBuilder private var nothing: some View {
        if let message = session.message {
            ContentUnavailableView {
                Label("Nothing to Show", systemImage: session.offline ? "wifi.exclamationmark" : "sparkles")
            } description: {
                Text(message).accessibilityIdentifier("before.error")
            } actions: {
                Button("Try Again") { Task { await session.open() } }.glassButton().accessibilityIdentifier("before.retry")
            }
        } else {
            ProgressView()
        }
    }
}
