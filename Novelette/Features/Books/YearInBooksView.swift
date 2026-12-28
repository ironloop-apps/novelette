import SwiftUI

// "Year in Books": a warm annual reading review (scope=books) with a stepper back through
// previous years that have data, rendering only facts present in the server response.

struct YearInBooksSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    var openBook: ((Publication) -> Void)? = nil

    private let currentYear = Calendar.current.component(.year, from: Date())
    @State private var year: Int = Calendar.current.component(.year, from: Date())
    @State private var cache: [Int: WrappedResponse] = [:]
    @State private var loading = false
    @State private var error: String? = nil

    private var current: WrappedResponse? { cache[year] }
    /// The nearest earlier year with books, which can be some years back (a year without any is passed over).
    private var earlierYear: Int? { WrappedLogic.earlierYear(before: year, in: cache) }
    private var canStepBack: Bool { earlierYear != nil }
    private var canStepForward: Bool { year < currentYear }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    yearStepper
                    content
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Year in Books")
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("year.done")
                }
            }
            .task(id: year) {
                await load(year: year)
            }
        }
        .toolSheet(half: false)
    }

    private var yearStepper: some View {
        HStack(spacing: 20) {
            Button {
                if let earlier = earlierYear { year = earlier }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
            }
            .glassButton()
            .buttonBorderShape(.circle)
            .disabled(!canStepBack)
            .accessibilityLabel("Previous Year")
            .accessibilityIdentifier("year.prev")

            Text(String(year))
                .font(.title2.weight(.bold).monospacedDigit())
                .frame(minWidth: 72)
                .multilineTextAlignment(.center)

            Button {
                year += 1
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
            }
            .glassButton()
            .buttonBorderShape(.circle)
            .disabled(!canStepForward)
            .accessibilityLabel("Next Year")
            .accessibilityIdentifier("year.next")
        }
        .padding(.top, 4)
    }

    @ViewBuilder
    private var content: some View {
        if loading && current == nil {
            ProgressView()
                .padding(.top, 60)
        } else if let error, current == nil {
            ContentUnavailableView {
                Label("Couldn't Load Year in Books", systemImage: "calendar")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") {
                    Task { await load(year: year, force: true) }
                }
            }
            .padding(.top, 40)
        } else if let wrapped = current {
            let finished = wrapped.booksFinished ?? []
            if finished.isEmpty {
                ContentUnavailableView(
                    "No Books Finished in \(String(year))",
                    systemImage: "books.vertical",
                    description: Text("Finish a book to see your year in reading here.")
                )
                .padding(.top, 40)
            } else {
                heroCard(finished: finished)
                if app.ai.on(.year) { summaryCard(wrapped.summary) }
                statsGrid(wrapped)
                highlightsCard(wrapped)
                authorsCard(wrapped.topAuthors)
                genresCard(wrapped.topGenres)
            }
        }
    }

    private func heroCard(finished: [WrappedBook]) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 2) {
                Text(WrappedLogic.formatInt(finished.count))
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                Text(finished.count == 1 ? "Book Finished" : "Books Finished")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("year.finished")

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 92), spacing: 12)], spacing: 14) {
                ForEach(Array(finished.enumerated()), id: \.offset) { index, book in
                    Button {
                        open(wrappedBook: book)
                    } label: {
                        VStack(spacing: 5) {
                            Color.clear
                                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                                .overlay { CoverImage(url: book.cover, title: book.title) }
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
                            Text(book.title)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("year.cover.\(index)")
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [Color.orange.opacity(0.14), Color.accentColor.opacity(0.10)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
    }

    @ViewBuilder
    private func summaryCard(_ summary: WrappedResponse.Summary?) -> some View {
        switch WrappedLogic.summaryDisplay(summary) {
        case .done(let text):
            VStack(alignment: .leading, spacing: 8) {
                Label("Your Year in Reading", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(text)
                    .font(.body)
                    .lineSpacing(3)
                Text("Summarized by AI")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("year.summary")
        case .pending:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Being written…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("year.summary")
        case .hidden:
            EmptyView()
        }
    }

    @ViewBuilder
    private func statsGrid(_ wrapped: WrappedResponse) -> some View {
        let tiles = statTiles(wrapped)
        if !tiles.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in
                    VStack(alignment: .leading, spacing: 6) {
                        Image(systemName: tile.icon)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(tile.color)
                        Text(tile.value)
                            .font(.title2.weight(.bold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(tile.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        if let subtitle = tile.subtitle {
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
        }
    }

    @ViewBuilder
    private func highlightsCard(_ wrapped: WrappedResponse) -> some View {
        let longest = wrapped.longestBook
        let fastest = wrapped.fastestFinish
        if longest != nil || fastest != nil {
            VStack(alignment: .leading, spacing: 12) {
                Text("Highlights")
                    .font(.headline)
                if let longest {
                    bookHighlightRow(
                        label: "Longest",
                        icon: "text.book.closed",
                        book: longest,
                        subtitle: WrappedLogic.longestSubtitle(longest)
                    )
                }
                if longest != nil && fastest != nil {
                    Divider()
                }
                if let fastest {
                    bookHighlightRow(
                        label: "Fastest",
                        icon: "hare",
                        book: fastest,
                        subtitle: WrappedLogic.fastestSubtitle(fastest)
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func bookHighlightRow(label: String, icon: String, book: WrappedBook, subtitle: String?) -> some View {
        Button {
            open(wrappedBook: book)
        } label: {
            HStack(spacing: 12) {
                Color.clear
                    .frame(width: 40, height: 60)
                    .overlay { CoverImage(url: book.cover, title: book.title) }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Label(label, systemImage: icon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(book.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func authorsCard(_ authors: [WrappedResponse.RankedCount]?) -> some View {
        if let authors, !authors.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Top Authors")
                    .font(.headline)
                ForEach(Array(authors.enumerated()), id: \.offset) { idx, author in
                    if idx > 0 { Divider() }
                    HStack {
                        Text(author.name)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if let count = author.count {
                            Text("\(count) \(count == 1 ? "book" : "books")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    @ViewBuilder
    private func genresCard(_ genres: [WrappedResponse.RankedCount]?) -> some View {
        if let genres, !genres.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Top Genres")
                    .font(.headline)
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(genres.enumerated()), id: \.offset) { _, genre in
                            HStack(spacing: 5) {
                                Text(genre.name)
                                    .font(.caption.weight(.medium))
                                if let count = genre.count {
                                    Text("\(count)")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private struct StatTile {
        var icon: String
        var color: Color
        var value: String
        var label: String
        var subtitle: String?
    }

    private func statTiles(_ wrapped: WrappedResponse) -> [StatTile] {
        var tiles: [StatTile] = []
        if let hours = WrappedLogic.hoursText(wrapped.hoursRead) {
            tiles.append(StatTile(icon: "clock.fill", color: .orange, value: hours, label: "Hours Read"))
        }
        if let days = wrapped.readingDays, days > 0 {
            tiles.append(StatTile(
                icon: "calendar",
                color: .blue,
                value: WrappedLogic.formatInt(days),
                label: days == 1 ? "Reading Day" : "Reading Days"
            ))
        }
        if let streak = WrappedLogic.daysText(wrapped.longestStreak?.days) {
            let range = WrappedLogic.dayRange(from: wrapped.longestStreak?.from, to: wrapped.longestStreak?.to) ?? ""
            tiles.append(StatTile(
                icon: "flame.fill",
                color: .red,
                value: streak,
                label: "Longest Streak",
                subtitle: range.isEmpty ? nil : range
            ))
        }
        if let pages = WrappedLogic.pagesStat(wrapped.pagesOrChars) {
            tiles.append(StatTile(icon: "book.pages.fill", color: .teal, value: pages.value, label: pages.label))
        }
        if let month = WrappedLogic.monthName(wrapped.busiestMonth?.month) {
            var parts: [String] = []
            if let finished = wrapped.busiestMonth?.booksFinished, finished > 0 {
                parts.append("\(finished) finished")
            }
            if let days = wrapped.busiestMonth?.readingDays, days > 0 {
                parts.append("\(days) days")
            }
            tiles.append(StatTile(
                icon: "sparkles",
                color: .purple,
                value: month,
                label: "Busiest Month",
                subtitle: parts.isEmpty ? nil : parts.joined(separator: " · ")
            ))
        }
        return tiles
    }

    private func load(year targetYear: Int, force: Bool = false) async {
        if !force, cache[targetYear] != nil {
            await probeEarlierYears(before: targetYear)
            return
        }
        loading = true
        error = nil
        do {
            let response = try await app.api.wrapped(year: targetYear)
            guard !Task.isCancelled else { return }
            cache[targetYear] = response
            loading = false
            await probeEarlierYears(before: targetYear)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            loading = false
            self.error = errorMessage(for: error)
        }
    }

    /// Looks back from `target` for a year with finished books, a few years at most: the server doesn't
    /// say which years it has. It stops at the first, or at one that can't be asked for.
    private func probeEarlierYears(before target: Int) async {
        for earlier in stride(from: target - 1, through: target - WrappedLogic.yearsLookedBack, by: -1) {
            if cache[earlier] == nil {
                guard let found = try? await app.api.wrapped(year: earlier), !Task.isCancelled else { return }
                cache[earlier] = found
            }
            if WrappedLogic.hasFinishedBooks(cache[earlier]) { return }
        }
    }

    private func open(wrappedBook: WrappedBook) {
        if let cached = app.publications.first(where: { $0.id == wrappedBook.publicationId }) {
            dismiss()
            if let openBook {
                openBook(cached)
            } else {
                app.open(book: cached)
            }
            return
        }
        Task {
            guard let fetched = try? await app.api.publication(wrappedBook.publicationId) else { return }
            dismiss()
            if let openBook {
                openBook(fetched)
            } else {
                app.open(book: fetched)
            }
        }
    }

    private func errorMessage(for error: Error) -> String {
        switch error as? APIError {
        case .network?: return "Can't connect right now."
        case .unauthorized?: return "Unauthorized — check the API key in Settings."
        case .status(501)?: return "Year in Books isn't turned on."
        default: return "Couldn't load your reading review right now."
        }
    }
}
