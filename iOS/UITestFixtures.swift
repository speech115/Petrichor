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

    for name in uitestFixtureNames {
        let destination = musicDirectory
            .appendingPathComponent(name)
            .appendingPathExtension("mp3")
        guard !fileManager.fileExists(atPath: destination.path) else { continue }
        // Tags make the metadata path deterministic; the filename fallback
        // would give the same title, but tags remove the ambiguity.
        let generated = try makeSilentMP3(artist: name, title: name)
        try fileManager.moveItem(at: generated, to: destination)
    }
}
#endif
