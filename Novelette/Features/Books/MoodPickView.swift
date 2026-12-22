import SwiftUI

// "Pick by Mood": chooses books from the user's own library for a described or preset mood.
// State lives on BookShelves so closing and reopening the sheet preserves the last mood and
// continues polling for the real picks while quick suggestions are on screen.

@MainActor
@Observable
final class MoodPickSession {
    private let api: APIClient

    var state = MoodState()
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    init(api: APIClient) {
        self.api = api
    }

    func pick(_ rawMood: String) {
        guard let valid = MoodLogic.validate(rawMood) else { return }
        requestTask?.cancel()
        pollTask?.cancel()
        pollTask = nil
        state.beginFetch(mood: valid)
        requestTask = Task { [weak self] in
            await self?.runInitialFetch(for: valid)
        }
    }

    func resumePollingIfNeeded() {
        guard state.shouldPoll, pollTask == nil || pollTask?.isCancelled == true else { return }
        ensurePolling()
    }

    func reset() {
        requestTask?.cancel()
        requestTask = nil
        pollTask?.cancel()
        pollTask = nil
        state = MoodState()
    }

    private func runInitialFetch(for mood: String) async {
        do {
            let response = try await api.pickByMood(mood: mood, limit: 8)
            guard !Task.isCancelled else { return }
            state.apply(response, for: mood)
            if state.shouldPoll {
                ensurePolling()
            }
        } catch is CancellationError {
        } catch APIError.status(429) {
            guard !Task.isCancelled, state.activeMood == mood else { return }
            state.apply(
                MoodPickResponse(mood: mood, items: [], pending: false, limited: true, error: "Too many picks this hour. Try again later."),
                for: mood
            )
        } catch {
            guard !Task.isCancelled else { return }
            state.applyFailure(errorMessage(for: error), for: mood)
        }
    }

    private func ensurePolling() {
        guard pollTask == nil || pollTask?.isCancelled == true, state.shouldPoll else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.state.shouldPoll else { break }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, self.state.shouldPoll else { break }
                let targetMood = self.state.activeMood
                do {
                    let response = try await self.api.pickByMood(mood: targetMood, limit: 8)
                    guard !Task.isCancelled else { break }
                    self.state.apply(response, for: targetMood)
                } catch is CancellationError {
                    break
                } catch APIError.status(429) {
                    guard !Task.isCancelled else { break }
                    self.state.apply(
                        MoodPickResponse(mood: targetMood, items: self.state.items, pending: false, limited: true, error: "Too many picks this hour. Try again later."),
                        for: targetMood
                    )
                    break
                } catch {
                    // Keep polling if quick suggestions are already displayed; otherwise surface the error.
                    if self.state.items.isEmpty {
                        self.state.applyFailure(self.errorMessage(for: error), for: targetMood)
                        break
                    }
                }
            }
            if !Task.isCancelled { self?.pollTask = nil }
        }
    }

    private func errorMessage(for error: Error) -> String {
        switch error as? APIError {
        case .network?: return "Can't reach the server."
        case .unauthorized?: return "Unauthorized — check the API key in Settings."
        case .status(501)?: return "Pick by Mood isn't turned on for this server."
        default: return "Couldn't pick books right now."
        }
    }
}

struct MoodPickSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    var openBook: ((Publication) -> Void)? = nil

    var body: some View {
        @Bindable var session = app.shelves.mood
        NavigationStack {
            List {
                Section {
                    inputField(draft: $session.state.draft)
                    MoodChipFlow {
                        ForEach(Array(MoodLogic.presets.enumerated()), id: \.offset) { index, preset in
                            let selected = session.state.activeMood == preset
                            Button {
                                session.pick(preset)
                            } label: {
                                Text(preset)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        selected ? Color.accentColor : Color.secondary.opacity(0.14),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("mood.chip.\(index)")
                        }
                    }
                    .padding(.vertical, 4)
                }

                if !session.state.items.isEmpty {
                    Section {
                        ForEach(Array(session.state.items.enumerated()), id: \.element.publicationId) { index, item in
                            pickRow(item, index: index)
                        }
                    } header: {
                        picksHeader(state: session.state)
                    } footer: {
                        if session.state.limited {
                            Text(session.state.serverError ?? "Too many picks this hour.")
                        } else if session.state.fallback {
                            Text("The AI couldn't choose this time. Pick the mood again to retry.")
                        }
                    }
                } else {
                    statusSection(session: session)
                }
            }
            .navigationTitle("Pick by Mood")
            .navigationBarTitleDisplayMode(.inline)
            .themedBackground()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("mood.done")
                }
            }
            .onAppear {
                session.resumePollingIfNeeded()
            }
        }
        .presentationDetents([.large])
    }

    private func inputField(draft: Binding<String>) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "wand.and.stars")
                .foregroundStyle(Color.accentColor)
            TextField("What are you in the mood for?", text: draft)
                .submitLabel(.search)
                .onSubmit {
                    app.shelves.mood.pick(draft.wrappedValue)
                }
                .accessibilityIdentifier("mood.field")
            if MoodLogic.validate(draft.wrappedValue) != nil {
                Button {
                    app.shelves.mood.pick(draft.wrappedValue)
                } label: {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Find picks")
            }
        }
    }

    private func picksHeader(state: MoodState) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(state.pending || state.fallback ? "Quick ideas" : "Picked for this mood")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .textCase(nil)
                if state.pending {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityIdentifier("mood.pending")
                }
            }
            Text(state.pending
                 ? "Better picks are coming, usually in a few minutes"
                 : state.fallback ? "From your library, by length and tags"
                 : (RecapLogic.modelName(state.model).map { "Picked by AI · \($0)" } ?? "From your library"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
    }

    private func pickRow(_ item: MoodPickItem, index: Int) -> some View {
        let matched = app.publications.first { $0.id == item.publicationId }
        let coverURL = matched?.cover ?? item.cover
        let author = matched?.author ?? item.author
        let hours = MoodLogic.hoursText(item.estHours)

        return Button {
            openPick(item, cached: matched)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Color.clear
                    .frame(width: 48, height: 72)
                    .overlay { CoverImage(url: coverURL, title: item.title) }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    let meta = [author, hours].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let reason = item.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                        Text(reason.capitalizedFirst)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("mood.pick.\(index)")
    }

    @ViewBuilder
    private func statusSection(session: MoodPickSession) -> some View {
        switch session.state.phase {
        case .loading:
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Finding books for this mood…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
        case .limited:
            Section {
                ContentUnavailableView(
                    "Too Many Picks This Hour",
                    systemImage: "hourglass",
                    description: Text(session.state.serverError ?? "Too many picks this hour. Try again later.")
                )
            }
        case .failed(let message):
            Section {
                ContentUnavailableView {
                    Label("Couldn't Load Picks", systemImage: "wand.and.stars")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { session.pick(session.state.activeMood) }
                }
            }
        case .idle, .pending, .ready:
            Section {
                ContentUnavailableView(
                    "Pick by Mood",
                    systemImage: "wand.and.stars",
                    description: Text("Choose a mood above or describe what you feel like reading from your library.")
                )
            }
        }
    }

    private func openPick(_ item: MoodPickItem, cached: Publication?) {
        if let cached {
            dismiss()
            if let openBook {
                openBook(cached)
            } else {
                app.open(book: cached)
            }
            return
        }
        Task {
            guard let fetched = try? await app.api.publication(item.publicationId) else { return }
            dismiss()
            if let openBook {
                openBook(fetched)
            } else {
                app.open(book: fetched)
            }
        }
    }
}

private struct MoodChipFlow: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
