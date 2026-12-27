import SwiftUI
import AVFoundation

// MARK: Categories

struct CategoriesSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var newName = ""
    @State private var renaming: Category?
    @State private var renameText = ""
    @State private var deleting: Category?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                ForEach(app.categories) { c in
                    HStack {
                        Text(c.name)
                        Spacer()
                        Text("\(app.library.filter { $0.categoryIds?.contains(c.id) == true }.count)").foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { renaming = c; renameText = c.name }
                    .swipeActions {
                        Button(role: .destructive) { deleting = c } label: { Label("Delete", systemImage: "trash") }
                        Button { renaming = c; renameText = c.name } label: { Label("Rename", systemImage: "pencil") }.tint(.indigo)
                    }
                    .accessibilityIdentifier("categories.row.\(c.name)")
                }
                .onMove { from, to in
                    app.categories.move(fromOffsets: from, toOffset: to)
                    let ids = app.categories.map(\.id)
                    Task { do { try await app.api.setCategoryOrder(ids) } catch { self.error = error.localizedDescription } }
                }
            } footer: {
                Text("Tap to rename, swipe to delete, drag to reorder. Deleting a category never removes its novels.")
            }
            Section {
                HStack {
                    TextField("New category", text: $newName)
                        .accessibilityIdentifier("categories.new")
                        .onSubmit(add)
                    Button("Add", action: add).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("categories.add")
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
        }
        .navigationTitle("Categories")
        .themedBackground()
        .toolbar { EditButton() }
        .alert("Rename Category", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Save") {
                guard let c = renaming else { return }
                let name = String(renameText.trimmingCharacters(in: .whitespaces).prefix(60))
                guard !name.isEmpty else { return }
                if let i = app.categories.firstIndex(where: { $0.id == c.id }) { app.categories[i].name = name }
                Task { do { try await app.api.renameCategory(c.id, name) } catch { self.error = error.localizedDescription } }
            }
            Button("Cancel", role: .cancel) {}
        }
        // From a swipe action: centred, as there is no button left to point at.
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Category", role: .destructive) {
                guard let c = deleting else { return }
                app.categories.removeAll { $0.id == c.id }
                Task {
                    do { try await app.api.deleteCategory(c.id); await app.loadLibrary() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("Novels in it stay in your Library.") }
    }

    private func add() {
        let name = String(newName.trimmingCharacters(in: .whitespaces).prefix(60))
        guard !name.isEmpty else { return }
        newName = ""
        Task {
            do { app.categories.append(try await app.api.createCategory(name)) }
            catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: Dictionaries

struct DictionariesSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var catalog: [DictionaryCatalogEntry] = []
    @State private var loading = true
    @State private var error: String?
    @State private var lookupText = ""
    @State private var lookup: BookSelection?

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Look up a word", text: $lookupText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(openLookup)
                        .accessibilityIdentifier("dictionaries.lookup")
                    Button("Define", action: openLookup).disabled(lookupText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("In a book, select a word and choose Define. In a web novel, hold the word; with scrolling, select it and choose Define.")
            }
            Section("Installed") {
                if app.dictionaries.installed.isEmpty {
                    Text("None yet. Install one below for offline lookups.").foregroundStyle(.secondary)
                }
                ForEach(app.dictionaries.installed) { d in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.name)
                        Text([d.publisher, ByteCountFormatter.string(fromByteCount: d.bytes, countStyle: .file)].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                        if let license = d.license { Text(license).font(.caption2).foregroundStyle(.tertiary) }
                    }
                    .swipeActions {
                        Button(role: .destructive) { app.dictionaries.remove(d.id) } label: { Label("Remove", systemImage: "trash") }
                    }
                    .accessibilityIdentifier("dictionaries.installed.\(d.id)")
                }
            }
            Section("Available") {
                if loading { ProgressView() }
                if let error { Text(error).foregroundStyle(.secondary) }
                ForEach(catalog) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                            Text([entry.words.map { "\($0.formatted()) words" },
                                  entry.bytes > 0 ? ByteCountFormatter.string(fromByteCount: Int64(entry.bytes), countStyle: .file) : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let p = app.dictionaries.progress[entry.id] {
                            if p >= 0 { ProgressView(value: p).frame(width: 60) } else { ProgressView() }
                        } else if !app.dictionaries.installed.contains(where: { $0.id == entry.id }) {
                            Button("Install") { install(entry) }.glassButton()
                                .accessibilityIdentifier("dictionaries.install.\(entry.id)")
                        } else if app.dictionaries.isOutdated(entry) {
                            Button("Update") { install(entry) }.glassButton()
                        } else {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                }
            }
        }
        .navigationTitle("Dictionaries")
        .themedBackground()
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $lookup) { WordLookupSheet(selection: $0) }
    }

    private func openLookup() {
        let word = lookupText.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else { return }
        lookup = BookSelection(text: word, sentence: word, before: "", after: "", resource: "", progression: 0)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do { catalog = try await app.api.dictionaries(); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func install(_ entry: DictionaryCatalogEntry) {
        Task {
            do { try await app.dictionaries.install(entry, api: app.api) }
            catch { self.error = error.localizedDescription }
        }
    }
}

// MARK: Pronunciation

struct PronunciationSettingsView: View {
    @State private var voice: String? = WordSpeaker.shared.voice
    @State private var rate: Float = WordSpeaker.shared.rate
    @State private var voices: [WordSpeaker.VoiceOption] = []

    var body: some View {
        List {
            Section("Speed") {
                ForEach(WordSpeaker.rates.indices, id: \.self) { i in
                    let r = WordSpeaker.rates[i]
                    row(r.label, selected: rate == r.value) {
                        rate = r.value; WordSpeaker.shared.rate = r.value
                        WordSpeaker.shared.speak("Pronunciation")
                    }
                }
            }
            Section {
                row("System default", detail: "Whichever voice iOS uses for English", selected: voice == nil) {
                    voice = nil; WordSpeaker.shared.voice = nil
                    WordSpeaker.shared.speak("Pronunciation")
                }
                ForEach(voices, id: \.identifier) { v in
                    row(v.name, detail: v.language + (v.enhanced ? " · Enhanced" : ""), selected: voice == v.identifier) {
                        voice = v.identifier; WordSpeaker.shared.voice = v.identifier
                        WordSpeaker.shared.speak("Pronunciation", voice: v.identifier)
                    }
                }
            } header: { Text("Voice") } footer: {
                Text("Download better voices in iOS Settings → Accessibility → Spoken Content → Voices.")
            }
        }
        .navigationTitle("Pronunciation")
        .themedBackground()
        .task { voices = await WordSpeaker.englishVoices() }
    }

    private func row(_ title: String, detail: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
    }
}

// MARK: Wordbank

struct WordbankView: View {
    /// On an iPad as its sidebar has it, where it is a place of its own too.
    @MainActor static let title = UIDevice.current.userInterfaceIdiom == .pad ? "Highlights & Words" : "Wordbank"
    @Environment(AppModel.self) private var app
    @State private var kind = WordbankEntry.Kind.word
    @State private var copied = false
    @State private var cannotOpen = false
    @State private var confirmClear = false
    @State private var practising = false

    private var list: [WordbankEntry] { kind == .word ? app.wordbank.words : app.wordbank.passages }

    var body: some View {
        List {
            // Also with no words here: ones saved on another device can be practised on this one.
            if kind == .word, app.ai.on(.wordPractice), !list.isEmpty || app.practice.state.total > 0 {
                Section {
                    Button { practising = true } label: { WordPracticeRow().contentShape(Rectangle()) }
                        .accessibilityIdentifier("wordbank.practice")
                }
            }
            if list.isEmpty {
                Text(kind == .passage ? "Passages you highlight in books appear here."
                     // Practice has every word on the server, this list those saved here.
                     : app.practice.state.total > 0 && app.ai.on(.wordPractice) ? "No words saved on this device yet. Practice has the ones you saved on others."
                     : "Words you save from the dictionary appear here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(list) { entry in
                Group {
                    // A word opens its page (with its AI explanation); a highlight jumps back into the book.
                    if kind == .word {
                        NavigationLink { WordDetailView(entry: entry) } label: { row(entry) }
                    } else {
                        Button { open(entry) } label: { row(entry) }
                    }
                }
                .swipeActions {
                    Button(role: .destructive) { app.wordbank.delete(entry.id) } label: { Label("Delete", systemImage: "trash") }
                }
                .accessibilityIdentifier("wordbank.entry.\(entry.word)")
            }
        }
        .task {
            // New words go up first, so they are among the ones to practise.
            await app.wordbankSync.sync()
            if app.ai.on(.wordPractice) { await app.practice.sync() }
        }
        .sheet(isPresented: $practising) { WordPracticeView().environment(app).smallSheet([.large]) }
        .topBar {
            Picker("Kind", selection: $kind) {
                Text("Words").tag(WordbankEntry.Kind.word)
                Text("Highlights").tag(WordbankEntry.Kind.passage)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal).padding(.vertical, 8)
            .accessibilityIdentifier("wordbank.kind")
        }
        .buttonStyle(.plain)
        .navigationTitle(Self.title)
        .themedBackground()
        // On an iPad as every other page: a small title would lie under the tabs on its side.
        .navigationBarTitleDisplayMode(app.isPad ? .large : .inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        UIPasteboard.general.string = kind == .word ? Wordbank.tsv(list) : Wordbank.quotes(list)
                        copied = true
                    } label: { Label(kind == .word ? "Copy for Anki (TSV)" : "Copy Quotes", systemImage: "doc.on.doc") }
                    ShareLink(item: kind == .word ? Wordbank.tsv(list) : Wordbank.quotes(list)) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { confirmClear = true } label: { Label("Clear", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                .disabled(list.isEmpty)
                // Anchored to its button, so on iPad it points at it.
                .confirmationDialog("Clear all \(kind == .word ? "words" : "highlights")?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear", role: .destructive) { app.wordbank.clear(kind: kind) }
                }
            }
        }
        .alert("Can't open the book", isPresented: $cannotOpen) { Button("OK") {} } message: {
            Text("The book could not be reached. Try again when you are online.")
        }
        .alert("Copied", isPresented: $copied) { Button("OK") {} } message: {
            Text(kind == .word ? "Paste into a text file and import it in Anki as two fields." : "Highlights copied as plain text.")
        }
    }

    /// An entry's row: the word (or the quote), then its AI meaning when one is written, else its sentence.
    private func row(_ entry: WordbankEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(kind == .word ? entry.word : "“\(entry.word)”")
                    .font(kind == .word ? .headline : .body).foregroundStyle(.primary)
                    .lineLimit(kind == .word ? 1 : 4)
                if let lemma = entry.lemma, lemma.lowercased() != entry.word.lowercased() {
                    Text(lemma).font(.caption).foregroundStyle(.secondary)
                }
            }
            if kind == .word, let meaning = meaning(entry) {
                Text(WordDetailView.markdown(meaning)).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
            }
            if kind == .word, !entry.sentence.isEmpty, entry.sentence.caseInsensitiveCompare(entry.word) != .orderedSame {
                Text(entry.sentence).font(.footnote).foregroundStyle(.secondary).lineLimit(meaning(entry) == nil ? 3 : 2)
            }
            if let title = entry.publicationTitle {
                Text(title).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    /// The word's AI meaning in its sentence, once written.
    private func meaning(_ entry: WordbankEntry) -> String? {
        guard app.ai.on(.words), case .ready(let e) = app.wordbankSync.display(entry.id) else { return nil }
        let text = e.meaning?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// Jumps back into the book at the place the entry was saved.
    private func open(_ entry: WordbankEntry) {
        guard let id = entry.publicationId, let resource = entry.resourceId else { return }
        Task {
            // Offline, the shelf's copy of the book is enough to open it (a downloaded copy is used).
            guard let book = (try? await app.api.publication(id)) ?? app.publications.first(where: { $0.id == id }) else {
                cannotOpen = true
                return
            }
            app.open(book: book, at: PublicationLocator(revisionId: book.activeRevisionId, resourceId: resource,
                                                        progression: entry.progression, highlight: entry.quoteHighlight), visit: true)
        }
    }
}

// MARK: Background refresh

struct BackgroundSettingsView: View {
    @State private var prefs = BackgroundRefresh.Preferences()
    @State private var loaded = false
    @State private var running = false
    @State private var lastRun: Date?
    @State private var systemStatus = UIBackgroundRefreshStatus.available
    @State private var scheduled = false

    var body: some View {
        Form {
            Section("Status") {
                LabeledContent("System status", value: {
                    switch systemStatus {
                    case .available: return "Allowed"
                    case .denied: return "Off in iOS Settings"
                    case .restricted: return "Restricted"
                    @unknown default: return "Unknown"
                    }
                }())
                .accessibilityIdentifier("background.systemStatus")
                LabeledContent("Task scheduled", value: scheduled ? "Yes" : "No")
                if systemStatus == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open iOS Settings", destination: url)
                }
            }
            Section {
                Toggle("Refresh Library in Background", isOn: $prefs.enabled)
                    .accessibilityIdentifier("background.enabled")
                Picker("At most every", selection: $prefs.intervalMinutes) {
                    ForEach(BackgroundRefresh.intervals, id: \.self) { m in
                        Text(m < 60 ? "\(m) minutes" : m == 60 ? "1 hour" : "\(m / 60) hours").tag(m)
                    }
                }
                .disabled(!prefs.enabled)
            } footer: {
                Text("iOS decides when background work actually runs, based on how often you open the app. The interval is a minimum, not a schedule.")
            }
            Section {
                Toggle("Download Queued Chapters on Wi-Fi", isOn: $prefs.backgroundDownloads)
                    .disabled(!prefs.enabled)
            } footer: {
                Text("A few chapters per run, so a long queue finishes over several runs.")
            }
            Section {
                LabeledContent("Last run", value: lastRun.map { $0.formatted(.relative(presentation: .named)) } ?? "Never")
                Button(running ? "Refreshing…" : "Run Now") {
                    running = true
                    Task {
                        await BackgroundRefresh.run()
                        lastRun = BackgroundRefresh.lastRun
                        running = false
                    }
                }
                .disabled(running)
            }
        }
        .navigationTitle("Background Refresh")
        .themedBackground()
        .task {
            systemStatus = UIApplication.shared.backgroundRefreshStatus
            scheduled = await BackgroundRefresh.isScheduled()
        }
        .onAppear {
            prefs = BackgroundRefresh.preferences
            lastRun = BackgroundRefresh.lastRun
            loaded = true
        }
        .onChange(of: prefs) { _, new in if loaded { BackgroundRefresh.preferences = new } }
    }
}

// MARK: Display & theme

struct DisplaySettingsView: View {
    @Environment(AppModel.self) private var app
    @AppStorage("app.appearance") private var appearance = "system"
    @AppStorage(RootTabBarController.resumeFromHistoryKey) private var resumeFromHistory = true
    @State private var confirmReset = false

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                Toggle("Blur sensitive covers", isOn: $app.blurNsfwCovers)
            } header: { Text("Covers") } footer: {
                Text("Blur covers flagged as sensitive, unless the source explicitly allows them.")
            }
            Section {
                Toggle("Resume from the History Tab", isOn: $resumeFromHistory)
            } header: { Text("History") } footer: {
                Text("Tapping History again when you're at the top of the list opens the last chapter you read.")
            }
            Section {
                Picker("Density", selection: $app.gridDensity) {
                    ForEach(AppModel.GridDensity.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("display.density")
                if app.gridDensity == .custom {
                    if app.isPad {
                        Stepper(value: $app.customColumnsPad, in: 3...8) { LabeledContent("Columns on iPad", value: "\(app.customColumnsPad)") }
                            .accessibilityIdentifier("display.columns")
                    } else {
                        Stepper(value: $app.customColumnsPhone, in: 2...5) { LabeledContent("Columns on iPhone", value: "\(app.customColumnsPhone)") }
                            .accessibilityIdentifier("display.columns")
                    }
                }
            } header: { Text("Library Grid") } footer: {
                Text(app.gridDensity == .custom
                     ? "The other device class keeps its own custom value."
                     : "Standard is 2 columns on iPhone, Compact 3; on iPad as many as the window has room for, with larger or smaller covers. Applies to Library, Books, Browse and search.")
            }
            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                ForEach(AppTheme.Field.allCases) { field in ThemeColorRow(field: field) }
            } header: { Text("Theme") } footer: {
                Text("Reader colours are set separately in Reader settings.")
            }
            Section {
                Button("Reset to Defaults", role: .destructive) { confirmReset = true }
                    // Anchored to its button, so on iPad it points at it.
                    .confirmationDialog("Reset grid and colours?", isPresented: $confirmReset, titleVisibility: .visible) {
                        Button("Reset", role: .destructive) {
                            app.gridDensity = .compact; app.customColumnsPhone = 3; app.customColumnsPad = 5
                            appearance = "system"
                            AppTheme.Field.allCases.forEach { UserDefaults.standard.removeObject(forKey: $0.key) }
                        }
                    }
            }
        }
        .navigationTitle("Display & Theme")
        .themedBackground()
    }
}

