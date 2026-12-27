import SwiftUI

// Where a book ends: one screen instead of several doors. The ending explained with its hints, the
// clues a mystery had planted, how one's own theories did, and then what to read next. Every passage
// it names opens the page, and the way back leads here again. What is on it is decided in
// Core/BookClues.swift.

/// A finished book's clues, looked for if nobody has yet. Quiet while it is: a book may have none.
@MainActor
@Observable
final class ClueSession {
    private let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private(set) var clues: BookClues?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(bookId: String, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.api = api
        self.store = store
    }

    private var key: String { "clues:\(bookId)" }

    /// Only for a finished book.
    func load() {
        guard task == nil else { return }
        if clues == nil { clues = store.read(BookClues.self, key: key) }
        guard clues?.ready.isEmpty != false else { return }
        task = Task { [weak self] in
            await self?.run()
            self?.task = nil
        }
    }

    private func run() async {
        guard var found = try? await api.clues(publicationId: bookId, write: false) else { return }
        if found.isMissing, let asked = try? await api.clues(publicationId: bookId, write: true) { found = asked }
        let limit = Date().addingTimeInterval(900)
        while found.isWriting || found.isMissing, !Task.isCancelled, Date() < limit {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if let next = try? await api.clues(publicationId: bookId, write: false) { found = next }
        }
        guard !Task.isCancelled else { return }
        withAnimation(.snappy) { clues = found }
        // "Not finished" is no answer to keep, and takes a kept one along.
        if found.status == "ready" || found.status == "none" { store.write(found, key: key) } else { store.remove(folder: "cache", key: key) }
    }

    func forget() {
        task?.cancel()
        task = nil
        clues = nil
        store.remove(folder: "cache", key: key)
    }
}

/// Where the screen leads.
struct EndingDoors {
    var jump: (PublicationLocator?, Int?) -> Void
    var open: (Publication) -> Void
    /// Closes the book; nil on the book's own page.
    var leave: (() -> Void)? = nil
}

