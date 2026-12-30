import XCTest
@testable import UseThatScreenHost

final class LinkPolicyTests: XCTestCase {
    private func targets(_ p: LinkPolicy, active: Set<String> = [], attached: Set<String> = [], follow: Bool = true,
                         always: Bool = false, now: Double) -> [String] {
        p.wifiTargets(visible: ["a", "b"], active: active, attached: attached, followCable: follow, always: always, now: now)
    }

    func testALostStreamIsPickedUpForAMinute() {
        var p = LinkPolicy()
        p.streaming("a")
        XCTAssertEqual(targets(p, now: 0), [])
        p.dropped("a", wasStreaming: true, now: 0)
        XCTAssertEqual(targets(p, attached: ["a"], now: 1), [], "adb still lists it")
        XCTAssertEqual(targets(p, now: 2), ["a"])
        XCTAssertEqual(targets(p, active: ["a"], now: 2), [])
        XCTAssertEqual(targets(p, follow: false, now: 2), [])
        p.dropped("a", wasStreaming: false, now: 3)
        XCTAssertEqual(targets(p, now: 4), [])
        XCTAssertEqual(targets(p, now: 8), ["a"])
        XCTAssertEqual(targets(p, now: 60), [], "failed attempts do not extend the window")
    }

    func testADisconnectIsRespected() {
        var p = LinkPolicy()
        p.streaming("a")
        p.endedOnPurpose("a")
        p.dropped("a", wasStreaming: true, now: 0)
        XCTAssertTrue(p.isPaused("a"))
        XCTAssertEqual(targets(p, always: true, now: 1), ["b"])
        p.resume("a")
        XCTAssertEqual(targets(p, now: 1), [], "back in reach, but not lost")
        XCTAssertEqual(targets(p, always: true, now: 1), ["a", "b"])
    }

    func testMultipleAdvertisementsStartOneSessionPerDevice() {
        let ids = LinkPolicy().wifiTargets(visible: ["a", "a", "b"], active: [], attached: [],
                                           followCable: false, always: true, now: 0)
        XCTAssertEqual(ids, ["a", "b"])
    }

    func testAlwaysWorksWithoutFollowing() {
        XCTAssertEqual(targets(LinkPolicy(), attached: ["b"], follow: false, always: true, now: 0), ["a"])
    }

    func testWaitsLongerForADeviceThatDoesNotAnswer() {
        var r = RetryDelay()
        XCTAssertEqual((0..<6).map { _ in r.delay(afterFailing: "a") }, [5, 10, 20, 40, 60, 60])
        XCTAssertEqual(r.delay(afterFailing: "b"), 5)
        r.reset("a")
        XCTAssertEqual(r.delay(afterFailing: "a"), 5)
    }
}
