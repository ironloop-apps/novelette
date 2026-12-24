import XCTest
@testable import Novelette

final class EdgePicturesTests: XCTestCase {
    private func stamp(_ change: (inout ReaderSettings) -> Void = { _ in }, dark: Bool = false, width: Double = 400) -> EdgeStamp {
        var settings = ReaderSettings()
        change(&settings)
        return EdgeStamp(revision: "r", settings: settings, dark: dark, frame: [width, 800])
    }

    func testAPictureIsOnlyShownForThePageItWasTakenOf() {
        var edges = EdgePictures<String>()
        edges.keep("next", of: 4, direction: 1, stamp: stamp())
        XCTAssertEqual(edges.image(of: 4, direction: 1, stamp: stamp()), "next")
        XCTAssertNil(edges.image(of: 5, direction: 1, stamp: stamp()), "another section")
        XCTAssertNil(edges.image(of: 4, direction: -1, stamp: stamp()), "its last page, not its first")
        XCTAssertNil(edges.image(of: 4, direction: 1, stamp: stamp { $0.fontSize += 1 }))
        XCTAssertNil(edges.image(of: 4, direction: 1, stamp: stamp(dark: true)))
        XCTAssertNil(edges.image(of: 4, direction: 1, stamp: stamp(width: 800)), "turned on its side")
        XCTAssertEqual(edges.image(of: 4, direction: 1, stamp: stamp { $0.readout = .percent }), "next", "the readout isn't on the page")
        edges.clear()
        XCTAssertNil(edges.image(of: 4, direction: 1, stamp: stamp()))
    }
}
