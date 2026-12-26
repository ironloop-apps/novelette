import SwiftUI

/// Moves a novel to the same work on another source. The server carries over read
/// history and Library membership, disables the old copy, and links the two.
struct MigrateSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let novelId: String
    let title: String
    let onDone: (String) -> Void

    @State private var query = ""
    @State private var searchOpen = false
    @State private var groups: [MigrateGroup] = []
    /// Starts true: the search runs as the sheet opens, so "no match" must not flash first.
    @State private var searching = true
    @State private var error: String?
    @State private var target: MigrateCandidate?
    @State private var moving = false
    /// Moved: what is left to say or to ask before the sheet goes.
    @State private var moved: Moved?
    @State private var failure: String?

    private struct Moved: Identifiable {
        var target: String
        var loss: String?
        var downloads: Int
        /// Taken off the queue.
        var waiting: Int
        var id: String { target }
        var text: String {
            [loss, waiting > 0 ? "\(waiting) \(waiting == 1 ? "chapter" : "chapters") still waiting to download from the old source \(waiting == 1 ? "was" : "were") taken off the queue." : nil, downloads > 0 ? "\(downloads) downloaded \(downloads == 1 ? "chapter is" : "chapters are") still the old source's. If you download them again, each old copy stays readable until its new one has arrived." : nil]
                .compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if searching {
                    HStack { Spacer(); ProgressView("Searching other sources…"); Spacer() }
                        .listRowBackground(Color.clear)
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                } else if groups.isEmpty {
                    Text("No other source has a match. Try a different title.").foregroundStyle(.secondary)
                }
                ForEach(groups) { group in
                    Section(app.sourceName(group.source)) {
                        if let failure = group.error {
                            Label(failure, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                        } else if (group.items ?? []).isEmpty {
                            Text("No results").font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(group.items ?? []) { candidate in
                            Button { target = candidate } label: {
                                HStack(spacing: 12) {
                                    Color.clear.frame(width: 44, height: 66)
                                        .overlay { CoverImage(url: candidate.cover, title: candidate.title, nsfw: candidate.nsfwCover ?? false, mode: candidate.nsfwCoverMode) }
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(candidate.title).foregroundStyle(.primary).lineLimit(2)
                                        if let latest = candidate.latestChapter { Text(latest).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                                    }
                                    Spacer(minLength: 0)
                                }
                                // The whole row: on iPad most of it is beside the title.
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("migrate.\(candidate.targetId)")
                        }
                    }
                }
            }
            .searchable(text: $query, isPresented: $searchOpen, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title on the other source")
            .sheetSearchedByKey($searchOpen)
            .onSubmit(of: .search) { Task { await search() } }
            .navigationTitle("Migrate Source")
            .themedBackground()
            .navigationBarTitleDisplayMode(.inline)
            // While moving, the list is inert and a spinner sits in the bar, as in Apple's apps.
            .disabled(moving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if moving { ToolbarItem(placement: .confirmationAction) { ProgressView() } }
            }
            .task {
                if query.isEmpty { query = title }
                await search()
            }
            // From a list row: centred, rather than floating off the row on iPad.
            .alert("Move to \(app.sourceName(target?.source ?? ""))?", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
                Button("Cancel", role: .cancel) {}
                Button("Migrate") { if let target { Task { await migrate(to: target) } } }
            } message: {
                Text("Read history, categories and Library membership move to the new copy, and this one is disabled. Migrating back later is a fresh migration.")
            }
            .alert("Couldn't Move It", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK") {}
            } message: { Text(failure ?? "") }
            .alert("Moved", isPresented: Binding(get: { moved != nil }, set: { if !$0 { moved = nil } }), presenting: moved) { done in
                if done.downloads > 0 {
                    Button("Download Them Again") { Task { await downloadAgain(from: done.target) } }
                    Button("Keep the Old Ones") { onDone(done.target) }
                } else {
                    Button("OK") { onDone(done.target) }
                }
            } message: { Text($0.text) }
        }
        .toolSheet(half: false)
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { searching = false; return }
        searching = true
        defer { searching = false }
        do {
            groups = try await app.api.migrateSearch(from: novelId, query: q)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The new source's list is fetched first, which can take a while; the sheet says so meanwhile.
    private func downloadAgain(from new: String) async {
        moving = true
        defer { moving = false }
        let found = await app.moveDownloads(from: novelId, to: new)
        onDone(new)
        guard !found else { return }
        let why = app.novelEntry(new).chapters.isEmpty ? "The new source's chapter list couldn't be loaded" : "The downloaded chapters weren't found on the new source"
        // Once the sheet has gone: shown over it, it would go with it.
        try? await Task.sleep(nanoseconds: 600_000_000)
        app.notice = why + ", so nothing is downloaded again. The old copies stay readable."
    }

    private func migrate(to candidate: MigrateCandidate) async {
        moving = true
        defer { moving = false }
        do {
            // Marks still waiting here belong to the old copy, whose history moves with it.
            await app.outbox.drain(using: app.api)
            let result = try await app.api.migrate(from: novelId, to: candidate.targetId)
            // Looked at a moment ago, it would still show what was read before the move.
            app.novelPages[candidate.targetId]?.fetchedAt = nil
            // The old source's chapters still on their way aren't wanted any more; those here stay.
            var waiting = app.downloads.cancel(novel: novelId)
            // The same is wanted of the new copy.
            if app.isKept(novelId) {
                waiting = 0 // those come from the new one by themselves
                app.setKept([novelId], false)
                app.setKept([candidate.targetId], true, quietly: true)
            }
            let done = Moved(target: candidate.targetId, loss: result.loss, downloads: app.downloadCount(novel: novelId), waiting: waiting)
            if done.text.isEmpty { onDone(done.target) } else { moved = done }
        } catch {
            // The results stay, to try again or pick another.
            failure = ChapterTrouble.move(error)
        }
    }
}
