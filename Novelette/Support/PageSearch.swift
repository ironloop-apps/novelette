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

    /// The search field on show gets the keys.
    static func focusField(in view: UIView?) {
        guard let view else { return }
        let shown = field(in: view, where: { $0 is UISearchTextField }) ?? field(in: view, where: { _ in true })
        shown?.becomeFirstResponder()
    }

    /// The same in the sheet in front.
    static func focusFieldInFront() {
        guard var top = RootTabBarController.current?.presentedViewController else { return }
        while let next = top.presentedViewController { top = next }
        focusField(in: top.view)
    }

    /// The first text field that can be seen and typed in.
    static func field(in view: UIView, where fits: (UITextField) -> Bool) -> UITextField? {
        guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
        if let field = view as? UITextField { return field.isEnabled && fits(field) ? field : nil }
        for inside in view.subviews {
            if let found = field(in: inside, where: fits) { return found }
        }
        return nil
    }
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
        onFindKey {
            // Open already: its field has the keys again.
            if open.wrappedValue { PageSearch.focusFieldInFront() } else { open.wrappedValue = true }
        }
    }

    /// The same for a field that is there all the time.
    func sheetSearchedByKey(_ focused: FocusState<Bool>.Binding) -> some View {
        onFindKey { focused.wrappedValue = true }
    }

    private func onFindKey(_ find: @escaping () -> Void) -> some View {
        background {
            Button("Search", action: find)
                .keyboardShortcut("f", modifiers: .command)
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
