import SwiftUI
import UserNotifications

/// One page of Settings: its row, and what a search finds it by.
@MainActor private struct SettingsPage: Identifiable {
    nonisolated let id: String
    let title: String
    let symbol: String
    let color: Color
    /// The options on the page, as named there, so a search for one finds the page.
    var options: [String] = []
    let destination: @MainActor () -> AnyView

    init<V: View>(_ id: String, _ title: String, _ symbol: String, _ color: Color, _ options: [String] = [], @ViewBuilder _ destination: @escaping @MainActor () -> V) {
        self.id = id; self.title = title; self.symbol = symbol; self.color = color; self.options = options
        self.destination = { AnyView(destination()) }
    }
}

/// A row's icon as the system's Settings draws it: white on a coloured tile.
private struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 29, height: 29)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var searchOpen = false
    /// iPad: the page open beside the list, or in a narrow window over it. The one last chosen is there
    /// again after a relaunch.
    @State private var page: String?
    @AppStorage("settings.page") private var lastPage = "reader"
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var split: Bool { app.isPad && sizeClass == .regular }

    private static let server = SettingsPage("connection", "Server", "server.rack", .blue, ["Address", "API key", "Test & Save", "Clear Credentials"]) { ConnectionSettingsView() }
    private static let reading: [SettingsPage] = [
        SettingsPage("reader", "Reading", "textformat.size", .orange,
                     ["Paged", "Scroll", "Theme", "Font", "Size", "Line spacing", "Paragraph spacing", "Letter spacing", "Justify", "Margins", "Text width", "Line length",
                      "Page turn", "Swipe to turn pages", "Right-to-left", "Page breaks", "Page numbers", "Progress bar", "Mark read on the last page",
                      "Load the next chapter ahead", "Two pages in landscape", "Tap zones"]) { ReaderSettingsForm() },
        SettingsPage("display", "Display & Theme", "paintpalette.fill", .purple,
                     ["Blur sensitive covers", "Resume from the History Tab", "Library grid", "Columns", "Appearance", "Dark mode", "Accent", "Text colour", "Background colour"]) { DisplaySettingsView() },
        SettingsPage("categories", "Categories", "folder.fill", .teal) { CategoriesSettingsView() },
        SettingsPage("ai", "Book AI", "sparkles", .indigo, AIFeature.allCases.map(\.title) + ["AI Recaps", "Show It After a Break"]) { BookAISettingsView() },
    ]
    private static let words: [SettingsPage] = [
        SettingsPage("dictionaries", "Dictionaries", "character.book.closed.fill", .brown, ["Look up a word", "Define"]) { DictionariesSettingsView() },
        SettingsPage("pronunciation", "Pronunciation", "speaker.wave.2.fill", .pink, ["Speed", "Voice"]) { PronunciationSettingsView() },
        SettingsPage("wordbank", WordbankView.title, "bookmark.fill", .yellow, ["Wordbank", "Saved words", "Highlights"]) { WordbankView() },
    ]
    private static let device: [SettingsPage] = [
        SettingsPage("notifications", "Notifications", "bell.badge.fill", .red, ["Push alerts"]) { NotificationSettingsView() },
        SettingsPage("background", "Background Refresh", "arrow.clockwise", .green, ["Refresh Library in Background", "Download Queued Chapters on Wi-Fi"]) { BackgroundSettingsView() },
        SettingsPage("downloads", "Downloads", "arrow.down.circle.fill", .blue, ["Offline chapters", "Delete All Downloads", "Keep Next Chapters", "Keep the Book You're Reading"]) { DownloadsView() },
        SettingsPage("storage", "Storage", "internaldrive.fill", .gray, ["Clear Reading Cache", "Clear Cover Cache", "Offline books"]) { StorageSettingsView() },
        SettingsPage("logs", "Logs", "doc.text.magnifyingglass", .gray, ["Memory in use"]) { LogsView() },
    ]

    private var term: String { query.trimmingCharacters(in: .whitespaces) }
    private var lockMatches: Bool { ["Require Face ID", "App lock", "Privacy", "Passcode"].contains { $0.localizedStandardContains(term) } }

    /// The pages a search finds, each with the options that matched (none when the page's own name did).
    private static let pages = [server] + reading + words + device
    private var matches: [(page: SettingsPage, options: [String])] {
        Self.pages.compactMap { page in
            let options = page.options.filter { $0.localizedStandardContains(term) }
            return page.title.localizedStandardContains(term) || !options.isEmpty ? (page, options) : nil
        }
    }

    var body: some View {
        Group {
            if split { beside } else { stacked }
        }
        .onChange(of: app.settingsPage, initial: true) { _, asked in
            guard let asked else { return }
            page = asked
            app.settingsPage = nil
        }
        .onChange(of: page) { _, page in
            if let page { lastPage = page } else if app.isPad, !split { RootTabBarController.current?.settingsListShows() }
        }
    }

    /// iPad: the list and its page side by side, as in the system's Settings.
    private var beside: some View {
        let open = Self.pages.first { $0.id == page ?? lastPage } ?? Self.server
        return NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: Binding<String?>(get: { open.id }, set: { if let id = $0 { page = id } })) { rows }
                .listStyle(.insetGrouped)
                .accessibilityIdentifier("settings.list")
                .modifier(SettingsSearch(query: $query, open: $searchOpen, none: nothingFound))
                .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 380)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            RoutedStack { open.destination().navigationDestination(for: Route.self) { routeDestination($0) } }.id(open.id)
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var stacked: some View {
        RoutedStack {
            Form { rows }
                .modifier(SettingsSearch(query: $query, open: $searchOpen, none: nothingFound))
                .navigationDestination(for: Route.self) { routeDestination($0) }
                .navigationDestination(item: $page) { id in Self.pages.first { $0.id == id }?.destination() }
        }
    }

    private var nothingFound: Bool { !term.isEmpty && matches.isEmpty && !lockMatches }

    @ViewBuilder private var rows: some View {
        if term.isEmpty {
            Section { row(Self.server, value: app.credentials.isComplete ? host : "Not set") }
            Section { ForEach(Self.reading) { row($0) } }
            Section("Words") {
                ForEach(Self.words) { row($0, value: $0.id == "wordbank" ? "\(app.wordbank.entries.count)" : nil) }
            }
            lockSection
            Section { ForEach(Self.device) { row($0, value: $0.id == "downloads" ? downloadsNote : nil) } }
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–")
            }
        } else {
            let found = matches
            if !found.isEmpty {
                Section { ForEach(found, id: \.page.id) { row($0.page, detail: $0.options.joined(separator: ", ")) } }
            }
            if lockMatches { lockSection }
        }
    }

    private func row(_ page: SettingsPage, value: String? = nil, detail: String = "") -> some View {
        Group {
            if split {
                face(page, value, detail)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
            } else if app.isPad {
                // Opened by its name, so that it stays open as the window widens.
                Button { self.page = page.id } label: {
                    HStack(spacing: 8) {
                        face(page, value, detail)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(Color.primary)
                    .contentShape(Rectangle())
                }
            } else {
                NavigationLink { page.destination() } label: { face(page, value, detail) }
            }
        }
        .accessibilityIdentifier("settings.\(page.id)")
        .tag(page.id)
    }

    private func face(_ page: SettingsPage, _ value: String?, _ detail: String) -> some View {
        LabeledContent {
            if let value { Text(value).foregroundStyle(.secondary).lineLimit(1) }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            } icon: { SettingsIcon(symbol: page.symbol, color: page.color) }
        }
    }

    @ViewBuilder private var lockSection: some View {
        @Bindable var app = app
        Section {
            Toggle(isOn: Binding(get: { app.lockEnabled }, set: { setLock($0) })) {
                Label { Text("Require Face ID") } icon: { SettingsIcon(symbol: "faceid", color: .green) }
            }
            if app.lockEnabled {
                Picker("Lock after", selection: $app.lockGrace) {
                    Text("Immediately").tag(0)
                    Text("After 1 minute").tag(60)
                    Text("After 5 minutes").tag(300)
                    Text("After 15 minutes").tag(900)
                }
            }
        } footer: {
            Text("Locks Novelette when it has been in the background longer than this, and hides it in the app switcher. This is a privacy screen, not encryption.")
        }
    }

    private var downloadsNote: String? {
        let failed = app.downloads.failed.count
        if failed > 0 { return "\(failed) failed" }
        return app.downloads.pendingCount > 0 ? "\(app.downloads.pendingCount) to go" : nil
    }

    private var host: String { URL(string: app.credentials.baseURL)?.host ?? app.credentials.baseURL }

    private func setLock(_ on: Bool) {
        guard on else { app.lockEnabled = false; return }
        AppLock.turnOn(app)
    }
}

