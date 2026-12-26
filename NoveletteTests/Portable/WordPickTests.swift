import XCTest
@testable import Novelette

final class WordPickTests: XCTestCase {
    private let text = "Chapter 1\nThe cartographer's map smoked. “Don’t touch it!” she said. It cost 3.50 marks\u{FFFC}\nNext." as NSString

    private func word(at piece: String, plus: Int = 0) -> String? {
        WordPick.range(in: text, at: text.range(of: piece).location + plus).map { text.substring(with: $0) }
    }

    func testTheWordUnderTheFinger() {
        XCTAssertEqual(word(at: "cartographer", plus: 4), "cartographer's", "with the apostrophe inside it")
        XCTAssertEqual(word(at: "Don", plus: 3), "Don’t", "on the apostrophe itself")
        XCTAssertEqual(word(at: "said"), "said")
        XCTAssertNil(word(at: " map"), "a space")
        XCTAssertNil(word(at: "“"), "a quotation mark")
        XCTAssertNil(word(at: "\u{FFFC}"), "a picture")
        XCTAssertNil(WordPick.range(in: text, at: text.length))
        XCTAssertNil(WordPick.range(in: "", at: 0))
        XCTAssertEqual(WordPick.range(in: "né", at: 1), NSRange(location: 0, length: 2))
    }

    func testDraggingOnTakesWholeWords() {
        let held = WordPick.range(in: text, at: text.range(of: "map").location)!
        let on = WordPick.range(in: text, from: held, marked: held, to: text.range(of: "smoked").location + 2)
        XCTAssertEqual(text.substring(with: on), "map smoked")
        let back = WordPick.range(in: text, from: held, marked: on, to: text.range(of: "The").location + 1)
        XCTAssertEqual(text.substring(with: back), "The cartographer's map")
        XCTAssertEqual(WordPick.range(in: text, from: held, marked: on, to: text.range(of: ". “").location), on, "between words nothing changes")
    }

    func testTheSentenceAroundIt() {
        func sentence(_ piece: String) -> String { WordPick.sentence(in: text, around: text.range(of: piece)) }
        XCTAssertEqual(sentence("map"), "The cartographer's map smoked.")
        XCTAssertEqual(sentence("touch"), "“Don’t touch it!”")
        XCTAssertEqual(sentence("cost"), "It cost 3.50 marks", "a decimal point ends nothing, a picture does")
        XCTAssertEqual(sentence("Chapter"), "Chapter 1")
        XCTAssertEqual(WordPick.words(in: "hy\u{AD}phen", NSRange(location: 0, length: 7)), "hyphen")
    }
}