/// The five app colours from the old app's Theme screen. Each is empty (theme default) or a hex.
enum AppTheme {
    enum Field: String, CaseIterable, Identifiable {
        case accent, text, textSecondary, background, novelTitle
        var id: String { rawValue }
        var key: String { self == .accent ? "app.accent" : "app.color.\(rawValue)" }
        var label: String {
            switch self {
            case .accent: return "Accent"
            case .text: return "Main text"
            case .textSecondary: return "Sub text"
            case .background: return "Background"
            case .novelTitle: return "Novel title"
            }
        }
        var hint: String {
            switch self {
            case .accent: return "Buttons, highlights, and active controls"
            case .text: return "Titles and primary text"
            case .textSecondary: return "Subtitles and muted labels"
            case .background: return "App and screen background"
            case .novelTitle: return "Novel and book titles under covers"
            }
        }
        var fallback: Color {
            switch self {
            case .accent: return .accentColor
            case .text, .novelTitle: return Color(.label)
            case .textSecondary: return Color(.secondaryLabel)
            case .background: return Color(.systemGroupedBackground)
            }
        }
    }
}

struct ThemeColorRow: View {
    let field: AppTheme.Field
    @AppStorage private var hex: String

    init(field: AppTheme.Field) {
        self.field = field
        _hex = AppStorage(wrappedValue: "", field.key)
    }

