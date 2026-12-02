import CoreGraphics
import Foundation

/// Which way the pages turn. Manga is right-to-left; western comics and most webtoons are not.
enum ReadingDirection: String, Codable, CaseIterable, Sendable {
    case rightToLeft
    case leftToRight

    var label: String {
        switch self {
        case .rightToLeft: "Right to left (manga)"
        case .leftToRight: "Left to right"
        }
    }

    var shortLabel: String {
        switch self {
        case .rightToLeft: "RTL"
        case .leftToRight: "LTR"
        }
    }

    var systemImage: String {
        switch self {
        case .rightToLeft: "arrow.left"
        case .leftToRight: "arrow.right"
        }
    }
}

/// How pages are laid out.
enum ReaderMode: String, Codable, CaseIterable, Sendable {
    /// One page (or spread) at a time, swiped sideways.
    case paged
    /// Vertical scroll with no gaps — how webtoons are meant to be read.
    case continuous

    var label: String {
        switch self {
        case .paged: "Paged"
        case .continuous: "Continuous scroll"
        }
    }

    var systemImage: String {
        switch self {
        case .paged: "book.pages"
        case .continuous: "arrow.down.doc"
        }
    }
}

/// How a page is sized to the screen before the reader zooms it.
enum PageFit: String, Codable, CaseIterable, Sendable {
    case screen
    case width
    case height

    var label: String {
        switch self {
        case .screen: "Fit screen"
        case .width: "Fit width"
        case .height: "Fit height"
        }
    }
}

/// A tint over the page, for reading in the dark or on paper-white glare. Display only — the
/// pages themselves are never changed.
enum PageFilter: String, Codable, CaseIterable, Sendable {
    case none
    /// Warm, like newsprint — easier on the eyes than paper white.
    case sepia
    /// Muted tan paper with dark ink, without inverting the artwork.
    case tan
    /// Red paper with dark ink for a low-light reading preference.
    case red
    /// The whole page darker, below what the screen's own brightness goes down to.
    case dim
    /// Black and white swapped (hues kept), for reading in bed with the lights off.
    case night

    var label: String {
        switch self {
        case .none: "None"
        case .sepia: "Sepia"
        case .tan: "Tan paper"
        case .red: "Red light"
        case .dim: "Dim"
        case .night: "Night (inverted)"
        }
    }
}

/// Whether to pair pages into a two-page spread, the way a physical book falls open.
enum SpreadMode: String, Codable, CaseIterable, Sendable {
    /// Pair them when the screen is wider than it is tall. The sane default.
    case auto
    case always
    case never

    var label: String {
        switch self {
        case .auto: "Automatic (landscape only)"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

/// Which way a zoomed page moves under your finger, on one axis.
///
/// Following the finger is how everything scrolls on iPad and iPhone, but some readers want an
/// axis inverted, and the two axes pull in different directions: sideways feels like a pager,
/// downwards like scrolling a document. So each axis is its own choice.
enum PanDirection: String, Codable, CaseIterable, Sendable {
    /// Inverted: drag right and you see what was off to the right, so the page moves the
    /// opposite way to the finger.
    case movesView
    /// The page follows your finger, like scrolling anywhere on iPad and iPhone.
    case movesPage

    var title: String {
        switch self {
        case .movesView: "Moves the view"
        case .movesPage: "Moves the page"
        }
    }

    var explanation: String {
        switch self {
        case .movesView: "Inverted: the page moves the other way, so dragging right shows what's off to the right."
        case .movesPage: "The page follows your finger, like scrolling anywhere on iPad and iPhone."
        }
    }

    /// +1 follows the finger, -1 moves the viewport instead.
    var sign: CGFloat { self == .movesPage ? 1 : -1 }
}

/// The pair of choices, and the arithmetic that applies them. Pure so the signs are testable
/// without a gesture.
struct PanAxes: Equatable, Sendable {
    var horizontal: PanDirection
    var vertical: PanDirection

    /// The page follows the finger both ways. Sideways used to be `.movesView`, chosen on manga
    /// while the flipped layout mirrored the offset, so on screen it followed the finger there and
    /// went against it only in left-to-right books. With the mirror cancelled, this is the setting
    /// that keeps manga as it was and makes every other book match.
    static let standard = PanAxes(horizontal: .movesPage, vertical: .movesPage)

    /// The offset handed to `.offset(x:)`, for a book that reads `direction`.
    ///
    /// A flipped layout direction renders an x offset on the other side of the page, while a drag
    /// reports the same translation whichever way the book reads. Cancelling the mirror here
    /// is what makes each setting mean what its label says in both directions.
    func offset(from committed: CGSize, translation: CGSize, direction: ReadingDirection) -> CGSize {
        CGSize(width: committed.width + horizontal.sign * mirror(for: direction) * translation.width,
               height: committed.height + vertical.sign * translation.height)
    }

    /// What SwiftUI does to an x offset for a book reading `direction`: -1 for manga, +1 otherwise.
    /// A flipped direction mirrors the horizontal axis only, so the vertical sign stands as is.
    func mirror(for direction: ReadingDirection) -> CGFloat {
        direction == .rightToLeft ? -1 : 1
    }

    func offset(from committed: CGSize, translation: CGSize) -> CGSize {
        offset(from: committed, translation: translation, direction: .leftToRight)
    }
}

/// Built-in fonts need no downloads and remain available offline.
enum NovelFont: String, CaseIterable, Sendable {
    case publisher, book, classic, rounded, system

    var label: String {
        switch self {
        case .publisher: "Publisher"
        case .book: "Book (Georgia)"
        case .classic: "Classic (Palatino)"
        case .rounded: "Rounded"
        case .system: "System"
        }
    }

    var css: String {
        switch self {
        case .publisher: "inherit"
        case .book: "Georgia, serif"
        case .classic: "Palatino, serif"
        case .rounded: "ui-rounded, system-ui, sans-serif"
        case .system: "system-ui, sans-serif"
        }
    }
}
