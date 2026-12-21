//
// UserJourneyUITests
//
// Permanent deterministic end-to-end user-journey suite across Light and Dark
// modes: Home -> Discover -> Playlists -> Favorites -> Search -> MiniPlayer ->
// Now Playing (Next/Prev title verification, Scrubber, Queue, Lyrics, Favorite)
// -> Relaunch restore.
//
// Uses `--uitest-seed-fixtures` by default so CI (`shard: journey`) stays
// fast and never collides with `--perf-seed-library`. Set `PETRICHOR_PERF=1`
// locally to exercise the 1,500-track perf library with the same journey.
//

import XCTest

@MainActor
final class UserJourneyUITests: XCTestCase {
    private static var usesPerfLibrary: Bool {
        ProcessInfo.processInfo.environment["PETRICHOR_PERF"] == "1"
    }

    private static var seedTrackName: String {
        if usesPerfLibrary { return "Perf Song 0001" }
        return "Alpha One"
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testLightModeUserJourney() throws {
        try runUserJourney(colorMode: "Light")
    }

    func testDarkModeUserJourney() throws {
        try runUserJourney(colorMode: "Dark")
    }

    // MARK: - Journey

    private func runUserJourney(colorMode: String) throws {
        let app = makeApp(colorMode: colorMode)
        app.launch()
        waitUntilHomeReady(in: app)
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-01-Home")

        visitDiscover(in: app, colorMode: colorMode)
        visitPlaylists(in: app, colorMode: colorMode)
        visitFavorites(in: app, colorMode: colorMode)
        let miniPlayer = searchAndStartPlayback(in: app, colorMode: colorMode)
        exerciseNowPlaying(in: app, miniPlayer: miniPlayer, colorMode: colorMode)
        app.terminate()

        verifyRelaunchRestore(colorMode: colorMode)
    }

    private func visitDiscover(in app: XCUIApplication, colorMode: String) {
        let discoverTab = app.tabBars.buttons["Discover"].firstMatch
        XCTAssertTrue(discoverTab.waitForExistence(timeout: 10), "Discover tab missing")
        discoverTab.tap()
        XCTAssertTrue(app.navigationBars["Discover"].waitForExistence(timeout: 15), "Discover screen did not appear")
        XCTAssertTrue(app.buttons["Refresh Selection"].firstMatch.waitForExistence(timeout: 10), "Discover refresh missing")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-02-Discover")
    }

    private func visitPlaylists(in app: XCUIApplication, colorMode: String) {
        let playlistsTab = app.tabBars.buttons["Playlists"].firstMatch
        XCTAssertTrue(playlistsTab.waitForExistence(timeout: 10), "Playlists tab missing")
        playlistsTab.tap()
        XCTAssertTrue(app.navigationBars["Playlists"].waitForExistence(timeout: 15), "Playlists screen did not appear")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-03-Playlists")
    }

    private func visitFavorites(in app: XCUIApplication, colorMode: String) {
        let homeTab = app.tabBars.buttons["Home"].firstMatch
        XCTAssertTrue(homeTab.waitForExistence(timeout: 10), "Home tab missing")
        homeTab.tap()
        let favoritesTile = app.buttons["home.favorites"].firstMatch
        XCTAssertTrue(favoritesTile.waitForExistence(timeout: 15), "Home favorites tile missing")
        favoritesTile.tap()
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 15), "Favorites detail did not push")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-04-Favorites")
        back.tap()
        XCTAssertTrue(favoritesTile.waitForExistence(timeout: 10), "Did not return to Home from Favorites")
    }

    private func searchAndStartPlayback(in app: XCUIApplication, colorMode: String) -> XCUIElement {
        let searchTab = app.tabBars.buttons["Search"].firstMatch
        XCTAssertTrue(searchTab.waitForExistence(timeout: 10), "Search tab missing")
        searchTab.tap()

        verifySearchQuery(in: app, colorMode: colorMode)

        let allMusicRow = app.buttons["library.allMusic"].firstMatch
        XCTAssertTrue(allMusicRow.waitForExistence(timeout: 15), "All Music row missing in Search")
        allMusicRow.tap()

        let trackRow = matchingTrackButton(in: app, query: Self.seedTrackName)
        XCTAssertTrue(trackRow.waitForExistence(timeout: 30), "Track '\(Self.seedTrackName)' missing in All Music")
        trackRow.tap()

        let miniPlayer = app.buttons["MiniPlayer"].firstMatch
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 30), "MiniPlayer did not appear")
        let pauseButton = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pauseButton.waitForExistence(timeout: 15), "MiniPlayer did not start playing")
        // Pause immediately so 1s test fixtures stay at ~0s before Now Playing Next/Prev checks.
        pauseButton.tap()
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-05b-MiniPlayer")
        return miniPlayer
    }

    private func verifySearchQuery(in app: XCUIApplication, colorMode: String) {
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), "Search field missing")
        searchField.tap()
        searchField.typeText(Self.seedTrackName)

        let songsScope = app.buttons["Songs"].firstMatch
        XCTAssertTrue(songsScope.waitForExistence(timeout: 10), "Songs search scope missing")
        songsScope.tap()

        XCTAssertTrue(app.staticTexts["Tracks"].firstMatch.waitForExistence(timeout: 15), "Tracks section missing in search")
        let searchHit = matchingTrackButton(in: app, query: Self.seedTrackName)
        XCTAssertTrue(searchHit.waitForExistence(timeout: 10), "FTS search did not return track '\(Self.seedTrackName)'")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-05-SearchResults")

        let cancelSearch = app.buttons["Cancel"].firstMatch
        if cancelSearch.exists && cancelSearch.isHittable {
            cancelSearch.tap()
        }
    }

    private func exerciseNowPlaying(in app: XCUIApplication, miniPlayer: XCUIElement, colorMode: String) {
        miniPlayer.tap()
        let closeButton = app.buttons["Close"].firstMatch
        XCTAssertTrue(closeButton.waitForExistence(timeout: 15), "Now Playing did not open")
        let titleElement = app.staticTexts["NowPlayingTitle"].firstMatch
        XCTAssertTrue(titleElement.waitForExistence(timeout: 10), "NowPlayingTitle missing")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-06-NowPlaying")

        tapTransportAndScrub(in: app, titleElement: titleElement, closeButton: closeButton)
        openQueueAndLyrics(in: app, colorMode: colorMode)

        let favoriteButton = app.buttons["Favorite"].firstMatch
        if favoriteButton.waitForExistence(timeout: 5) {
            favoriteButton.tap()
        }

        closeButton.tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 10), "MiniPlayer missing after closing Now Playing")
    }

    private func ensureRepeatAllEnabled(in app: XCUIApplication) {
        let queueButton = app.buttons["Queue"].firstMatch
        XCTAssertTrue(queueButton.waitForExistence(timeout: 5), "Queue button missing")
        queueButton.tap()
        let repeatButton = app.buttons["Repeat"].firstMatch
        XCTAssertTrue(repeatButton.waitForExistence(timeout: 10), "Repeat toggle missing in Queue")
        // Cycle `.off -> .all -> .one -> .off` until Off (`isSelected == false`), then tap once for Repeat All.
        for _ in 0..<3 where repeatButton.isSelected {
            repeatButton.tap()
        }
        XCTAssertFalse(repeatButton.isSelected, "Repeat did not reset to Off")
        repeatButton.tap()
        XCTAssertTrue(repeatButton.isSelected, "Repeat All did not activate")
        queueButton.tap()
    }

    private func pausePlaybackIfRunning(in app: XCUIApplication) {
        let pauseButton = app.buttons["Pause"].firstMatch
        if pauseButton.exists && pauseButton.isHittable {
            pauseButton.tap()
        }
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 5), "Player did not enter paused state")
    }

    private func tapTransportAndScrub(
        in app: XCUIApplication,
        titleElement: XCUIElement,
        closeButton: XCUIElement
    ) {
        ensureRepeatAllEnabled(in: app)
        pausePlaybackIfRunning(in: app)
        let titleBefore = titleElement.label
        XCTAssertFalse(titleBefore.isEmpty, "NowPlayingTitle label is empty")

        let nextButton = app.buttons["Next"].firstMatch
        let prevButton = app.buttons["Previous"].firstMatch
        XCTAssertTrue(nextButton.waitForExistence(timeout: 5), "Next button missing")
        XCTAssertTrue(prevButton.waitForExistence(timeout: 5), "Previous button missing")

        nextButton.tap()
        let advanced = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", titleBefore),
            object: titleElement
        )
        XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 5), .completed, "Next did not advance track title")

        pausePlaybackIfRunning(in: app)
        let titleBeforePrevious = titleElement.label
        prevButton.tap()
        let movedBack = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label != %@", titleBeforePrevious),
            object: titleElement
        )
        XCTAssertEqual(XCTWaiter.wait(for: [movedBack], timeout: 5), .completed, "Previous did not switch track title")
        pausePlaybackIfRunning(in: app)

        let scrubber = app.descendants(matching: .any)["Playback position"].firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5), "Scrubber missing")
        let scrubStart = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2))
        scrubStart.press(forDuration: 0.05, thenDragTo: scrubStart.withOffset(CGVector(dx: 90, dy: 0)))
        XCTAssertTrue(closeButton.isHittable, "Now Playing unexpectedly dismissed while scrubbing")
    }

    private func openQueueAndLyrics(in app: XCUIApplication, colorMode: String) {
        let queueButton = app.buttons["Queue"].firstMatch
        XCTAssertTrue(queueButton.waitForExistence(timeout: 5), "Queue button missing")
        queueButton.tap()
        XCTAssertTrue(
            app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 10)
                || app.staticTexts["Queue is Empty"].firstMatch.waitForExistence(timeout: 5),
            "Queue panel content did not appear"
        )
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-07-Queue")

        let lyricsButton = app.buttons["Lyrics"].firstMatch
        XCTAssertTrue(lyricsButton.waitForExistence(timeout: 5), "Lyrics button missing")
        lyricsButton.tap()
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-08-Lyrics")
    }

    private func verifyRelaunchRestore(colorMode: String) {
        let relaunched = makeApp(colorMode: colorMode)
        relaunched.launch()
        waitUntilHomeReady(in: relaunched)
        let miniPlayer = relaunched.buttons["MiniPlayer"].firstMatch
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 20), "MiniPlayer did not restore after relaunch")
        attachBestEffortScreenshot(of: relaunched, named: "Journey-\(colorMode)-09-RelaunchRestore")
        relaunched.terminate()
    }

    // MARK: - Helpers

    private func matchingTrackButton(in app: XCUIApplication, query: String) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'MiniPlayer'", query)
        ).firstMatch
    }

    private func makeApp(colorMode: String) -> XCUIApplication {
        let app = XCUIApplication()
        let seedArg = Self.usesPerfLibrary ? "--perf-seed-library" : "--uitest-seed-fixtures"
        app.launchArguments += [
            seedArg,
            "-colorMode", colorMode,
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        return app
    }

    private func waitUntilHomeReady(in app: XCUIApplication) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "App did not reach foreground")
        let favorites = app.buttons["home.favorites"].firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 60), "Home favorites tile did not appear")
        let noMusic = app.staticTexts["No Music"].firstMatch
        if noMusic.exists {
            XCTAssertTrue(noMusic.waitForNonExistence(timeout: 60), "Seeded library did not load")
        }
    }
}
