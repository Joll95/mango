import SwiftUI
import UIKit

/// What a tap on a page means, and how long it has to wait to find out. Pure, so the timing rules
/// are testable without a gesture.
struct PageTaps {
    enum Action: Equatable {
        case turn(towardsLeft: Bool)
        /// Might be the first half of a double tap: act on it only if no second tap follows.
        case awaitSecondTap
        case zoom
    }

    /// Two taps closer together than this, in the middle, are a double tap.
    static let doubleTapInterval: TimeInterval = 0.3
    /// …and no further apart on the page than this.
    static let doubleTapDistance: CGFloat = 60
    /// The outer share of the page, either side, that turns it. Weighted towards the middle: a
    /// mis-tap should show the controls, not silently lose your place.
    static let edgeFraction: CGFloat = 0.25

    private var pending: (location: CGPoint, time: TimeInterval)?

    /// `x` is distance from the left edge of the screen, whichever way the book reads. An edge
    /// tap turns the page at once: waiting to see whether a second one follows is what made every
    /// turn 350 ms late. The price is that double-tap zoom lives in the middle of the page while
    /// the edges turn it.
    mutating func tap(at location: CGPoint, time: TimeInterval, width: CGFloat, edgesTurn: Bool) -> Action {
        let edge = width * Self.edgeFraction
        if edgesTurn, width > 0, location.x < edge || location.x > width - edge {
            pending = nil
            return .turn(towardsLeft: location.x < edge)
        }
        if let first = pending, time - first.time <= Self.doubleTapInterval,
           hypot(location.x - first.location.x, location.y - first.location.y) <= Self.doubleTapDistance {
            pending = nil
            return .zoom
        }
        pending = (location, time)
        return .awaitSecondTap
    }
}

/// One finger, down and up again without moving. A SwiftUI `SpatialTapGesture` made simultaneous
/// with the pager also fires for a short, quick swipe — so swiping back on the edge that taps
/// forward turned the page back and then forward again. A UIKit recognizer is exclusive with the
/// scroll view's pan (whichever recognizes first rules the other out), and this one gives up as
/// soon as the finger has moved, so a swipe can never also be a tap.
struct PageTapGesture: UIGestureRecognizerRepresentable {
    var space: String
    var onTap: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> PageTapRecognizer { PageTapRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: PageTapRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        onTap(context.converter.location(in: .named(space)))
    }
}

final class PageTapRecognizer: UIGestureRecognizer {
    /// Matches how far a scroll view lets a finger wander before it starts scrolling.
    static let slop: CGFloat = 10
    static let maxDuration: TimeInterval = 0.6

    private var start: CGPoint = .zero
    private var startTime: TimeInterval = 0

    static func isTap(from start: CGPoint, to end: CGPoint, duration: TimeInterval) -> Bool {
        hypot(end.x - start.x, end.y - start.y) < slop && duration <= maxDuration
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        // The scroll view still has to see the touch end, or it would think the drag goes on.
        cancelsTouchesInView = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first, numberOfTouches == 1, state == .possible else { state = .failed; return }
        start = touch.location(in: nil)
        startTime = touch.timestamp
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        check(touches)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        check(touches)
        if state == .possible { state = .ended }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .cancelled
    }

    private func check(_ touches: Set<UITouch>) {
        guard let touch = touches.first,
              Self.isTap(from: start, to: touch.location(in: nil), duration: touch.timestamp - startTime)
        else { state = .failed; return }
    }
}
