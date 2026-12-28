import SwiftUI

/// Everything stored on this device for offline reading, grouped by novel and book.
struct DownloadsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmDeleteAll = false
    @State private var deleting: NovelGroup?
    /// Size on disk, measured off the main thread whenever downloads change.
    @State private var diskSize: Int64 = 0
    /// Keep Next, chosen higher: asked for first where that comes to many chapters.
    @State private var raising: Int?

    private struct NovelGroup: Identifiable {
        let id: String
        let title: String
        let count: Int
        let queued: Int
    }

    private var groups: [NovelGroup] {
        _ = app.downloads.revision
        let index = app.store.downloadIndex().values
        var byNovel: [String: (String, Int)] = [:]
        for entry in index {
            let current = byNovel[entry.novelId] ?? (entry.novelTitle, 0)
            byNovel[entry.novelId] = (current.0.isEmpty ? entry.novelTitle : current.0, current.1 + 1)
        }
        let pending = Dictionary(grouping: app.downloads.queue + (app.downloads.active.map { [$0] } ?? []), by: \.novelId)
        for (novel, jobs) in pending where byNovel[novel] == nil { byNovel[novel] = (jobs.first?.novelTitle ?? "", 0) }
        return byNovel.map { id, value in
            NovelGroup(id: id, title: value.0.isEmpty ? (app.inLibrary(id)?.title ?? "Novel") : value.0,
                       count: value.1, queued: pending[id]?.count ?? 0)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var keptNote: String {
        let kept = app.library.filter { app.isKept($0.id) }.count
        var whose = "For the \(kept) novels with Keep Next on This Device."
        if kept == 0 { whose = "For novels with Keep Next on This Device in their menu." }
        if kept == 1 { whose = "For the novel with Keep Next on This Device." }
        return whose + " The next unread chapters are downloaded on Wi-Fi. Choosing fewer deletes nothing."
    }

    private func more(_ count: Int) -> Int {
        app.keptChapters(count, before: app.keptCount, for: Array(app.keptNovels))
    }

    private func choose(_ count: Int) {
        if more(count) > DownloadRules.askAbove { raising = count } else { app.keptCount = count }
    }

    private var keptPicker: some View {
        Picker("Keep Next", selection: Binding<Int>(get: { app.keptCount }, set: { choose($0) })) {
            ForEach(DownloadRules.keptChoices, id: \.self) { Text("\($0) Chapters").tag($0) }
        }
        .accessibilityIdentifier("downloads.keptCount")
        .alert("Download up to \(more(raising ?? 0)) chapters?", isPresented: Binding<Bool>(get: { raising != nil }, set: { if !$0 { raising = nil } }),
               presenting: raising) { count in
            Button("Download") { app.keptCount = count }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text(DownloadRules.takesTime) }
    }

    var body: some View {
        // Worked out once per redraw, not once for every place it is read.
        let groups = self.groups
        return List {
            if app.downloads.pendingCount > 0 || !app.downloads.failed.isEmpty {
                Section {
                    if let active = app.downloads.active {
                        HStack {
                            ProgressView().controlSize(.small)
                            VStack(alignment: .leading) {
                                Text(active.title).lineLimit(1)
                                Text(active.novelTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    if app.downloads.storageFull {
                        Label("This device is full. Downloads go on when there is room.", systemImage: "externaldrive.badge.exclamationmark")
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("downloads.full")
                    }
                    if app.downloads.waiting {
                        Label("Waiting for a connection", systemImage: "wifi.slash").foregroundStyle(.secondary)
                            .accessibilityIdentifier("downloads.waiting")
                    }
                    if app.downloads.queue.count > 0 {
                        LabeledContent("Waiting", value: "\(app.downloads.queue.count) \(app.downloads.queue.count == 1 ? "chapter" : "chapters")")
                        Button("Cancel All", role: .destructive) { app.downloads.cancelAll() }
                    }
                    ForEach(app.downloads.failed) { job in
                        HStack {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                            VStack(alignment: .leading) {
                                Text(job.title).lineLimit(1)
                                Text("Couldn't be downloaded" + (job.novelTitle.isEmpty ? "" : " · \(job.novelTitle)"))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button { app.downloads.dismissFailed(job) } label: {
                                Image(systemName: "xmark")
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Dismiss failed download")
                        }
                    }
                    if !app.downloads.failed.isEmpty {
                        Button("Retry Failed") { app.downloads.retryFailed() }
                    }
                } header: {
                    Text("Queue")
                } footer: {
                    if app.downloads.pendingCount > 0 { Text(DownloadRules.stay) }
                }
            }
            Section {
                if groups.isEmpty {
                    Text("No chapters downloaded. Download from a novel's menu or by swiping a chapter.")
                        .foregroundStyle(.secondary)
                }
                ForEach(groups) { group in
                    RouteLink(.novel(id: group.id, title: group.title), row: true) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.title).lineLimit(1)
                            Text(group.queued > 0 ? "\(group.count) downloaded · \(group.queued) queued" : (group.count == 1 ? "1 chapter" : "\(group.count) chapters"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        // Not the destructive role, which takes the row away before the answer.
                        Button { deleting = group } label: { Label("Delete", systemImage: "trash") }.tint(.red)
                    }
                    .contextMenu {
                        OpenNovelButton(id: group.id, title: group.title)
                        Divider()
                        Button(role: .destructive) { deleting = group } label: { Label("Delete Downloads", systemImage: "trash") }
                    }
                    .accessibilityIdentifier("downloads.novel.\(group.id)")
                }
            } header: {
                Text("Offline Chapters")
            } footer: {
                Text(ByteCountFormatter.string(fromByteCount: diskSize, countStyle: .file) + " on this device")
            }
            Section {
                keptPicker
            } header: {
                Text("Kept by Themselves")
            } footer: {
                Text(keptNote)
            }
            BookDownloadsSection()
            if !groups.isEmpty {
                Section {
                    Button("Delete All Downloads", role: .destructive) { confirmDeleteAll = true }
                        // Anchored to its button, so on iPad it points at it.
                        .confirmationDialog("Delete every downloaded chapter?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                            Button("Delete All", role: .destructive) { app.downloads.deleteAll() }
                        }
                }
            }
        }
        .navigationTitle("Downloads")
        .alert("Delete all downloads?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { group in
            Button("Delete", role: .destructive) { app.downloads.deleteNovel(group.id) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The downloaded chapters of \($0.title) will be deleted from this device.") }
        .themedBackground()
        .task(id: app.downloads.revision) {
            let store = app.store
            diskSize = await Task.detached { store.downloadsSize() }.value
        }
    }
}
