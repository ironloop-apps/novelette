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
    var who: PublicationWho? = nil
    var upto: Int? = nil

    @State private var selectedPerson: String?
    @State private var openPeriods: Set<String> = []
    @State private var seededPeriods = false

    var body: some View {
        let people = visiblePeople
        let activePerson = people.first { $0.name == selectedPerson }

        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if let timeline = session.timeline, timeline.isReady {
                        let rows = TimelineLogic.rows(timeline, person: activePerson)
                        let periods = activePerson == nil ? TimelineLogic.periods(rows) : []
                        if !periods.isEmpty {
                            ForEach(Array(periods.enumerated()), id: \.element.id) { index, period in
                                let isOpen = openPeriods.contains(period.id)
                                Section {
                                    if isOpen {
                                        eventRows(period.rows)
                                    }
                                } header: {
                                    periodHeader(period, isOpen: isOpen, index: index)
                                } footer: {
                                    if index == periods.count - 1 {
                                        Text(footer(timeline))
                                            .accessibilityIdentifier("timeline.model")
                                    }
                                }
                                .readerCards()
                            }
                        } else {
                            Section {
                                eventRows(rows)
                            } header: {
                                Text(activePerson.map { "Events with \($0.name)" } ?? "In the order it happened, as far as you've read")
                                    .textCase(nil)
                            } footer: {
                                Text(footer(timeline))
                                    .accessibilityIdentifier("timeline.model")
                            }
                            .readerCards()
                        }
                    }
                }
                .accessibilityIdentifier("timeline.list")
                .overlay { if !session.isReady { empty } }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !people.isEmpty {
                        personFilter(people: people, selected: activePerson?.name)
                            .readerFieldBar()
                    }
                }
                .task(id: "\(session.isReady)|\(session.timeline?.events?.count ?? 0)") {
                    guard session.isReady, let timeline = session.timeline else { return }
                    let periods = TimelineLogic.periods(TimelineLogic.rows(timeline))
                    if !periods.isEmpty, !seededPeriods {
                        if let here = periods.first(where: \.containsHere) ?? periods.last {
                            openPeriods = [here.id]
                        }
                        seededPeriods = true
                    }
                    // The rows have to be laid out before one can be scrolled to.
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    proxy.scrollTo("here", anchor: .center)
                }
            }
            .themedBackground()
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

    private var visiblePeople: [PublicationWho.Item] {
        guard let timeline = session.timeline, timeline.isReady, let items = who?.items else { return [] }
        let limit = upto.flatMap { u in who.map { min($0.upto, u) } } ?? who?.upto
        return TimelineLogic.people(in: timeline, from: items, upto: limit)
    }

    @ViewBuilder private func eventRows(_ rows: [TimelineLogic.Row]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            TimelineRowView(row: row, first: index == 0, last: index == rows.count - 1) { event in
                dismiss()
                show(event)
            }
            .id(row.id)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        }
    }

    private func periodHeader(_ period: TimelineLogic.Period, isOpen: Bool, index: Int) -> some View {
        Button {
            withAnimation(.snappy) {
                if isOpen { openPeriods.remove(period.id) } else { openPeriods.insert(period.id) }
            }
        } label: {
            HStack(spacing: 8) {
                Text(period.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if period.containsHere {
                    Text("You Are Here")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: Capsule())
                }
                Spacer(minLength: 8)
                Text("\(period.eventCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityHint(isOpen ? "Collapses this period" : "Expands this period")
        .accessibilityIdentifier("timeline.period.\(index)")
    }

    private func personFilter(people: [PublicationWho.Item], selected: String?) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                filterChip("All", active: selected == nil, id: "timeline.person.all") {
                    withAnimation(.snappy) { selectedPerson = nil }
                }
                ForEach(people, id: \.name) { person in
                    filterChip(person.name, active: selected == person.name, id: "timeline.person.\(person.name)") {
                        withAnimation(.snappy) { selectedPerson = selected == person.name ? nil : person.name }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("timeline.filter")
    }

    private func filterChip(_ title: String, active: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(active ? Color.white : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(active ? Color.accentColor : Color.secondary.opacity(0.16), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier(id)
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
