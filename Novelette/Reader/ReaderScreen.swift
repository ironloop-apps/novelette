import SwiftUI
import UIKit

struct ReaderScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model: ReaderModel
    @State private var pageSize = CGSize.zero
    @State private var barWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .footnote) private var hundred: CGFloat = 100

    /// iPad full screen: the settings are a popover from their button.
    /// iPad only: a Plus or Pro Max phone turned sideways is regular width too, and a sheet
    /// open while it turned would have to become a popover mid-presentation.
    private var wide: Bool { sizeClass == .regular && UIDevice.current.userInterfaceIdiom == .pad }

    private let requestId: String

    init(app: AppModel, request: ReaderRequest) {
        requestId = request.id
        _model = State(initialValue: ReaderModel(app: app, request: request))
    }

    private var palette: ReaderPalette { app.reader.palette(systemDark: scheme == .dark) }
    private var key: ReaderLayoutKey { ReaderLayoutKey(settings: app.reader, palette: palette, renderVersion: model.renderVersion) }

    /// The controls show while asked for, while there is no page yet (loading, an error),
    /// and while the settings' popover is open, since it hangs from them.
    private var controlsShown: Bool {
        model.chromeVisible || model.current == nil || (wide && model.showSettings)
    }

    var body: some View {
        NavigationStack {
            page
                .modifier(ReaderTitle(title: model.novelTitle, detail: model.current?.title ?? model.chapters.first { $0.id == model.currentId }?.title,
                                      offline: model.offlineCopy, looking: model.look != nil && !model.lookMoved && model.shownMode == .paged, palette: palette))
                .toolbar { toolbar }
                .readerBars(palette, visible: controlsShown)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
        // The system's own animation for the bars coming and going.
        .animation(.default, value: controlsShown)
        .statusBarHidden(!controlsShown)
        .onChange(of: controlsShown, initial: true) { _, shown in ReaderSwipeClose.barsShown = shown }
        .preferredColorScheme(app.reader.theme == .system ? nil : (palette.isDark ? .dark : .light))
        // Back after being covered (a book opened over it): what is loaded stays, the load isn't begun again.
        .task { if model.current == nil { await model.start() } }
        .task(id: [model.chromeVisible, model.showSettings, model.showChapters, model.notice != nil, model.isScrubbing]) {
            // Controls hide themselves after a while unless a panel is open or a message is showing;
            // either ending starts the wait again.
            guard model.chromeVisible, !model.showSettings, !model.showChapters, model.notice == nil, !model.isScrubbing,
                  app.reader.autoHide > 0, model.current != nil else { return }
            if await ReaderAutoHide.wait(app.reader.autoHide), !model.showSettings, !model.showChapters { model.chromeVisible = false }
        }
        // A message shows in the bottom bar, so the bars come up with it, and it clears itself.
        .onChange(of: model.notice) { _, notice in if notice != nil { model.chromeVisible = true } }
        .task(id: model.notice) {
            guard model.notice != nil else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { model.notice = nil }
        }
        .onChange(of: app.reader.mode) { _, mode in
            PerfProbe.shared.begin("mode.switch")
            FrameWatch.shared.watch("mode")
            withAnimation(.easeInOut(duration: 0.22)) { model.switchMode(to: mode) }
        }
        .onAppear {
            ScreenAwake.touched(on: app.reader.keepAwake)
            model.leave = leave
            model.reappeared()
            // What closing does, for whoever closes it: this screen, or the presenter when it is dismissed from
            // below with something over it (its view is off screen then and never disappears again).
            let model = model, app = app
            ReaderHostingController.whenGone(requestId) {
                ScreenAwake.release()
                model.close()
                // It holds this screen, which holds the model.
                model.leave = nil
                app.novelReaderClosed()
            }
        }
        // Closed by the button or by the system's swipe down: either way the reader goes here.
        .onDisappear {
            // Only covered (a book opened over it): the place is kept and the reader goes on when it is back.
            if ReaderHostingController.isOpen(requestId) { model.covered(); return }
            ReaderHostingController.gone(requestId)
        }
        .sheet(isPresented: Binding(get: { model.showSettings && !wide }, set: { model.showSettings = $0 })) {
            ReaderSettingsSheet(page: pageSize, copyText: { [model] in model.plainText() }, done: { model.showSettings = false })
                .readerPanelPresentation()
                .readerPanelScheme(palette)
                .readerSheetSurface(palette)
        }
        .sheet(isPresented: $model.showChapters) {
            ChapterListSheet(model: model).readerPanelScheme(palette).readerSheetSurface(palette)
        }
        .onChange(of: model.lookup == nil) { _, gone in if gone, wide { model.lookupClosed?() } }
        .sheet(item: Binding(get: { wide ? nil : model.lookup }, set: { model.lookup = $0 }), onDismiss: { model.lookupClosed?() }) { words in
            WordLookupSheet(selection: words, novel: model.novelTitle).readerPanelScheme(palette).readerSheetSurface(palette)
        }
    }

    private var page: some View {
        ZStack {
            Color(palette.background).ignoresSafeArea()
            if model.current != nil {
                Group {
                    if model.shownMode == .paged {
                        PagedReaderView(model: model, key: key, jump: model.jump)
                    } else {
                        ScrollReaderView(model: model, key: key, jump: model.jump, next: model.nextTitle)
                    }
                }
                .id(model.shownMode)
                // A mode switch crossfades: the new view is already laid out at the same line.
                .transition(.opacity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
                .modifier(LookupPopover(words: $model.lookup, wide: wide, palette: palette, novel: model.novelTitle))
                .ignoresSafeArea()
            }
            if model.isLoading {
                VStack(spacing: 14) {
                    ProgressView().tint(Color(palette.secondary)).accessibilityIdentifier("reader.loading")
                    if model.slow {
                        Text(ReaderModel.stillTrying).font(.footnote).foregroundStyle(Color(palette.secondary)).accessibilityIdentifier("reader.slow")
                    }
                }
            } else if model.current == nil, let error = model.loadError {
                errorView(error)
            }
            // The page has the keys once there is one.
            if model.current == nil { ReaderCloseKeys(close: leave) }
            if !controlsShown, model.current != nil, app.reader.mode == .scroll ? app.reader.scrollProgress : app.reader.pagedProgressBar {
                ChapterProgressLine(model: model, palette: palette)
            }
            if let title = model.backTitle, model.trouble == nil, model.waitingText == nil, !model.isLoading {
                AskReturnPill(back: { Task { await model.backToPlace() } }, stay: { model.stayHere() }, compact: model.look == nil || model.lookMoved, backTitle: title,
                              besideNumber: model.shownMode == .paged)
                    .readerPanelScheme(palette)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // Over the chapter's name at the top, where a page has room; the bar takes it with the controls.
            if model.look != nil, !model.lookMoved, model.shownMode == .paged, !controlsShown {
                JustLooking(palette: palette)
            }
            if let trouble = model.trouble { ReaderTrouble(model: model, trouble: trouble).readerPanelScheme(palette) }
            if let text = model.waitingText { ReaderWaiting(text: text).readerPanelScheme(palette) }
        }
    }

    /// iPad: the tools are at the thumb, and the scrubber takes what they leave.
    private var thumb: ReaderBar.Fit? {
        guard wide else { return nil }
        return ReaderBar.fit(width: barWidth, tools: ReaderToolbar.toolCount(copy: app.reader.showCopyButton, more: model.current != nil), text: hundred / 100)
    }

    private var toolbar: ReaderToolbar {
        ReaderToolbar(
            palette: palette,
            ids: .init(close: "reader.close", contents: "reader.chapters", settings: "reader.settings",
                       previous: "reader.prev", next: "reader.next"),
            contentsLabel: "Chapters",
            copy: app.reader.showCopyButton ? copyChapter : nil,
            readout: AnyView(ChapterReadout(model: model, palette: palette, paged: app.reader.mode == .paged,
                                            rightToLeft: app.reader.mode == .paged && app.reader.rightToLeft,
                                            room: thumb.map { CGFloat($0.readout) })),
            // Also with a chapter that won't load: they lead past it.
            canGoPrevious: model.previous(before: model.currentId) != nil,
            canGoNext: model.next(after: model.currentId) != nil,
            // Clears the request that presents the reader, the same path the system's swipe down
            // takes, rather than the environment's dismiss, which a close while loading sometimes missed.
            close: leave,
            contents: { model.showChapters = true },
            settings: {
                PerfProbe.shared.begin("aa.open")
                FrameWatch.shared.watch("aa")
                model.showSettings = true
            },
            previous: { Task { await model.previous() } },
            next: { Task { await model.next() } },
            // Beside the tools, plain arrows would look like page buttons.
            chapterButtons: wide,
            popovers: wide ? .init(
                settingsShown: $model.showSettings,
                settings: { AnyView(ReaderSettingsSheet(page: pageSize, copyText: { [model] in model.plainText() }).environment(app)) }) : nil,
            more: model.current == nil ? nil : .init(id: "reader.more", items: { AnyView(chapterActions) }),
            thumb: thumb)
    }

    /// For a chapter whose text is garbled or cut short, or read better at its source.
    @ViewBuilder private var chapterActions: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Once the menu has gone: its bar takes the keys.
            Button { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.findInChapter?() } } label: { Label("Find in Chapter", systemImage: "text.magnifyingglass") }
                .accessibilityIdentifier("reader.find")
        }
        Button { Task { await model.fetchAgain() } } label: { Label("Fetch Chapter Again", systemImage: "arrow.clockwise") }
            .disabled(model.fetchingAgain)
            .accessibilityIdentifier("reader.fetchAgain")
        if let url = model.original(of: model.currentId) {
            Link(destination: url) { Label("Open Original Page", systemImage: "safari") }
                .accessibilityIdentifier("reader.original")
        }
    }

    private func leave() {
        PerfProbe.shared.record("close.tap", 1)
        model.close()
        app.readerRequest = nil
    }

    private func copyChapter() {
        UIPasteboard.general.string = model.plainText()
        model.notice = "Chapter text copied"
    }

    private func errorView(_ error: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't Load Chapter", systemImage: error == ChapterTrouble.offline ? "wifi.exclamationmark" : "exclamationmark.triangle")
                .foregroundStyle(Color(palette.text))
        } description: {
            Text(error).foregroundStyle(Color(palette.text))
        } actions: {
            // No text colour for all of it: on the filled button it could hardly be read.
            Button("Try Again") { Task { await model.retry() } }.glassProminentButton().accessibilityIdentifier("reader.retry")
            if error == ChapterTrouble.offline {
                if model.held?.past == model.currentId {
                    Button("Go to the Next Downloaded Chapter") { Task { await model.goToHeld(past: model.currentId) } }
                        .tint(Color(palette.text)).accessibilityIdentifier("reader.held")
                }
            } else if model.canSkip(model.currentId) {
                Button("Skip to the Next Chapter") { Task { await model.skip(model.currentId) } }
                    .tint(Color(palette.text)).accessibilityIdentifier("reader.skip")
            }
            if let url = model.original(of: model.currentId) {
                Link("Open Original Page", destination: url)
                    .tint(Color(palette.text)).accessibilityIdentifier("reader.original")
            }
        }
    }
}

