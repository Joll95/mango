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
    @State private var isZoomed = false
    @State private var taps = PageTaps()
    /// A middle tap waiting to see whether it's half of a double tap.
    @State private var pendingTap: Task<Void, Never>?
    /// Bumped by each double tap; the page on screen answers it.
    @State private var zoomToggles = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let space = "mango.pager"

    var body: some View {
        GeometryReader { geometry in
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
            .accessibilityIdentifier("ComicPager")
            .scrollIndicators(.hidden)
            // The whole point of not using TabView: while zoomed, the drag belongs to the page.
            .scrollDisabled(isZoomed)
            .environment(\.layoutDirection, engine.direction == .rightToLeft ? .rightToLeft : .leftToRight)
            // A hit-testable overlay on top of the pager would eat the swipe before the scroll
            // view sees it; a recognizer on the pager itself is settled against the scroll.
            .gesture(PageTapGesture(space: Self.space) { handleTap(at: $0, width: geometry.size.width) })
        }
        // Artwork and tap regions use the same full reader viewport. Native vertical
        // toolbars can retain a horizontal safe-area inset after their chrome is hidden;
        // keeping it would shrink each page and expose its neighbor after a turn.
        .ignoresSafeArea(.container, edges: .horizontal)
        .coordinateSpace(.named(Self.space))
        .onAppear { scrollPosition = engine.groupIndex }
        .onDisappear { pendingTap?.cancel() }
        // Two-way: the slider and tap-to-turn drive the scroll view, and scrolling drives the
        // engine. Both sides check before writing so they can't ping-pong.
        .onChange(of: engine.groupIndex) { _, new in
            if scrollPosition != new {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { scrollPosition = new }
            }
        }
        .onChange(of: scrollPosition) { _, new in
            guard let new else { return }
            // Landing on the trailing slot means "past the last page", not "page N+1".
            guard new < engine.groups.count else {
                engine.notifyReachedEnd()
                return
            }
            guard engine.groupIndex != new else { return }
            engine.groupIndex = new
        }
    }

    /// A group is one page, or two shown side by side. In right-to-left the environment flips
    /// the HStack too, so the lower page number lands on the right — which is correct.
    @ViewBuilder
    private func spread(_ group: [Int], active: Bool) -> some View {
        ZoomableView(resetToken: group, panAxes: panAxes, isZoomed: $isZoomed,
                     active: active, locksZoom: engine.locksZoom, retainedZoom: $engine.retainedZoom,
                     zoomToggles: zoomToggles) {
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
        let edgesTurn = tapToTurn && (!isZoomed || engine.locksZoom)
        switch taps.tap(at: location, time: ProcessInfo.processInfo.systemUptime, width: width, edgesTurn: edgesTurn) {
        case .turn(let towardsLeft):
            engine.turn(towardsLeft: towardsLeft)
        case .zoom:
            zoomToggles += 1
        case .awaitSecondTap:
            pendingTap = Task {
                try? await Task.sleep(for: .seconds(PageTaps.doubleTapInterval))
                guard !Task.isCancelled else { return }
                engine.toggleControls()
            }
        }
    }
}
