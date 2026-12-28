import SwiftUI
import UIKit

enum Route: Hashable {
    case novel(id: String, title: String)
    case source(SourceInfo)
    /// A genre, optionally opened filtered to one source (a genre tapped on a novel's page).
    case genre(String, source: String = "")
    case book(Publication)
    case bookTag(String)
    /// Books like this one that aren't here yet.
    case similar(Publication)
    case downloads
    case connection
    case related(RelatedNovels)

    /// A novel's and a book's own page grows out of its cover and closes under the finger.
    var zooms: Bool {
        switch self {
        case .novel, .book: return true
        default: return false
        }
    }
}

struct NovelCard: View {
    let title: String
    let cover: String?
    var nsfw = false
    var mode: NsfwCoverMode? = nil
    var badge: Int? = nil
    var subtitle: String? = nil
    @AppStorage("app.color.novelTitle") private var titleHex = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { CoverImage(url: cover, title: title, nsfw: nsfw, mode: mode) }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .routeZoomSource(cornerRadius: 8)
                .coverHover(cornerRadius: 8)
                .overlay(alignment: .topTrailing) {
                    if let badge, badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Color.accentColor, in: Capsule())
                            .padding(5)
                    }
                }
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(titleHex.isEmpty ? Color.primary : Color(hex: titleHex))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(Rectangle())
    }
}

/// Which novels the category picker edits: one novel's set (replaced) or many (added to and removed from).
enum CategoryTarget: Identifiable {
    case novel(LibraryNovel), bulk([String])
    var id: String { switch self { case .novel(let n): return n.id; case .bulk(let ids): return ids.joined(separator: ",") } }
}

/// A novel's other copies and related novels, for their own page.
struct RelatedNovels: Hashable {
    let title: String
    let linked: [LinkedNovel]
    let related: [NovelSummary]
    let similar: [NovelSummary]
}

@ViewBuilder
func routeDestination(_ route: Route) -> some View {
    switch route {
    case .novel(let id, let title): NovelDetailView(novelId: id, initialTitle: title).closesUnderTheFinger()
    case .source(let source): SourceListingView(source: source)
    case .genre(let genre, let source): GenreView(genre: genre, initialSource: source)
    case .book(let book): BookDetailView(book: book).closesUnderTheFinger()
    case .bookTag(let tag): TaggedBooksView(tag: tag)
    case .similar(let book): SimilarBooksView(book: book)
    case .downloads: DownloadsView()
    case .connection: ConnectionSettingsView()
    case .related(let r): RelatedNovelsPage(title: r.title, linked: r.linked, related: r.related, similar: r.similar)
    }
}

/// Category membership for one novel (replace) or many (add/remove without replacing).
struct CategoryPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let target: CategoryTarget
    @State private var chosen: Set<Int> = []
    @State private var removing: Set<Int> = []
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(app.categories) { c in
                        Button { cycle(c.id) } label: {
                            HStack {
                                Text(c.name).foregroundStyle(Color.primary)
                                Spacer()
                                if chosen.contains(c.id) { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                                else if removing.contains(c.id) { Image(systemName: "minus").foregroundStyle(.red) }
                            }
                            // The whole row is the target, not just the name.
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen.contains(c.id) ? .isSelected : [])
                        .accessibilityIdentifier("categories.pick.\(c.name)")
                    }
                } footer: {
                    if case .bulk = target { Text("Checked categories are added, minus marks are removed, and the rest are left as they are.") }
                }
                Section {
                    HStack {
                        TextField("New category", text: $newName)
                            .onSubmit { addCategory() }
                        // Borderless, or the whole List row becomes one tap target.
                        Button("Add") { addCategory() }
                            .buttonStyle(.borderless)
                    }
                }
            }
            .navigationTitle("Categories")
            .themedBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.accessibilityIdentifier("categories.save")
                }
            }
            .onAppear {
                if case .novel(let novel) = target { chosen = Set(novel.categoryIds ?? []) }
            }
        }
        .smallSheet()
    }

    private func addCategory() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        newName = ""
        app.attempt {
            do {
                let made = try await app.api.createCategory(String(name.prefix(60)))
                app.categories.append(made)
                chosen.insert(made.id)
            } catch {
                newName = name
                throw error
            }
        }
    }

    private func cycle(_ id: Int) {
        switch target {
        case .novel:
            if chosen.contains(id) { chosen.remove(id) } else { chosen.insert(id) }
        case .bulk:
            if chosen.contains(id) { chosen.remove(id); removing.insert(id) }
            else if removing.contains(id) { removing.remove(id) }
            else { chosen.insert(id) }
        }
    }

    private func save() {
        switch target {
        case .novel(let novel):
            app.attempt { [chosen] in
                try await app.setCategories(novel.id, chosen)
                await app.loadLibrary()
            }
        case .bulk(let ids):
            let request = LibraryBulkRequest(action: "categories", novelIds: ids,
                                             addCategoryIds: Array(chosen), removeCategoryIds: Array(removing))
            app.attempt { _ = try await app.api.bulk(request); await app.loadLibrary() }
        }
        dismiss()
    }
}

/// One margin for everything on the shelf, matching the navigation bar's search field and buttons.
enum ShelfMetrics {
    static let margin: CGFloat = 20
    /// Around the other pages' grids: on iPad the Library's, so that covers start at one edge everywhere.
    static func page(pad: Bool) -> CGFloat { pad ? margin : 16 }
}
