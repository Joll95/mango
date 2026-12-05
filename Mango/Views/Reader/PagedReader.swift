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

    /// Where the pager is, read as it stands now. A class so every action sees the latest value,
    /// not the copy it was handed one update ago.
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
                // No `scrollPosition` binding. SwiftUI scrolls back to whatever page it names
                // whenever the pager's size changes, and keeping it right was its own trouble: an
                // animated write pinned the pager to that page, so the next swipe was pulled
                // straight back, and an unanimated one at rest made a swipe back jump to the page
                // it was written as. Left stale after a tap turn, the status bar coming back with
                // the controls (the pager is 32 pt shorter) put the page before the turns on
                // screen while the counter said otherwise. The page is read off the offset instead.
                .onScrollGeometryChange(for: Int.self) { page(at: $0) } action: { _, page in
                    // While a turn animates, the page is the one it's going to.
                    guard pager.followsFinger else { return }
                    pager.group = page
                    engine.passingGroup = page
                }
                .onScrollPhaseChange { old, phase, context in
                    pager.isMoving = phase != .idle
                    pager.followsFinger = phase == .interacting || phase == .decelerating
                    if pager.followsFinger { pager.hasStraightened = false }
                    guard phase == .idle else { return }
                    guard old == .interacting || old == .decelerating else {
                        commitPosition()
                        return
                    }
                    let group = page(at: context.geometry)
                    pager.group = group
                    // The pager's next update scrolls back to the proxy's last target: after a
                    // tap turn and a swipe back, telling the engine brought the turned-to page
                    // straight back. So the target becomes the page the swipe ended on, and the
                    // engine hears of it once that has gone through.
                    // A hard flick now and then leaves paging at rest between two pages, which
                    // the same scroll straightens. Once per touch, so a pager that can't be
                    // straightened isn't chased forever.
                    let width = context.geometry.containerSize.width
                    let pages = context.geometry.contentOffset.x / max(width, 1)
                    let between = abs(pages - pages.rounded()) * width > 1
                    if !between || !pager.hasStraightened {
                        pager.hasStraightened = between
                        withAnimation(between && !reduceMotion ? .smooth(duration: 0.2) : nil) {
                            proxy.scrollTo(group, anchor: .center)
                        }
                    }
                    Task { commitPosition() }
                }
                .onAppear {
                    pager.group = engine.groupIndex
                    proxy.scrollTo(engine.groupIndex, anchor: .center)
                }
                .accessibilityIdentifier("ComicPager")
                .scrollIndicators(.hidden)
                // The whole point of not using TabView: while zoomed, the drag belongs to the page.
                .scrollDisabled(isZoomed)
                .environment(\.layoutDirection, engine.direction == .rightToLeft ? .rightToLeft : .leftToRight)
                // A hit-testable overlay on top of the pager would eat the swipe before the scroll
                // view sees it; a recognizer on the pager itself is settled against the scroll.
                .gesture(PageTapGesture(space: Self.space) { handleTap(at: $0, width: geometry.size.width) })
                // A rotation keeps the offset, which is a different page at the new width.
                .onChange(of: geometry.size.width) {
                    guard let group = pager.group else { return }
                    proxy.scrollTo(group, anchor: .center)
                }
                // The slider and tap-to-turn move the engine; the pager follows.
                .onChange(of: engine.groupIndex) { _, new in
                    guard pager.group != new else { return }
                    pager.group = new
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { proxy.scrollTo(new, anchor: .center) }
                }
            }
        }
        // Artwork and tap regions use the same full reader viewport. Native vertical
        // toolbars can retain a horizontal safe-area inset after their chrome is hidden;
        // keeping it would shrink each page and expose its neighbor after a turn.
        .ignoresSafeArea(.container, edges: .horizontal)
        .coordinateSpace(.named(Self.space))
        .onDisappear { pendingTap?.cancel() }
    }

    /// The page in the middle of the pager. The offset runs in reading order whichever way the
    /// book reads, because the pager's layout direction is flipped, not its pages.
    private func page(at geometry: ScrollGeometry) -> Int {
        let page = Int((geometry.contentOffset.x / max(geometry.containerSize.width, 1)).rounded())
        return min(max(page, 0), engine.groups.count)
    }

    /// Tells the engine where the pager came to rest. Never mid-flight: the engine's change
    /// rebuilds this view while the scroll's own new position isn't settled, and SwiftUI then
    /// scrolls back to the old one — the page turned and turned straight back.
    private func commitPosition() {
        engine.passingGroup = nil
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
        /// A finger is swiping it, or it's coasting from one: the offset says where it is.
        var followsFinger = false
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
