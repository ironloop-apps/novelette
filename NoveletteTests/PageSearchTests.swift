import UIKit
import XCTest
@testable import Novelette

/// The field ⌘F goes to on a page whose search is open already.
@MainActor
final class PageSearchTests: XCTestCase {
    private func field(in page: UIView) -> UITextField? {
        PageSearch.field(in: page, where: { $0 is UISearchTextField })
    }

    func testASheetFindsAsItsFrontPageSays() {
        let sheet = UIView()
        XCTAssertNil(PageSearch.finder(in: sheet))
        let under = FindAnchor(), over = FindAnchor()
        sheet.addSubview(under)
        XCTAssertTrue(PageSearch.finder(in: sheet) === under)
        sheet.addSubview(over)
        XCTAssertTrue(PageSearch.finder(in: sheet) === over)
        over.isHidden = true
        XCTAssertTrue(PageSearch.finder(in: sheet) === under)
    }

    func testOnlyAPageOnShowAnswers() {
        let search = PageSearch(), window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let novel = PageSearch.Mark(), history = PageSearch.Mark()
        let novelView = UIView(), historyView = UIView()
        novel.view = novelView
        history.view = historyView
        search.put(UUID(), .init(title: "History", isOpen: false, set: { _ in }), at: history)
        search.put(UUID(), .init(title: "Novel", isOpen: false, set: { _ in }), at: novel)
        XCTAssertNil(search.current)
        window.addSubview(historyView)
        XCTAssertEqual(search.current?.title, "History", "the novel's page came last, but in a tab behind")
        window.addSubview(novelView)
        XCTAssertEqual(search.current?.title, "Novel")
        novelView.removeFromSuperview()
        XCTAssertEqual(search.current?.title, "History")
    }

    func testOnlyASearchIsFound() {
        let page = UIView()
        let address = UITextField()
        let box = UIView()
        let search = UISearchTextField()
        page.addSubview(address)
        page.addSubview(box)
        box.addSubview(search)
        XCTAssertTrue(field(in: page) === search)
        search.removeFromSuperview()
        XCTAssertNil(field(in: page), "an address is not a search")
    }

    func testNoFieldThatCannotBeSeen() {
        let page = UIView()
        let folded = UIView()
        let search = UISearchTextField()
        folded.addSubview(search)
        page.addSubview(folded)
        folded.alpha = 0
        XCTAssertNil(field(in: page))
        folded.alpha = 1
        folded.isHidden = true
        XCTAssertNil(field(in: page))
        folded.isHidden = false
        XCTAssertTrue(field(in: page) === search)
    }
}
