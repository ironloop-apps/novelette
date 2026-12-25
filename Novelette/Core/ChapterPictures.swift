import Foundation

/// The pictures in a web novel's chapter. A downloaded one's are kept with it (`OfflineStore`): the
/// cover cache, where they are otherwise, is the system's to empty.
enum ChapterPictures {
    static func sources(of chapter: ChapterDetail) -> [String] {
        var seen = Set<String>()
        return ChapterContent.blocks(for: chapter).compactMap { block in
            guard case .image(let src, _) = block.kind, seen.insert(identity(src)).inserted else { return nil }
            return src
        }
    }

    /// The image a URL names. Presigned object links (S3/R2 `X-Amz-*` query) get a new
    /// signature every time the chapter is fetched, so the signature isn't part of it.
    static func identity(_ url: String) -> String {
        guard url.contains("X-Amz-"), var parts = URLComponents(string: url) else { return url }
        parts.queryItems = parts.queryItems?.filter { !$0.name.lowercased().hasPrefix("x-amz-") }
        if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        return parts.string ?? url
    }

    /// Its file, within its novel's folder: the same picture in many chapters is one file. FNV-1a,
    /// which stays the same from one start of the app to the next.
    static func file(_ url: String) -> String {
        let hash = identity(url).utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return String(hash, radix: 16)
    }
}