struct ReaderSettingsSheet: View {
    /// Over a book's page, not a chapter's.
    var books = false
    /// The size of that page.
    var page: CGSize? = nil
    /// The chapter's text, built only when copied (it renders the whole chapter).
    var copyText: (() -> String)? = nil
    /// As a sheet (iPhone), a Done button closes it; a popover closes on a tap outside.
    var done: (() -> Void)? = nil

    /// A standard system sheet: the system's background, corners and resizing, nothing drawn on top.
    var body: some View {
        NavigationStack {
            ReaderSettingsForm(books: books, page: page, copyText: copyText)
                .readerSurfaceInside()
                .toolbar {
                    if let done {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", action: done).accessibilityIdentifier("settings.done")
                        }
                    }
                }
        }
    }
}

extension View {
    /// The reading settings as a standard sheet: half height with the page still live behind
    /// it, full height by dragging it up or scrolling the form.
    func readerPanelPresentation() -> some View {
        presentationDetents([.medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }
}

struct ReaderSettingsForm: View {
    /// Over a book's page or a chapter's: only what does something there. Nil in Settings, for both.
    var books: Bool? = nil
    private var forBook: Bool { books == true }
    /// The page it is shown over; nil in Settings.
    var page: CGSize? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    var copyText: (() -> String)? = nil
    @State private var copied = false
    @State private var confirmReset = false

    var body: some View {
        @Bindable var app = app
        let palette = app.reader.palette(systemDark: scheme == .dark)
        Form {
            sections(palette: palette)
        }
        .navigationTitle("Reading")
        // In Settings on an iPad as its other pages: a small title would lie under the tabs on its side.
        .navigationBarTitleDisplayMode(page == nil && app.isPad ? .large : .inline)
        .onAppear { DispatchQueue.main.async { PerfProbe.shared.end("aa.open") } }
    }

    @ViewBuilder
    private func sections(palette: ReaderPalette) -> some View {
        @Bindable var app = app
            // The page's colour is the row's own background, so the system cuts its corners.
            Section {
                ReaderPreview(settings: app.reader, palette: palette)
                    .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    .listRowBackground(Color(palette.background))
            }
            Section { sizeButtons }.readerCards()
            Group {
                Section {
                    Picker("Mode", selection: $app.reader.mode) {
                        ForEach(ReaderSettings.Mode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.mode")
                    Picker("Theme", selection: $app.reader.theme) {
                        ForEach(ReaderSettings.Theme.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("settings.theme")
                }
                Section("Text") {
                    Picker("Font", selection: $app.reader.font) {
                        ForEach(ReaderSettings.Font.allCases) { Text($0.label).tag($0) }
                    }
                    Stepper(value: $app.reader.lineSpacing, in: 1.1...2.2, step: 0.05) {
                        LabeledContent("Line spacing", value: String(format: "%.2f", app.reader.lineSpacing))
                    }
                    Stepper(value: $app.reader.paragraphSpacing, in: 0...2, step: 0.1) {
                        LabeledContent("Paragraph spacing", value: String(format: "%.1f em", app.reader.paragraphSpacing))
                    }
                    Stepper(value: $app.reader.letterSpacing, in: -1...3, step: 0.25) {
                        LabeledContent("Letter spacing", value: String(format: "%+.2f", app.reader.letterSpacing))
                    }
                    Toggle("Justify", isOn: $app.reader.justify)
                }
                Section("Layout") {
                    // The iPhone app is portrait only, and narrower than any of its lines could be.
                    let shown = UIDevice.current.userInterfaceIdiom == .pad ? app.reader.widthControls(on: pages) : .init(margins: true, portrait: true)
                    if shown.line {
                        let now = app.reader.lineLength ?? ReaderSettings.comfortableLine
                        Stepper(label: {
                            LabeledContent("Line length", value: app.reader.fillsTheWidth(on: pages) ? "Full width" : "About \(now) characters")
                        }, onIncrement: step(longer: true), onDecrement: step(longer: false))
                        .accessibilityIdentifier("settings.lineLength")
                    }
                    if shown.margins {
                        Stepper(value: $app.reader.margin, in: 8...56, step: 4) {
                            LabeledContent("Margins", value: "\(Int(app.reader.margin))")
                        }
                    }
                    if shown.portrait {
                        Stepper(value: $app.reader.widthPortrait, in: 0.5...1, step: 0.05) {
                            LabeledContent("Text width, portrait", value: "\(Int(app.reader.widthPortrait * 100))%")
                        }
                    }
                    if shown.landscape {
                        Stepper(value: $app.reader.widthLandscape, in: 0.4...1, step: 0.05) {
                            LabeledContent("Text width, landscape", value: "\(Int(app.reader.widthLandscape * 100))%")
                        }
                    }
                }
                Section {
                    let theme = app.reader.theme == .system ? (scheme == .dark ? ReaderSettings.Theme.dark : .light) : app.reader.theme
                    ColorPicker("Background", selection: colorBinding(theme: theme, text: false, fallback: palette.background), supportsOpacity: false)
                    ColorPicker("Text", selection: colorBinding(theme: theme, text: true, fallback: palette.text), supportsOpacity: false)
                    if app.reader.themeColors[theme.rawValue] != nil {
                        Button("Reset \(theme.label) Colours") { app.reader.themeColors[theme.rawValue] = nil }
                    }
                } header: { Text("Colours") } footer: { Text("Custom colours apply to the current theme only.") }
                if app.reader.mode == .paged {
                    Section("Pages") {
                        Picker("Page turn", selection: $app.reader.turn) {
                            ForEach(ReaderSettings.Turn.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("settings.turn")
                        Toggle("Swipe to turn pages", isOn: $app.reader.swipe)
                        Toggle("Right-to-left", isOn: $app.reader.rightToLeft)
                        Toggle("Progress bar", isOn: $app.reader.pagedProgressBar)
                        Toggle("Page numbers", isOn: $app.reader.showProgress)
                        if !forBook {
                            Picker("Page breaks", selection: $app.reader.pageBreak) {
                                ForEach(ReaderSettings.PageBreak.allCases) { Text($0.label).tag($0) }
                            }
                            Toggle("Mark read on the last page", isOn: $app.reader.markReadOnLastPage)
                            Toggle("Load the next chapter ahead", isOn: $app.reader.preloadNext)
                        }
                        if UIDevice.current.userInterfaceIdiom == .pad {
                            Toggle("Two pages in landscape", isOn: $app.reader.twoPages)
                            if app.reader.twoPages, !forBook { Toggle("First page on its own", isOn: $app.reader.twoPagesCoverAlone) }
                        }
                    }
                    Section {
                        Picker("Tap zones", selection: $app.reader.tapZones) {
                            ForEach(ReaderSettings.TapZonePreset.allCases) { Text($0.label).tag($0) }
                        }
                        .accessibilityIdentifier("settings.tapZones")
                        if app.reader.tapZones != .disabled {
                            Picker("Flip", selection: $app.reader.tapInversion) {
                                ForEach(ReaderSettings.TapZoneInversion.allCases) { Text($0.label).tag($0) }
                            }
                            TapZoneGuide(settings: app.reader).frame(height: 170).listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        }
                    } header: { Text("Taps") } footer: {
                        Text(app.reader.tapZones == .disabled ? "Every tap shows the controls." : "Green turns forward, red goes back, the rest shows the controls.")
                    }
                } else {
                    Section("Scrolling") {
                        Toggle("Progress bar", isOn: $app.reader.scrollProgress)
                        if !forBook {
                            Toggle("Mark read at the bottom", isOn: $app.reader.markReadAtBottom)
                            Toggle("Load the next chapter ahead", isOn: $app.reader.preloadNext)
                        }
                    }
                }
                Section("Behaviour") {
                    Picker("Hide controls", selection: $app.reader.autoHide) {
                        Text("Never").tag(0.0)
                        Text("After 3.5 s").tag(3.5)
                        Text("After 5 s").tag(5.0)
                    }
                    if !forBook { Toggle("Mark read when going to the next chapter", isOn: $app.reader.markReadOnNext) }
                    Toggle("Keep screen awake", isOn: $app.reader.keepAwake)
                        .onChange(of: app.reader.keepAwake) { _, on in if books != nil { ScreenAwake.touched(on: on) } }
                    if !forBook { Toggle("Copy button in the reader", isOn: $app.reader.showCopyButton) }
                }
                if books != false, app.ai.enabled, app.ai.known(.marginNotes) {
                    Section {
                        Toggle("Margin notes", isOn: Binding(get: { app.ai.chosen(.marginNotes) }, set: { on in
                            // Back on, the ones put away one by one are there again.
                            if on { MarginNotesSession.showHidden(in: app.store) }
                            app.ai.set(.marginNotes, on)
                        }))
                        .accessibilityIdentifier("settings.marginNotes")
                    } footer: {
                        Text("A dot in the margin beside a word or a hint worth a note. Off and on again brings back notes you've hidden.")
                    }
                }
                if books != false, app.ai.enabled, app.ai.known(.stops) {
                    Section {
                        Toggle("Good places to stop", isOn: Binding(get: { app.ai.chosen(.stops) }, set: { app.ai.set(.stops, $0) }))
                            .accessibilityIdentifier("settings.stops")
                    } footer: {
                        Text(app.reader.mode == .paged ? "How many pages on a scene ends, beside the pages left. Only where that comes before the chapter's end."
                             : "How far on a scene ends, with the controls. Only where that comes before the chapter's end.")
                    }
                }
                if books != false {
                    Section {
                        Toggle("Whole book at once", isOn: $app.reader.wholeBook)
                    } header: { Text("Books") } footer: {
                        Text("Off, a book loads as you read, which is faster for long books. On, all of it is one continuous document.")
                    }
                }
                if let copyText {
                    Section {
                        Button(copied ? "Copied" : "Copy Chapter Text") {
                            UIPasteboard.general.string = copyText()
                            copied = true
                        }
                    }
                }
                Section {
                    Button("Reset to Defaults", role: .destructive) { confirmReset = true }
                        // Anchored to its button, so on iPad it points at it.
                        .confirmationDialog("Reset every reading setting?", isPresented: $confirmReset, titleVisibility: .visible) {
                            Button("Reset", role: .destructive) { app.reader = ReaderSettings() }
                        }
                        .accessibilityIdentifier("settings.resetReader")
                }
            }
            .readerCards()
    }

    /// The page on screen, or in Settings both that the iPad can have.
    private var pages: [CGSize] {
        if let page, page.width > 0 { return [page] }
        let window = RootTabBarController.current?.view.bounds.size ?? CGSize(width: 1024, height: 1366)
        return [window, CGSize(width: window.height, height: window.width)]
    }

    /// Nil at the end, which greys the button.
    private func step(longer: Bool) -> (() -> Void)? {
        guard let length = app.reader.lineLength(longer: longer, on: pages) else { return nil }
        return { app.reader.lineLength = length }
    }

    /// A small A and a large one, as in Apple Books: the setting changed most, so it comes first.
    private var sizeButtons: some View {
        HStack(spacing: 0) {
            sizeButton(-1, letter: 17, label: "Smaller Text", id: "settings.smaller")
            Divider().padding(.vertical, 8)
            Text("\(Int(app.reader.fontSize)) pt").font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 72)
                .accessibilityLabel("Text size \(Int(app.reader.fontSize))")
                .accessibilityIdentifier("settings.fontSize")
            Divider().padding(.vertical, 8)
            sizeButton(1, letter: 26, label: "Larger Text", id: "settings.larger")
        }
        .listRowInsets(EdgeInsets())
    }

    private func sizeButton(_ step: Double, letter: CGFloat, label: String, id: String) -> some View {
        let next = app.reader.fontSize(stepped: step)
        return Button { app.reader.fontSize = next } label: {
            Text("A").font(.system(size: letter, weight: .medium, design: .serif))
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
        }
        // Two buttons in one row: each takes its own taps.
        .buttonStyle(.borderless)
        .buttonRepeatBehavior(.enabled)
        .disabled(next == app.reader.fontSize)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func colorBinding(theme: ReaderSettings.Theme, text: Bool, fallback: UIColor) -> Binding<Color> {
        Binding(
            get: { Color(uiColor: fallback) },
            set: { color in
                var custom = app.reader.themeColors[theme.rawValue] ?? .init()
                if text { custom.text = color.hexString } else { custom.background = color.hexString }
                app.reader.themeColors[theme.rawValue] = custom
            }
        )
    }
}

/// A few lines in the current settings, long enough to wrap: font, size, spacing, justification
/// and colours at a glance, laid out as the page is.
/// Kept small, since the page itself shows every change behind the panel.
struct ReaderPreview: View {
    let settings: ReaderSettings
    let palette: ReaderPalette

    private var text: NSAttributedString {
        let renderer = ChapterRenderer(settings: settings, palette: palette, contentWidth: 300, images: [:])
        let rendered = NSMutableAttributedString(attributedString: renderer.render(title: "", blocks: ChapterContent.blocks(for: ChapterDetail(
            id: "preview", novelId: "", title: "", number: 1,
            contentParagraphs: ["The lamplighters came out at dusk, and one by one the streets turned gold.",
                                "“Again?” she asked. He nodded, and together they started up the long hill home."]))))
        // No heading: the empty title line is dropped.
        if rendered.string.hasPrefix("\n") { rendered.deleteCharacters(in: NSRange(location: 0, length: 1)) }
        return rendered
    }

    var body: some View {
        PreviewText(text: text, maxHeight: CGFloat(settings.fontSize * (settings.lineSpacing * 5 + settings.paragraphSpacing)) + 2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("settings.preview")
    }
}

/// The tap layout drawn on a small page, so a preset can be understood at a glance.
struct TapZoneGuide: View {
    let settings: ReaderSettings

    var body: some View {
        GeometryReader { geo in
            let w = min(geo.size.width * 0.5, geo.size.height * 0.62)
            let size = CGSize(width: w, height: geo.size.height)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(Color(.secondarySystemBackground))
                ForEach(Array(TapZones.zones(settings).enumerated()), id: \.offset) { _, zone in
                    let r = zone.rect
                    let fill: Color = zone.action == .next ? .green.opacity(0.45) : zone.action == .previous ? .red.opacity(0.4) : .clear
                    Rectangle().fill(fill)
                        .overlay(Text(zone.action == .next ? "Next" : zone.action == .previous ? "Back" : "Controls")
                            .font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.5).padding(2))
                        .frame(width: r.width * size.width, height: r.height * size.height)
                        .offset(x: r.minX * size.width, y: r.minY * size.height)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.4)))
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("settings.tapGuide")
    }
}

struct ChapterListSheet: View {
    let model: ReaderModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readerSurface) private var surface
    /// Read lately or fetched ahead: these open without a connection too.
    @State private var recent: Set<String> = []

    var body: some View {
        NavigationStack {
            ReaderChapterList(chapters: model.chapters, currentId: model.currentId,
                              downloaded: { app.downloads.isDownloaded($0) },
                              recent: recent,
                              downloadsRevision: app.downloads.revision,
                              clear: surface != nil,
                              onTap: { id in Task { await model.open(id) } })
                .ignoresSafeArea(.container, edges: .bottom)
                .overlay {
                    if model.chapters.isEmpty {
                        if let error = model.chaptersError {
                            ContentUnavailableView {
                                Label("Chapter List Unavailable", systemImage: "list.bullet")
                            } description: { Text(error) } actions: {
                                Button("Try Again") { Task { await model.loadChapters() } }
                            }
                        } else { ProgressView() }
                    }
                }
                .readerSurfaceInside()
                .navigationTitle("Chapters")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("chapters.done")
                    }
                }
        }
        .toolSheet(half: false)
        .task(id: model.chapters.count) {
            let store = app.store, list = model.chapters
            recent = await Task.detached(priority: .userInitiated) { store.recentOnes(in: list) }.value
        }
    }
}

/// The reader's chapter sheet as a native list: reused rows, only changed rows
/// reconfigured, opened centred on the chapter being read.
struct ReaderChapterList: UIViewRepresentable {
    var chapters: [ChapterSummary]
    var currentId: String
    var downloaded: (String) -> Bool
    var recent: Set<String> = []
    var downloadsRevision: Int
    /// Over the page's colour the list draws no background of its own.
    var clear = false
    var onTap: (String) -> Void

    struct Row: Hashable { var chapter: ChapterSummary; var current: Bool; var downloaded: Bool; var recent: Bool }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        var list = UICollectionLayoutListConfiguration(appearance: .plain)
        if clear { list.backgroundColor = .clear }
        let view = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewCompositionalLayout.list(using: list))
        if clear { view.backgroundColor = .clear }
        view.delegate = context.coordinator
        context.coordinator.attach(view)
        context.coordinator.apply()
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.apply()
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        var parent: ReaderChapterList
        private var dataSource: UICollectionViewDiffableDataSource<Int, String>?
        private var rows: [String: Row] = [:]
        private var ids: [String] = []
        private weak var view: UICollectionView?
        private var centred = false

        init(_ parent: ReaderChapterList) { self.parent = parent }

        func attach(_ view: UICollectionView) {
            self.view = view
            let registration = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
                guard let row = self?.rows[id] else { return }
                Self.configure(cell, row)
                if self?.parent.clear == true {
                    cell.configurationUpdateHandler = { cell, state in
                        var background = UIBackgroundConfiguration.listPlainCell().updated(for: state)
                        if !state.isHighlighted && !state.isSelected { background.backgroundColor = .clear }
                        cell.backgroundConfiguration = background
                    }
                }
            }
            dataSource = UICollectionViewDiffableDataSource(collectionView: view) { view, path, id in
                view.dequeueConfiguredReusableCell(using: registration, for: path, item: id)
            }
        }

        func apply() {
            guard let dataSource else { return }
            let p = parent
            var next: [String: Row] = [:]
            next.reserveCapacity(p.chapters.count)
            var changed: [String] = []
            for chapter in p.chapters {
                let row = Row(chapter: chapter, current: chapter.id == p.currentId, downloaded: p.downloaded(chapter.id), recent: p.recent.contains(chapter.id))
                if let old = rows[chapter.id], old != row { changed.append(chapter.id) }
                next[chapter.id] = row
            }
            rows = next
            let nextIds = p.chapters.map(\.id)
            if nextIds != ids {
                ids = nextIds
                var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
                snapshot.appendSections([0])
                snapshot.appendItems(nextIds)
                dataSource.applySnapshotUsingReloadData(snapshot)
            } else if !changed.isEmpty {
                var snapshot = dataSource.snapshot()
                snapshot.reconfigureItems(changed)
                dataSource.apply(snapshot, animatingDifferences: false)
            }
            centreOnCurrent()
        }

        /// Once, when the list first has rows: open on the chapter being read.
        private func centreOnCurrent() {
            guard !centred, let dataSource, dataSource.indexPath(for: parent.currentId) != nil else { return }
            centred = true
            DispatchQueue.main.async { [weak self] in
                // Looked up again here: the list can be rebuilt in between (a popover
                // re-creates it while presenting), and a stale row would crash UIKit.
                guard let self, let view = self.view, let path = self.dataSource?.indexPath(for: self.parent.currentId),
                      path.section < view.numberOfSections, path.item < view.numberOfItems(inSection: path.section) else { return }
                view.layoutIfNeeded()
                view.scrollToItem(at: path, at: .centeredVertically, animated: false)
            }
        }

        static func configure(_ cell: UICollectionViewListCell, _ row: Row) {
            let chapter = row.chapter
            var content = UIListContentConfiguration.subtitleCell()
            content.text = chapter.title
            content.textProperties.numberOfLines = 2
            let body = UIFont.preferredFont(forTextStyle: .body)
            content.textProperties.font = row.current ? .systemFont(ofSize: body.pointSize, weight: .semibold) : body
            content.textProperties.color = chapter.isRead && !row.current ? .secondaryLabel : .label
            content.secondaryText = WireDate.relative(chapter.publishedAt)
            content.secondaryTextProperties.font = .preferredFont(forTextStyle: .caption1)
            content.secondaryTextProperties.color = .tertiaryLabel
            content.textToSecondaryTextVerticalPadding = 2
            cell.contentConfiguration = content

            var accessories: [UICellAccessory] = []
            if row.downloaded {
                accessories.append(Self.symbol("arrow.down.circle.fill", .secondaryLabel, label: "Downloaded"))
            } else if row.recent {
                accessories.append(Self.symbol("checkmark.circle", .tertiaryLabel, label: "Opens offline"))
            }
            if row.current {
                accessories.append(Self.symbol("book.fill", .tintColor, label: "Reading"))
            }
            cell.accessories = accessories
            cell.accessibilityIdentifier = "reader.chapter.\(chapter.id)"
            cell.accessibilityTraits = row.current ? [.button, .selected] : .button
        }

        private static func symbol(_ name: String, _ tint: UIColor, label: String) -> UICellAccessory {
            let image = UIImageView(image: UIImage(systemName: name))
            image.tintColor = tint
            image.preferredSymbolConfiguration = .init(textStyle: .caption1)
            image.isAccessibilityElement = true
            image.accessibilityLabel = label
            return .customView(configuration: .init(customView: image, placement: .trailing(), reservedLayoutWidth: .actual))
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard let id = dataSource?.itemIdentifier(for: indexPath) else { return }
            parent.onTap(id)
        }
    }
}

/// Reads the progress in its own body, so a scroll frame redraws the readout rather than
/// the whole reader screen.
private struct ChapterReadout: View {
    let model: ReaderModel
    let palette: ReaderPalette
    let paged: Bool
    let rightToLeft: Bool
    /// What the bar has for it, where other controls share it.
    var room: CGFloat?
    /// Where the scrubber is held; nil when it is not.
    @State private var held: Double?
    // Read so a rotation measures the bar again.
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.horizontalSizeClass) private var width

