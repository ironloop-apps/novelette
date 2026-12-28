import SwiftUI
import UIKit

/// The search field of the page on show, for ⌘F and Escape: the tab bar controller has the keys (see
/// RootTabBarController), the field belongs to the page. Each page says so while it shows.
@MainActor
final class PageSearch {
    struct Entry {
        var title: String
        var isOpen: Bool
        /// A field of the page's own, not the system's search field.
        var ownField = false
        var set: (Bool) -> Void
    }

    /// Where a page is: its view is in the window only while it shows.
    final class Mark {
        weak var view: UIView?
    }

    static let shared = PageSearch()
    private var pages: [(id: UUID, entry: Entry, mark: Mark)] = []

    /// The page that came last: one pushed over another shows, and its own going brings that one back. A page
    /// of another tab isn't always told that it went, and ⌘F would open a search nobody sees.
    var current: Entry? { onShow?.entry }

    /// Lies in that page.
    var currentView: UIView? { onShow?.mark.view }

    private var onShow: (id: UUID, entry: Entry, mark: Mark)? { pages.last { $0.mark.view?.window != nil } }

    func put(_ id: UUID, _ entry: Entry, at mark: Mark) {
        // Pages that are gone and were never told so.
        pages.removeAll { $0.id != id && $0.mark.view == nil }
        if let i = pages.firstIndex(where: { $0.id == id }) { pages[i].entry = entry } else { pages.append((id, entry, mark)) }
    }

    func take(_ id: UUID) { pages.removeAll { $0.id == id } }

    /// The search field on show gets the keys. Only a search: ⌘F is no way into a form.
    @discardableResult
    static func focusSearch(in view: UIView?) -> Bool {
        field(in: view, where: { $0 is UISearchTextField })?.becomeFirstResponder() ?? false
    }

    /// The sheet in front.
    private static var front: UIView? {
        guard var top = RootTabBarController.current?.presentedViewController else { return nil }
        while let next = top.presentedViewController { top = next }
        return top.viewIfLoaded
    }

    /// Its search field.
    static func focusSearchInFront() { focusSearch(in: front) }

    /// ⌘F in it: what it says finds (see `sheetSearchedByKey`), or else its search field.
    static func findInFront() {
        guard let front else { return }
        if let sheet = finder(in: front) { sheet.find() } else { focusSearch(in: front) }
    }

    /// The last one: a page pushed over another lies above it.
    static func finder(in view: UIView) -> FindAnchor? {
        guard !view.isHidden else { return nil }
        if let anchor = view as? FindAnchor { return anchor }
        for inside in view.subviews.reversed() {
            if let found = finder(in: inside) { return found }
        }
        return nil
    }

    /// The first text field that can be seen and typed in.
    static func field(in view: UIView?, where fits: (UITextField) -> Bool) -> UITextField? {
        guard let view, !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return nil }
        if let field = view as? UITextField { return field.isEnabled && fits(field) ? field : nil }
        for inside in view.subviews {
            if let found = field(in: inside, where: fits) { return found }
        }
        return nil
    }
}

/// Lies behind a sheet's page and knows how that page finds.
final class FindAnchor: UIView {
    var find: () -> Void = {}
}

private struct FindsHere: UIViewRepresentable {
    let find: () -> Void

    func makeUIView(context: Context) -> FindAnchor {
        let view = FindAnchor()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: FindAnchor, context: Context) { view.find = find }
}

private struct MarksPage: UIViewRepresentable {
    let mark: PageSearch.Mark

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        mark.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { mark.view = view }
}

private struct SearchedByKey: ViewModifier {
    let title: String
    let ownField: Bool
    let on: Bool
    @Binding var open: Bool
    @State private var id = UUID()
    @State private var mark = PageSearch.Mark()
    @State private var shows = false

    func body(content: Content) -> some View {
        content
            .background { MarksPage(mark: mark).accessibilityHidden(true) }
            .onAppear { shows = true; tell() }
            .onDisappear { shows = false; PageSearch.shared.take(id) }
            .onChange(of: open) { _, _ in tell() }
            .onChange(of: on) { _, _ in tell() }
    }

    private func tell() {
        guard shows, on else { return PageSearch.shared.take(id) }
        PageSearch.shared.put(id, .init(title: title, isOpen: open, ownField: ownField, set: { open = $0 }), at: mark)
    }
}

extension View {
    /// ⌘F opens this page's search, whose field `open` shows, and Escape closes it.
    /// `ownField`: the page's own text field, not the system's search.
    func searchedByKey(_ title: String, open: Binding<Bool>, on: Bool = true, ownField: Bool = false) -> some View {
        modifier(SearchedByKey(title: title, ownField: ownField, on: on, open: open))
    }

    /// The same in a sheet, which has the keys itself.
    func sheetSearchedByKey(_ open: Binding<Bool>) -> some View {
        onFindKey {
            // Open already: its field has the keys again.
            if open.wrappedValue { PageSearch.focusSearchInFront() } else { open.wrappedValue = true }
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
        // For ⌘F from the menu, which comes first.
        .background { FindsHere(find: find).accessibilityHidden(true) }
    }
}
