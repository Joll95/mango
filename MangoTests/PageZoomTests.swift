import XCTest
@testable import Mango

/// Zooming happens around the fingers: whatever art was under them stays under them, in books that
/// read either way.
final class PageZoomTests: XCTestCase {
    private let size = CGSize(width: 400, height: 800)

    /// Where on screen a piece of art lands, measured from the page's top-left. `art` is its place
    /// on the unzoomed page, from the middle; `offset` is what `.offset` gets, which a right-to-left
    /// layout mirrors sideways.
    private func screen(_ art: CGPoint, scale: CGFloat, offset: CGSize, direction: ReadingDirection) -> CGPoint {
        let mirror: CGFloat = direction == .rightToLeft ? -1 : 1
        return CGPoint(x: size.width / 2 + art.x * scale + mirror * offset.width,
                       y: size.height / 2 + art.y * scale + offset.height)
    }

    private func assertStays(_ finger: CGPoint, from scale: CGFloat, offset: CGSize, to newScale: CGFloat,
                             direction: ReadingDirection, file: StaticString = #filePath, line: UInt = #line) {
        let mirror: CGFloat = direction == .rightToLeft ? -1 : 1
        let art = CGPoint(x: (finger.x - size.width / 2 - mirror * offset.width) / scale,
                          y: (finger.y - size.height / 2 - offset.height) / scale)
        XCTAssertEqual(screen(art, scale: scale, offset: offset, direction: direction).x, finger.x, accuracy: 0.001,
                       file: file, line: line)
        let newOffset = PageZoom.offset(keeping: finger, in: size, scale: scale, offset: offset,
                                        to: newScale, direction: direction)
        let after = screen(art, scale: newScale, offset: newOffset, direction: direction)
        XCTAssertEqual(after.x, finger.x, accuracy: 0.001, "the art under the finger drifted sideways", file: file, line: line)
        XCTAssertEqual(after.y, finger.y, accuracy: 0.001, "the art under the finger drifted up or down", file: file, line: line)
    }

    func testZoomingInAroundACornerKeepsThatCornerUnderTheFinger() {
        for direction in ReadingDirection.allCases {
            assertStays(CGPoint(x: 60, y: 100), from: 1, offset: .zero, to: 2.5, direction: direction)
            assertStays(CGPoint(x: 350, y: 700), from: 1, offset: .zero, to: 2.5, direction: direction)
        }
    }

    func testPinchingFurtherOnAPannedPageKeepsTheArtUnderTheFingers() {
        for direction in ReadingDirection.allCases {
            assertStays(CGPoint(x: 120, y: 500), from: 2, offset: CGSize(width: 90, height: -150), to: 4, direction: direction)
            assertStays(CGPoint(x: 300, y: 200), from: 3, offset: CGSize(width: -200, height: 300), to: 1.5, direction: direction)
        }
    }

    /// The middle of the page is the one place the old zoom already got right.
    func testZoomingAroundTheMiddleLeavesThePageCentred() {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        for direction in ReadingDirection.allCases {
            XCTAssertEqual(PageZoom.offset(keeping: middle, in: size, scale: 1, offset: .zero, to: 2.5, direction: direction),
                           .zero)
        }
    }

    /// Zooming around the left of the page moves it right on screen in either book; a manga gets
    /// there through the mirrored offset.
    func testTheOffsetIsMirroredForManga() {
        let finger = CGPoint(x: 50, y: 400)
        let western = PageZoom.offset(keeping: finger, in: size, scale: 1, offset: .zero, to: 2, direction: .leftToRight)
        let manga = PageZoom.offset(keeping: finger, in: size, scale: 1, offset: .zero, to: 2, direction: .rightToLeft)
        XCTAssertEqual(western, CGSize(width: 150, height: 0))
        XCTAssertEqual(manga, CGSize(width: -150, height: 0))
    }

    /// Fingers that move together while pinching take the page with them: the art that was under
    /// them is under them where they end up.
    func testAPinchThatMovesCarriesTheArtWithTheFingers() {
        let start = CGPoint(x: 120, y: 300)
        let end = CGPoint(x: 260, y: 520)
        for direction in ReadingDirection.allCases {
            let mirror: CGFloat = direction == .rightToLeft ? -1 : 1
            let offset = CGSize(width: 40, height: -60)
            let art = CGPoint(x: (start.x - size.width / 2 - mirror * offset.width) / 2,
                              y: (start.y - size.height / 2 - offset.height) / 2)
            let moved = PageZoom.offset(keeping: start, movedTo: end, in: size, scale: 2, offset: offset,
                                        to: 3, direction: direction)
            let after = screen(art, scale: 3, offset: moved, direction: direction)
            XCTAssertEqual(after.x, end.x, accuracy: 0.001)
            XCTAssertEqual(after.y, end.y, accuracy: 0.001)
        }
    }
}