    private var page: Int {
        guard let held else { return model.pageIndex }
        return Int((held * Double(max(model.pageCount - 1, 0))).rounded())
    }

    private var text: String {
        // No page to count: it said "Page 1 of 1" under a chapter that wouldn't load.
        if model.current == nil { return model.loadError == nil ? "Loading…" : "Not loaded" }
        if paged { return "Page \(page + 1) of \(max(model.pageCount, 1))" }
        return "\(Int(((held ?? model.progress) * 100).rounded()))%"
    }

    /// The bar sizes its items to what they ask for: all the room between previous and next, up to
    /// a length that is still a short drag on iPad.
    private var barWidth: CGFloat {
        if let room { return room }
        _ = (height, width)
        let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first?.bounds.width ?? 390
        return min(max(window - 190, 160), 420)
    }

    var body: some View {
        if model.notice != nil || model.current == nil || (paged && model.pageCount < 2) {
            ReaderReadout(palette: palette, text: text, id: "reader.progress", notice: model.notice)
        } else {
            VStack(spacing: 0) {
                Slider(value: Binding(get: { held ?? min(max(model.progress, 0), 1) }, set: { value in
                    // VoiceOver's steps set a value without holding the slider.
                    if model.isScrubbing { held = value }
                    // Text scrolls along; pages wait for the release, as each would be drawn on the way.
                    if !paged || !model.isScrubbing { model.scrub?(value) }
                }), in: 0...1) { editing in
                    model.isScrubbing = editing
                    if editing { held = model.progress; return }
                    if let held { model.scrub?(held) }
                    held = nil
                }
                .controlSize(.mini)
                .tint(Color(palette.text))
                .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
                .accessibilityLabel("Place in chapter")
                .accessibilityValue(text)
                .accessibilityIdentifier("reader.scrubber")
                Text(text)
                    // The page's own text colour: over text scrolling behind the glass, the
                    // secondary one could not be read.
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color(palette.text))
                    .accessibilityIdentifier("reader.progress")
            }
            .padding(.horizontal, 8) // the knob clear of the glass's rounded ends
            .frame(width: barWidth)
            .sensoryFeedback(.selection, trigger: page) { _, _ in paged && held != nil }
            .onDisappear { model.isScrubbing = false }
        }
    }
}

