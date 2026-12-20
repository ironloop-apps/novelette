import SwiftUI
import UserNotifications
import LocalAuthentication

struct SettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationStack {
            Form {
                Section {
                    NavigationLink(value: Route.connection) {
                        LabeledContent {
                            Text(app.credentials.isComplete ? host : "Not set").foregroundStyle(.secondary)
                        } label: {
                            Label("Server", systemImage: "server.rack")
                        }
                    }
                    .accessibilityIdentifier("settings.connection")
                }
                Section("Reading") {
                    NavigationLink {
                        ReaderSettingsForm()
                    } label: { Label("Reader", systemImage: "textformat.size") }
                    .accessibilityIdentifier("settings.reader")
                    NavigationLink { DisplaySettingsView() } label: { Label("Display & Theme", systemImage: "paintpalette") }
                        .accessibilityIdentifier("settings.display")
                    NavigationLink { CategoriesSettingsView() } label: { Label("Categories", systemImage: "folder") }
                        .accessibilityIdentifier("settings.categories")
                    NavigationLink { BookAISettingsView() } label: { Label("AI Recaps", systemImage: "sparkles") }
                        .accessibilityIdentifier("settings.ai")
                }
                Section("Words") {
                    NavigationLink { DictionariesSettingsView() } label: { Label("Dictionaries", systemImage: "character.book.closed") }
                        .accessibilityIdentifier("settings.dictionaries")
                    NavigationLink { PronunciationSettingsView() } label: { Label("Pronunciation", systemImage: "speaker.wave.2") }
                    NavigationLink { WordbankView() } label: {
                        LabeledContent {
                            Text("\(app.wordbank.entries.count)").foregroundStyle(.secondary)
                        } label: { Label("Wordbank", systemImage: "bookmark") }
                    }
                    .accessibilityIdentifier("settings.wordbank")
                }
                Section {
                    Toggle(isOn: Binding(get: { app.lockEnabled }, set: { setLock($0) })) {
                        Label("Require Face ID", systemImage: "faceid")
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
                Section {
                    NavigationLink { NotificationSettingsView() } label: { Label("Notifications", systemImage: "bell.badge") }
                    NavigationLink { BackgroundSettingsView() } label: { Label("Background Refresh", systemImage: "arrow.clockwise.icloud") }
                        .accessibilityIdentifier("settings.background")
                    NavigationLink(value: Route.downloads) { Label("Downloads", systemImage: "arrow.down.circle") }
                        .accessibilityIdentifier("settings.downloads")
                    NavigationLink { StorageSettingsView() } label: { Label("Storage", systemImage: "internaldrive") }
                        .accessibilityIdentifier("settings.storage")
                    NavigationLink { LogsView() } label: { Label("Logs", systemImage: "doc.text.magnifyingglass") }
                        .accessibilityIdentifier("settings.logs")
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                    LabeledContent("Build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–")
                    LabeledContent("Memory in use", value: ByteCountFormatter.string(fromByteCount: Int64(memoryFootprint()), countStyle: .memory))
                }
            }
            .navigationTitle("Settings")
            .themedBackground()
            .navigationDestination(for: Route.self) { routeDestination($0) }
        }
    }

    private var host: String { URL(string: app.credentials.baseURL)?.host ?? app.credentials.baseURL }

    private func setLock(_ on: Bool) {
        guard on else { app.lockEnabled = false; return }
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Turn on app lock") { ok, _ in
            DispatchQueue.main.async { if ok { app.lockEnabled = true } }
        }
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
        .navigationTitle("Connection")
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
    @State private var permission: UNAuthorizationStatus?

    var body: some View {
        @Bindable var push = app.push
        Form {
            Section {
                TextField("Push project id", text: $push.projectId)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: {
                Text("The server sends new-chapter alerts through Expo's push service. Paste the project id used by the server's push setup. Alerts only arrive when this app is signed with a push-enabled profile.")
            }
            Section {
                if app.push.isRegistered {
                    Button("Turn Off Push Alerts", role: .destructive) { Task { await app.push.disable() } }
                } else {
                    Button("Turn On Push Alerts") { Task { await app.push.enable() } }
                }
                if !app.push.status.isEmpty { Text(app.push.status).font(.footnote).foregroundStyle(.secondary) }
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
    }
}

struct StorageSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var downloads: Int64 = 0
    @State private var count = 0
    @State private var covers: Int64 = 0
    @State private var readingCache: Int64 = 0
    @State private var confirm = false
    @State private var confirmBooks = false

    var body: some View {
        Form {
            Section("Downloads") {
                LabeledContent("Chapters", value: "\(count)")
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: downloads, countStyle: .file))
                if app.downloads.pendingCount > 0 {
                    LabeledContent("Downloading", value: "\(app.downloads.pendingCount) left")
                    Button("Cancel Downloads", role: .destructive) { app.downloads.cancelAll() }
                }
                if !app.downloads.failed.isEmpty {
                    Button("Retry \(app.downloads.failed.count) Failed") { app.downloads.retryFailed() }
                }
                Button("Delete All Downloads", role: .destructive) { confirm = true }
                    .disabled(count == 0)
                    // Anchored to its button, so on iPad it points at it.
                    .confirmationDialog("Delete every downloaded chapter?", isPresented: $confirm, titleVisibility: .visible) {
                        Button("Delete All", role: .destructive) {
                            app.downloads.deleteAll()
                            measure()
                        }
                    }
            }
            Section {
                LabeledContent("Reading cache", value: ByteCountFormatter.string(fromByteCount: readingCache, countStyle: .file))
                Button("Clear Reading Cache") { app.store.clearReadingCache(); measure() }
                    .accessibilityIdentifier("storage.clearReadingCache")
            } header: { Text("Cache") } footer: {
                Text("Saved novel pages and chapter lists. They are fetched again when needed; downloads and reading positions are kept.")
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
        .onChange(of: app.downloads.revision) { _, _ in measure() }
    }

    private func measure() {
        downloads = app.store.downloadsSize()
        count = app.store.downloadedChapterCount()
        covers = CoverCache.shared.diskSize()
        readingCache = app.store.readingCacheSize()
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
