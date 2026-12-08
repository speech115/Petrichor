import Foundation
import Testing
@testable import Petrichor

@MainActor
@Test func nfcM3UEntryMatchesNFDStoredTrack() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("petrichor-m3u-nfd-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let likedDir = root.appendingPathComponent("Spotify/Liked Songs", isDirectory: true)
    let playlistsDir = root.appendingPathComponent("Petrichor-Sync", isDirectory: true)
    try FileManager.default.createDirectory(at: likedDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: playlistsDir, withIntermediateDirectories: true)

    let mp3 = try makeSilentMP3(artist: "SALUKI", title: "Лёд")
    defer { try? FileManager.default.removeItem(at: mp3) }

    let nfdFilename = "2026-11-26 - SALUKI - \u{041B}\u{0435}\u{0308}\u{0434}.mp3"
    let nfcEntry = "../Spotify/Liked Songs/2026-11-26 - SALUKI - \u{041B}\u{0451}\u{0434}.mp3"
    try FileManager.default.moveItem(at: mp3, to: likedDir.appendingPathComponent(nfdFilename))

    MetadataEngine.readerOverride = TestMetadataReader.shared
    let databaseManager = try DatabaseManager(pool: makeTestDatabasePool(in: root))
    _ = try await databaseManager.addFoldersAsync([root], bookmarkDataMap: [:])

    let resolved = await M3UTrackResolver.resolveTracks(
        for: [nfcEntry],
        sourceDirectory: playlistsDir,
        using: databaseManager.m3uQuery()
    )
    #expect(resolved.count == 1)
    #expect(resolved[0]?.url.lastPathComponent == nfdFilename)
}

#if os(macOS)
private struct MacSyncFixture {
    let root: URL
    let likedDir: URL
    let syncDir: URL
    let libraryManager: LibraryManager
    let playlistManager: PlaylistManager
    let existingPlaylist: Playlist
}

@MainActor
private func makeMacSyncFixture() async throws -> MacSyncFixture {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("petrichor-mac-sync-\(UUID().uuidString)", isDirectory: true)
    let likedDir = root.appendingPathComponent("Spotify/Liked Songs", isDirectory: true)
    let syncDir = root.appendingPathComponent(LibraryManager.macSyncPlaylistsDirectoryName, isDirectory: true)
    try FileManager.default.createDirectory(at: likedDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: syncDir, withIntermediateDirectories: true)

    let firstMP3 = try makeSilentMP3(artist: "Drake", title: "Janice STFU")
    let secondMP3 = try makeSilentMP3(artist: "Don Toliver", title: "VOGUE")
    try FileManager.default.moveItem(at: firstMP3, to: likedDir.appendingPathComponent("2026-12-06 - Drake - Janice STFU.mp3"))
    try FileManager.default.moveItem(at: secondMP3, to: likedDir.appendingPathComponent("2026-12-07 - Don Toliver - VOGUE.mp3"))

    MetadataEngine.readerOverride = TestMetadataReader.shared
    let databaseManager = try DatabaseManager(pool: makeTestDatabasePool(in: root))
    _ = try await databaseManager.addFoldersAsync([root], bookmarkDataMap: [:])

    let libraryManager = LibraryManager(databaseManager: databaseManager, deferLaunchWork: true)
    let playlistManager = PlaylistManager()
    playlistManager.setLibraryManager(libraryManager)

    let janiceURL = likedDir.appendingPathComponent("2026-12-06 - Drake - Janice STFU.mp3")
    let existingTrack = try #require(await databaseManager.findTrackByPath(janiceURL.path))
    let existingPlaylist = playlistManager.createPlaylist(name: "Spotify - Liked Songs", tracks: [existingTrack])

    return MacSyncFixture(
        root: root,
        likedDir: likedDir,
        syncDir: syncDir,
        libraryManager: libraryManager,
        playlistManager: playlistManager,
        existingPlaylist: existingPlaylist
    )
}

@MainActor
@Test func macSyncReplacesExistingPlaylistInPlaceAndSkipsUnchangedMtime() async throws {
    let fixture = try await makeMacSyncFixture()
    let mtimesKey = "testMacM3uImportMtimes-\(UUID().uuidString)"
    defer {
        UserDefaults.standard.removeObject(forKey: mtimesKey)
        try? FileManager.default.removeItem(at: fixture.root)
    }

    let m3uURL = fixture.syncDir.appendingPathComponent("Spotify - Liked Songs.m3u8")
    let vogueName = "2026-12-07 - Don Toliver - VOGUE.mp3"
    let janiceName = "2026-12-06 - Drake - Janice STFU.mp3"
    try "#EXTM3U\n../Spotify/Liked Songs/\(vogueName)\n../Spotify/Liked Songs/\(janiceName)\n"
        .write(to: m3uURL, atomically: true, encoding: .utf8)

    await fixture.libraryManager.importMacSyncPlaylistsIfNeeded(playlistManager: fixture.playlistManager, mtimesKey: mtimesKey)
    let afterFirst = fixture.playlistManager.playlists.filter { $0.name == "Spotify - Liked Songs" }
    #expect(afterFirst.count == 1 && afterFirst[0].id == fixture.existingPlaylist.id)
    #expect(afterFirst[0].tracks.map(\.url.lastPathComponent) == [vogueName, janiceName])

    await fixture.libraryManager.importMacSyncPlaylistsIfNeeded(playlistManager: fixture.playlistManager, mtimesKey: mtimesKey)
    #expect(fixture.playlistManager.playlists.first { $0.name == "Spotify - Liked Songs" }?.dateModified == afterFirst[0].dateModified)

    try "#EXTM3U\n../Spotify/Liked Songs/2026-12-06 - Drake - Janice STFU.mp3\n".write(to: m3uURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(15)], ofItemAtPath: m3uURL.path)

    await fixture.libraryManager.importMacSyncPlaylistsIfNeeded(playlistManager: fixture.playlistManager, mtimesKey: mtimesKey)
    let afterThird = fixture.playlistManager.playlists.filter { $0.name == "Spotify - Liked Songs" }
    #expect(afterThird.count == 1)
    #expect(afterThird[0].tracks.map(\.url.lastPathComponent) == ["2026-12-06 - Drake - Janice STFU.mp3"])
    try await Task.sleep(nanoseconds: 100_000_000)
}
#endif
