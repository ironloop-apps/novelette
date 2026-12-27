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
