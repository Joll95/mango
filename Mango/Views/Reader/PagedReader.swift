import SwiftUI

/// One page — or one spread — at a time, swiped sideways.
///
/// Built on a paging `ScrollView` rather than a page-style `TabView` for one reason: paging has
/// to be suspendable. While a page is zoomed in, a horizontal drag means "pan across the art",
/// not "next page", and a `TabView` gives no way to hand the gesture over.
///
/// Pages stay in reading order and the whole pager gets `layoutDirection` flipped for
/// right-to-left manga, so "swipe from the right edge" advances in manga and "swipe from the
/// left" advances in a western comic, with no reversed arrays anywhere.
struct PagedReader: View {
    @Bindable var engine: ReaderEngine
    var fit: PageFit
    var tapToTurn: Bool
    var panAxes: PanAxes

    @State private var scrollPosition: Int?
    /// Where the pager is, read as it stands now. A class because an `onChange` action's copy of
    /// `scrollPosition` can be one update old, which is how a swipe came to be undone.
    @State private var pager = PagerPosition()
    @State private var isZoomed = false
    @State private var taps = PageTaps()
    /// A middle tap waiting to see whether it's half of a double tap.
    @State private var pendingTap: Task<Void, Never>?
    /// Bumped by each double tap, with where it landed; the page on screen zooms in around it.
    @State private var zoomToggle = ZoomToggle()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let space = "mango.pager"

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(Array(engine.groups.enumerated()), id: \.offset) { position, group in
                            spread(group, active: position == engine.groupIndex)
                                .containerRelativeFrame(.horizontal)
                                .id(position)
                        }
                        // One empty slot past the last page. Swiping into it is how a reader
                        // naturally says "I'm done with this one" — without it, the end is only
                        // reachable by tapping, and over-scrolling drove groupIndex out of range.
                        Color.clear
                            .containerRelativeFrame(.horizontal)
                            .id(engine.groups.count)
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $scrollPosition, anchor: .center)
                .onScrollPhaseChange { _, phase, context in
                    pager.isMoving = phase != .idle
                    if phase == .interacting || phase == .decelerating { pager.hasStraightened = false }
                    guard phase == .idle else { return }
                    commitPosition()
                    // A turn through the proxy leaves the binding on the page before it, and that's
                    // left alone. Bringing it up to date here, at rest, made a swipe back to that
                    // page jump to the turned-to page as it crossed halfway, coast to a stop between
                    // the two, and get straightened onto the wrong one. SwiftUI puts the binding
                    // right itself when the next swipe starts; rotation is handled below.
                    // A hard flick now and then leaves paging at rest between two pages. Once per
                    // touch, so a pager that can't be straightened isn't chased forever.
                    let width = context.geometry.containerSize.width
                    let pages = context.geometry.contentOffset.x / max(width, 1)
                    if let group = pager.group, !pager.hasStraightened, abs(pages - pages.rounded()) * width > 1 {
                        pager.hasStraightened = true
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { proxy.scrollTo(group, anchor: .center) }
                    }
                }
                .accessibilityIdentifier("ComicPager")
                .scrollIndicators(.hidden)
                // The whole point of not using TabView: while zoomed, the drag belongs to the page.
                .scrollDisabled(isZoomed)
                .environment(\.layoutDirection, engine.direction == .rightToLeft ? .rightToLeft : .leftToRight)
                // A hit-testable overlay on top of the pager would eat the swipe before the scroll
                // view sees it; a recognizer on the pager itself is settled against the scroll.
                .gesture(PageTapGesture(space: Self.space) { handleTap(at: $0, width: geometry.size.width) })
                // A rotation returns to the page the binding names, which a tap turn leaves behind
                // (see above), so the pager goes back to its own page.
                .onChange(of: geometry.size.width) {
                    guard let group = pager.group else { return }
                    proxy.scrollTo(group, anchor: .center)
                }
                // The slider and tap-to-turn move the engine; the pager follows. Through the proxy,
                // not by writing `scrollPosition`: an animated write leaves SwiftUI pinned to that
                // page, and the next swipe went to its page and was pulled straight back.
                .onChange(of: engine.groupIndex) { _, new in
                    guard pager.group != new else { return }
                    pager.group = new
                    if reduceMotion {
                        scrollPosition = new // no animation, so no idle to sync the binding at
                    } else {
                        withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(new, anchor: .center) }
                    }
                }
            }
        }
        // Artwork and tap regions use the same full reader viewport. Native vertical
        // toolbars can retain a horizontal safe-area inset after their chrome is hidden;
        // keeping it would shrink each page and expose its neighbor after a turn.
        .ignoresSafeArea(.container, edges: .horizontal)
        .coordinateSpace(.named(Self.space))
        .onAppear {
            pager.group = engine.groupIndex
            scrollPosition = engine.groupIndex
        }
        .onDisappear { pendingTap?.cancel() }
        // The other way: scrolling drives the engine.
        .onChange(of: scrollPosition) { _, new in
            guard let new else { return }
            pager.group = new
            if !pager.isMoving { commitPosition() }
        }
    }

    /// Tells the engine where the pager came to rest. Never mid-flight: the engine's change
    /// rebuilds this view while the scroll's own new position isn't settled, and SwiftUI then
    /// scrolls back to the old one — the page turned and turned straight back.
    private func commitPosition() {
        guard let group = pager.group else { return }
        // Landing on the trailing slot means "past the last page", not "page N+1".
        guard group < engine.groups.count else {
            engine.notifyReachedEnd()
            return
        }
        guard engine.groupIndex != group else { return }
        engine.groupIndex = group
    }

    private final class PagerPosition {
        var group: Int?
        var isMoving = false
        var hasStraightened = false
    }

    /// A group is one page, or two shown side by side. In right-to-left the environment flips
    /// the HStack too, so the lower page number lands on the right — which is correct.
    @ViewBuilder
    private func spread(_ group: [Int], active: Bool) -> some View {
        ZoomableView(resetToken: group, panAxes: panAxes, isZoomed: $isZoomed,
                     active: active, locksZoom: engine.locksZoom, retainedZoom: $engine.retainedZoom,
                     zoomToggle: zoomToggle) {
            if group.count == 1 {
                PageImageView(index: group[0], engine: engine, fit: fit)
            } else {
                GeometryReader { geometry in
#if IPHONE_DUO_LAYOUTS
                    if #available(iOS 27.1, *),
                       let fold = geometry.reservedRegions(kind: .division).first(where: {
                           $0.frame.height > $0.frame.width && $0.frame.minX > 0 && $0.frame.maxX < geometry.size.width
                       }) {
                        // Keep the scrolling pages clear of the fold without nesting an
                        // arrangement container inside the pager's scroll view.
                        let leadingWidth = max(0, fold.frame.minX - fold.margins.leading)
                        let trailingWidth = max(0, geometry.size.width - fold.frame.maxX - fold.margins.trailing)
                        HStack(spacing: geometry.size.width - leadingWidth - trailingWidth) {
                            PageImageView(index: group[0], engine: engine, fit: fit)
                                .frame(width: leadingWidth)
                            PageImageView(index: group[1], engine: engine, fit: fit)
                                .frame(width: trailingWidth)
                        }
                    } else {
                        facingPages(group)
                    }
#else
                    facingPages(group)
#endif
                }
            }
        }
    }

    private func facingPages(_ group: [Int]) -> some View {
        HStack(spacing: 12) {
            ForEach(group, id: \.self) { index in
                PageImageView(index: index, engine: engine, fit: fit)
                    .shadow(color: .black.opacity(0.3), radius: 8, x: index == group.first ? 4 : -4)
            }
        }
    }

    /// Outer quarters turn the page, the middle half toggles the chrome, or zooms on a double tap.
    /// Measured in screen space — the coordinate space is named outside the flipped environment,
    /// so x is always "distance from the left edge of the device" — and "forward" then follows the
    /// reading direction. Locked zoom keeps edge taps available; other zoomed taps show controls.
    private func handleTap(at location: CGPoint, width: CGFloat) {
        pendingTap?.cancel()
        // A tap while a swipe is still settling turns from the page it's settling on.
        commitPosition()
        let edgesTurn = tapToTurn && (!isZoomed || engine.locksZoom)
        switch taps.tap(at: location, time: ProcessInfo.processInfo.systemUptime, width: width, edgesTurn: edgesTurn) {
        case .turn(let towardsLeft):
            engine.turn(towardsLeft: towardsLeft)
        case .zoom:
            zoomToggle = ZoomToggle(count: zoomToggle.count + 1, location: location)
        case .awaitSecondTap:
            pendingTap = Task {
                try? await Task.sleep(for: .seconds(PageTaps.doubleTapInterval))
                guard !Task.isCancelled else { return }
                engine.toggleControls()
            }
        }
    }
}
