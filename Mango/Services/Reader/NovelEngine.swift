import Foundation
import Observation
import SwiftUI
import UIKit
import os

/// Drives one light-novel reading session.
///
/// The comic reader counts pages; a reflowable book has none — the "page" depends on the font
/// size and the screen. Position is therefore a chapter plus how far down it you are, and the
/// overall percentage weights chapters by their byte size, because chapter 3 of 40 is not 7.5%
/// of a book when chapter 3 is the prologue.
@MainActor @Observable
final class NovelEngine {
    let comic: Comic

    private(set) var isOpening = true
    private(set) var openError: String?
    private(set) var chapterLoadError: String?
    private(set) var chapters: [EPUBSpineItem] = []
    /// The chapters by the book's own names, from its table of contents (numbered without one).
    private(set) var contents = NovelContents(titles: [])
    private(set) var bookTitle: String?
    private(set) var author: String?

    var chapterIndex = 0 { didSet { onChapterChanged() } }
    /// 0...1 down the current chapter, reported by the web view as it scrolls.
    var scrollFraction: Double = 0 {
        didSet {
            // Scrolling is the novel equivalent of turning a page: it's what proves you're reading.
            recorder?.tick(page: chapterIndex)
            scheduleSave()
        }
    }
    var showsControls = true
    private(set) var jumpOrigin: (chapter: Int, fraction: Double)?
    private(set) var jumpID = 0
    private(set) var chapterWords = 0
    var chapterMinutesRemaining: Int? {
        guard chapterWords > 0 else { return nil }
        return max(1, Int(ceil(Double(chapterWords) * max(0, 1 - scrollFraction) / 220)))
    }

    func undoJump() {
        pendingTextAnchor = nil
        guard let origin = jumpOrigin else { return }
        jumpOrigin = nil
        pendingJumpFraction = origin.fraction
        scrollFraction = origin.fraction
        chapterIndex = origin.chapter
        jumpID += 1
        keepControlsAwake()
    }
    private(set) var reachedEnd = false
    @ObservationIgnored var onReachedEnd: (@MainActor () -> Void)?

    @ObservationIgnored private(set) var document: EPUBDocument?
    @ObservationIgnored private var weights: [Double] = []
    @ObservationIgnored private let library: LibraryModel
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var recorder: SessionRecorder?
    @ObservationIgnored private var lifecycleObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var sessionClosed = false

    init(comic: Comic, library: LibraryModel, settings: AppSettings) {
        self.comic = comic
        self.library = library
        self.settings = settings
    }

    deinit {
        saveTask?.cancel()
        hideTask?.cancel()
    }

    var chapterCount: Int { chapters.count }
    var isAtStart: Bool { chapterIndex <= 0 && scrollFraction <= 0.01 }
    var isAtLastChapter: Bool { chapterIndex >= chapters.count - 1 }

    /// Weighted percentage through the whole book.
    var progressFraction: Double {
        guard !weights.isEmpty, chapters.indices.contains(chapterIndex) else { return 0 }
        let before = weights.prefix(chapterIndex).reduce(0, +)
        return min(1, max(0, before + weights[chapterIndex] * scrollFraction))
    }

    /// The book's own name for where you are ("Chapter 20"), or, for a book whose contents don't
    /// name its chapters, the place in its reading order ("Chapter 23 of 26").
    var chapterLabel: String {
        guard chapterCount > 0 else { return "" }
        return contents.isNamed ? contents.name(of: chapterIndex) : "Chapter \(chapterIndex + 1) of \(chapterCount)"
    }

    var percentLabel: String { "\(Int(progressFraction * 100))%" }

    /// "Chapter 20 · 88%".
    var positionLabel: String { chapterCount > 0 ? "\(chapterLabel) · \(percentLabel)" : "" }

    var currentChapter: EPUBSpineItem? {
        chapters.indices.contains(chapterIndex) ? chapters[chapterIndex] : nil
    }

    // MARK: Opening

