import SwiftUI

// The Timeline: a book that jumps in time, straightened out as far as it has been read.

/// One book's timeline, fetched as sections are finished and kept to read offline.
@MainActor
@Observable
final class TimelineSession {
    let bookId: String
    private let api: APIClient
    private let store: OfflineStore
    private(set) var timeline: BookTimeline?
    private(set) var error: APIError?
    @ObservationIgnored private var asked = 0

    init(bookId: String, api: APIClient, store: OfflineStore) {
        self.bookId = bookId
        self.api = api
        self.store = store
    }

    /// Whether there is anything to open: most books are told in order and have no timeline.
    var isReady: Bool { timeline?.isReady == true }

    /// `position`: the section being read; `.max` once the book is finished. Offline, a kept
    /// timeline is used only if it goes no further than that.
    func load(position: Int?, revision: String) async {
        asked += 1
        let request = asked
        let key = "ai-timeline:\(bookId)"
        do {
            let fetched = try await api.timeline(publicationId: bookId)
            guard request == asked else { return }
            timeline = fetched
            error = nil
            let told = (fetched.events ?? []).compactMap(\.position).max() ?? -1
            store.write(BookAISession.Cached(revision: revision, boundary: max(position ?? 0, told + 1), value: fetched), key: key)
        } catch let failure as APIError {
            guard request == asked else { return }
            error = failure
            timeline = nil
            guard failure.isOffline, let position, let kept = store.read(BookAISession.Cached<BookTimeline>.self, key: key),
                  RecapLogic.cacheUsable(cachedBoundary: kept.boundary, cachedRevision: kept.revision, wanted: position, revision: revision)
            else { return }
            timeline = kept.value
        } catch {}
    }

    /// Back to an earlier section or another start: what was here could be from further on.
    func forget() {
        asked += 1
        timeline = nil
    }
}

struct BookTimelineView: View {
    @Environment(\.dismiss) private var dismiss
    let session: TimelineSession
    let reload: () async -> Void
    /// Shows where the book tells an event.
    let show: (BookTimeline.Event) -> Void

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if let timeline = session.timeline, timeline.isReady {
                        let rows = TimelineLogic.rows(timeline)
                        Section {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                TimelineRowView(row: row, first: index == 0, last: index == rows.count - 1) { event in
                                    dismiss()
                                    show(event)
                                }
                                .id(row.id)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            }
                        } header: {
                            Text("In the order it happened, as far as you've read").textCase(nil)
                        } footer: {
                            Text(footer(timeline))
                                .accessibilityIdentifier("timeline.model")
                        }
                        .readerCards()
                    }
                }
                .refreshable { await reload() }
                .accessibilityIdentifier("timeline.list")
                .overlay { if !session.isReady { empty } }
                .task(id: session.isReady) {
                    guard session.isReady else { return }
                    // The rows have to be laid out before one can be scrolled to.
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    proxy.scrollTo("here", anchor: .center)
                }
            }
            .themedBackground()
            .readerSurfaceInside()
            .navigationTitle("Timeline")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("timeline.done")
                }
            }
            .task { await reload() }
        }
        .presentationDetents([.medium, .large])
    }

    private func footer(_ timeline: BookTimeline) -> String {
        let place = timeline.here == nil ? "Your own place shows here once you're a few pages into a chapter. " : ""
        return place + RecapLogic.attribution(timeline.model) + ". AI can make mistakes. Tap an event to see where the book tells it."
    }

    @ViewBuilder private var empty: some View {
        if let error = session.error {
            ContentUnavailableView {
                Label("Can't Show the Timeline", systemImage: error.isOffline ? "wifi.exclamationmark" : "calendar.day.timeline.left")
            } description: {
                Text(error.isOffline ? "Can't connect right now, and no timeline for this page is saved here." : "It couldn't be loaded right now.")
                    .accessibilityIdentifier("timeline.error")
            } actions: {
                Button("Try Again") { Task { await reload() } }.glassButton().accessibilityIdentifier("timeline.retry")
            }
        } else if session.timeline == nil {
            ProgressView()
        } else {
            let words = TimelineLogic.nothing(session.timeline)
            ContentUnavailableView {
                Label(words.title, systemImage: "calendar.day.timeline.left")
            } description: {
                Text(words.text)
            } actions: {
                if session.timeline?.status == "writing" || session.timeline?.status == "none" {
                    Button("Check Again") { Task { await reload() } }.glassButton().accessibilityIdentifier("timeline.reload")
                }
            }
        }
    }
}

/// An event on its line, or the reader's own place.
private struct TimelineRowView: View {
    let row: TimelineLogic.Row
    let first: Bool
    let last: Bool
    let show: (BookTimeline.Event) -> Void

    var body: some View {
        switch row {
        case .event(let event):
            Button { show(event) } label: {
                line(marker: Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 2, dash: event.sure == false ? [2, 2] : []))
                    .frame(width: 11, height: 11)) {
                    if let when = TimelineLogic.when(event.when) {
                        Text(when).font(.subheadline.weight(.semibold))
                    }
                    Text(event.text).font(.body)
                    let told = [event.section.map { "Told in \($0)" }, event.sure == false ? "Its place is a guess" : nil].compactMap { $0 }
                    if !told.isEmpty { Text(told.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canOpen(event))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(TimelineLogic.spoken(row))
            .accessibilityAddTraits(canOpen(event) ? .isButton : [])
            .accessibilityIdentifier("timeline.event.\(event.id)")
        case .here(let here):
            line(marker: Circle().fill(Color.accentColor).frame(width: 13, height: 13)) {
                Text("You Are Here").font(.subheadline.weight(.bold)).foregroundStyle(Color.accentColor)
                let detail = [here.section, TimelineLogic.when(here.when)].compactMap { $0 }.joined(separator: " · ")
                if !detail.isEmpty { Text(detail).font(.subheadline) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(TimelineLogic.spoken(row))
            .accessibilityIdentifier("timeline.here")
        }
    }

    private func canOpen(_ event: BookTimeline.Event) -> Bool {
        event.resourceId != nil || event.position != nil
    }

    private func line(marker: some View, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 4) {
                Rectangle().fill(first ? Color.clear : Color.secondary.opacity(0.35)).frame(width: 2, height: 10)
                marker
                Rectangle().fill(last ? Color.clear : Color.secondary.opacity(0.35)).frame(width: 2).frame(maxHeight: .infinity)
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) { content() }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
