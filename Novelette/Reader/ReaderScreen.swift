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

    private var palette: ReaderPalette { ReaderPalette.resolve(app.reader.theme, systemDark: scheme == .dark) }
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
            if let notice = model.notice { noticeView(notice) }
        }
        .animation(.easeInOut(duration: 0.18), value: model.chromeVisible)
        .statusBarHidden(!model.chromeVisible && model.current != nil)
        .preferredColorScheme(app.reader.theme == .system ? nil : (palette.isDark ? .dark : .light))
        .task { await model.start() }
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
        .accessibilityIdentifier("reader.chrome")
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
    let copyText: String
    @State private var copied = false

    var body: some View {
        @Bindable var app = app
            Form {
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
                    Stepper(value: $app.reader.margin, in: 8...56, step: 4) {
                        LabeledContent("Margins", value: "\(Int(app.reader.margin))")
                    }
                    Toggle("Justify", isOn: $app.reader.justify)
                }
                Section("Behaviour") {
                    if app.reader.mode == .paged {
                        Picker("Page turn", selection: $app.reader.turn) {
                            ForEach(ReaderSettings.Turn.allCases) { Text($0.label).tag($0) }
                        }
                        Toggle("Tap edges to turn pages", isOn: $app.reader.tapToTurn)
                        Toggle("Page numbers", isOn: $app.reader.showProgress)
                    }
                    Toggle("Mark read at chapter end", isOn: $app.reader.markReadAtEnd)
                    Toggle("Keep screen awake", isOn: $app.reader.keepAwake)
                        .onChange(of: app.reader.keepAwake) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
                }
                if !copyText.isEmpty {
                    Section {
                        Button(copied ? "Copied" : "Copy Chapter Text") {
                            UIPasteboard.general.string = copyText
                            copied = true
                        }
                    }
                }
            }
            .navigationTitle("Reading")
            .navigationBarTitleDisplayMode(.inline)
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
