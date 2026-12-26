import SwiftUI
import UIKit

/// The search field of the page on show, for ⌘F and Escape: the tab bar controller has the keys (see
/// RootTabBarController), the field belongs to the page. Each page says so while it shows.
@MainActor
final class PageSearch {
    struct Entry {
        var title: String
        var isOpen: Bool
        var set: (Bool) -> Void
    }

    static let shared = PageSearch()
    private var pages: [(id: UUID, entry: Entry)] = []

    /// The page that came last: one pushed over another shows, and its own going brings that one back.
    var current: Entry? { pages.last?.entry }

    fileprivate func put(_ id: UUID, _ entry: Entry) {
        if let i = pages.firstIndex(where: { $0.id == id }) { pages[i].entry = entry } else { pages.append((id, entry)) }
    }

    fileprivate func take(_ id: UUID) { pages.removeAll { $0.id == id } }
}

private struct SearchedByKey: ViewModifier {
    let title: String
    let on: Bool
    @Binding var open: Bool
    @State private var id = UUID()
    @State private var shows = false

    func body(content: Content) -> some View {
        content
            .onAppear { shows = true; tell() }
            .onDisappear { shows = false; PageSearch.shared.take(id) }
            .onChange(of: open) { _, _ in tell() }
            .onChange(of: on) { _, _ in tell() }
    }

    private func tell() {
        guard shows, on else { return PageSearch.shared.take(id) }
        PageSearch.shared.put(id, .init(title: title, isOpen: open, set: { open = $0 }))
    }
}

extension View {
    /// ⌘F opens this page's search, whose field `open` shows, and Escape closes it.
    func searchedByKey(_ title: String, open: Binding<Bool>, on: Bool = true) -> some View {
        modifier(SearchedByKey(title: title, on: on, open: open))
    }

    /// The same in a sheet, which has the keys itself.
    func sheetSearchedByKey(_ open: Binding<Bool>) -> some View {
        background {
            Button("Search") { open.wrappedValue = true }
                .keyboardShortcut("f", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
