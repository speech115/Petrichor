#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import GRDB
import os
import Testing
@testable import Petrichor

private enum TrackArtworkCacheTestError: Error {
    case imageEncodingFailed
    case missingRowID
}

@Suite("macOS TrackArtworkCache Coalescing & Cancellation")
struct TrackArtworkCachePerfTests {
    private static func makeJPEG(width: Int, height: Int, seed: Int) throws -> Data {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { throw TrackArtworkCacheTestError.imageEncodingFailed }

        let red = CGFloat((seed * 53) % 255) / 255.0
        let green = CGFloat((seed * 97) % 255) / 255.0
        let blue = CGFloat((seed * 193) % 255) / 255.0
        ctx.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(), let data = ImageUtils.encodeJPEG(image, quality: 0.85) else {
            throw TrackArtworkCacheTestError.imageEncodingFailed
        }
        return data
    }

    private static func seedTracks(albumCount: Int, tracksPerAlbum: Int) throws -> (URL, DatabaseManager, [Track]) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("petrichor-art-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let dbManager = try DatabaseManager(pool: makeTestDatabasePool(in: root))
        let thumbJPEG = try makeJPEG(width: 420, height: 420, seed: 7)
        let fullJPEG = try makeJPEG(width: 960, height: 960, seed: 101)
        let tracks: [Track] = try dbManager.dbQueue.write { db in
            try Folder(url: LibraryPathStore.libraryRoot).insert(db)
            guard let folderId = try Int64.fetchOne(db, sql: "SELECT id FROM folders ORDER BY id LIMIT 1") else {
                throw TrackArtworkCacheTestError.missingRowID
            }
            for albumIdx in 0..<albumCount {
                let album = Album(title: "Album \(albumIdx)")
                album.artworkThumbnail = thumbJPEG
                album.artworkData = fullJPEG
                try album.insert(db)
                guard let albumId = album.id else { throw TrackArtworkCacheTestError.missingRowID }
                for pos in 0..<tracksPerAlbum {
                    let idx = albumIdx * tracksPerAlbum + pos
                    var track = FullTrack(url: LibraryPathStore.libraryRoot.appendingPathComponent("Music/\(albumIdx)/\(idx).mp3"))
                    track.folderId = folderId
                    track.title = "Song \(idx)"
                    track.albumId = albumId
                    try track.insert(db)
                }
            }
            return try Track.lightweightRequest().fetchAll(db)
        }
        return (root, dbManager, tracks)
    }

    private static func makeTrack(albumId: Int64) -> Track {
        var track = Track(url: LibraryPathStore.libraryRoot.appendingPathComponent("Music/a\(albumId).mp3"))
        track.trackId = albumId * 10
        track.albumId = albumId
        return track
    }

    private static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<5_000 where !condition() {
            await Task.yield()
        }
    }

    private static func waitSemaphore(_ semaphore: DispatchSemaphore) async {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                semaphore.wait()
                cont.resume()
            }
        }
    }

    @Test func albumKeyedCacheReadsOncePerAlbum() async throws {
        let (root, dbManager, tracks) = try Self.seedTracks(albumCount: 10, tracksPerAlbum: 15)
        defer { try? FileManager.default.removeItem(at: root) }

        let cache = TrackArtworkCache()
        let dbReads = OSAllocatedUnfairLock(initialState: 0)
        let bytesRead = OSAllocatedUnfairLock(initialState: 0)
        var syncHits = 0

        for track in tracks {
            if cache.getCachedImage(for: track) != nil {
                syncHits += 1
                continue
            }
            let image = await cache.loadImage(for: track) {
                let data = TrackArtworkCache.loadListArtworkData(for: track, database: dbManager)
                dbReads.withLock { $0 += 1 }
                bytesRead.withLock { $0 += data?.count ?? 0 }
                return data
            }
            #expect(image != nil)
        }
        #expect(dbReads.withLock { $0 } == 10)
        #expect(syncHits == 140)
        #expect(bytesRead.withLock { $0 } < 500_000)
    }

    @Test func concurrentBurstCoalescesToSingleRead() async throws {
        let (root, dbManager, tracks) = try Self.seedTracks(albumCount: 2, tracksPerAlbum: 15)
        defer { try? FileManager.default.removeItem(at: root) }

        let cache = TrackArtworkCache()
        let burstReads = OSAllocatedUnfairLock(initialState: 0)
        let loadedCount = await withTaskGroup(of: Bool.self) { group in
            for track in tracks.prefix(15) {
                group.addTask {
                    let img = await cache.loadImage(for: track) {
                        burstReads.withLock { $0 += 1 }
                        return TrackArtworkCache.loadListArtworkData(for: track, database: dbManager)
                    }
                    return img != nil
                }
            }
            var count = 0
            for await ok in group where ok { count += 1 }
            return count
        }
        #expect(loadedCount == 15)
        #expect(burstReads.withLock { $0 } == 1)
    }

    @Test func cancelledQueuedLoadsSkipLoader() async throws {
        let jpeg = try Self.makeJPEG(width: 120, height: 120, seed: 3)
        let cache = TrackArtworkCache(maxConcurrentLoads: 1)
        let blockerStarted = DispatchSemaphore(value: 0)
        let releaseBlocker = DispatchSemaphore(value: 0)

        let blocker = Task {
            await cache.loadImage(for: Self.makeTrack(albumId: 1)) {
                blockerStarted.signal()
                releaseBlocker.wait()
                return jpeg
            }
        }
        await Self.waitSemaphore(blockerStarted)

        let cancelledLoaderCalls = OSAllocatedUnfairLock(initialState: 0)
        let queuedTracks = (2...21).map { Self.makeTrack(albumId: Int64($0)) }
        let queuedTasks = queuedTracks.map { track in
            Task {
                await cache.loadImage(for: track) {
                    cancelledLoaderCalls.withLock { $0 += 1 }
                    return jpeg
                }
            }
        }
        await Self.waitUntil { queuedTracks.allSatisfy { cache.inFlightWaiterCount(for: $0) == 1 } }
        queuedTasks.forEach { $0.cancel() }
        await Self.waitUntil { queuedTracks.allSatisfy { cache.inFlightWaiterCount(for: $0) == 0 } }

        releaseBlocker.signal()
        #expect(await blocker.value != nil)
        for task in queuedTasks { #expect(await task.value == nil) }
        #expect(cancelledLoaderCalls.withLock { $0 } == 0)
    }

    @Test func partialCancelKeepsSharedInFlightLoadAlive() async throws {
        let jpeg = try Self.makeJPEG(width: 120, height: 120, seed: 9)
        let cache = TrackArtworkCache(maxConcurrentLoads: 1)
        let sharedTrack = Self.makeTrack(albumId: 42)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let loaderCalls = OSAllocatedUnfairLock(initialState: 0)

        let first = Task {
            await cache.loadImage(for: sharedTrack) {
                loaderCalls.withLock { $0 += 1 }
                started.signal()
                release.wait()
                return jpeg
            }
        }
        await Self.waitSemaphore(started)

        let second = Task {
            await cache.loadImage(for: sharedTrack) {
                loaderCalls.withLock { $0 += 1 }
                return jpeg
            }
        }
        await Self.waitUntil { cache.inFlightWaiterCount(for: sharedTrack) == 2 }
        first.cancel()
        await Self.waitUntil { cache.inFlightWaiterCount(for: sharedTrack) == 1 }

        release.signal()
        #expect(await second.value != nil)
        _ = await first.value
        #expect(loaderCalls.withLock { $0 } == 1)
    }
}
#endif