    var body: some View {
        HStack {
            ColorPicker(selection: Binding(get: { hex.isEmpty ? field.fallback : Color(hex: hex) }, set: { hex = $0.hexString }),
                        supportsOpacity: false) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(field.label)
                    Text(hex.isEmpty ? field.hint : "#" + hex.uppercased()).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !hex.isEmpty {
                Button { hex = "" } label: { Image(systemName: "arrow.uturn.backward.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Reset \(field.label)")
            }
        }
        .accessibilityIdentifier("theme.\(field.rawValue)")
    }
}

/// Applies the custom app background, when one is set, behind lists and grids.
struct ThemedBackground: ViewModifier {
    @AppStorage("app.color.background") private var hex = ""
    @Environment(\.readerSurface) private var readerSurface
    func body(content: Content) -> some View {
        if readerSurface != nil {
            // Over a page, the page's colour, not the app's.
            content.readerSurfaceInside()
        } else if hex.isEmpty {
            content
        } else {
            content
                .scrollContentBackground(.hidden)
                .background(Color(hex: hex).ignoresSafeArea())
        }
    }
}

extension View {
    func themedBackground() -> some View { modifier(ThemedBackground()) }
}

extension Color {
    init(hex: String) {
        let v = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "%02x%02x%02x", Int(max(0, min(1, r)) * 255), Int(max(0, min(1, g)) * 255), Int(max(0, min(1, b)) * 255))
    }
}