struct EndingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    let book: Publication
    /// Without it nothing of the ending is told, only offered.
    let finished: Bool
    let finish: () async -> Void
    let ending: BriefSession?
    let start: () -> Void
    let clues: ClueSession?
    let theories: TheorySession?
    let label: (Int) -> String?
    let doors: EndingDoors
    @State private var finishing = false
    /// Kept while it is looked for: once it has arrived it isn't wanted any more.
    @State private var looking: WantedVolume?

    private var next: SeriesLogic.NextVolume? { SeriesLogic.nextVolume(after: book, in: app.publications) }
    /// The one that isn't here. Not before the library is: it may only not have come yet.
    private var wanted: WantedVolume? { app.publicationsLoaded ? SeriesLogic.wanted(after: book, in: app.publications) : nil }
    private var offersNext: Bool { next != nil || wanted != nil || app.shelves.shows(.nextRead) }

    var body: some View {
        let parts = finished ? EndingLogic.parts(on: Set([AIFeature.afterword, .clues, .theories].filter(app.ai.on)), clues: clues?.clues,
                                                 theories: theories?.items.count ?? 0, hasNext: offersNext) : []
        NavigationStack {
            List {
                Group {
                    ForEach(parts) { part in
                        switch part {
                        case .ending: if let ending { EndingSections(session: ending, start: start, jump: doors.jump) }
                        case .clues: if let list = clues?.clues { CluesSection(clues: list, label: label, jump: doors.jump) }
                        case .theories: if let theories { AfterwordTheories(session: theories, label: label, jump: doors.jump) }
                        case .next: nextSection
                        }
                    }
                    if finished, let leave = doors.leave {
                        Section {
                            Button(action: leave) { Text("Close the Book").frame(maxWidth: .infinity, minHeight: 28) }
                                .accessibilityIdentifier("ending.close")
                        }
                    }
                }
                .readerCards()
            }
            .accessibilityIdentifier("ending.list")
            .overlay { if !finished { unfinished } }
            .readerSurfaceInside()
            .navigationTitle(BriefKind.afterword.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("brief.done") }
            }
        }
        .toolSheet(half: false)
        .sheet(item: $looking) { NextVolumeSheet(wanted: $0, open: doors.open).environment(app) }
        .answersOnScreen(BriefKind.afterword.serverName)
        .task(id: finished) {
            guard finished else { return }
            if app.ai.on(.afterword) { start() }
            if app.ai.on(.clues) { clues?.load() }
            if app.ai.on(.theories) { await theories?.openedAfterTheEnd() }
        }
    }

    private var unfinished: some View {
        ContentUnavailableView {
            Label("Not Finished Yet", systemImage: "text.book.closed")
        } description: {
            Text("This opens once you've finished the book, so it can't give the ending away.")
        } actions: {
            Button("Finish the Book") {
                finishing = true
                Task { await finish(); finishing = false }
            }
            .glassButton()
            .disabled(finishing)
            .accessibilityIdentifier("brief.finish")
        }
    }

    // MARK: What to read next

    @ViewBuilder private var nextSection: some View {
        let session = app.shelves.nextRead
        if next != nil || wanted != nil {
            Section {
                if let missing = next?.missingNotice { Text(missing).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("end.next.missing") }
                if let wanted {
                    Button { looking = wanted } label: { volumeRow(wanted.buttonTitle) { Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(Color.accentColor) } }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("end.next.get")
                }
                if let next {
                    Button { doors.open(next.book) } label: {
                        volumeRow(next.buttonTitle) {
                            Color.clear.frame(height: 66)
                                .overlay { CoverImage(url: next.book.cover, title: next.book.title) }
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("end.next")
                }
            } header: { Text("The Next Volume").textCase(nil) }
        }
        if app.shelves.shows(.nextRead) {
            Section {
                if let brief = session.brief {
                    if let verdict = brief.parts?.first { Text(verdict.text).accessibilityIdentifier("next.verdict") }
                    ForEach((brief.books ?? []).filter { $0.publicationId != book.id && $0.publicationId != next?.book.id }) { pick in
                        NextPickRow(pick: pick, open: doors.open)
                    }
                } else if let message = session.message {
                    Text(message).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("next.error")
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(BriefKind.nextRead.working).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("next.working")
                    // Only once somebody has read down to here.
                    .onAppear { app.shelves.compareNext() }
                }
            } header: {
                Text(BriefKind.nextRead.title).textCase(nil).accessibilityIdentifier("ending.next")
            } footer: {
                if let brief = session.brief { BriefFooter(brief: brief, kind: .nextRead) }
            }
        }
    }
}

extension EndingView {
    private func volumeRow(_ title: String, @ViewBuilder leading: () -> some View) -> some View {
        HStack(spacing: 12) {
            leading().frame(width: 44)
            Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.primary)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

// MARK: The ending

/// The ending explained, the hints along the way with their passages, and what stays open.
private struct EndingSections: View {
    let session: BriefSession
    let start: () -> Void
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        if let brief = session.brief, let parts = brief.parts, !parts.isEmpty {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                Section {
                    if let items = part.items, !items.isEmpty {
                        ForEach(Array(items.enumerated()), id: \.offset) { n, item in hint(item, "ending.hint.\(index).\(n)") }
                    } else {
                        ForEach(Array(BriefLogic.lines(part.text).enumerated()), id: \.offset) { _, line in BriefLineView(line: line) }
                    }
                } header: {
                    Text(part.title).textCase(nil).accessibilityIdentifier("brief.part.\(index)")
                } footer: {
                    if index == parts.count - 1 { BriefFooter(brief: brief, kind: .afterword) }
                }
            }
        } else {
            Section {
                if let message = session.message {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(message).font(.subheadline).foregroundStyle(.secondary).accessibilityIdentifier("brief.error")
                        if session.error != .status(403) {
                            Button("Try Again", action: start).buttonStyle(.borderless).frame(minHeight: 44).accessibilityIdentifier("brief.retry")
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Looking back over the whole book. Usually under a minute.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("brief.working")
                }
            }
        }
    }

    /// A hint opens the passage it speaks of, where that has been found.
    @ViewBuilder private func hint(_ item: BookBrief.Part.Item, _ id: String) -> some View {
        if let place = item.place {
            Button { jump(place.locator, place.position) } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.text).lineSpacing(3)
                        if let section = place.sectionLabel { Text(section).font(.caption).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .foregroundStyle(Color.primary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the passage")
            .accessibilityIdentifier(id)
        } else {
            Text(item.text).lineSpacing(3).padding(.vertical, 2).accessibilityIdentifier(id)
        }
    }
}

// MARK: Clues

private struct CluesSection: View {
    let clues: BookClues
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        let all = clues.ready
        Section {
            ForEach(Array(all.prefix(EndingLogic.first).enumerated()), id: \.offset) { i, clue in ClueRow(clue: clue, number: i, label: label, jump: jump) }
            if all.count > EndingLogic.first {
                NavigationLink {
                    AllClues(clues: clues, label: label, jump: jump)
                } label: {
                    Text("All \(all.count) Clues").frame(minHeight: 28)
                }
                .accessibilityIdentifier("clues.all")
            }
        } header: {
            Text("The Clues You Missed").textCase(nil).accessibilityIdentifier("ending.clues")
        }
    }
}

private struct AllClues: View {
    let clues: BookClues
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        List {
            Group {
                Section {
                    ForEach(Array(clues.ready.enumerated()), id: \.offset) { i, clue in ClueRow(clue: clue, number: i, label: label, jump: jump) }
                } footer: {
                    Text((RecapLogic.modelName(clues.model).map { "Found by AI · \($0)." } ?? "Found by AI.") + " The quotes are the book's own words.")
                }
            }
            .readerCards()
        }
        .readerSurfaceInside()
        .navigationTitle("The Clues You Missed")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("clues.list")
    }
}

/// The words that were there all along, what they looked like, what they meant, and where it showed.
private struct ClueRow: View {
    let clue: BookClues.Clue
    let number: Int
    let label: (Int) -> String?
    let jump: (PublicationLocator?, Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            passage(clue.planted, prominent: true, id: "clue.\(number).planted")
            line("You may have thought", clue.took)
            line("It meant", clue.meant)
            if let shown = clue.shown { passage(shown, prominent: false, id: "clue.\(number).shown") }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("clue.\(number)")
    }

    private func line(_ lead: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(lead).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.subheadline)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func passage(_ spot: BookClues.Spot, prominent: Bool, id: String) -> some View {
        Button { jump(spot.locator, spot.position) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let quote = spot.quote { Text("“\(quote)”").font(prominent ? .body : .subheadline) }
                    if let section = spot.section ?? label(spot.position) {
                        Text(prominent ? section : "It shows in \(section)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        // Each passage of the row is a button of its own.
        .buttonStyle(.borderless)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the passage")
        .accessibilityIdentifier(id)
    }
}

// MARK: The ways in

/// On a finished book's page.
struct EndingRow: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 14) {
                Image(systemName: "text.book.closed")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(BriefKind.afterword.title).font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                    Text("The ending explained, what led to it, and what to read next").font(.footnote).foregroundStyle(.secondary)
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

/// Over the last page when the reader turns past it: one button that finishes the book and opens
/// its last screen. Nothing of the ending is told until it is pressed.
struct EndCard: View {
    let model: BookReaderModel
    /// Whether there is a last screen to open.
    let more: Bool
    /// The next volume, if the library has it, and whether What to Read Next is on.
    var next: SeriesLogic.NextVolume? = nil
    var picks = false
    /// The library is here: no next volume means that there is none.
    var loaded = true
    var openNext: (Publication) -> Void = { _ in }
    var openPicks: () -> Void = {}
    let read: () -> Void
    let leave: () -> Void
    let close: () -> Void

    var body: some View {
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
                    if more { wide(BriefKind.afterword.title, id: "afterword.read", action: read).glassProminentButton() }
                } else {
                    wide("Finish the Book", id: "end.finish") {
                        Task {
                            await model.markFinished()
                            if model.finished, more { read() }
                        }
                    }
                    .glassProminentButton()
                    .disabled(model.finishing)
                    if let error = model.finishError {
                        Text(error).font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("end.error")
                    }
                }
                nextDoor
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

    /// One row of the same height whatever is in it, so that a volume found late changes nothing.
    @ViewBuilder private var nextDoor: some View {
        let inSeries = model.book.seriesIndex != nil && !(model.book.seriesTitle ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        switch EndingLogic.nextDoor(hasNextVolume: next != nil, picks: picks) {
        case .volume?:
            if let next { wide(next.buttonTitle, id: "endcard.next", lines: 2) { openNext(next.book) }.glassButton() }
        case .picks?:
            wide(BriefKind.nextRead.title, id: "endcard.picks", action: openPicks).glassButton()
        case nil:
            if EndingLogic.reservesNextDoor(inSeries: inSeries, hasNextVolume: false, picks: false, loaded: loaded) {
                wide(BriefKind.nextRead.title, id: "endcard.next.later") {}.glassButton().hidden().accessibilityHidden(true)
            }
        }
    }

    /// `lines`: a book's title may need a second one.
    private func wide(_ title: String, id: String, lines: Int = 1, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).lineLimit(lines).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 2)
        }
        .accessibilityIdentifier(id)
    }
}
