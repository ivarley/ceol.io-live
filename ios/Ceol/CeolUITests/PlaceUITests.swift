import XCTest

/// A place's page (spec 055/062): reached from a long press on a session's row in the
/// Sessions list (and from the session's details); its sessions, then the Tunes tab, where a tune opens to say which sessions
/// play it and offers its sheet. Read as a guest: a place's page needs no account.
/// Screenshots go to CEOL_SHOTS when set.
final class PlaceUITests: XCTestCase {
    private var server: String!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let s = ProcessInfo.processInfo.environment["CEOL_TEST_SERVER"], !s.isEmpty else {
            throw XCTSkip("No CEOL_TEST_SERVER: UI tests need a development server (make ios-ui-test).")
        }
        server = s
    }

    private func snapshot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot)
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if let dir = ProcessInfo.processInfo.environment["CEOL_SHOTS"], !dir.isEmpty {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    @MainActor
    func testAPlacesSessionsAndTunes() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CeolServerURL", server, "-CeolResetSession", "YES"]
        app.launch()

        app.buttons["tab.sessions"].firstMatch.tap()
        // A long press on a session's row offers its town's page.
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.press(forDuration: 1.2)
        let toPlace = app.buttons["Sessions and tunes: Austin"].firstMatch
        XCTAssertTrue(toPlace.waitForExistence(timeout: 5))
        toPlace.tap()

        // The place's own sessions: the town's region is a link.
        XCTAssertTrue(app.buttons["place.link.texas"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch.waitForExistence(timeout: 10))
        snapshot("place 1 sessions")

        // The Tunes tab: ranked, with a type filter.
        app.buttons.matching(NSPredicate(format: "label == 'Tunes' AND identifier != 'tab.tunes'")).firstMatch.tap()
        let count = app.staticTexts["place.tunes.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 15))
        let all = count.label
        snapshot("place 2 tunes")
        app.buttons["place.tunes.type.jig"].firstMatch.tap()
        XCTAssertNotEqual(count.label, all)
        app.buttons["place.tunes.type.all"].firstMatch.tap()
        XCTAssertEqual(count.label, all)

        // A tune opens to say which sessions play it, and on what share of their nights.
        let tune = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'place.tune.'")).firstMatch
        XCTAssertTrue(tune.waitForExistence(timeout: 5))
        tune.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '% of nights'")).firstMatch.waitForExistence(timeout: 5))
        snapshot("place 3 a tune's sessions")
        let details = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH '.details'")).firstMatch
        XCTAssertTrue(details.exists)
        details.tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'History'")).firstMatch.waitForExistence(timeout: 10))
        snapshot("place 4 the tune's sheet")
        app.buttons["Done"].firstMatch.tap()

        // A session played here opens, and its details link back to the town.
        app.buttons["Mueller Session"].firstMatch.tap()
        let band = app.buttons["session.band"]
        XCTAssertTrue(band.waitForExistence(timeout: 10))
        band.tap()
        XCTAssertTrue(app.buttons["session.place"].waitForExistence(timeout: 5))
    }

    /// A region's page (spec 062) lists its towns, each a link to that town's page.
    @MainActor
    func testARegionLeadsToItsTowns() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-CeolServerURL", server, "-CeolResetSession", "YES", "-CeolOpenURL", "\(server!)/sessions/texas"]
        app.launch()

        let austin = app.buttons["place.link.austin"]
        XCTAssertTrue(austin.waitForExistence(timeout: 15))
        snapshot("place 5 a region")
        austin.tap()
        XCTAssertTrue(app.buttons["place.link.texas"].waitForExistence(timeout: 10))
    }
}