// MARK: Logs

struct LogsView: View {
    @State private var events = DiagnosticLog.shared.all
    @State private var confirmClear = false

    var body: some View {
        List {
            Section {
                LabeledContent("Memory in use", value: ByteCountFormatter.string(fromByteCount: Int64(memoryFootprint()), countStyle: .memory))
            }
            if events.isEmpty { Text("No events recorded.").foregroundStyle(.secondary) }
            ForEach(events) { e in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(e.level.uppercased()).font(.caption2.weight(.bold))
                            .foregroundStyle(e.level == "error" ? .red : e.level == "warn" ? .orange : .secondary)
                        Text(e.date.formatted(date: .abbreviated, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(e.message).font(.footnote.monospaced())
                }
            }
        }
        .navigationTitle("Logs")
        .themedBackground()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { UIPasteboard.general.string = DiagnosticLog.shared.formatted() } label: { Label("Copy All", systemImage: "doc.on.doc") }
                    ShareLink(item: DiagnosticLog.shared.formatted()) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { confirmClear = true } label: { Label("Clear", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis.circle") }
                // Anchored to its button, so on iPad it points at it.
                .confirmationDialog("Clear logs?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Clear", role: .destructive) { DiagnosticLog.shared.clear(); events = [] }
                }
            }
        }
        .refreshable { events = DiagnosticLog.shared.all }
    }
}
