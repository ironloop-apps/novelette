import SwiftUI

// What kind of read a book is, on its page while nobody has opened it yet.

@MainActor
@Observable
final class BeforeSession {
    let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private(set) var before: BookBefore?
    private(set) var working = false
    /// The server has no such thing (too old, or no AI): there is nothing to offer.
    private(set) var unsupported = false

    init(bookId: String, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.api = api
        self.store = store
        before = store.read(BookBefore.self, key: "ai-before:\(bookId)")
    }

    /// What is there already, with nothing asked for.
    func look() async {
        do {
            take(try await api.before(publicationId: bookId, write: false))
            unsupported = false
        } catch APIError.status(let code) where code == 404 || code == 501 {
            unsupported = before == nil
        } catch {}
    }

    /// Has it written where it isn't, and waits for it: for a page somebody stays on. The server writes
    /// most of them ahead.
    func write() async {
        guard !working, before?.isReady != true, !unsupported else { return }
        working = true
        defer { working = false }
        do {
            var latest = try await api.before(publicationId: bookId, write: true)
            let limit = Date().addingTimeInterval(600)
            while latest.isWriting, Date() < limit {
                take(latest)
                try await Task.sleep(nanoseconds: 3_000_000_000)
                do { latest = try await api.before(publicationId: bookId, write: false) } catch let e as APIError where e.isOffline {}
            }
            take(latest)
        } catch {
            // The page is complete without it, and asks again the next time.
        }
    }

    private func take(_ found: BookBefore) {
        // A written one is never replaced by the news that it is being written again.
        guard found.isReady || before?.isReady != true else { return }
        before = found
        store.write(found, key: "ai-before:\(bookId)")
    }
}

/// What kind of read it is: among the first lines of an unopened book's page where it was known as the
/// page opened, at its foot where it came later (BeforeLogic.Opened).
struct BookBeforeLines: View {
    let before: BookBefore?
    let facts: [BeforeLogic.Fact]
    /// With the written part.
    let written: Bool
    var working = false
    /// In two columns, what it is at the left and the rest at the right.
    var halves = false

    private var kind: String? { written ? before?.kind.flatMap { $0.isEmpty ? nil : $0 } : nil }

    var body: some View {
        Group {
            if halves, kind != nil || working {
                HStack(alignment: .top, spacing: CGFloat(PageShape.gap)) {
                    what.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 8) { more }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    what
                    more
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var what: some View {
        if let kind {
            Text(kind).font(.subheadline).lineSpacing(2).textSelection(.enabled).accessibilityIdentifier("before.kind")
        } else if working {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Looking at how it opens…").font(.footnote).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("before.working")
        }
    }

    @ViewBuilder private var more: some View {
        ForEach(facts, id: \.self) { fact in
            Label(fact.text, systemImage: fact.icon)
                .font(.footnote.weight(.medium))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("before.fact.\(fact.icon)")
        }
        if written, let before {
            if let why = before.why, !why.isEmpty { Text(why).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("before.why") }
            Text((RecapLogic.modelName(before.model).map { "Written by AI · \($0)" } ?? "Written by AI") + ", from the description and the opening pages.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("before.model")
        }
    }
}
