import SwiftUI
import UIKit
import CryptoKit
import ImageIO

/// Two-level cover cache: decoded images in memory, raw bytes on disk under Caches
/// (iOS may purge it; covers re-download). Keys are hashes of the cover URL, so no
/// server address or key ever appears in a file name.
final class CoverCache: @unchecked Sendable {
    static let shared = CoverCache()

    private let memory = NSCache<NSString, UIImage>()
    private let dir: URL
    private var inflight: [String: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    init() {
        memory.countLimit = 300
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("covers")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func key(_ url: String) -> String {
        SHA256.hash(data: Data(Self.identity(url).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The image a URL names. Presigned object links (S3/R2 `X-Amz-*` query) get a new
    /// signature every time the chapter is fetched, so the signature isn't part of it.
    static func identity(_ url: String) -> String {
        guard url.contains("X-Amz-"), var parts = URLComponents(string: url) else { return url }
        parts.queryItems = parts.queryItems?.filter { !$0.name.lowercased().hasPrefix("x-amz-") }
        if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        return parts.string ?? url
    }

    func cached(_ url: String) -> UIImage? { memory.object(forKey: key(url) + "@600" as NSString) }

    /// Covers are shown at most a few hundred points wide; decoding them at full size
    /// (often 1000+ pixels tall) on the main thread is what made shelves stutter.
    static func thumbnail(_ data: Data, maxPixels: Int = 600) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Full-size decode for images inside chapters, where detail matters.
    func image(for url: String, api: APIClient) async -> UIImage? { await load(url, api: api, maxPixels: 2400) }

    /// Downsampled, decoded off the main thread, for covers.
    func cover(for url: String, api: APIClient) async -> UIImage? { await load(url, api: api, maxPixels: 600) }

    private func load(_ url: String, api: APIClient, maxPixels: Int) async -> UIImage? {
        let k = key(url) + "@\(maxPixels)"
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let file = dir.appendingPathComponent(key(url))
        let fromDisk = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? Data(contentsOf: file) else { return nil }
            return CoverCache.thumbnail(data, maxPixels: maxPixels)
        }.value
        if let fromDisk {
            memory.setObject(fromDisk, forKey: k as NSString)
            return fromDisk
        }
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inflight[k] { return existing }
            let t = Task<UIImage?, Never>.detached(priority: .userInitiated) {
                guard let request = api.coverRequest(for: url),
                      let data = try? await api.imageData(request),
                      let img = CoverCache.thumbnail(data, maxPixels: maxPixels) else { return nil }
                try? data.write(to: file, options: .atomic)
                return img
            }
            inflight[k] = t
            return t
        }
        let img = await task.value
        lock.withLock { inflight[k] = nil }
        if let img { memory.setObject(img, forKey: k as NSString) }
        return img
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func diskSize() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

struct CoverImage: View {
    @Environment(AppModel.self) private var app
    let url: String?
    var title: String = ""
    var nsfw: Bool = false
    var mode: NsfwCoverMode? = nil

    @State private var image: UIImage?
    @State private var failed = false

    init(url: String?, title: String = "", nsfw: Bool = false, mode: NsfwCoverMode? = nil) {
        self.url = url
        self.title = title
        self.nsfw = nsfw
        self.mode = mode
        // A cover already in memory shows on the first frame, without a placeholder flash.
        _image = State(initialValue: url.flatMap { $0.isEmpty ? nil : CoverCache.shared.cached($0) })
    }

    private var blurred: Bool {
        switch mode {
        case .blur: return true
        case .show: return false
        default: return nsfw && app.blurNsfwCovers
        }
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .blur(radius: blurred ? 18 : 0, opaque: true)
                    .transition(.opacity)
            } else {
                placeholder
            }
        }
        .clipped()
        .task(id: url) {
            guard let url, !url.isEmpty else { failed = true; return }
            if let hit = CoverCache.shared.cached(url) { if image !== hit { image = hit }; return }
            // A view handed another cover keeps the old picture until the new one loads (a
            // different book's cover flashed first): the placeholder shows meanwhile.
            if image != nil { image = nil }
            let loaded = await CoverCache.shared.cover(for: url, api: app.api)
            withAnimation(.easeOut(duration: 0.15)) { image = loaded }
            failed = loaded == nil
        }
    }

    private var placeholder: some View {
        LinearGradient(colors: [Color.accentColor.opacity(0.55), Color.accentColor.opacity(0.25)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Text(initials)
                    .font(.system(.title2, design: .serif).weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(6)
                    .minimumScaleFactor(0.5)
            }
    }

    private var initials: String {
        title.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
    }
}
