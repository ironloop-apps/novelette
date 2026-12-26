import XCTest
@testable import Novelette

final class KeepAwakeTests: XCTestCase {
    func testHeldWhileAReaderWantsItAndTheAppIsInFront() {
        var rule = KeepAwakeRule()
        XCTAssertFalse(rule.holds)
        rule.wanted = true
        XCTAssertTrue(rule.holds)
    }

    func testLetGoWhenTheAppLeavesTheFrontAndBackAgain() {
        var rule = KeepAwakeRule(wanted: true)
        rule.inFront = false
        XCTAssertFalse(rule.holds)
        rule.inFront = true
        XCTAssertTrue(rule.holds)
    }

    func testLetGoWhenTheReaderClosesOrTheSwitchIsOff() {
        var rule = KeepAwakeRule(wanted: true)
        rule.wanted = false
        XCTAssertFalse(rule.holds)
    }
}