/// The list's search and title, the same beside its page and on its own.
private struct SettingsSearch: ViewModifier {
    @Binding var query: String
    @Binding var open: Bool
    let none: Bool

    func body(content: Content) -> some View {
        content
            .overlay { if none { ContentUnavailableView.search(text: query.trimmingCharacters(in: .whitespaces)) } }
            .searchable(text: $query, isPresented: $open, prompt: "Search")
            .searchedByKey("Search Settings", open: $open)
            .navigationTitle("Settings")
            .themedBackground()
    }
}

struct ConnectionSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var key = ""
    @State private var status: String?
    @State private var ok = false
    @State private var testing = false
    @State private var showKey = false
    @State private var confirmClear = false
    @State private var confirmServerChange = false
    private enum Field { case url, key }
    @FocusState private var focus: Field?

    /// Saving a different server clears the downloads and caches of the current one.
    private var changesServer: Bool {
        !app.credentials.baseURL.isEmpty && Credentials.normalise(url) != app.credentials.baseURL
    }

    var body: some View {
        Form {
            Section {
                TextField("https://reader.example.com", text: $url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .url)
                    .submitLabel(.next)
                    .onSubmit { focus = .key }
                    .accessibilityIdentifier("connection.url")
                HStack {
                    Group {
                        if showKey { TextField("API key", text: $key) } else { SecureField("API key", text: $key) }
                    }
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .key)
                    .accessibilityIdentifier("connection.key")
                    Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showKey ? "Hide API key" : "Show API key")
                        .accessibilityIdentifier("connection.showKey")
                }
            } footer: {
                Text("The address is scheme and host only. The key is stored in the iOS Keychain on this device.")
            }
            Section {
                Button {
                    focus = nil
                    if changesServer { confirmServerChange = true } else { Task { await test() } }
                } label: {
                    HStack {
                        Text("Test & Save")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(url.isEmpty || key.isEmpty || testing)
                .accessibilityIdentifier("connection.save")
                // Anchored to its button, so on iPad it points at it.
                .confirmationDialog("Switch to this server?", isPresented: $confirmServerChange, titleVisibility: .visible) {
                    Button("Test & Save", role: .destructive) { Task { await test() } }
                } message: {
                    Text("Downloaded chapters and caches for the current server are cleared once it connects. Your words and highlights are kept.")
                }
                if let status {
                    Label(status, systemImage: ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(ok ? .green : .red)
                }
            }
            if app.credentials.isComplete {
                Section {
                    Button("Clear Credentials", role: .destructive) { confirmClear = true }
                        .accessibilityIdentifier("connection.clear")
                        // Anchored to its button, so on iPad it points at it.
                        .confirmationDialog("Clear the server address and key?", isPresented: $confirmClear, titleVisibility: .visible) {
                            Button("Clear Credentials", role: .destructive) {
                                app.saveCredentials(Credentials(baseURL: "", apiKey: ""))
                                url = ""; key = ""; status = nil
                            }
                        } message: { Text("Downloads and the saved Library for this server are removed from the device.") }
                }
            }
        }
        .navigationTitle("Server")
        .themedBackground()
        .onAppear {
            url = app.credentials.baseURL
            key = app.credentials.apiKey
        }
    }

    private func test() async {
        focus = nil
        testing = true
        defer { testing = false }
        let candidate = Credentials(baseURL: Credentials.normalise(url), apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines))
        let transport: Transport = app.isUITesting ? SampleTransport() : URLSessionTransport()
        let probe = APIClient(transport: transport, credentials: candidate)
        do {
            try await probe.testConnection()
            app.saveCredentials(candidate)
            url = candidate.baseURL
            ok = true
            status = "Connected"
            await app.loadLibrary()
        } catch {
            ok = false
            status = error.localizedDescription
        }
    }
}

struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var needsProject = false
    @State private var permission: UNAuthorizationStatus?

    var body: some View {
        @Bindable var push = app.push
        Form {
            // Only when the server doesn't give the id itself.
            if needsProject {
                Section {
                    TextField("Push project id", text: $push.projectId)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("The server sends new-chapter alerts through Expo's push service. Paste the project id used by the server's push setup.")
                }
            }
            Section {
                if app.push.isRegistered {
                    Button("Turn Off Push Alerts", role: .destructive) { Task { await app.push.disable() } }
                } else {
                    Button("Turn On Push Alerts") { Task { await app.push.enable() } }
                }
                if !app.push.status.isEmpty { Text(app.push.status).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                if app.push.oldAlertsMayArrive, permission == .authorized {
                    Text("Alerts set up in the previous version can still arrive. To stop them, turn push alerts on here and then off again, or turn off notifications for Novelette in iOS Settings.")
                        .accessibilityIdentifier("push.oldAlerts")
                }
            }
            Section {
                LabeledContent("iOS permission", value: {
                    switch permission {
                    case .authorized, .provisional, .ephemeral: return "Allowed"
                    case .denied: return "Blocked"
                    case .notDetermined: return "Not asked yet"
                    default: return "–"
                    }
                }())
                if permission == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open iOS Settings", destination: url)
                }
            } footer: {
                if permission == .denied { Text("Notifications are blocked for Novelette in iOS Settings, so alerts cannot be shown.") }
            }
        }
        .navigationTitle("Notifications")
        .themedBackground()
        .task { permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
        .task {
            await app.push.findProject()
            needsProject = app.push.projectId.isEmpty
        }
    }
}

