import SwiftUI
import UIKit

/// Relative offsets preserve the same part of a page across viewport sizes.
struct PageZoom: Equatable {
    var scale: CGFloat = 1
    var x: CGFloat = 0
    var y: CGFloat = 0

    func offset(in size: CGSize) -> CGSize {
        let limit = max(0, (scale - 1) / 2)
        return CGSize(width: min(max(x, -limit), limit) * size.width,
                      height: min(max(y, -limit), limit) * size.height)
    }

    /// The offset that keeps the art under `point` under it while the scale goes from `scale` to
    /// `newScale`: zooming happens around the fingers, not the middle of the page.
    ///
    /// `point` is in the page's own frame, measured from its top-left, which is how gestures report
    /// it whichever way the book reads. The offset is the one handed to `.offset`, which a flipped
    /// layout direction mirrors on the x axis, so the horizontal sum is done in screen space and
    /// mirrored back (`PanAxes.mirror(for:)`).
    static func offset(keeping point: CGPoint, in size: CGSize, scale: CGFloat, offset: CGSize,
                       to newScale: CGFloat, direction: ReadingDirection) -> CGSize {
        self.offset(keeping: point, movedTo: point, in: size, scale: scale, offset: offset,
                    to: newScale, direction: direction)
    }

    /// The same, while the fingers also move: the art that was under `point` ends up under
    /// `movedTo`, so a pinch pans with the fingers as it zooms, like Photos.
    static func offset(keeping point: CGPoint, movedTo: CGPoint, in size: CGSize, scale: CGFloat,
                       offset: CGSize, to newScale: CGFloat, direction: ReadingDirection) -> CGSize {
        guard scale > 0 else { return offset }
        let mirror = PanAxes.standard.mirror(for: direction)
        // Where that piece of art sits on the unzoomed page, measured from the middle (where
        // scaleEffect anchors).
        let artX = (point.x - size.width / 2 - mirror * offset.width) / scale
        let artY = (point.y - size.height / 2 - offset.height) / scale
        return CGSize(width: mirror * (movedTo.x - size.width / 2 - artX * newScale),
                      height: movedTo.y - size.height / 2 - artY * newScale)
    }
}

/// Two fingers on the page: UIKit's pinch, because it reports where the fingers are all the way
/// through. SwiftUI's `MagnifyGesture` only says where they started, so the page couldn't follow
/// fingers that moved together while pinching.
struct PagePinchGesture: UIGestureRecognizerRepresentable {
    struct Change {
        /// Since the pinch began.
        var scale: CGFloat
        /// Between the fingers, in the page's own frame.
        var location: CGPoint
        var touches: Int
        var ended: Bool
    }

    var onChange: (Change) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Delegate { Delegate() }

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChange(Change(scale: recognizer.scale, location: context.converter.localLocation,
                            touches: recognizer.numberOfTouches, ended: false))
        case .ended, .cancelled, .failed:
            onChange(Change(scale: recognizer.scale, location: context.converter.localLocation,
                            touches: 0, ended: true))
        default:
            break
        }
    }

    /// Works alongside the pager and the page's own drag, as `MagnifyGesture` did.
    final class Delegate: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// A double tap, and where on the page it landed. The location is in the pager's own space, which
/// is the same full-screen frame as the page on screen.
struct ZoomToggle: Equatable {
    var count = 0
    var location: CGPoint?
}

/// Pinch-to-zoom and pan for one page, with double-tap to toggle between fit and 2.5×. Both zoom
/// around the fingers — the art under them stays under them — not around the middle of the page.
///
/// Reports its zoom state upward: while a page is zoomed in, the pager has to stop claiming
/// horizontal drags or panning across the page is impossible.
///
/// The active page can share a normalized zoom with the next page for this reading session.
struct ZoomableView<Content: View>: View {
    var resetToken: AnyHashable
    var maxScale: CGFloat = 5
    var panAxes: PanAxes = .standard
    @Binding var isZoomed: Bool
    var active: Bool
    var locksZoom: Bool
    @Binding var retainedZoom: PageZoom
    /// Changes when the reader double-taps. The pager decides what a double tap is, because only
    /// it knows which taps turn the page.
    var zoomToggle: ZoomToggle
    @ViewBuilder var content: () -> Content

    /// The pager flips this for manga, which mirrors an x offset but not a drag's translation;
    /// `PanAxes` cancels the mirror.
    @Environment(\.layoutDirection) private var layoutDirection

    @State private var scale: CGFloat = 1
    @State private var committedScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var committedOffset: CGSize = .zero
    /// While pinching: the offset that keeps the art under the fingers where it was.
    @State private var pinchOffset: CGSize?
    /// Where this stretch of the pinch started: a finger lifting or landing moves the point between
    /// them, so each change in the number of fingers starts a new stretch from what's on screen.
    @State private var pinch: PinchStart?
    /// While dragging: how far the drag has moved the page from the committed offset.
    @State private var dragDelta: CGSize = .zero
    /// The drag's translation when it last took over from a pinch. While pinching, the pinch moves
    /// the page (it knows where both fingers are; a drag follows only one), and afterwards the drag
    /// pans only by what the finger does next.
    @State private var dragBaseline: CGSize = .zero

    /// Below this, treat it as "not zoomed" — floating point never lands exactly on 1.
    private static var zoomThreshold: CGFloat { 1.01 }

