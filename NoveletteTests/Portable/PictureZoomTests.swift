import XCTest
@testable import Novelette

final class PictureZoomTests: XCTestCase {
    private let picture = CGSize(width: 2000, height: 1000), upright = CGSize(width: 1000, height: 1400), flat = CGSize(width: 1400, height: 1000)

    func testAWholePictureIsWholeOnTheTurnedScreen() {
        let before = PictureZoom.on(upright, picture: picture, looking: nil), after = PictureZoom.on(flat, picture: picture, looking: nil)
        XCTAssertEqual(before.scale, 0.5)
        XCTAssertEqual(before.offset, CGPoint(x: 0, y: -450), "in the middle")
        XCTAssertEqual(after.scale, 0.7)
        XCTAssertEqual(after.offset, CGPoint(x: 0, y: -150))
    }

    func testWhatIsLookedAtCloselyStaysInTheMiddle() {
        let at = CGPoint(x: 900, y: 600), turned = PictureZoom.on(flat, picture: picture, looking: (2, at))
        XCTAssertEqual(turned.scale, 2, "as close as before")
        XCTAssertEqual((turned.offset.x + flat.width / 2) / turned.scale, at.x)
        XCTAssertEqual((turned.offset.y + flat.height / 2) / turned.scale, at.y)
        XCTAssertEqual(PictureZoom.on(upright, picture: picture, looking: (2, at)).offset, CGPoint(x: 1300, y: 500), "and turned back")
    }

    func testTheCornerStaysOnTheScreen() {
        let turned = PictureZoom.on(flat, picture: picture, looking: (2, CGPoint(x: 1950, y: 980)))
        XCTAssertEqual(turned.offset, CGPoint(x: 4000 - 1400, y: 2000 - 1000), "no empty room beside the picture's edge")
    }

    func testNeverSmallerThanTheWholeOfIt() {
        let turned = PictureZoom.on(flat, picture: picture, looking: (0.55, CGPoint(x: 1000, y: 500)))
        XCTAssertEqual(turned.scale, turned.least)
        XCTAssertEqual(turned.offset, CGPoint(x: 0, y: -150))
    }
}
