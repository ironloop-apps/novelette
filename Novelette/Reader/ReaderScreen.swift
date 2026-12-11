import SwiftUI
import UIKit

struct ReaderScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var model: ReaderModel

    init(app: AppModel, request: ReaderRequest) {
        _model = State(initialValue: ReaderModel(app: app, request: request))
    }

    private var palette: ReaderPalette { app.reader.palette(systemDark: scheme == .dark) }
    private var key: ReaderLayoutKey { ReaderLayoutKey(settings: app.reader, palette: palette, renderVersion: model.renderVersion) }

    var body: some View {
        ZStack {
            Color(palette.background).ignoresSafeArea()
            if model.current != nil {
                Group {
                    if app.reader.mode == .paged {
                        PagedReaderView(model: model, key: key, jump: model.jump)
                    } else {
                        ScrollReaderView(model: model, key: key, jump: model.jump)
                    }
                }
                .id(app.reader.mode)
                .ignoresSafeArea()
            }
            if model.isLoading {
                ProgressView().tint(Color(palette.secondary)).accessibilityIdentifier("reader.loading")
            } else if model.current == nil, let error = model.loadError {
                errorView(error)
            }
            if model.chromeVisible || model.current == nil { chrome.transition(.opacity) }
            else if model.current != nil, app.reader.mode == .scroll ? app.reader.scrollProgress : app.reader.pagedProgressBar { scrollProgressBar }
            if let notice = model.notice { noticeView(notice) }
        }
        .animation(.easeInOut(duration: 0.18), value: model.chromeVisible)
        .statusBarHidden(!model.chromeVisible && model.current != nil)
        .preferredColorScheme(app.reader.theme == .system ? nil : (palette.isDark ? .dark : .light))
        .task { await model.start() }
        .task(id: model.chromeVisible) {
            // Controls hide themselves after a while unless a sheet is open.
            guard model.chromeVisible, app.reader.autoHide > 0, model.current != nil else { return }
            try? await Task.sleep(nanoseconds: UInt64(app.reader.autoHide * 1_000_000_000))
            if !Task.isCancelled, !model.showSettings, !model.showChapters { model.chromeVisible = false }
        }
        .onChange(of: app.reader.mode) { _, _ in model.reanchor() }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = app.reader.keepAwake }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            model.close()
        }
        .sheet(isPresented: $model.showSettings) {
            ReaderSettingsSheet(copyText: model.plainText())
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: $model.showChapters) {
            ChapterListSheet(model: model)
        }
    }

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { model.close(); dismiss() } label: {
                    Image(systemName: "chevron.down").font(.headline).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Close reader")
                .accessibilityIdentifier("reader.close")
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.novelTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(model.current?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button { model.showChapters = true } label: {
                    Image(systemName: "list.bullet").font(.headline).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Chapters")
                .accessibilityIdentifier("reader.chapters")
                if app.reader.showCopyButton {
                    Button {
                        UIPasteboard.general.string = model.plainText()
                        model.notice = "Chapter text copied"
                    } label: {
                        Image(systemName: "doc.on.doc").font(.headline).frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Copy chapter text")
                    .accessibilityIdentifier("reader.copy")
                }
                Button { model.showSettings = true } label: {
                    Image(systemName: "textformat.size").font(.headline).frame(width: 36, height: 36)
                }
                .accessibilityLabel("Reading settings")
                .accessibilityIdentifier("reader.settings")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.regularMaterial)

            Spacer(minLength: 0)
                .contentShape(Rectangle())
                .onTapGesture { model.chromeVisible = false }

            VStack(spacing: 8) {
                if model.offlineCopy {
                    Label("Reading the downloaded copy", systemImage: "arrow.down.circle.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button { Task { await model.previous() } } label: {
                        Label("Previous", systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 44, height: 36)
                    }
                    .disabled(model.current?.previousChapter == nil)
                    .accessibilityIdentifier("reader.prev")
                    Spacer()
                    Text(progressText).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityIdentifier("reader.progress")
                    Spacer()
                    Button { Task { await model.next() } } label: {
                        Label("Next", systemImage: "chevron.right").labelStyle(.iconOnly).frame(width: 44, height: 36)
                    }
                    .disabled(model.current?.nextChapter == nil)
                    .accessibilityIdentifier("reader.next")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .background(.regularMaterial)
        }
        .foregroundStyle(Color(palette.text))
    }

    private var scrollProgressBar: some View {
        VStack {
            Spacer()
            GeometryReader { geo in
                Capsule().fill(Color(palette.secondary).opacity(0.5))
                    .frame(width: max(4, geo.size.width * model.progress), height: 2)
            }
            .frame(height: 2)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var progressText: String {
        if app.reader.mode == .paged {
            return "Page \(model.pageIndex + 1) of \(max(model.pageCount, 1))"
        }
        return "\(Int((model.progress * 100).rounded()))%"
    }

    private func errorView(_ error: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
            Text(error).multilineTextAlignment(.center).foregroundStyle(Color(palette.text))
            Button("Try Again") { Task { await model.retry() } }.buttonStyle(.borderedProminent)
        }
        .padding(32)
    }

    private func noticeView(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.thickMaterial, in: Capsule())
                .padding(.bottom, 90)
        }
        .task(id: text) {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            model.notice = nil
        }
        .allowsHitTesting(false)
    }
}

struct ReaderSettingsSheet: View {
    let copyText: String

    var body: some View {
        NavigationStack { ReaderSettingsForm(copyText: copyText) }
    }
}

struct ReaderSettingsForm: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    let copyText: String
    @State private var copied = false
    @State private var confirmReset = false

    var body: some View {
        @Bindable var app = app
        let palette = app.reader.palette(systemDark: scheme == .dark)
        Form {
            Section {
                ReaderPreview(settings: app.reader, palette: palette)
                    .listRowInsets(EdgeInsets())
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
                Stepper(value: $app.reader.fontSize, in: 13...34, step: 1) {
                    LabeledContent("Size", value: "\(Int(app.reader.fontSize)) pt")
                }
                .accessibilityIdentifier("settings.fontSize")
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
                Stepper(value: $app.reader.margin, in: 8...56, step: 4) {
                    LabeledContent("Margins", value: "\(Int(app.reader.margin))")
                }
                Stepper(value: $app.reader.widthPortrait, in: 0.5...1, step: 0.05) {
                    LabeledContent("Text width, portrait", value: "\(Int(app.reader.widthPortrait * 100))%")
                }
                Stepper(value: $app.reader.widthLandscape, in: 0.4...1, step: 0.05) {
                    LabeledContent("Text width, landscape", value: "\(Int(app.reader.widthLandscape * 100))%")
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
                    Picker("Page breaks", selection: $app.reader.pageBreak) {
                        ForEach(ReaderSettings.PageBreak.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Page numbers", isOn: $app.reader.showProgress)
                    Toggle("Progress bar", isOn: $app.reader.pagedProgressBar)
                    Toggle("Mark read on the last page", isOn: $app.reader.markReadOnLastPage)
                    Toggle("Load the next chapter ahead", isOn: $app.reader.preloadNext)
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        Toggle("Two pages in landscape", isOn: $app.reader.spread)
                        if app.reader.spread { Toggle("First page on its own", isOn: $app.reader.spreadCoverAlone) }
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
                    Toggle("Mark read at the bottom", isOn: $app.reader.markReadAtBottom)
                    Toggle("Swipe to change chapter", isOn: $app.reader.swipeChapters)
                }
            }
            Section("Behaviour") {
                Picker("Hide controls", selection: $app.reader.autoHide) {
                    Text("Never").tag(0.0)
                    Text("After 3.5 s").tag(3.5)
                    Text("After 5 s").tag(5.0)
                }
                Toggle("Mark read when going to the next chapter", isOn: $app.reader.markReadOnNext)
                Toggle("Keep screen awake", isOn: $app.reader.keepAwake)
                    .onChange(of: app.reader.keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
                Toggle("Copy button in the reader", isOn: $app.reader.showCopyButton)
            }
            Section {
                Toggle("Whole book at once", isOn: $app.reader.wholeBook)
            } header: { Text("Books") } footer: {
                Text("Off, a book opens one section at a time, which is faster for long books. On, the whole book is one continuous document.")
            }
            if !copyText.isEmpty {
                Section {
                    Button(copied ? "Copied" : "Copy Chapter Text") {
                        UIPasteboard.general.string = copyText
                        copied = true
                    }
                }
            }
            Section {
                Button("Reset to Defaults", role: .destructive) { confirmReset = true }
                    .accessibilityIdentifier("settings.resetReader")
            }
        }
        .navigationTitle("Reading")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Reset every reading setting?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { app.reader = ReaderSettings() }
        }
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

/// A few lines in the current settings, so changes can be judged without opening a chapter.
struct ReaderPreview: View {
    let settings: ReaderSettings
    let palette: ReaderPalette

    var body: some View {
        let renderer = ChapterRenderer(settings: settings, palette: palette, contentWidth: 300, images: [:])
        let text = renderer.render(title: "Preview", blocks: ChapterContent.blocks(for: ChapterDetail(
            id: "preview", novelId: "", title: "Preview", number: 1,
            contentParagraphs: ["The lamplighters came out at dusk, one street at a time, and the city remembered its shape.",
                                "“Again?” she asked. He only nodded, and lit the next one."])))
        Text((try? AttributedString(text, including: \.uiKit)) ?? AttributedString(text.string))
            .padding(.horizontal, CGFloat(min(settings.margin, 28)))
            .padding(.vertical, 14)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(palette.background))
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

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(model.chapters) { chapter in
                    Button {
                        Task { await model.open(chapter.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chapter.title)
                                    .foregroundStyle(chapter.isRead && chapter.id != model.currentId ? .secondary : .primary)
                                    .fontWeight(chapter.id == model.currentId ? .semibold : .regular)
                                if let date = WireDate.relative(chapter.publishedAt) {
                                    Text(date).font(.caption).foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            if app.downloads.isDownloaded(chapter.id) {
                                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.secondary).font(.caption)
                            }
                            if chapter.id == model.currentId {
                                Image(systemName: "book.fill").foregroundStyle(Color.accentColor).font(.caption)
                            }
                        }
                    }
                    .id(chapter.id)
                }
                .listStyle(.plain)
                .overlay { if model.chapters.isEmpty { ProgressView() } }
                .onAppear { proxy.scrollTo(model.currentId, anchor: .center) }
            }
            .navigationTitle("Chapters")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.large])
    }
}
