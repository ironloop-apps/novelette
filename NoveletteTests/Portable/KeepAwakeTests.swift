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

    /// The lock's own question takes the app out of the front and back again while it is still locked.
    func testNotUnderTheLockAndAgainOnceItIsOpened() {
        var rule = KeepAwakeRule(wanted: true)
        rule.inFront = false
        rule.locked = true
        rule.inFront = true
        XCTAssertFalse(rule.holds, "nobody is reading behind the lock")
        rule.locked = false
        XCTAssertTrue(rule.holds, "without waiting for the next page")
    }

    func testAReaderThatClosedUnderTheLockIsNotHeldAfterIt() {
        var rule = KeepAwakeRule(wanted: true, locked: true)
        rule.wanted = false
        rule.locked = false
        XCTAssertFalse(rule.holds)
    }
}
