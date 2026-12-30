import XCTest
@testable import UseThatScreenHost

final class TouchRouterTests: XCTestCase {
    func testSecondDisplayMustLiftBeforeItCanMoveThePointer() {
        let first = SimulatedPointer(), second = SimulatedPointer()
        var events = [String]()
        first.perform(anyDown: true) { events.append("drag") }
        second.perform(anyDown: true) { XCTFail("stole the drag") }
        first.perform(anyDown: false) {
            second.perform(anyDown: true) { XCTFail("interrupted release") }
            events.append("up")
        }
        second.perform(anyDown: true) { XCTFail("resumed mid-gesture") }
        second.perform(anyDown: false) { XCTFail("unmatched lift") }
        second.perform(anyDown: true) { events.append("new drag") }
        second.reset()
        first.perform(anyDown: true) { events.append("after disconnect") }
        XCTAssertEqual(events, ["drag", "up", "new drag", "after disconnect"])
    }

    func testAGestureKeepsThePathItStartedOn() {
        var r = TouchRouter()
        XCTAssertEqual(r.route(anyDown: true, canStart: { false }, isAlive: { true }), .simulated)
        XCTAssertEqual(r.route(anyDown: true, canStart: { true }, isAlive: { true }), .simulated)
        XCTAssertEqual(r.route(anyDown: false, canStart: { true }, isAlive: { true }), .simulated)
        XCTAssertEqual(r.route(anyDown: true, canStart: { true }, isAlive: { true }), .native)
        XCTAssertEqual(r.route(anyDown: true, canStart: { false }, isAlive: { true }), .native)
        XCTAssertEqual(r.route(anyDown: false, canStart: { false }, isAlive: { true }), .native)
        XCTAssertEqual(r.route(anyDown: true, canStart: { false }, isAlive: { true }), .simulated)
    }

    func testALostConnectionDiscardsTheRestOfTheGesture() {
        var r = TouchRouter()
        XCTAssertEqual(r.route(anyDown: true, canStart: { true }, isAlive: { true }), .native)
        XCTAssertEqual(r.route(anyDown: true, canStart: { false }, isAlive: { false }), .discard)
        XCTAssertEqual(r.route(anyDown: true, canStart: { true }, isAlive: { true }), .discard)
        XCTAssertEqual(r.route(anyDown: false, canStart: { true }, isAlive: { true }), .discard)
        XCTAssertEqual(r.route(anyDown: true, canStart: { false }, isAlive: { false }), .simulated)
    }
}
