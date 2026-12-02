import XCTest
@testable import Mango

/// Tapping to turn pages: edges act at once, the middle waits to see if it's a double tap, and a
/// swipe is never a tap.
final class PageTapsTests: XCTestCase {
    private let width: CGFloat = 1000

    func testEdgeTapsTurnAtOnceHoweverQuicklyTheyFollowEachOther() {
        var taps = PageTaps()
        for tap in 0..<4 {
            let action = taps.tap(at: CGPoint(x: 950, y: 500), time: Double(tap) * 0.05, width: width, edgesTurn: true)
            XCTAssertEqual(action, .turn(towardsLeft: false))
        }
        XCTAssertEqual(taps.tap(at: CGPoint(x: 50, y: 500), time: 1, width: width, edgesTurn: true), .turn(towardsLeft: true))
    }

    func testADoubleTapInTheMiddleZooms() {
        var taps = PageTaps()
        let middle = CGPoint(x: 500, y: 500)
        XCTAssertEqual(taps.tap(at: middle, time: 0, width: width, edgesTurn: true), .awaitSecondTap)
        XCTAssertEqual(taps.tap(at: middle, time: 0.2, width: width, edgesTurn: true), .zoom)
        XCTAssertEqual(taps.tap(at: middle, time: 0.4, width: width, edgesTurn: true), .awaitSecondTap, "a third tap starts over")
    }

    func testSlowOrDistantTapsAreNotADoubleTap() {
        var taps = PageTaps()
        XCTAssertEqual(taps.tap(at: CGPoint(x: 400, y: 500), time: 0, width: width, edgesTurn: true), .awaitSecondTap)
        XCTAssertEqual(taps.tap(at: CGPoint(x: 400, y: 500), time: 0.5, width: width, edgesTurn: true), .awaitSecondTap)
        XCTAssertEqual(taps.tap(at: CGPoint(x: 600, y: 500), time: 0.6, width: width, edgesTurn: true), .awaitSecondTap)
    }

    /// Zoomed in, or with tap-to-turn off, the edges are just more page.
    func testEdgesZoomWhenTheyDontTurn() {
        var taps = PageTaps()
        XCTAssertEqual(taps.tap(at: CGPoint(x: 950, y: 500), time: 0, width: width, edgesTurn: false), .awaitSecondTap)
        XCTAssertEqual(taps.tap(at: CGPoint(x: 950, y: 500), time: 0.1, width: width, edgesTurn: false), .zoom)
    }

    /// A turn between two middle taps means they aren't a pair.
    func testATurnForgetsThePendingTap() {
        var taps = PageTaps()
        _ = taps.tap(at: CGPoint(x: 270, y: 500), time: 0, width: width, edgesTurn: true)
        _ = taps.tap(at: CGPoint(x: 240, y: 500), time: 0.1, width: width, edgesTurn: true)
        XCTAssertEqual(taps.tap(at: CGPoint(x: 270, y: 500), time: 0.2, width: width, edgesTurn: true), .awaitSecondTap)
    }

    func testAShortSwipeIsNotATap() {
        let start = CGPoint(x: 900, y: 500)
        XCTAssertTrue(PageTapRecognizer.isTap(from: start, to: CGPoint(x: 904, y: 503), duration: 0.1))
        XCTAssertFalse(PageTapRecognizer.isTap(from: start, to: CGPoint(x: 914, y: 500), duration: 0.03))
        XCTAssertFalse(PageTapRecognizer.isTap(from: start, to: start, duration: 1))
    }
}
