//
// UITestFixtures (iOS)
//
// DEBUG-only UI-test fixture seeding into `Documents/Music` on launch
// (`--uitest-seed-fixtures`). `makeSilentMP3` lives in
// `Utilities/SilentMP3Fixture.swift` so both targets share one copy.
//

#if DEBUG
import Foundation

// MARK: - UI-test seeding

/// Launch argument that makes the DEBUG app seed the smoke-test fixtures into
/// `Documents/Music` before the library reconciliation starts. The UI test
/// passes it explicitly; without it nothing is seeded, and the whole file is
/// DEBUG-only, so the seeding never reaches a Release build.
let uitestSeedFixturesLaunchArgument = "--uitest-seed-fixtures"

/// Fixture names `PlaybackSmokeUITests` expects in `Documents/Music`, as
/// `<name>.mp3`.
let uitestFixtureNames = ["Alpha One", "Beta Two", "Gamma Three"]

/// Seeds the UI-test fixtures into `Documents/Music`, idempotently: an
/// existing file with the same name is left untouched, so repeated launches
/// (and repeated test runs without an app reinstall) do not rewrite anything.
/// Called before `AppCoordinator` is created, so the fixtures are on disk
/// before the launch reconciliation scans the library.
func seedUITestFixturesIfNeeded() throws {
    let fileManager = FileManager.default
    let musicDirectory = LibraryPathStore.libraryRoot
        .appendingPathComponent("Music", isDirectory: true)
    try fileManager.createDirectory(at: musicDirectory, withIntermediateDirectories: true)

    let longTracks = CommandLine.arguments.contains("--uitest-seed-long-tracks")
    let durationSeconds = longTracks ? 15 : 1
    for name in uitestFixtureNames {
        let destination = musicDirectory
            .appendingPathComponent(name)
            .appendingPathExtension("mp3")
        if fileManager.fileExists(atPath: destination.path) {
            let existingSize = (try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? Int) ?? 0
            if !longTracks || existingSize >= 100_000 || !isSilentFixtureMP3(at: destination) { continue }
            try fileManager.removeItem(at: destination)
        }
        // Tags make the metadata path deterministic; the filename fallback
        // would give the same title, but tags remove the ambiguity.
        let generated = try makeSilentMP3(artist: name, title: name, seconds: durationSeconds)
        try fileManager.moveItem(at: generated, to: destination)
    }
}

private func isSilentFixtureMP3(at url: URL) -> Bool {
    guard let data = try? Data(contentsOf: url), !data.isEmpty else { return false }
    var offset = 0
    if data.count >= 10, data[0] == 0x49, data[1] == 0x44, data[2] == 0x33 {
        let tagSize = (Int(data[6] & 0x7F) << 21)
            | (Int(data[7] & 0x7F) << 14)
            | (Int(data[8] & 0x7F) << 7)
            | Int(data[9] & 0x7F)
        offset = 10 + tagSize
    }
    let frameLength = 417
    guard offset < data.count, (data.count - offset).isMultiple(of: frameLength) else { return false }
    while offset < data.count {
        guard data[offset] == 0xFF, data[offset + 1] == 0xFB, data[offset + 2] == 0x90, data[offset + 3] == 0x00,
              data[(offset + 4)..<(offset + frameLength)].allSatisfy({ $0 == 0 }) else {
            return false
        }
        offset += frameLength
    }
    return true
}
#endif
