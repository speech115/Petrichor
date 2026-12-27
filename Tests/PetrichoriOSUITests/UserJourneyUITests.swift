// UserJourneyUITests — Light & Dark E2E journey (`--uitest-seed-fixtures` / `--uitest-seed-long-tracks`).
import XCTest

@MainActor
final class UserJourneyUITests: XCTestCase {
    private static var usesPerfLibrary: Bool { ProcessInfo.processInfo.environment["PETRICHOR_PERF"] == "1" }
    private static var seedTrackName: String { usesPerfLibrary ? "Perf Song 0001" : "Alpha One" }
    override func setUpWithError() throws { continueAfterFailure = false }
    func testLightModeUserJourney() throws { try runUserJourney(colorMode: "Light") }
    func testDarkModeUserJourney() throws { try runUserJourney(colorMode: "Dark") }

    private func runUserJourney(colorMode: String) throws {
        let app = makeApp(colorMode: colorMode)
        app.launch()
        waitUntilHomeReady(in: app)
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-01-Home")
        visitDiscover(in: app, colorMode: colorMode)
        visitPlaylists(in: app, colorMode: colorMode)
        visitFavorites(in: app, colorMode: colorMode)
        let miniPlayer = searchAndStartPlayback(in: app, colorMode: colorMode)
        let (playedTitle, expectedElapsed) = exerciseNowPlaying(in: app, miniPlayer: miniPlayer, colorMode: colorMode)
        app.terminate()
        verifyRelaunchRestore(colorMode: colorMode, expectedTitle: playedTitle, expectedElapsed: expectedElapsed)
    }

    private func visitDiscover(in app: XCUIApplication, colorMode: String) {
        openTab("Discover", in: app)
        XCTAssertTrue(app.buttons["Refresh Selection"].firstMatch.waitForExistence(timeout: 10), "Discover refresh missing")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-02-Discover")
    }
    private func visitPlaylists(in app: XCUIApplication, colorMode: String) {
        openTab("Playlists", in: app)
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
        XCTAssertTrue(matchingTrackButton(in: app, query: Self.seedTrackName).waitForExistence(timeout: 10), "FTS search missed track")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-05-SearchResults")
        dismissSearch(in: app, searchField: searchField)
    }

