import UIKit
import XCTest
@testable import Novelette

/// The field ⌘F goes to on a page whose search is open already.
@MainActor
final class PageSearchTests: XCTestCase {
    private func field(in page: UIView) -> UITextField? {
        PageSearch.field(in: page, where: { $0 is UISearchTextField }) ?? PageSearch.field(in: page, where: { _ in true })
    }

    func testTheSearchComesBeforeOtherFields() {
        let page = UIView()
        let address = UITextField()
        let box = UIView()
        let search = UISearchTextField()
        page.addSubview(address)
        page.addSubview(box)
        box.addSubview(search)
        XCTAssertTrue(field(in: page) === search)
        search.removeFromSuperview()
        XCTAssertTrue(field(in: page) === address)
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