/// Over the page: the chapter gone on to didn't come, why, and what can be done.
private struct ReaderTrouble: View {
    let model: ReaderModel
    let trouble: ReaderModel.Trouble

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Couldn't load “\(trouble.title)”").font(.subheadline.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 8)
                    CardCloseButton(id: "reader.trouble.close") { model.forgetTrouble() }
                }
                Text(trouble.reason).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("reader.trouble.reason")
                HStack(spacing: 10) {
                    Button("Try Again") { Task { await model.open(trouble.chapter, atEnd: !trouble.forward, startIfFinished: true) } }
                        .glassProminentButton().accessibilityIdentifier("reader.trouble.retry")
                    if trouble.reason == ChapterTrouble.offline {
                        // The one after it is most likely missing too, and so is the web.
                        if let held = model.held, held.past == trouble.chapter {
                            Button("Go to Ch. \(held.chapter.number.chapterLabel), on This Device") { Task { await model.goToHeld(past: trouble.chapter, forward: trouble.forward) } }
                                .glassButton().accessibilityIdentifier("reader.trouble.held")
                        }
                    } else if model.canSkip(trouble.chapter, forward: trouble.forward) {
                        Button("Skip It") { Task { await model.skip(trouble.chapter, forward: trouble.forward) } }
                            .glassButton().accessibilityIdentifier("reader.trouble.skip")
                    }
                    if trouble.reason != ChapterTrouble.offline, let url = model.original(of: trouble.chapter) {
                        Link(destination: url) { Label("Original", systemImage: "safari") }
                            .glassButton().accessibilityIdentifier("reader.trouble.original")
                    }
                }
                .font(.footnote.weight(.medium))
            }
            .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 10)
            .frame(maxWidth: 520, alignment: .leading)
            .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("reader.trouble")
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// At the foot of the page while a chapter is on its way: what is being waited for.
private struct ReaderWaiting: View {
    let text: String

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(text).font(.footnote.weight(.medium))
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassSurface(in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("reader.waiting")
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

/// Reads the progress in its own body, so a scroll frame redraws the line rather than
/// the whole reader screen.
private struct ChapterProgressLine: View {
    let model: ReaderModel
    let palette: ReaderPalette
    var body: some View { ReaderProgressLine(palette: palette, progress: model.progress) }
}

/// The sample, laid out and drawn as a page of a chapter is.
private struct PreviewText: UIViewRepresentable {
    let text: NSAttributedString
    /// About five lines; past that the rest is cut rather than growing the panel.
    let maxHeight: CGFloat

    func makeUIView(context: Context) -> PreviewTextView { PreviewTextView() }

    func updateUIView(_ view: PreviewTextView, context: Context) { view.show(text, maxHeight: maxHeight) }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: PreviewTextView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 20 ? $0 : nil } ?? 300
        return CGSize(width: width, height: view.height(width: width))
    }
}

private final class PreviewTextView: UIView {
    private var text = NSAttributedString()
    private var maxHeight: CGFloat = 0
    private var made: ChapterLayout?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: NSAttributedString, maxHeight: CGFloat) {
        guard text != self.text || maxHeight != self.maxHeight else { return }
        self.text = text
        self.maxHeight = maxHeight
        accessibilityLabel = text.string
        made = nil
        setNeedsDisplay()
    }

    private func layout(width: CGFloat) -> ChapterLayout {
        if let made, abs(made.pageSize.width - width) < 0.01 { return made }
        let new = ChapterLayout(chapterId: "preview", text: text, pageSize: CGSize(width: width, height: max(maxHeight, 60)))
        made = new
        return new
    }

    func height(width: CGFloat) -> CGFloat {
        let layout = self.layout(width: width)
        return ceil(layout.layoutManager.usedRect(for: layout.containers[0]).maxY)
    }

    override func draw(_ rect: CGRect) {
        guard bounds.width > 20 else { return }
        let layout = self.layout(width: bounds.width)
        layout.layoutManager.drawGlyphs(forGlyphRange: layout.glyphRange(ofPage: 0), at: .zero)
    }
}
