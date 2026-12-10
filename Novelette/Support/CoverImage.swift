import SwiftUI
import UIKit
import CryptoKit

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
        SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func cached(_ url: String) -> UIImage? { memory.object(forKey: key(url) as NSString) }

    func image(for url: String, api: APIClient) async -> UIImage? {
        let k = key(url)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        let file = dir.appendingPathComponent(k)
        if let data = try? Data(contentsOf: file), let img = UIImage(data: data) {
            memory.setObject(img, forKey: k as NSString)
            return img
        }
        let task: Task<UIImage?, Never> = lock.withLock {
            if let existing = inflight[k] { return existing }
            let t = Task<UIImage?, Never> {
                guard let request = api.coverRequest(for: url),
                      let data = try? await api.imageData(request),
                      let img = UIImage(data: data) else { return nil }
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
            if let hit = CoverCache.shared.cached(url) { image = hit; return }
            let loaded = await CoverCache.shared.image(for: url, api: app.api)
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