    private func dismissSearch(in app: XCUIApplication, searchField: XCUIElement) {
        tapIfHittable(app.buttons["All"].firstMatch)
        tapIfHittable(searchField.buttons.firstMatch)
        let allMusicRow = app.buttons["library.allMusic"].firstMatch
        guard !allMusicRow.waitForExistence(timeout: 2) else { return }
        ["Cancel", "Close"].forEach { title in if !allMusicRow.exists { tapIfHittable(app.buttons[title].firstMatch) } }
        if !allMusicRow.waitForExistence(timeout: 2) { clearSearchFieldByTyping(searchField, waitingFor: allMusicRow) }
        XCTAssertTrue(allMusicRow.waitForExistence(timeout: 15), "All Music row missing after clearing Search")
    }
    private func clearSearchFieldByTyping(_ searchField: XCUIElement, waitingFor allMusicRow: XCUIElement) {
        guard searchField.exists else { return }
        searchField.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        tapIfHittable(searchField.buttons.firstMatch)
        guard !allMusicRow.waitForExistence(timeout: 1) else { return }
        let text = (searchField.value as? String) ?? ""
        searchField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: max(text.count, Self.seedTrackName.count) + 2))
    }
    private func tapIfHittable(_ element: XCUIElement) {
        if element.exists && element.isHittable { element.tap() }
    }

    private func exerciseNowPlaying(in app: XCUIApplication, miniPlayer: XCUIElement, colorMode: String) -> (String, Int?) {
        miniPlayer.tap()
        let closeButton = app.buttons["Close"].firstMatch
        XCTAssertTrue(closeButton.waitForExistence(timeout: 15), "Now Playing did not open")
        let titleElement = app.staticTexts["NowPlayingTitle"].firstMatch
        XCTAssertTrue(titleElement.waitForExistence(timeout: 10), "NowPlayingTitle missing")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-06-NowPlaying")
        tapTransportAndScrub(in: app, titleElement: titleElement, closeButton: closeButton)
        let expectedElapsed = currentScrubberElapsedSeconds(in: app)
        if !Self.usesPerfLibrary {
            XCTAssertGreaterThanOrEqual(expectedElapsed ?? 0, 2, "Expected scrub >= 2s on 15s fixture")
        }
        openQueueAndLyrics(in: app, colorMode: colorMode)
        let favoriteButton = app.buttons["Favorite"].firstMatch
        if favoriteButton.waitForExistence(timeout: 5) { favoriteButton.tap() }
        let playedTitle = titleElement.label
        XCTAssertFalse(playedTitle.isEmpty, "Active track title is empty before terminate")
        closeButton.tap()
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 10), "MiniPlayer missing after closing Now Playing")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        return (playedTitle, expectedElapsed)
    }

    private func currentScrubberElapsedSeconds(in app: XCUIApplication) -> Int? {
        let scrubber = app.descendants(matching: .any)["Playback position"].firstMatch
        return scrubber.waitForExistence(timeout: 5) ? Self.parseScrubberElapsedSeconds(scrubber.value as? String) : nil
    }
    private func ensureRepeatAllEnabled(in app: XCUIApplication) {
        let queueButton = app.buttons["Queue"].firstMatch
        XCTAssertTrue(queueButton.waitForExistence(timeout: 5), "Queue button missing")
        queueButton.tap()
        let repeatButton = app.buttons["Repeat"].firstMatch
        XCTAssertTrue(repeatButton.waitForExistence(timeout: 10), "Repeat toggle missing in Queue")
        for _ in 0..<3 where repeatButton.isSelected { repeatButton.tap() }
        XCTAssertFalse(repeatButton.isSelected, "Repeat did not reset to Off")
        repeatButton.tap()
        XCTAssertTrue(repeatButton.isSelected, "Repeat All did not activate")
        queueButton.tap()
    }

    private func pausePlaybackIfRunning(in app: XCUIApplication) {
        let pause = app.buttons["Pause"].firstMatch
        if pause.waitForExistence(timeout: 1.5), pause.isHittable { pause.tap() }
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 10), "Player did not enter paused state")
    }
    private func tapTransportAndScrub(in app: XCUIApplication, titleElement: XCUIElement, closeButton: XCUIElement) {
        ensureRepeatAllEnabled(in: app)
        pausePlaybackIfRunning(in: app)
        let titleBefore = titleElement.label
        XCTAssertFalse(titleBefore.isEmpty, "NowPlayingTitle label is empty")
        let nextButton = app.buttons["Next"].firstMatch
        XCTAssertTrue(nextButton.waitForExistence(timeout: 5), "Next button missing")
        nextButton.tap()
        waitFor(titleElement, predicate: NSPredicate(format: "label != %@", titleBefore), timeout: 15, message: "Next did not advance")
        pausePlaybackIfRunning(in: app)
        returnViaPrevious(in: app, titleElement: titleElement, expectedTitle: titleBefore)
        pausePlaybackIfRunning(in: app)
        let scrubber = app.descendants(matching: .any)["Playback position"].firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5), "Scrubber missing")
        scrubForward(scrubber)
        XCTAssertTrue(closeButton.isHittable, "Now Playing unexpectedly dismissed while scrubbing")
        tapIfHittable(app.buttons["Play"].firstMatch)
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 10), "Playback did not resume after scrub")
        pausePlaybackIfRunning(in: app)
    }
    /// Playback is paused, so only the drag can move the playhead: one still
    /// under 2 s means the slow runner dropped the gesture, and it is repeated once.
    private func scrubForward(_ scrubber: XCUIElement) {
        let start = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2))
        let end = scrubber.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.2))
        start.press(forDuration: 0.05, thenDragTo: end)
        let landed = XCTNSPredicateExpectation(
            predicate: NSPredicate { element, _ in
                MainActor.assumeIsolated {
                    (Self.parseScrubberElapsedSeconds((element as? XCUIElement)?.value as? String) ?? 0) >= 2
                }
            },
            object: scrubber
        )
        guard XCTWaiter.wait(for: [landed], timeout: 3) != .completed else { return }
        start.press(forDuration: 0.05, thenDragTo: end)
    }
    /// Past 3 s Previous restarts the track instead of stepping back, and a slow
    /// runner can start playback after the last pause. Pausing before each tap
    /// keeps a restarted track at zero, so the following tap steps back.
    private func returnViaPrevious(in app: XCUIApplication, titleElement: XCUIElement, expectedTitle: String) {
        let prevButton = app.buttons["Previous"].firstMatch
        XCTAssertTrue(prevButton.waitForExistence(timeout: 5), "Previous button missing")
        let returned = NSPredicate(format: "label == %@", expectedTitle)
        for _ in 0..<4 {
            pausePlaybackIfRunning(in: app)
            // The previous tap may have landed late; another would overshoot.
            if titleElement.label == expectedTitle { return }
            prevButton.tap()
            let expectation = XCTNSPredicateExpectation(predicate: returned, object: titleElement)
            if XCTWaiter.wait(for: [expectation], timeout: 8) == .completed { return }
        }
        XCTFail("Previous did not return to '\(expectedTitle)', still on '\(titleElement.label)'")
    }
    private func openQueueAndLyrics(in app: XCUIApplication, colorMode: String) {
        let queueButton = app.buttons["Queue"].firstMatch
        XCTAssertTrue(queueButton.waitForExistence(timeout: 5), "Queue button missing")
        queueButton.tap()
        let hasQueue = app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 10)
            || app.staticTexts["Queue is Empty"].firstMatch.waitForExistence(timeout: 5)
        XCTAssertTrue(hasQueue, "Queue panel content did not appear")
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-07-Queue")
        let lyricsButton = app.buttons["Lyrics"].firstMatch
        XCTAssertTrue(lyricsButton.waitForExistence(timeout: 5), "Lyrics button missing")
        lyricsButton.tap()
        attachBestEffortScreenshot(of: app, named: "Journey-\(colorMode)-08-Lyrics")
    }
    private func verifyRelaunchRestore(colorMode: String, expectedTitle: String, expectedElapsed: Int?) {
        let relaunched = makeApp(colorMode: colorMode)
        relaunched.launch()
        waitUntilHomeReady(in: relaunched)
        let miniPlayer = relaunched.buttons["MiniPlayer"].firstMatch
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 20), "MiniPlayer did not restore after relaunch")
        let labelMatches = NSPredicate(format: "label CONTAINS[c] %@", expectedTitle)
        waitFor(miniPlayer, predicate: labelMatches, timeout: 10, message: "Restored MiniPlayer missing '\(expectedTitle)'")
        miniPlayer.tap()
        verifyRestoredNowPlaying(in: relaunched, expectedTitle: expectedTitle, expectedElapsed: expectedElapsed)
        attachBestEffortScreenshot(of: relaunched, named: "Journey-\(colorMode)-09-RelaunchRestore")
        relaunched.terminate()
    }
}
// MARK: - Helpers
private extension UserJourneyUITests {
    func waitFor(_ element: XCUIElement, predicate: NSPredicate, timeout: TimeInterval = 5, message: String) {
        let exp = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [exp], timeout: timeout), .completed, message)
    }
    nonisolated static func parseScrubberTimestamps(_ raw: String?) -> (elapsed: Int, total: Int)? {
        let tokens = (raw ?? "").split(separator: " ").filter { $0.contains(":") }
        guard let first = tokens.first, let last = tokens.last,
              let elapsed = parseDurationToken(first), let total = parseDurationToken(last) else { return nil }
        return (elapsed, total)
    }
    nonisolated private static func parseDurationToken(_ token: Substring) -> Int? {
        let parts = token.split(separator: ":").compactMap { Int($0) }
        return parts.isEmpty ? nil : parts.reduce(0) { $0 * 60 + $1 }
    }
    nonisolated static func parseScrubberElapsedSeconds(_ raw: String?) -> Int? { parseScrubberTimestamps(raw)?.elapsed }

    func verifyRestoredNowPlaying(in app: XCUIApplication, expectedTitle: String, expectedElapsed: Int?) {
        XCTAssertTrue(app.buttons["Close"].firstMatch.waitForExistence(timeout: 15), "Restored Now Playing did not open")
        let titleElement = app.staticTexts["NowPlayingTitle"].firstMatch
        XCTAssertTrue(titleElement.waitForExistence(timeout: 10), "Restored NowPlayingTitle missing")
        XCTAssertEqual(titleElement.label, expectedTitle, "Restored track title mismatch")

        let scrubber = app.descendants(matching: .any)["Playback position"].firstMatch
        XCTAssertTrue(scrubber.waitForExistence(timeout: 5), "Restored scrubber missing")
        let initialScrubber = scrubber.value as? String ?? ""
        if let expected = expectedElapsed, expected >= 2 {
            let restored = Self.parseScrubberElapsedSeconds(initialScrubber) ?? -1
            XCTAssertGreaterThanOrEqual(restored, 2, "Restored position < 2s: '\(initialScrubber)'")
            XCTAssertLessThanOrEqual(abs(restored - expected), 2, "Restored \(restored)s != \(expected)s")
        }
        let playButton = app.buttons["Play"].firstMatch
        XCTAssertTrue(playButton.waitForExistence(timeout: 10), "Restored Play button missing")
        let playStartedAt = Date()
        playButton.tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 15), "Restored track failed to play")
        assertRestoredEngineProgressed(in: app, expectedTitle: expectedTitle, initialScrubber: initialScrubber, playStartedAt: playStartedAt)
        pausePlaybackIfRunning(in: app)
        let titleBeforeNext = titleElement.label
        let nextButton = app.buttons["Next"].firstMatch
        XCTAssertTrue(nextButton.waitForExistence(timeout: 5), "Restored Next button missing")
        nextButton.tap()
        waitFor(titleElement, predicate: NSPredicate(format: "label != %@", titleBeforeNext), timeout: 15, message: "Next failed")
        pausePlaybackIfRunning(in: app)
    }

    func assertRestoredEngineProgressed(in app: XCUIApplication, expectedTitle: String, initialScrubber: String, playStartedAt: Date) {
        let titleElement = app.staticTexts["NowPlayingTitle"].firstMatch
        let scrubber = app.descendants(matching: .any)["Playback position"].firstMatch
        let timestamps = Self.parseScrubberTimestamps(initialScrubber)
        let (initialElapsed, totalSeconds) = (timestamps?.elapsed ?? 0, timestamps?.total ?? 0)
        let canAutoAdvance = totalSeconds <= 3 || initialElapsed >= max(totalSeconds - 4, 1)
        let deadline = Date().addingTimeInterval(6.0)
        while Date() < deadline {
            if didScrubberAdvance(titleElement, scrubber: scrubber, title: expectedTitle, initial: initialElapsed) { return }
            if canAutoAdvance && titleElement.label != expectedTitle {
                XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(playStartedAt), 0.45, "Track skipped immediately")
                pausePlaybackIfRunning(in: app)
                returnViaPrevious(in: app, titleElement: titleElement, expectedTitle: expectedTitle)
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTFail("Restored playhead did not advance past \(initialElapsed)s on '\(expectedTitle)'")
    }
    private func didScrubberAdvance(_ titleEl: XCUIElement, scrubber: XCUIElement, title: String, initial: Int) -> Bool {
        titleEl.label == title && (Self.parseScrubberElapsedSeconds(scrubber.value as? String) ?? -1) > initial
    }

    func matchingTrackButton(in app: XCUIApplication, query: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND identifier != 'MiniPlayer'", query)).firstMatch
    }
    func makeApp(colorMode: String) -> XCUIApplication {
        let app = XCUIApplication()
        let seedArgs = Self.usesPerfLibrary ? ["--perf-seed-library"] : ["--uitest-seed-fixtures", "--uitest-seed-long-tracks"]
        app.launchArguments += seedArgs + ["-colorMode", colorMode, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        return app
    }

    /// A tap on a busy runner can be dropped; a tab that is still not selected
    /// after 15 s gets one more. Tapping an already selected tab would pop it.
    func openTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 10), "\(name) tab missing")
        tab.tap()
        let screen = app.navigationBars[name]
        if !screen.waitForExistence(timeout: 15), !tab.isSelected { tab.tap() }
        XCTAssertTrue(screen.waitForExistence(timeout: 15), "\(name) screen did not appear")
    }

    func waitUntilHomeReady(in app: XCUIApplication) {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "App did not reach foreground")
        XCTAssertTrue(app.buttons["home.favorites"].firstMatch.waitForExistence(timeout: 60), "Home favorites tile missing")
        let noMusic = app.staticTexts["No Music"].firstMatch
        if noMusic.exists { XCTAssertTrue(noMusic.waitForNonExistence(timeout: 60), "Seeded library did not load") }
    }
}