    func open() async {
        let sw = Stopwatch()
        isOpening = true
        openError = nil
        chapterLoadError = nil
        do {
            let document = try await library.openNovel(comic)
            self.document = document
            chapters = document.spine
            bookTitle = document.package.title
            author = document.package.creator
            weights = await document.chapterWeights()
            contents = NovelContents(spine: document.spine, toc: await document.tableOfContents())
            library.rememberChapterTitles(contents.titles, for: comic)
            library.beginReading(comic, pageCount: chapters.count)

            // Resume: page holds the chapter, and the fraction rides along in the override.
            if let saved = library.progress(for: comic), saved.isStarted, !saved.finished,
               saved.page < chapters.count {
                chapterIndex = saved.page
                scrollFraction = saved.fractionInChapter
            }
            countChapterWords()
            isOpening = false
            Logger.reader.info("[novel] opened \(self.comic.title, privacy: .public) chapters=\(self.chapters.count) named=\(self.contents.isNamed) in \(sw.ms, format: .fixed(precision: 0))ms")
            keepControlsAwake()
            beginSession(at: chapterIndex)
        } catch {
            isOpening = false
            openError = error.localizedDescription
            Logger.reader.error("[novel] open failed for \(self.comic.title, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func close() {
        // The end callback captures NovelReaderView's State, which in turn owns this
        // engine. Break that cycle when the reading session leaves the screen.
        onReachedEnd = nil
        saveTask?.cancel()
        hideTask?.cancel()
        endSession()
        persist()
        library.publishWidgetSnapshot()
        Logger.reader.info("[novel] closed \(self.comic.title, privacy: .public) at chapter \(self.chapterIndex + 1), \(self.scrollFraction, format: .fixed(precision: 3)) through it")
    }

    // MARK: Navigation

    func chapterLoadFailed(_ message: String) {
        guard !sessionClosed, !reachedEnd, currentChapter != nil, chapterLoadError == nil else { return }
        chapterLoadError = message
        keepControlsAwake()
        Logger.reader.error("[novel] chapter \(self.chapterIndex + 1) of \(self.comic.title, privacy: .public) failed: \(message, privacy: .public)")
    }

    func retryChapter() {
        guard !sessionClosed, chapterLoadError != nil else { return }
        chapterLoadError = nil
        pendingJumpFraction = scrollFraction
        jumpID += 1
        countChapterWords()
        keepControlsAwake()
    }

    func nextChapter() {
        pendingTextAnchor = nil
        guard !isAtLastChapter else {
            notifyReachedEnd()
            return
        }
        // A bookmark jump's landing point applies to that one load only; turning the chapter
        // afterwards must start at the top, not wherever the bookmark was.
        jumpOrigin = (chapterIndex, scrollFraction)
        pendingJumpFraction = 0
        scrollFraction = 0
        chapterIndex += 1
    }

    func previousChapter(atEnd: Bool = false) {
        pendingTextAnchor = nil
        guard chapterIndex > 0 else { return }
        jumpOrigin = (chapterIndex, scrollFraction)
        pendingJumpFraction = atEnd ? 1 : 0
        scrollFraction = pendingJumpFraction
        chapterIndex -= 1
    }

    func goToChapter(_ index: Int) {
        pendingTextAnchor = nil
        guard chapters.indices.contains(index), index != chapterIndex else { return }
        jumpOrigin = (chapterIndex, scrollFraction)
        pendingJumpFraction = 0
        scrollFraction = 0
        chapterIndex = index
    }

    /// A link in the book to another of its documents — its own contents page, usually. Goes
    /// there as the chapter list does, so Undo brings the reader back.
    func openLink(toPath path: String) {
        guard let index = chapters.firstIndex(where: { $0.path == path }) else {
            Logger.reader.info("[novel] link to \(path, privacy: .public), which isn't in the reading order; staying put")
            return
        }
        Logger.reader.info("[novel] link from chapter \(self.chapterIndex + 1) to chapter \(index + 1)")
        goToChapter(index)
    }

    func notifyReachedEnd() {
        guard !reachedEnd, !isOpening, !chapters.isEmpty else { return }
        Logger.reader.info("[novel] reached the end of \(self.comic.title, privacy: .public)")
        reachedEnd = true
        onReachedEnd?()
    }

    // MARK: Bookmarks

    var bookmarks: [Bookmark] { library.bookmarks(for: comic) }

    var isHereBookmarked: Bool {
        bookmarks.contains { $0.anchor == nil && $0.page == chapterIndex && abs(($0.fraction ?? 0) - scrollFraction) < 0.02 }
    }

    func toggleBookmark() {
        if let here = bookmarks.first(where: { $0.anchor == nil && $0.page == chapterIndex && abs(($0.fraction ?? 0) - scrollFraction) < 0.02 }) {
            library.removeBookmark(here, from: comic)
        } else {
            library.addBookmark(page: chapterIndex, fraction: scrollFraction, to: comic)
        }
        keepControlsAwake()
    }

    func go(to bookmark: Bookmark) {
        guard chapters.indices.contains(bookmark.page) else { return }
        chapterLoadError = nil
        jumpOrigin = (chapterIndex, scrollFraction)
        jumpID += 1
        pendingTextAnchor = bookmark.anchor
        pendingJumpFraction = bookmark.fraction ?? 0
        // Save the landing point immediately; backgrounding can precede the web view's load.
        scrollFraction = pendingJumpFraction
        if chapterIndex != bookmark.page {
            chapterIndex = bookmark.page
        }
    }

    func removeBookmark(_ bookmark: Bookmark) {
        library.removeBookmark(bookmark, from: comic)
    }

    /// Where to land in a chapter being jumped to from a bookmark, handed to the web view once.
    var pendingJumpFraction: Double = 0
    var pendingTextAnchor: NovelTextAnchor?
    var findRequest = 0

    // MARK: Chrome

    func keepControlsAwake(for seconds: Double = 4.5) {
        // In an animation, as hiding is, or the iPad's status bar comes half a second late.
        if !showsControls { withAnimation(.smooth(duration: 0.25)) { showsControls = true } }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.25)) { self?.showsControls = false }
        }
    }

    func toggleControls() {
        hideTask?.cancel()
        if showsControls {
            withAnimation(.smooth(duration: 0.25)) { showsControls = false }
        } else {
            keepControlsAwake()
        }
    }

    // MARK: Session timing

    /// Starts timing a session. Leaving the app commits what's accrued rather than just pausing:
    /// on iOS people rarely tap Close — they swipe home, and the system may kill the app before
    /// they're back, which would otherwise lose the whole session.
    private func beginSession(at page: Int) {
        recorder = SessionRecorder(startingAt: page)
        guard lifecycleObservers.isEmpty else { return }
        lifecycleObservers = [
            NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Save the place now rather than a second from now: the app may be
                    // suspended, and later killed, before the debounced save runs.
                    self?.flushProgress()
                    self?.commitSession()
                }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restartSession() }
            },
        ]
    }

    /// Records whatever this sitting amounts to and stops timing.
    private func commitSession() {
        guard var recorder else { return }
        self.recorder = nil
        if let session = recorder.finish(comic: comic, seriesKey: SeriesGrouper.key(for: comic)) {
            library.recordSession(session)
        }
    }

    /// Back in the app with the book still open: a new sitting starts now.
    private func restartSession() {
        guard recorder == nil, !sessionClosed else { return }
        recorder = SessionRecorder(startingAt: chapterIndex)
    }

    private func endSession() {
        sessionClosed = true
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        lifecycleObservers = []
        commitSession()
    }

    // MARK: Internals

    private func countChapterWords() {
        chapterWords = 0
        guard let document else { return }
        let index = chapterIndex
        Task { [weak self] in
            guard let data = await document.chapterHTML(at: index),
                  let html = String(data: data, encoding: .utf8) else { return }
            let prose = html.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            guard let self, self.chapterIndex == index else { return }
            self.chapterWords = prose.split(whereSeparator: \.isWhitespace).count
        }
    }

    private func onChapterChanged() {
        chapterLoadError = nil
        countChapterWords()
        if showsControls { keepControlsAwake() }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    private func flushProgress() {
        saveTask?.cancel()
        persist()
    }

    private func persist() {
        guard !chapters.isEmpty else { return }
        Logger.reader.debug("[novel] save chapter \(self.chapterIndex + 1) at \(self.scrollFraction, format: .fixed(precision: 3))")
        library.recordNovelProgress(chapter: chapterIndex, chapterCount: chapters.count,
                                    fraction: scrollFraction, for: comic, fractionInBook: progressFraction)
    }
}
