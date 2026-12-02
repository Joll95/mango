import CoreGraphics
import Foundation
import XCTest
@testable import Mango

/// Tapping a cell in the page grid reacts slowly while swiping it does not. Every cell is a whole
/// page read, and `SMB2Manager` serialises its own I/O on one queue, so a flick leaves the page
/// you tapped waiting behind every cell it scrolled past. Swiping feels fine because those pages
/// were already read — it's the tap that the connection should be free for.
final class PageGridTests: XCTestCase {
    // MARK: Helpers

    /// A grid's worth of pages, stored uncompressed so a page read is exactly the PNG's bytes —
    /// that is how `HoldingReader` tells a grid read from any other read.
    private func openGrid(pages: Int, pageBytes: [Int: Data] = [:]) async throws -> (any ComicArchive, HoldingReader, Int) {
        let gridPage = ZipTestBuilder.pngPixel(width: 100, height: 150)
        let gridBytes = gridPage.count
        // Counting a read by its size only works if nothing else the zip asks for is that size.
        XCTAssertNotEqual(gridBytes, 4096) // ZipReader.shortTailProbe
        XCTAssertNotEqual(gridBytes, ZipComicArchive.sizeProbeBytes)

        let inputs = (0..<pages).map { index in
            ZipTestBuilder.Input(name: String(format: "%03d.png", index + 1),
                                 data: pageBytes[index] ?? gridPage, deflate: false)
        }
        let holding = HoldingReader(inner: DataReader(ZipTestBuilder.make(inputs)), gridBytes: gridBytes)
        let archive = try await ZipComicArchive.open(reader: holding, displayName: "Grid")
        return (archive, holding, gridBytes)
    }

    /// Gives the requests time to get as far as they are going to.
    private func settle(until check: () async -> Bool) async throws -> Bool {
        for _ in 0..<100 {
            if await check() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    // MARK: A flick

    /// The flick: the grid asked for every cell it passed, and SwiftUI cancelled the tasks for the
    /// ones it did not land on. Those must not put reads on the connection.
    func testFlickingTheGridDoesNotReadCellsThatScrolledAway() async throws {
        let (archive, holding, _) = try await openGrid(pages: 40)
        let loader = PageLoader(archive: archive, capacity: 6)
        let gate = Gate()
        await holding.holdGridReads()

        let onScreen = Set(20..<24)
        var requests: [Task<CGImage?, Never>] = []
        for index in 0..<40 {
            requests.append(Task {
                await gate.wait()
                return await loader.thumbnail(at: index)
            })
        }
        for (index, request) in requests.enumerated() where !onScreen.contains(index) {
            request.cancel()
        }
        await gate.open()

        // Before anything is let through, only the cells still on screen can have reached the
        // connection — and only as many of them as the grid is allowed to read at once.
        let reached = try await settle(until: { await holding.gridReadsStarted >= min(onScreen.count, PageLoader.maxConcurrentThumbnailReads) })
        XCTAssertTrue(reached, "the cells still on screen should have reached the connection")
        let held = await holding.gridReadsStarted
        XCTAssertLessThanOrEqual(held, PageLoader.maxConcurrentThumbnailReads,
                                 "cells that scrolled away must not queue reads ahead of the ones on screen")

        await holding.letThrough()
        for (index, request) in requests.enumerated() {
            let image = await request.value
            if onScreen.contains(index) {
                XCTAssertNotNil(image, "page \(index + 1) was on screen, so it should have been read")
            } else {
                XCTAssertNil(image, "page \(index + 1) was cancelled before it was read")
            }
        }
        let reads = await holding.gridReadsStarted
        XCTAssertEqual(reads, onScreen.count, "one read per cell still on screen, none for the rest")
    }

    /// Even with every cell on screen, a flick must not put forty reads on one serialized
    /// connection — that is what a tap then has to wait behind.
    func testTheGridReadsOnlyAFewCellsAtATime() async throws {
        let (archive, holding, _) = try await openGrid(pages: 40)
        let loader = PageLoader(archive: archive, capacity: 6)
        await holding.holdGridReads()
        let requests = (0..<40).map { index in Task<CGImage?, Never> { await loader.thumbnail(at: index) } }

        let reached = try await settle(until: { await holding.gridReadsStarted >= PageLoader.maxConcurrentThumbnailReads })
        XCTAssertTrue(reached, "the grid should have started reading")
        let held = await holding.gridReadsStarted
        XCTAssertLessThanOrEqual(held, PageLoader.maxConcurrentThumbnailReads,
                                 "the grid may read a few cells at a time, not all of them")

        await holding.letThrough()
        for request in requests {
            let image = await request.value
            XCTAssertNotNil(image)
        }
        let reads = await holding.gridReadsStarted
        XCTAssertEqual(reads, 40, "every cell still gets its page, just not all at once")
    }

    // MARK: The page that was tapped

    /// A tap is the one read that must not queue: the page the reader shows is not gated by the
    /// grid, even while the grid has reads held open.
    func testATappedPageDoesNotQueueBehindTheGrid() async throws {
        let otherPage = ZipTestBuilder.pngPixel(width: 60, height: 90)
        let (archive, holding, gridBytes) = try await openGrid(pages: 40, pageBytes: [30: otherPage])
        XCTAssertNotEqual(otherPage.count, gridBytes, "the tapped page must not count as a grid read")
        let loader = PageLoader(archive: archive, capacity: 6)
        await holding.holdGridReads()

        let requests = (0..<40).map { index in Task<CGImage?, Never> { await loader.thumbnail(at: index) } }
        let reached = try await settle(until: { await holding.gridReadsStarted >= 1 })
        XCTAssertTrue(reached, "the grid should have started reading")

        let shown = await withTaskGroup(of: CGImage?.self) { group in
            group.addTask { try? await loader.page(at: 30, sizing: .fitScreen(maxPixel: 1200)) }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(400))
                return nil
            }
            return await group.next() ?? nil
        }
        XCTAssertNotNil(shown, "the page you tapped must not wait behind the grid")

        await holding.letThrough()
        for request in requests { _ = await request.value }
    }

