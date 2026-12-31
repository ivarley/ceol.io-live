import XCTest

/// Which build this is, and the cutoff (specs/current/logic/app-builds.md), through the
/// real app. `-CeolAppBuild`, `-CeolAppLatest` and `-CeolAppMin` stand in for the build
/// number and for what the server would have said; the server is then not asked.
///
/// Needs a development server for everything behind the Update screen
/// (make ios-ui-test), as the other UI tests do.
final class UpdateUITests: XCTestCase {
    private var server: String!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let s = ProcessInfo.processInfo.environment["CEOL_TEST_SERVER"], !s.isEmpty else {
            throw XCTSkip("No CEOL_TEST_SERVER: UI tests need a development server (make ios-ui-test).")
        }
        server = s
    }

    private func launch(build: Int, latest: Int, min: Int) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-CeolServerURL", server, "-CeolResetSession", "YES",
            "-CeolAppBuild", "\(build)", "-CeolAppLatest", "\(latest)", "-CeolAppMin", "\(min)",
        ]
        app.launch()
        return app
    }

    func testABuildBelowTheCutoffIsStoppedAtTheDoor() {
        let app = launch(build: 5, latest: 9, min: 7)
        XCTAssertTrue(app.buttons["update.open"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["update.version"].label.hasSuffix("(5)"))
        // Nothing of the app is behind it: no tabs, no way to sign in.
        XCTAssertFalse(app.buttons["tab.me"].exists)
        XCTAssertFalse(app.buttons["home.signIn"].exists)
    }

    func testMeSaysWhichBuildThisIsAndThatThereIsANewer() {
        let app = launch(build: 8, latest: 9, min: 7)
        let me = app.buttons["tab.me"]
        XCTAssertTrue(me.waitForExistence(timeout: 15))
        me.tap()
        let version = app.descendants(matching: .any)["me.version"]
        XCTAssertTrue(version.waitForExistence(timeout: 10))
        XCTAssertTrue(version.label.contains("(8)"), version.label)
        XCTAssertTrue(app.buttons["me.update"].exists)
    }

    func testHomeSaysThereIsANewerBuildUntilItIsDismissed() {
        let app = launch(build: 8, latest: 9, min: 7)
        XCTAssertTrue(app.buttons["home.update.open"].waitForExistence(timeout: 15))
        app.buttons["home.update.dismiss"].tap()
        XCTAssertTrue(app.buttons["home.update.open"].waitForNonExistence(timeout: 5))
        // Me still says so.
        app.buttons["tab.me"].tap()
        XCTAssertTrue(app.buttons["me.update"].waitForExistence(timeout: 10))

        // Opened again: it stays away for that build, and is back for a newer one.
        app.terminate()
        var again = XCUIApplication()
        again.launchArguments = ["-CeolServerURL", server, "-CeolAppBuild", "8", "-CeolAppLatest", "9", "-CeolAppMin", "7"]
        again.launch()
        XCTAssertTrue(again.buttons["home.signIn"].waitForExistence(timeout: 15))
        XCTAssertFalse(again.buttons["home.update.open"].exists)
        again.terminate()
        again = XCUIApplication()
        again.launchArguments = ["-CeolServerURL", server, "-CeolAppBuild", "8", "-CeolAppLatest", "10", "-CeolAppMin", "7"]
        again.launch()
        XCTAssertTrue(again.buttons["home.update.open"].waitForExistence(timeout: 15))
    }

    func testTheNewestBuildIsOfferedNothing() {
        let app = launch(build: 9, latest: 9, min: 7)
        XCTAssertTrue(app.buttons["home.signIn"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["home.update.open"].exists)
        let me = app.buttons["tab.me"]
        XCTAssertTrue(me.waitForExistence(timeout: 15))
        me.tap()
        XCTAssertTrue(app.descendants(matching: .any)["me.version"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["me.update"].exists)
        XCTAssertFalse(app.buttons["update.open"].exists)
    }
}