    var body: some View {
        GeometryReader { geometry in
            content()
                .scaleEffect(scale)
                .offset(offset)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .contentShape(.rect)
                .gesture(PagePinchGesture { pinched($0, in: geometry.size) })
                .simultaneousGesture(scale > Self.zoomThreshold ? pan(in: geometry.size) : nil)
                .animation(.snappy(duration: 0.2), value: scale)
                .animation(.snappy(duration: 0.2), value: offset)
                .onAppear { restore(in: geometry.size) }
                .onChange(of: zoomToggle) { _, toggle in
                    if active { toggleZoom(at: toggle.location, in: geometry.size) }
                }
                .onChange(of: active) { _, _ in restore(in: geometry.size) }
                .onChange(of: locksZoom) { _, locked in
                    guard active else { return }
                    if locked { remember(in: geometry.size) } else { reset() }
                }
                .onChange(of: geometry.size) { _, size in restore(in: size) }
                .onChange(of: scale) { _, _ in remember(in: geometry.size) }
                .onChange(of: offset) { _, _ in remember(in: geometry.size) }
        }
        .onChange(of: resetToken) { reset() }
        .onChange(of: scale) { _, new in
            let zoomed = new > Self.zoomThreshold
            if active, zoomed != isZoomed { isZoomed = zoomed }
        }
    }

    private func remember(in size: CGSize) {
        guard active, locksZoom, size.width > 0, size.height > 0 else { return }
        retainedZoom = PageZoom(scale: scale, x: offset.width / size.width, y: offset.height / size.height)
    }

    private func restore(in size: CGSize) {
        guard active else { return }
        if locksZoom {
            scale = retainedZoom.scale
            committedScale = scale
            offset = retainedZoom.offset(in: size)
            committedOffset = offset
            isZoomed = scale > Self.zoomThreshold
        } else { reset() }
    }

    private struct PinchStart {
        var location: CGPoint
        var scale: CGFloat
        var offset: CGSize
        var recognizerScale: CGFloat
        var touches: Int
    }

    private func pinched(_ change: PagePinchGesture.Change, in size: CGSize) {
        if change.ended {
            pinch = nil
            committedScale = scale
            if scale <= Self.zoomThreshold { reset(); return }
            // What's on screen now is the new resting place; a drag still going carries on from it.
            committedOffset = clamp(pinchOffset ?? committedOffset, in: size)
            pinchOffset = nil
            applyOffset(in: size)
            return
        }
        if pinch == nil {
            // A drag that came first is where the pinch starts from.
            committedOffset = offset
            dragDelta = .zero
        }
        if pinch?.touches != change.touches {
            pinch = PinchStart(location: change.location, scale: scale, offset: offset,
                               recognizerScale: max(change.scale, 0.01), touches: change.touches)
        }
        guard let pinch else { return }
        scale = min(max(1, pinch.scale * change.scale / pinch.recognizerScale), maxScale)
        pinchOffset = PageZoom.offset(keeping: pinch.location, movedTo: change.location, in: size,
                                      scale: pinch.scale, offset: pinch.offset, to: scale,
                                      direction: readingDirection)
        applyOffset(in: size)
    }

    private func pan(in size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard pinchOffset == nil else {
                    dragBaseline = value.translation
                    return
                }
                let moved = CGSize(width: value.translation.width - dragBaseline.width,
                                   height: value.translation.height - dragBaseline.height)
                dragDelta = panAxes.offset(from: .zero, translation: moved, direction: readingDirection)
                applyOffset(in: size)
            }
            .onEnded { _ in
                if pinchOffset == nil { committedOffset = clamp(committedOffset + dragDelta, in: size) }
                dragDelta = .zero
                dragBaseline = .zero
                applyOffset(in: size)
            }
    }

    /// The pinch's offset, or the resting one plus whatever a drag adds, kept on the page.
    private func applyOffset(in size: CGSize) {
        offset = clamp(pinchOffset ?? committedOffset + dragDelta, in: size)
    }

    private var readingDirection: ReadingDirection {
        layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }

    /// Keeps the page from being dragged off screen entirely.
    private func clamp(_ proposed: CGSize, in size: CGSize, scale: CGFloat? = nil) -> CGSize {
        let scale = scale ?? self.scale
        let limitX = max(0, (size.width * scale - size.width) / 2)
        let limitY = max(0, (size.height * scale - size.height) / 2)
        return CGSize(width: min(max(proposed.width, -limitX), limitX),
                      height: min(max(proposed.height, -limitY), limitY))
    }

    private func toggleZoom(at location: CGPoint?, in size: CGSize) {
        if scale > Self.zoomThreshold {
            reset()
        } else {
            let target: CGFloat = 2.5
            if let location {
                committedOffset = clamp(PageZoom.offset(keeping: location, in: size, scale: scale, offset: offset,
                                                        to: target, direction: readingDirection),
                                        in: size, scale: target)
                offset = committedOffset
            }
            scale = target
            committedScale = target
        }
    }

    private func reset() {
        scale = 1
        committedScale = 1
        offset = .zero
        committedOffset = .zero
        pinchOffset = nil
        pinch = nil
        dragDelta = .zero
        dragBaseline = .zero
        if active, isZoomed { isZoomed = false }
    }
}

private extension CGSize {
    static func + (lhs: CGSize, rhs: CGSize) -> CGSize {
        CGSize(width: lhs.width + rhs.width, height: lhs.height + rhs.height)
    }
}
