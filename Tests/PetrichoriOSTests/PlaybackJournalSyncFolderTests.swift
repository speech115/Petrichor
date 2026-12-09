import Foundation
import Testing
@testable import Petrichor

@MainActor
struct PlaybackJournalSyncFolderTests {
    @Test
    func sharedSyncFolderRoutesOutboxAndInboxToPeerFilenames() async throws {
        let suiteName = "petrichor.test.sync.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sharedDir = root.appendingPathComponent("iCloudPetrichor", isDirectory: true)
        let localSeed = root.appendingPathComponent("local-playback-journal.jsonl")
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let seedEvent = PlaybackJournalEvent.played(path: "seed.mp3", at: Date(timeIntervalSince1970: 1_000))
        try Data((try PlaybackJournalCodec.encodeLine(seedEvent) + "\n").utf8).write(to: localSeed)

        #expect(PlaybackJournalFiles.sharedFolderDisplayName(defaults: defaults) == nil)
        let fallback = PlaybackJournalFiles.withResolvedLocation(defaults: defaults) { $0 }
        #expect(!fallback.isSharedFolder)

        try PlaybackJournalFiles.saveSharedFolder(sharedDir, defaults: defaults, seedFrom: localSeed)
        #expect(PlaybackJournalFiles.sharedFolderDisplayName(defaults: defaults) == "iCloudPetrichor")

        let resolved = PlaybackJournalFiles.withResolvedLocation(defaults: defaults) { $0 }
        #expect(resolved.isSharedFolder)
        #expect(resolved.outbox.lastPathComponent == PlaybackJournalFiles.sharedOutboxFilename)
        #expect(resolved.inbox.lastPathComponent == PlaybackJournalFiles.sharedInboxFilename)
        #expect(resolved.outbox.lastPathComponent != resolved.inbox.lastPathComponent)

        let journal = JSONLPlaybackJournal(defaults: defaults)
        let liveEvent = PlaybackJournalEvent.favorite(
            path: "live.mp3",
            value: true,
            at: Date(timeIntervalSince1970: 2_000)
        )
        journal.favoriteChanged(relativePath: "live.mp3", value: true, at: Date(timeIntervalSince1970: 2_000))
        await journal.flush()

        let written = try String(contentsOf: resolved.outbox, encoding: .utf8)
        #expect(try PlaybackJournalCodec.decodeLines(written) == [seedEvent, liveEvent])

        PlaybackJournalFiles.clearSharedFolder(defaults: defaults)
        #expect(PlaybackJournalFiles.sharedFolderDisplayName(defaults: defaults) == nil)
    }
}