struct StorageSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var downloads: Int64 = 0
    @State private var count = 0
    @State private var covers: Int64 = 0
    @State private var readingCache: Int64 = 0
    @State private var confirmBooks = false
    /// The previous version's downloads, which nothing opens any more.
    @State private var oldDownloads: Int64 = 0
    @State private var confirmOld = false
    @State private var measuring = false
    @State private var measureAgain = false

    var body: some View {
        Form {
            Section {
                // Deleting them lives on the Downloads page, with what they are.
                NavigationLink { DownloadsView() } label: {
                    LabeledContent("Downloads", value: count == 0 ? "None"
                        : "\(count) chapters · " + ByteCountFormatter.string(fromByteCount: downloads, countStyle: .file))
                }
                .accessibilityIdentifier("storage.downloads")
            }
            Section {
                LabeledContent("Reading cache", value: ByteCountFormatter.string(fromByteCount: readingCache, countStyle: .file))
                Button("Clear Reading Cache") { app.store.clearReadingCache(); measure() }
                    .accessibilityIdentifier("storage.clearReadingCache")
            } header: { Text("Cache") } footer: {
                Text("Saved novel pages, chapter lists and the chapters read lately. They are fetched again when needed; downloads and reading positions are kept.")
            }
            Section("Books") {
                LabeledContent("Offline books", value: "\(app.books.installed.count)")
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: app.books.totalBytes, countStyle: .file))
                Button("Remove All Offline Books", role: .destructive) { confirmBooks = true }
                    .disabled(app.books.installed.isEmpty)
                    // Anchored to its button, so on iPad it points at it.
                    .confirmationDialog("Remove every offline book?", isPresented: $confirmBooks, titleVisibility: .visible) {
                        Button("Remove All", role: .destructive) { app.books.removeAll() }
                    }
            }
            if oldDownloads > 0 {
                Section {
                    LabeledContent("Old downloads", value: ByteCountFormatter.string(fromByteCount: oldDownloads, countStyle: .file))
                    Button("Delete Old Downloads", role: .destructive) { confirmOld = true }
                        .accessibilityIdentifier("storage.deleteOld")
                        .confirmationDialog("Delete the previous version's downloads?", isPresented: $confirmOld, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) {
                                LegacySignIn.removeLeftovers(in: Self.documents)
                                oldDownloads = 0
                            }
                        }
                } header: { Text("From the Previous Version") } footer: {
                    Text("Chapters and books downloaded in the previous version can't be opened here. Download the ones you want again.")
                }
            }
            Section {
                LabeledContent("Cover cache", value: ByteCountFormatter.string(fromByteCount: covers, countStyle: .file))
                Button("Clear Cover Cache") { CoverCache.shared.clear(); measure() }
            } footer: {
                Text("Covers re-download as you browse.")
            }
        }
        .navigationTitle("Storage")
        .themedBackground()
        .onAppear(perform: measure)
        .task {
            guard !app.isUITesting else { return }
            let documents = Self.documents
            oldDownloads = await Task.detached { LegacySignIn.leftoverBytes(in: documents) }.value
        }
        .onChange(of: app.downloads.revision) { _, _ in measure() }
    }

    private static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// The sizes are worked out off the main actor (they walk folders), one run at a time: one asked for
    /// while another is on its way is measured after it.
    private func measure() {
        guard !measuring else { measureAgain = true; return }
        measuring = true
        let store = app.store
        Task {
            repeat {
                measureAgain = false
                let sizes = await Task.detached(priority: .utility) {
                    (store.downloadsSize(), store.downloadedChapterCount(), CoverCache.shared.diskSize(), store.readingCacheSize())
                }.value
                (downloads, count, covers, readingCache) = sizes
            } while measureAgain
            measuring = false
        }
    }
}

/// The app's physical memory footprint, as Xcode's memory gauge reports it.
func memoryFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}