    /// Two cells asking for the same page — the grid's own prefetch and a tap — read it once.
    func testTheSamePageIsNotReadTwiceForTwoCellsAskingAtOnce() async throws {
        let (archive, holding, _) = try await openGrid(pages: 12)
        let loader = PageLoader(archive: archive, capacity: 6)
        await holding.holdGridReads()

        let first = Task<CGImage?, Never> { await loader.thumbnail(at: 3) }
        let second = Task<CGImage?, Never> { await loader.thumbnail(at: 3) }

        let reached = try await settle(until: { await holding.gridReadsStarted >= 1 })
        XCTAssertTrue(reached, "the first cell should have reached the connection")
        // The second request's chance to reach it as well, while the first is still held open.
        try await Task.sleep(for: .milliseconds(100))
        let reads = await holding.gridReadsStarted
        XCTAssertEqual(reads, 1, "the second cell joins the read already underway")

        await holding.letThrough()
        let firstImage = await first.value
        let secondImage = await second.value
        XCTAssertNotNil(firstImage)
        XCTAssertNotNil(secondImage)
    }

    /// Scrolled away while queued, then back before its turn came: the cell that came back joins
    /// the cancelled request, and must still get its picture.
    func testACellThatScrollsBackWhileItsCancelledRequestIsQueuedStillGetsItsPage() async throws {
        let (archive, holding, _) = try await openGrid(pages: 12)
        let loader = PageLoader(archive: archive, capacity: 6)
        await holding.holdGridReads()

        let busy = (0..<PageLoader.maxConcurrentThumbnailReads).map { index in
            Task<CGImage?, Never> { await loader.thumbnail(at: index) }
        }
        let reached = try await settle(until: { await holding.gridReadsStarted >= PageLoader.maxConcurrentThumbnailReads })
        XCTAssertTrue(reached)
        let away = Task<CGImage?, Never> { await loader.thumbnail(at: 8) }
        try await Task.sleep(for: .milliseconds(50))
        away.cancel()
        let back = Task<CGImage?, Never> { await loader.thumbnail(at: 8) }
        try await Task.sleep(for: .milliseconds(50))

        await holding.letThrough()
        for request in busy { _ = await request.value }
        let image = await back.value
        XCTAssertNotNil(image, "the cell is on screen again, so it should have its page")
    }

    func testACachedThumbnailIsServedWithoutReadingThePageAgain() async throws {
        let (archive, holding, _) = try await openGrid(pages: 8)
        let loader = PageLoader(archive: archive, capacity: 6)

        let first = await loader.thumbnail(at: 4)
        XCTAssertNotNil(first)
        let reads = await holding.gridReadsStarted
        let again = await loader.thumbnail(at: 4)
        XCTAssertNotNil(again)
        let after = await holding.gridReadsStarted
        XCTAssertEqual(after, reads, "the grid shouldn't read a page it already has")
    }
}

/// A connection that can hold a grid read open, so a test can see which requests actually reach
/// it. Reads of exactly `gridBytes` are grid reads; everything else passes straight through.
actor HoldingReader: RandomAccessReader {
    private let inner: any RandomAccessReader
    private let gridBytes: Int
    private var holding = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var gridReadsStarted = 0

    init(inner: any RandomAccessReader, gridBytes: Int) {
        self.inner = inner
        self.gridBytes = gridBytes
    }

    func holdGridReads() { holding = true }

    func length() async throws -> Int64 { try await inner.length() }

    func read(offset: Int64, count: Int) async throws -> Data {
        guard count == gridBytes else { return try await inner.read(offset: offset, count: count) }
        gridReadsStarted += 1
        if holding {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waiters.append(continuation)
            }
        }
        return try await inner.read(offset: offset, count: count)
    }

    /// Releases what's held and lets the reads after it through normally.
    func letThrough() {
        holding = false
        for continuation in waiters { continuation.resume() }
        waiters.removeAll()
    }
}

/// Parks requests until the test is ready, so cancellation is in place before any of them reaches
/// the loader.
actor Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    func open() {
        for continuation in waiters { continuation.resume() }
        waiters.removeAll()
    }
}
