import CoreGraphics
import XCTest
@testable import UseThatScreenHost

final class TabletGesturesTests: XCTestCase {
    private let a = CGPoint(x: -100, y: 30)

    func testTapSlopAndScroll() {
        var g = TabletGestures()
        XCTAssertEqual(g.update([a]), [])
        XCTAssertEqual(g.update([CGPoint(x: -97, y: 31)]), [])
        XCTAssertEqual(g.update([]), [.click(a)])

        let b = CGPoint(x: -100, y: 45)
        XCTAssertEqual(g.update([a]), [])
        XCTAssertEqual(g.update([b]), [.scrollBegin(a), .scrollChange(a, CGSize(width: 0, height: 15))])
        XCTAssertEqual(g.update([], cancelled: true), [.scrollEnd(a)])
        XCTAssertEqual(g.update([]), [])
    }

    func testPinchStopsScrollAndSuppressesTrailingFinger() {
        var g = TabletGestures()
        let b = CGPoint(x: 0, y: 30), c = CGPoint(x: 30, y: 30)
        _ = g.update([b])
        _ = g.update([a])
        XCTAssertEqual(g.update([a, b]), [.scrollEnd(b)])
        XCTAssertEqual(g.update([a, CGPoint(x: 5, y: 30)]), [])
        XCTAssertEqual(g.update([c, a]), [.zoom(CGPoint(x: -35, y: 30), inward: false)])
        XCTAssertEqual(g.update([a, b]), [.zoom(CGPoint(x: -50, y: 30), inward: true)])
        XCTAssertEqual(g.update([b]), [])
        XCTAssertEqual(g.update([]), [])
    }

    func testCancelAndThreeFingerGesturesNeverClick() {
        var g = TabletGestures()
        _ = g.update([a])
        XCTAssertEqual(g.update([], cancelled: true), [])
        _ = g.update([a, .zero])
        XCTAssertEqual(g.update([a], cancelled: true), [])
        XCTAssertEqual(g.update([a]), [])
        XCTAssertEqual(g.update([]), [])
        _ = g.update([a, .zero, CGPoint(x: 7, y: 9)])
        XCTAssertEqual(g.update([a, .zero]), [])
        XCTAssertEqual(g.update([a]), [])
        XCTAssertEqual(g.update([]), [])
    }
}
