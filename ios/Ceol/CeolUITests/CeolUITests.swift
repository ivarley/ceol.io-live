//
//  CeolUITests.swift
//  CeolUITests
//
//  Created by Ian Varley on 6/29/26.
//

import XCTest

/// Sign-in, driven through the real app against a development server (plan Phase 2).
///
/// These talk to a server, so they run only when given one — never production:
///
///     make ios-ui-test          # starts nothing; expects the app on http://127.0.0.1:5031
///
/// which passes CEOL_TEST_SERVER (and, for the emailed-link test, CEOL_TEST_LOGIN_TOKEN,
/// a magic-link token it writes into the local database) through to this process.
/// Uses the seeded password account, so nothing is emailed.
final class CeolUITests: XCTestCase {
    private var server: String!

    override func setUpWithError() throws {
        continueAfterFailure = false
        guard let s = ProcessInfo.processInfo.environment["CEOL_TEST_SERVER"], !s.isEmpty else {
            throw XCTSkip("No CEOL_TEST_SERVER: sign-in UI tests need a development server (make ios-ui-test).")
        }
        server = s
    }

    private func launch(openURL: String? = nil, reset: Bool = true, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-CeolServerURL", server, "-CeolResetSession", reset ? "YES" : "NO"] + extra
        if let openURL { app.launchArguments += ["-CeolOpenURL", openURL] }
        app.launch()
        return app
    }

    /// The app opens as a guest (spec 060): Home's button opens the sign-in sheet.
    private func openSignIn(_ app: XCUIApplication) {
        let button = app.buttons["home.signIn"]
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        button.tap()
    }

    /// Sign in with a seeded password account (nothing is emailed): the admin unless
    /// another is named.
    private func signIn(_ app: XCUIApplication, as account: String = "ian@ceol.io") {
        openSignIn(app)
        signInOnSheet(app, as: account)
    }

    /// The sign-in sheet, already up: fill it in, and wait for it to go.
    private func signInOnSheet(_ app: XCUIApplication, as account: String = "ian@ceol.io") {
        let email = app.textFields["signin.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 15))
        email.tap()
        email.typeText(account)
        app.buttons["signin.continue"].tap()
        let password = app.secureTextFields["signin.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        password.tap()
        password.typeText("password123")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(password.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["tab.me"].firstMatch.waitForExistence(timeout: 10))
    }

    private func snapshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// An action from the night's "⋯" menu (spec 052 Phase 7: the bar holds the menu
    /// and Done; Edit log, Select and the rest are in it).
    private func nightMenu(_ app: XCUIApplication, _ id: String) {
        let menu = app.buttons["night.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        let item = app.buttons[id]
        XCTAssertTrue(item.waitForExistence(timeout: 5), id)
        item.tap()
    }

    /// Start logging the open night, from its menu.
    private func editLog(_ app: XCUIApplication) { nightMenu(app, "night.edit") }

    /// Phase 3: the read-only screens, walked the way a person would.
    @MainActor
    func testBrowsingASessionToANight() throws {
        let app = launch()
        signIn(app)
        XCTAssertTrue(app.staticTexts["Welcome back, Ian"].waitForExistence(timeout: 10))
        snapshot("home")

        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        snapshot("sessions")
        mueller.tap()

        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Tunes'")).firstMatch.waitForExistence(timeout: 10))
        snapshot("session")
        // A tune on the session's list opens its sheet, with this session's plays.
        let tune = app.buttons["session.tune"].firstMatch
        XCTAssertTrue(tune.waitForExistence(timeout: 10))
        tune.tap()
        XCTAssertTrue(app.staticTexts["Played at this session"].waitForExistence(timeout: 10))
        snapshot("session tune")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Played at this session"].waitForNonExistence(timeout: 5))
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        // The first night with tunes in it (the newest may have none yet).
        let night = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[1-9][0-9]* tunes.*'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        snapshot("logs")
        night.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Set 1'")).firstMatch.waitForExistence(timeout: 10))
        snapshot("night")
    }

    /// The App Store's screenshots, as an ordinary member (no admin badge or tools):
    /// Home, Sessions, a session, a night's log, Tunes, a tune, Listen. Not a check;
    /// run it alone on a 6.9" phone (see ios/README.md) and export the attachments.
    @MainActor
    func testAppStoreScreenshots() throws {
        let app = launch()
        signIn(app, as: "sarah.oconnor@example.com")
        sleep(2)
        snapshot("01 home")

        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("02 sessions")
        mueller.tap()
        XCTAssertTrue(app.buttons["session.tune"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("03 session")
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        let night = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[1-9][0-9]* tunes.*'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        night.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Set 1'")).firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("04 night")

        app.buttons["tab.tunes"].firstMatch.tap()
        sleep(2)
        snapshot("05 tunes")
        app.buttons.containing(NSPredicate(format: "label CONTAINS \"Cooley's\"")).firstMatch.tap()
        XCTAssertTrue(app.buttons["sheet.notation"].waitForExistence(timeout: 20))
        sleep(1)
        snapshot("06 tune")
        app.buttons["Done"].firstMatch.tap()

        app.buttons["tab.listen"].firstMatch.tap()
        XCTAssertTrue(app.buttons["start.listen"].waitForExistence(timeout: 10))
        sleep(1)
        snapshot("07 listen")
    }

    /// A festival is one row in the list; it opens its year (spec 056), which leads with
    /// a "Sessions" tab grouped by day, every night shown whether or not it has tunes.
    @MainActor
    func testAFestivalShowsItsSessionsByDay() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let filter = app.buttons["sessions.search.filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        filter.tap()
        let all = app.buttons["All"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        app.buttons["filters.done"].tap()
        let festival = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Hill Country Trad Fest'")).firstMatch
        XCTAssertTrue(festival.waitForExistence(timeout: 10))
        snapshot("sessions with a festival")
        festival.tap()

        // Its only year opens in the festival's place; its first tab is "Sessions".
        let sessionsTab = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Sessions'")).firstMatch
        XCTAssertTrue(sessionsTab.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Friday, June 5"].waitForExistence(timeout: 10))
        let opening = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Opening Ceili'")).firstMatch
        XCTAssertTrue(opening.waitForExistence(timeout: 5))
        snapshot("festival sessions by day")
    }

    /// A session's three tabs each lead with a search and a filter button, as on the web.
    @MainActor
    func testSearchingASessionsTabs() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()

        // Tunes: the search narrows the list; the filter opens its drawer.
        let tunes = app.textFields["session.tunes.search"]
        XCTAssertTrue(tunes.waitForExistence(timeout: 10))
        tunes.tap()
        tunes.typeText("drowsy")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Showing 1 of'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "session.tune").count, 1)
        snapshot("session tunes search")
        app.buttons["session.tunes.search.filter"].tap()
        XCTAssertTrue(app.buttons["filters.done"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Nights I attended"].exists)
        snapshot("session tunes filter")
        app.buttons["filters.done"].tap()

        // Logs: a tune search suggests what's been logged here, then shows its nights.
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        let logs = app.textFields["logs.search"]
        XCTAssertTrue(logs.waitForExistence(timeout: 10))
        logs.tap()
        logs.typeText("drowsy")
        let suggestion = app.buttons["logs.suggestion"].firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 10))
        suggestion.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'with Drowsy Maggie'")).firstMatch.waitForExistence(timeout: 10))
        snapshot("session logs search")
        app.buttons["logs.search.filter"].tap()
        XCTAssertTrue(app.buttons["Attended"].waitForExistence(timeout: 5))
        snapshot("session logs filter")
        app.buttons["filters.done"].tap()

        // People: the search, and members / visitors / archived and the sort behind the
        // filter. Each row says whether they're on Ceol.
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'People'")).firstMatch.tap()
        XCTAssertTrue(app.textFields["people.search"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'session.person' AND value == 'On Ceol'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'session.person' AND value == 'Not on Ceol'")).firstMatch.exists)
        snapshot("session people")
        app.buttons["people.search.filter"].tap()
        XCTAssertTrue(app.buttons["Visitors"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Regulars"].exists)
        app.buttons["Name"].tap()
        snapshot("session people filter")
        app.buttons["filters.done"].tap()
        // Sorted by name, Aisling Burke leads the members.
        let first = app.buttons.matching(identifier: "session.person").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.hasPrefix("Aisling Burke"), first.label)
        snapshot("session people by name")
    }

    /// A session's + buttons: a tune onto its list (from the catalogue, with the name the
    /// session gives it), and someone onto its people; and the Tunes search by notes.
    /// Writes to the seeded database: a rerun finds the tune already there and opens it.
    @MainActor
    func testAddingToASession() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()

        // Notes, not a name: Drowsy Maggie's second bar.
        let search = app.textFields["session.tunes.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("BABc dAFD")
        XCTAssertTrue(app.staticTexts["♪ notes match"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Drowsy Maggie"].exists)
        snapshot("session notes search")
        app.buttons["Clear"].firstMatch.tap()

        // A tune from the catalogue.
        app.buttons["session.addTune"].tap()
        let field = app.textFields["deep.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Lucy Farr")
        let result = app.buttons["deep.result"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        // The card opens its preview (the look before you add); its button adds at once.
        result.tap()
        let preview = app.buttons["preview.action"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        snapshot("add session tune")
        preview.tap()
        if app.staticTexts["Played at this session"].waitForExistence(timeout: 5) {
            // Already there from an earlier run: it opens instead.
            app.buttons["Done"].firstMatch.tap()
        } else {
            XCTAssertTrue(preview.waitForNonExistence(timeout: 10))
            // Searched to the new one.
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'session.tune' AND label CONTAINS \"Lucy Farr's\"")).firstMatch.waitForExistence(timeout: 10))
        }

        // Someone new on the People tab.
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'People'")).firstMatch.tap()
        let addPerson = app.buttons["session.addPerson"]
        XCTAssertTrue(addPerson.waitForExistence(timeout: 10))
        addPerson.tap()
        let last = "Fiddler\(Int(Date().timeIntervalSince1970) % 100000)"
        let name = app.searchFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Uitest \(last)")
        app.buttons["addPerson.new"].tap()
        let create = app.buttons["newPerson.add"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        snapshot("add session person")
        create.tap()
        XCTAssertTrue(create.waitForNonExistence(timeout: 10))
        let added = app.buttons.matching(NSPredicate(format: "identifier == 'session.person' AND label BEGINSWITH %@", "Uitest \(last)"))
        XCTAssertTrue(added.firstMatch.waitForExistence(timeout: 10))
        snapshot("session person added")
    }

    /// A person on a session's People tab opens their sheet: how often they come, and an
    /// admin's controls (archived and restored here, so the roster is as it was), and a
    /// night they came opens its log.
    @MainActor
    func testAPersonsSheet() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'People'")).firstMatch.tap()
        let sarah = app.buttons.matching(NSPredicate(format: "identifier == 'session.person' AND label BEGINSWITH \"Sarah O'Connor\"")).firstMatch
        XCTAssertTrue(sarah.waitForExistence(timeout: 10))
        sarah.tap()

        XCTAssertTrue(app.staticTexts["person.nights"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["person.relationship"].exists)
        snapshot("person sheet")
        let archive = app.buttons["person.archive"]
        XCTAssertTrue(archive.exists)
        archive.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'person.archive' AND label BEGINSWITH 'Restore'")).firstMatch.waitForExistence(timeout: 10))
        archive.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'person.archive' AND label BEGINSWITH 'Archive'")).firstMatch.waitForExistence(timeout: 10))

        let night = app.buttons["person.night"].firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 5))
        night.tap()
        XCTAssertTrue(app.buttons["night.header"].waitForExistence(timeout: 15))
        snapshot("person's night")
    }

    /// Someone on Ceol: their sheet leads to the tunes you both have, filtered and opened
    /// in the app.
    @MainActor
    func testTunesInCommon() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'People'")).firstMatch.tap()
        let sarah = app.buttons.matching(NSPredicate(format: "identifier == 'session.person' AND label BEGINSWITH \"Sarah O'Connor\"")).firstMatch
        XCTAssertTrue(sarah.waitForExistence(timeout: 10))
        sarah.tap()

        let common = app.buttons["person.commonTunes"]
        XCTAssertTrue(common.waitForExistence(timeout: 10))
        common.tap()
        XCTAssertTrue(app.staticTexts["common.count"].waitForExistence(timeout: 10))
        let tunes = app.buttons.matching(identifier: "common.tune")
        XCTAssertTrue(tunes.firstMatch.waitForExistence(timeout: 5))
        snapshot("tunes in common")

        let search = app.textFields["common.search"]
        search.tap()
        search.typeText("maggie")
        XCTAssertEqual(tunes.count, 1)
        snapshot("tunes in common searched")
        tunes.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Drowsy Maggie"].firstMatch.waitForExistence(timeout: 10))
        snapshot("tune in common")
    }

    /// Phase 3c: the Tunes tab, a tune's sheet, and the catalogue below your matches.
    @MainActor
    func testBrowsingTunes() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.tunes"].firstMatch.tap()
        let cooleys = app.buttons.containing(NSPredicate(format: "label CONTAINS \"Cooley's\"")).firstMatch
        XCTAssertTrue(cooleys.waitForExistence(timeout: 10))
        // The wordmark says where you are: no "Tunes" in the bar (the kept-payload slot
        // once rendered empty, which brought the system title back). What's there is
        // the slot's one-pixel stand-in, which carries the title as its label.
        XCTAssertLessThan(app.navigationBars.staticTexts["Tunes"].frame.width, 10)
        snapshot("tunes")
        cooleys.tap()
        XCTAssertTrue(app.buttons["sheet.notation"].waitForExistence(timeout: 20))
        snapshot("sheet")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["sheet.notation"].waitForNonExistence(timeout: 5))

        // The sort and filter drawer.
        app.buttons["tunes.search.filter"].tap()
        XCTAssertTrue(app.buttons["filters.done"].waitForExistence(timeout: 5))
        snapshot("tunes filter")
        app.buttons["filters.done"].tap()
        let search = app.textFields["tunes.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        search.typeText("maid")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Not on your list")).firstMatch.waitForExistence(timeout: 10))
        snapshot("search")
    }

    /// Phase 4a: add a catalogue tune, change it, and remove it again (so the seed
    /// data ends as it began).
    @MainActor
    func testEditingATune() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.tunes"].firstMatch.tap()
        let search = app.textFields["tunes.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        search.typeText("maid")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Not on your list")).firstMatch.waitForExistence(timeout: 10))
        let row = app.buttons.matching(identifier: "catalogue.row").firstMatch
        let name = row.staticTexts.firstMatch.label
        row.tap()

        let toLearn = app.buttons["sheet.add.want to learn"]
        XCTAssertTrue(toLearn.waitForExistence(timeout: 10))
        toLearn.tap()
        let learnSelected = app.buttons["sheet.status.want to learn"]
        XCTAssertTrue(learnSelected.waitForExistence(timeout: 10))
        XCTAssertTrue(learnSelected.isSelected)
        // The stepper reads its label and value as one: "Heard it, once".
        let heard = app.steppers["sheet.heard"]
        XCTAssertTrue(heard.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS 'once'")).firstMatch.exists
            || heard.label.contains("once"), heard.debugDescription)
        heard.buttons.element(boundBy: 1).tap()
        let twice = app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS '2 times'")).firstMatch
        XCTAssertTrue(twice.waitForExistence(timeout: 5) || heard.label.contains("2 times"), heard.debugDescription)
        app.buttons["sheet.status.learning"].tap()
        XCTAssertTrue(app.steppers["sheet.heard"].waitForNonExistence(timeout: 5))
        snapshot("edited")

        // A tag: typed as "UI Test Tag", kept as "ui-test-tag", shown as a chip.
        app.swipeUp()
        let tagInput = app.textFields["sheet.tagInput"]
        XCTAssertTrue(tagInput.waitForExistence(timeout: 5))
        tagInput.tap()
        tagInput.typeText("UI Test Tag\n")
        XCTAssertTrue(app.descendants(matching: .any)["sheet.tag.ui-test-tag"].waitForExistence(timeout: 10))
        snapshot("tagged")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.textFields["sheet.tagInput"].waitForNonExistence(timeout: 5))

        // The Tag filter offers it, and leaves only this tune.
        app.buttons["Clear"].firstMatch.tap()
        app.buttons["tunes.search.filter"].tap()
        XCTAssertTrue(app.buttons["filters.done"].waitForExistence(timeout: 5))
        app.buttons["ui-test-tag"].firstMatch.tap()
        app.buttons["filters.done"].tap()
        let listRows = app.buttons.matching(identifier: "tunes.row")
        XCTAssertTrue(listRows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(listRows.count, 1)
        XCTAssertTrue(listRows.firstMatch.label.contains(name), listRows.firstMatch.label)
        snapshot("by tag")
        app.buttons["tunes.search.filter"].tap()
        XCTAssertTrue(app.buttons["filters.clear"].waitForExistence(timeout: 5))
        app.buttons["filters.clear"].tap()
        app.buttons["filters.done"].tap()

        // Back in the sheet, the tag goes with the tune.
        search.tap()
        search.typeText("maid")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Not on your list")).firstMatch.waitForExistence(timeout: 10))
        app.buttons.matching(identifier: "tunes.row").containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.tap()
        XCTAssertTrue(app.buttons["sheet.remove"].waitForExistence(timeout: 10))
        app.swipeUp()
        app.buttons["sheet.remove"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Remove' AND identifier != 'sheet.remove'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["sheet.remove"].waitForNonExistence(timeout: 10))
        // Back in the catalogue, not on the list: searched again, since the last search
        // ran while the tune was on the list.
        app.buttons["Clear"].firstMatch.tap()
        search.tap()
        search.typeText("maid")
        XCTAssertTrue(
            app.buttons.matching(identifier: "catalogue.row").containing(NSPredicate(format: "label == %@", name)).firstMatch
                .waitForExistence(timeout: 10))
    }

    /// Phase 4b: Admin opens the web in a Safari view, already signed in.
    @MainActor
    func testAdminOpensTheWebSignedIn() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.me"].firstMatch.tap()
        let admin = app.buttons["me.admin"]
        XCTAssertTrue(admin.waitForExistence(timeout: 10))
        // Below the Account rows now: scroll it clear of the tab bar first.
        app.swipeUp()
        admin.tap()
        // The web's own page, not its login form.
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.waitForExistence(timeout: 20))
        let people = web.links.containing(NSPredicate(format: "label CONTAINS 'People'")).firstMatch
        XCTAssertTrue(people.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(web.secureTextFields.firstMatch.exists, "landed on the login form")
        // The app's tab bar is the navigation; the web leaves its own out here.
        XCTAssertFalse(web.links["Sessions"].exists && web.links["Me"].exists, "the web's tab bar is showing")
        snapshot("admin")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(admin.waitForExistence(timeout: 10))
    }

    /// Phase 4c: join a session you don't belong to, change your role, add a night,
    /// and leave again. The night stays (nights aren't yours to delete); the seed is
    /// refreshed by the next test-DB reseed.
    @MainActor
    func testJoiningASessionAndAddingANight() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let filter = app.buttons["sessions.search.filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        filter.tap()
        // Everyone's sessions (the status stays Active).
        let everyones = app.buttons["All"].firstMatch
        XCTAssertTrue(everyones.waitForExistence(timeout: 5))
        everyones.tap()
        app.buttons["filters.done"].tap()
        let boston = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Boston Celtic Session'")).firstMatch
        XCTAssertTrue(boston.waitForExistence(timeout: 10))
        boston.tap()
        // The session's details (and the role pill) fold under its band: open them.
        let band = app.buttons["session.band"]
        XCTAssertTrue(band.waitForExistence(timeout: 10))
        band.tap()

        let join = app.buttons["session.join"]
        let role = app.buttons["session.role"]
        // A run that failed partway may have left us a member: leave first.
        if role.waitForExistence(timeout: 5) {
            role.tap()
            app.buttons["role.leave"].tap()
            app.buttons.matching(NSPredicate(format: "label == 'Leave' AND identifier != 'role.leave'")).firstMatch.tap()
        }
        XCTAssertTrue(join.waitForExistence(timeout: 10))
        join.tap()
        let visiting = app.buttons["Just visiting"]
        XCTAssertTrue(visiting.waitForExistence(timeout: 5))
        visiting.tap()
        XCTAssertTrue(role.waitForExistence(timeout: 10))
        XCTAssertTrue(role.label.contains("Visitor"), role.label)
        snapshot("joined")

        role.tap()
        let member = app.buttons["I attend this session"].firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 5))
        member.tap()
        app.buttons["role.save"].tap()
        XCTAssertTrue(app.buttons["role.save"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(role.label.contains("Member"), role.label)

        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        let addNight = app.buttons["session.addNight"]
        XCTAssertTrue(addNight.waitForExistence(timeout: 10))
        addNight.tap()
        let add = app.buttons["night.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        snapshot("add night")
        add.tap()
        // Straight to the new night's log.
        XCTAssertTrue(app.staticTexts["No tunes logged yet."].waitForExistence(timeout: 10))
        snapshot("new night")
        app.navigationBars.buttons.firstMatch.tap()

        XCTAssertTrue(role.waitForExistence(timeout: 10))
        role.tap()
        app.buttons["role.leave"].tap()
        let leave = app.buttons.matching(NSPredicate(format: "label == 'Leave' AND identifier != 'role.leave'")).firstMatch
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        leave.tap()
        XCTAssertTrue(app.buttons["session.join"].waitForExistence(timeout: 10))
    }

    /// Phase 4d: add a session by hand (no thesession.org call), with a weekly schedule,
    /// and land on its page. Each run's name is new, so a second run isn't refused as a
    /// taken path; the test-DB reseed clears them (paths 'uitest-town/ui-test-session-*').
    @MainActor
    func testAddingASessionByHand() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let add = app.buttons["sessions.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let manual = app.buttons["addSession.manual"]
        XCTAssertTrue(manual.waitForExistence(timeout: 10))
        manual.tap()

        func type(_ id: String, _ text: String) {
            let f = app.textFields[id]
            XCTAssertTrue(f.waitForExistence(timeout: 5), id)
            f.tap()
            f.typeText(text)
        }
        let n = Int.random(in: 1000...9999)
        type("details.name", "UI Test Session \(n)")
        type("details.city", "UITest Town")
        type("details.state", "TX")
        type("details.country", "USA")
        // The path is made from the city and name as the web makes it.
        XCTAssertTrue(app.staticTexts["ceol.io/sessions/uitest-town/ui-test-session-\(n)"].exists)

        app.keyboards.buttons["Return"].firstMatch.tap()
        let repeats = app.buttons["details.repeats"]
        XCTAssertTrue(repeats.waitForExistence(timeout: 5))
        repeats.tap()
        let weekly = app.buttons["Weekly"].firstMatch
        XCTAssertTrue(weekly.waitForExistence(timeout: 5))
        weekly.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Tuesdays from 7pm-10pm'")).firstMatch
            .waitForExistence(timeout: 5))
        snapshot("details")

        app.buttons["details.save"].tap()
        // Straight to the new session's page, as its admin (in the details under its band).
        let band = app.buttons["session.band"]
        XCTAssertTrue(band.waitForExistence(timeout: 15), app.debugDescription)
        band.tap()
        let role = app.buttons["session.role"]
        XCTAssertTrue(role.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(role.label.contains("Admin"), role.label)
        XCTAssertTrue(app.staticTexts["Tuesdays from 7:00pm-10:00pm"].exists || app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS 'Tuesdays'")).firstMatch.exists)
        snapshot("created")
    }

    /// The + on Tunes: search the catalogue, add a tune at once as To Learn, open it,
    /// and remove it again.
    @MainActor
    func testAddingATuneFromThePlus() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.tunes"].firstMatch.tap()
        let plus = app.buttons["tunes.add"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let query = app.textFields["deep.field"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        query.typeText("kisco")
        let quickAdd = app.buttons["deep.quick"].firstMatch
        XCTAssertTrue(quickAdd.waitForExistence(timeout: 10))
        quickAdd.tap()
        XCTAssertTrue(app.images["On your list"].firstMatch.waitForExistence(timeout: 10)
            || app.otherElements["On your list"].firstMatch.exists || app.descendants(matching: .any)["On your list"].exists)
        snapshot("add a tune")
        // The card's preview, then its button, open the tune's sheet (already added: its status shows).
        app.buttons["deep.result"].firstMatch.tap()
        let preview = app.buttons["preview.action"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.tap()
        let learn = app.buttons["sheet.status.want to learn"]
        XCTAssertTrue(learn.waitForExistence(timeout: 10))
        XCTAssertTrue(learn.isSelected)
        app.swipeUp()
        app.buttons["sheet.remove"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Remove' AND identifier != 'sheet.remove'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["sheet.remove"].waitForNonExistence(timeout: 10))
    }

    /// A tune Ceol doesn't hold: the add sheet asks thesession.org by itself (no
    /// "Search on thesession.org" tap), and its card's preview adds it (the server
    /// imports it) as To Learn and opens its sheet. Needs network; the import stays in
    /// the local database, so a second run is skipped until `make seed-test-db`.
    @MainActor
    func testAddingATuneOnlyTheSessionHas() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let local = try await api.get("/api/tunes/deep-search?q=gander%20in%20the%20pratie&scope=mine")
        if let rs = local["results"] as? [[String: Any]], !rs.isEmpty {
            throw XCTSkip("Ceol already holds the Gander In The Pratie Hole: reseed (make seed-test-db) to run this again.")
        }
        let app = launch()
        signIn(app)
        app.buttons["tab.tunes"].firstMatch.tap()
        let plus = app.buttons["tunes.add"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        let query = app.textFields["deep.field"]
        XCTAssertTrue(query.waitForExistence(timeout: 10))
        query.tap()
        query.typeText("gander in the pratie")
        let remote = app.buttons["deep.remote"].firstMatch
        XCTAssertTrue(remote.waitForExistence(timeout: 20), "thesession.org's tunes come without a tap")
        XCTAssertFalse(app.buttons["deep.thesession"].exists)
        snapshot("add a tune from thesession.org")
        remote.tap()
        let preview = app.buttons["preview.action"]
        XCTAssertTrue(preview.waitForExistence(timeout: 20))
        preview.tap()
        let learn = app.buttons["sheet.status.want to learn"]
        XCTAssertTrue(learn.waitForExistence(timeout: 20))
        XCTAssertTrue(learn.isSelected)
        snapshot("added from thesession.org")
        app.swipeUp()
        app.buttons["sheet.remove"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Remove' AND identifier != 'sheet.remove'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["sheet.remove"].waitForNonExistence(timeout: 10))
    }

    /// Home's Learning box opens Tunes, filtered to the tunes you're learning.
    @MainActor
    func testHomeLearningOpensTunes() throws {
        let app = launch()
        signIn(app)
        let learning = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'Learning'")).matching(
            NSPredicate(format: "identifier != 'tab.tunes'")).firstMatch
        app.swipeUp()
        XCTAssertTrue(learning.waitForExistence(timeout: 10))
        learning.tap()
        let segment = app.segmentedControls.buttons["Learning"]
        XCTAssertTrue(segment.waitForExistence(timeout: 10))
        XCTAssertTrue(segment.isSelected)
    }

    /// Lists scroll clear of the tab bar: at rest after scrolling to the end, the last
    /// row sits above the bar (it came to rest under it).
    @MainActor
    func testListsEndAboveTheTabBar() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.tunes"].firstMatch.tap()
        let last = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Rights Of Man'")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        for _ in 0..<3 { app.swipeUp() }
        sleep(1)
        let bar = app.buttons["tab.home"].firstMatch.frame.minY - 6
        snapshot("tunes end")
        XCTAssertLessThanOrEqual(last.frame.maxY, bar, "the last tune rests under the tab bar")

        app.buttons["tab.me"].firstMatch.tap()
        let signOut = app.buttons["me.signout"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 10))
        for _ in 0..<3 { app.swipeUp() }
        sleep(1)
        snapshot("me end")
        XCTAssertLessThanOrEqual(signOut.frame.maxY, bar, "Log Out rests under the tab bar")
    }

    /// Share: the pane with a QR code and this screen's address; with a tune's drawer
    /// up, Share (still in reach above it) offers that tune.
    @MainActor
    func testSharingAScreenAndATune() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.tunes"].firstMatch.tap()
        // Share is in the top bar's "⋯", with Report.
        let menu = app.buttons["page.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let share = app.buttons["share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        XCTAssertTrue(app.images["share.qr"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["share.url"].label.hasSuffix("/my-tunes"), app.staticTexts["share.url"].label)
        snapshot("share")
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.images["share.qr"].waitForNonExistence(timeout: 5))

        app.buttons.containing(NSPredicate(format: "label CONTAINS \"Cooley's\"")).firstMatch.tap()
        XCTAssertTrue(app.buttons["sheet.notation"].waitForExistence(timeout: 20))
        snapshot("drawer below the bar")
        // Tapped where it is on screen: behind a sheet, accessibility calls it hidden
        // even though the drawer stops below the bar and the tap gets through.
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["share"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["share"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["share.url"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["share.url"].label.contains("thesession.org/tunes/"), app.staticTexts["share.url"].label)
    }

    /// Report (App Store guideline 1.2): in the "⋯" on every screen, a form about that
    /// screen. Not sent: a local server's email is real.
    @MainActor
    func testReportingAScreen() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let menu = app.buttons["page.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        let report = app.buttons["report"].firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let send = app.buttons["report.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled, "nothing chosen yet")
        app.buttons["report.other"].tap()
        XCTAssertFalse(send.isEnabled, "Something else needs a few words")
        app.buttons["report.offensive"].tap()
        XCTAssertTrue(send.isEnabled)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label ENDSWITH \"/sessions\"")).firstMatch.exists)
        snapshot("report")
    }

    /// Phase 5a: a night shows what another client logs, live. The test is the other
    /// client: it signs in over the API and adds a tune to the night the app has open,
    /// then removes it again.
    @MainActor
    func testANightUpdatesLive() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let nights = try await api.get("/api/sessions/austin/mueller/logs")
        let years = (nights["sorted_years"] as? [Any])?.compactMap { "\($0)" } ?? []
        let byYear = nights["instances_by_year"] as? [String: [[String: Any]]] ?? [:]
        let newest = try XCTUnwrap(years.first.flatMap { byYear[$0]?.first })
        let instanceID = try XCTUnwrap(newest["session_instance_id"] as? Int)

        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        showAllNights(app)
        let night = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[0-9]+ tunes?.*'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        night.tap()
        let status = app.descendants(matching: .any)["night.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let live = NSPredicate(format: "label CONTAINS 'Live'")
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: live, object: status)], timeout: 15)

        let name = "Live Test Reel \(Int.random(in: 1000...9999))"
        let added = try await api.post("/api/live/instances/\(instanceID)/ops", [
            "op_id": UUID().uuidString.lowercased(), "op_type": "add_tune", "name": name,
        ])
        let recordID = (added["record"] as? [String: Any])?["session_instance_tune_id"] as? Int
        XCTAssertTrue(labelled(app, name).waitForExistence(timeout: 10), "the tune didn't arrive live")
        snapshot("night live")
        if let recordID {
            _ = try await api.post("/api/live/instances/\(instanceID)/ops", [
                "op_id": UUID().uuidString.lowercased(), "op_type": "remove_tune", "record_id": recordID,
            ])
            XCTAssertTrue(labelled(app, name).waitForNonExistence(timeout: 10), "the removal didn't arrive live")
        }
    }

    /// Phase 5b.1: logging a night. Two tunes go in (shown at once, then saved), the set
    /// is split between them from the ↑ pill's seam, and then joined; one tune is swiped
    /// away and the other removed from its row. The server is checked after each step,
    /// and what's left is cleaned up.
    @MainActor
    func testLoggingANight() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let nights = try await api.get("/api/sessions/austin/mueller/logs")
        let years = (nights["sorted_years"] as? [Any])?.compactMap { "\($0)" } ?? []
        let byYear = nights["instances_by_year"] as? [String: [[String: Any]]] ?? [:]
        let newest = try XCTUnwrap(years.first.flatMap { byYear[$0]?.first })
        let instanceID = try XCTUnwrap(newest["session_instance_id"] as? Int)
        func records() async throws -> [[String: Any]] {
            let b = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
            return ((b["records"] as? [[String: Any]]) ?? [])
                .filter { ($0["deleted"] as? Bool) != true }
                .sorted { ($0["order_position"] as? String ?? "") < ($1["order_position"] as? String ?? "") }
        }
        func waitFor(_ what: String, _ check: ([[String: Any]]) -> Bool) async throws {
            for _ in 0..<40 {
                if check(try await records()) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("the server never showed: \(what)")
        }
        let before = try await records().compactMap { $0["session_instance_tune_id"] as? Int }

        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        showAllNights(app)
        let night = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[0-9]+ tunes?.*'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        night.tap()
        let status = app.descendants(matching: .any)["night.status"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        await fulfillment(
            of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Live'"), object: status)], timeout: 15)

        editLog(app)
        let input = app.textFields["log.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["tab.home"].exists, "the tab bar gives way to the composer")
        // A closed log starts a new set; an open one would need End set first.
        if app.buttons["log.endSet"].exists { app.buttons["log.endSet"].tap() }

        let n = Int.random(in: 1000...9999)
        let first = "Edit Test Jig \(n)"
        let second = "Edit Test Reel \(n)"
        input.tap()
        input.typeText(first + "\n")
        input.typeText(second)
        app.buttons["log.commit"].tap()
        XCTAssertTrue(app.staticTexts[first].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[second].waitForExistence(timeout: 5))
        try await waitFor("both tunes, in order, in one set") { rs in
            let names = rs.map { ($0["record_type"] as? String) == "break" ? "|" : ($0["name"] as? String ?? "") }
            guard let i = names.firstIndex(of: first) else { return false }
            return i + 1 < names.count && names[i + 1] == second
        }
        snapshot("logged two")

        // Select the second tune, insert above it: the seam between them, with Split.
        app.staticTexts[second].tap()
        XCTAssertTrue(app.buttons["row.insertAbove"].waitForExistence(timeout: 3))
        snapshot("selected")
        app.buttons["row.insertAbove"].tap()
        XCTAssertTrue(app.buttons["seam.split"].waitForExistence(timeout: 3))
        app.buttons["seam.split"].tap()
        try await waitFor("a break between them") { rs in
            let names = rs.map { ($0["record_type"] as? String) == "break" ? "|" : ($0["name"] as? String ?? "") }
            guard let i = names.firstIndex(of: first) else { return false }
            return i + 2 < names.count && names[i + 1] == "|" && names[i + 2] == second
        }
        snapshot("split")
        // The same spot now joins them again.
        XCTAssertTrue(app.buttons["seam.join"].waitForExistence(timeout: 3))
        app.buttons["seam.join"].tap()
        try await waitFor("the break gone") { rs in
            let names = rs.map { ($0["record_type"] as? String) == "break" ? "|" : ($0["name"] as? String ?? "") }
            guard let i = names.firstIndex(of: first) else { return false }
            return i + 1 < names.count && names[i + 1] == second
        }

        // Swipe one away (the row, not its name: a swipe travels with the element's
        // width, and the name wraps beside the "unlinked" badge, too narrow to reach the
        // threshold); remove the other from its row.
        app.descendants(matching: .any).matching(identifier: "log.row")
            .containing(NSPredicate(format: "label == %@", second)).firstMatch.swipeLeft()
        XCTAssertTrue(app.staticTexts[second].waitForNonExistence(timeout: 5))
        app.staticTexts[first].tap()
        XCTAssertTrue(app.buttons["row.remove"].waitForExistence(timeout: 3))
        app.buttons["row.remove"].tap()
        XCTAssertTrue(app.staticTexts[first].waitForNonExistence(timeout: 5))
        try await waitFor("both removed") { rs in !rs.contains { ($0["name"] as? String) == first || ($0["name"] as? String) == second } }

        app.buttons["night.done"].tap()
        XCTAssertTrue(app.buttons["night.done"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tab.home"].waitForExistence(timeout: 3))

        // Leave the night as it was: drop any break this test added.
        for r in try await records() where (r["record_type"] as? String) == "break" {
            if let id = r["session_instance_tune_id"] as? Int, !before.contains(id) {
                _ = try await api.post("/api/live/instances/\(instanceID)/ops", [
                    "op_id": UUID().uuidString.lowercased(), "op_type": "set_break", "action": "remove", "record_id": id,
                ])
            }
        }
    }

    /// Phase 5b.2: select mode. Three tunes are put on the night over the API; in the
    /// app the last is dragged by its handle to between the first two, two are deleted
    /// and brought back with Undo, one is copied and pasted, and a set's starter is set
    /// from its tray. The server is checked after each, and everything is cleaned up.
    @MainActor
    func testSelectModeMovesDeletesAndPastes() async throws {
        let api = try await TestAPI.signedIn(server: server)
        // A night of its own: the shared newest night collects other tests' leftovers,
        // and a long log puts the drag near the bottom edge, where holding scrolls it.
        let date = String(format: "2013-%02d-%02d", Int.random(in: 1...12), Int.random(in: 1...28))
        let made = try await api.post("/api/sessions/austin/mueller/add_instance", ["date": date])
        let instanceID = try XCTUnwrap(made["session_instance_id"] as? Int, "\(made)")
        addTeardownBlock { _ = try? await api.delete("/api/sessions/austin/mueller/\(date)/delete") }
        let opsPath = "/api/live/instances/\(instanceID)/ops"
        func op(_ body: [String: Any]) async throws -> [String: Any] {
            try await api.post(opsPath, body.merging(["op_id": UUID().uuidString.lowercased()]) { a, _ in a })
        }
        func live() async throws -> [[String: Any]] {
            let b = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
            return ((b["records"] as? [[String: Any]]) ?? [])
                .filter { ($0["deleted"] as? Bool) != true }
                .sorted { ($0["order_position"] as? String ?? "") < ($1["order_position"] as? String ?? "") }
        }
        let n = Int.random(in: 1000...9999)
        let (a, b, c) = ("Sel Alpha \(n)", "Sel Bravo \(n)", "Sel Charlie \(n)")
        func ours(_ rs: [[String: Any]]) -> [String] {
            rs.compactMap { $0["name"] as? String }.filter { $0.hasSuffix(" \(n)") }
        }
        func waitFor(_ what: String, _ check: ([[String: Any]]) -> Bool) async throws {
            for _ in 0..<40 {
                if check(try await live()) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("the server never showed: \(what) — it has \(ours(try await live()))")
        }
        let before = try await live().compactMap { $0["session_instance_tune_id"] as? Int }
        let wasHere = Set(((try await api.get("/api/live/instances/\(instanceID)/people")["people"] as? [[String: Any]]) ?? [])
            .filter { ($0["attending"] as? Bool) == true }.compactMap { $0["person_id"] as? Int })
        // A set of our own at the end.
        if let last = try await live().last, (last["record_type"] as? String) == "tune" {
            _ = try await op(["op_type": "set_break", "action": "insert", "after_record_id": NSNull()])
        }
        for name in [a, b, c] { _ = try await op(["op_type": "add_tune", "name": name]) }
        addTeardownBlock {
            await Self.clearAdded(api, instanceID, keeping: Set(before))
            await Self.checkOutAdded(api, instanceID, keeping: wasHere)
        }
        try await selectModeSteps(a, b, c, waitFor: waitFor, ours: ours)
    }

    /// Check out whoever was checked in since `keeping` was taken (a teardown block).
    static func checkOutAdded(_ api: TestAPI, _ instanceID: Int, keeping: Set<Int>) async {
        let now = (try? await api.get("/api/live/instances/\(instanceID)/people")["people"] as? [[String: Any]]) ?? []
        for p in now where (p["attending"] as? Bool) == true {
            if let id = p["person_id"] as? Int, !keeping.contains(id) {
                _ = try? await api.post("/api/live/instances/\(instanceID)/ops",
                                        ["op_id": UUID().uuidString.lowercased(), "op_type": "attendance_remove", "person_id": id])
            }
        }
    }

    @MainActor
    private func selectModeSteps(
        _ a: String, _ b: String, _ c: String,
        waitFor: (String, ([[String: Any]]) -> Bool) async throws -> Void,
        ours: @escaping ([[String: Any]]) -> [String]
    ) async throws {
        let app = launch()
        signIn(app)
        let item = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Finish logging' AND label CONTAINS '2013'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        editLog(app)
        XCTAssertTrue(app.staticTexts[c].waitForExistence(timeout: 10))
        nightMenu(app, "night.select")
        XCTAssertTrue(app.descendants(matching: .any)["select.count"].waitForExistence(timeout: 3))

        // Drag Charlie by its handle to between Alpha and Bravo.
        let row = app.descendants(matching: .any).matching(identifier: "select.row")
            .containing(NSPredicate(format: "label == %@", c)).firstMatch
        let grab = row.descendants(matching: .any)["row.grab"]
        XCTAssertTrue(grab.waitForExistence(timeout: 3))
        let alpha = app.staticTexts[a]
        let bravo = app.staticTexts[b]
        let gap = (alpha.frame.maxY + bravo.frame.minY) / 2
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = grab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = origin.withOffset(CGVector(dx: grab.frame.midX, dy: gap))
        from.press(forDuration: 0.5, thenDragTo: to, withVelocity: 300, thenHoldForDuration: 0.4)
        try await waitFor("Charlie between Alpha and Bravo") { ours($0) == [a, c, b] }
        snapshot("moved")

        // Delete two, then Undo.
        app.staticTexts[a].tap()
        app.staticTexts[b].tap()
        XCTAssertEqual(app.descendants(matching: .any)["select.count"].label, "2 selected")
        app.buttons["select.delete"].tap()
        XCTAssertTrue(app.staticTexts[a].waitForNonExistence(timeout: 5))
        try await waitFor("Alpha and Bravo deleted") { ours($0) == [c] }
        XCTAssertTrue(app.buttons["toast.undo"].waitForExistence(timeout: 3))
        snapshot("undo")
        app.buttons["toast.undo"].tap()
        XCTAssertTrue(app.staticTexts[a].waitForExistence(timeout: 5))
        try await waitFor("Alpha and Bravo back") { ours($0) == [a, c, b] }

        // Copy Charlie, paste it (at the cursor: after the moved tune).
        app.staticTexts[c].tap()
        app.buttons["select.copy"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["toast.flash"].waitForExistence(timeout: 3))
        app.buttons["select.paste"].tap()
        try await waitFor("a second Charlie") { ours($0).filter { $0 == c }.count == 2 }

        // Set the starter from the set's tray, where the session tracks starters.
        app.buttons["select.done"].tap()
        let label = app.descendants(matching: .any).matching(identifier: "set.label").allElementsBoundByIndex.last
        if let label, label.exists {
            label.tap()
            let starter = app.buttons["tray.starter"]
            if starter.waitForExistence(timeout: 3) {
                starter.tap()
                let person = app.buttons.matching(identifier: "people.person").firstMatch
                XCTAssertTrue(person.waitForExistence(timeout: 10))
                snapshot("starter picker")
                person.tap()
                try await waitFor("a starter on our set") { rs in
                    rs.contains { ($0["name"] as? String) == c && !($0["started_by_person_id"] is NSNull) && $0["started_by_person_id"] != nil }
                }
            }
        }
        app.buttons["night.done"].tap()
    }

    /// Phase 5c: finding tunes as you type. A name the session knows logs at once; "maid"
    /// shows several and one is tapped; Enter on "maid" once the answer is in asks which,
    /// and the first choice is taken; a name nothing matches logs unlinked, and is then
    /// edited and relinked from the suggestions; deep search logs a tune from its sheet.
    /// Each lands on the server as expected; everything added is removed after.
    @MainActor
    func testFindingTunesAsYouType() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let nights = try await api.get("/api/sessions/austin/mueller/logs")
        let years = (nights["sorted_years"] as? [Any])?.compactMap { "\($0)" } ?? []
        let byYear = nights["instances_by_year"] as? [String: [[String: Any]]] ?? [:]
        let newest = try XCTUnwrap(years.first.flatMap { byYear[$0]?.first })
        let instanceID = try XCTUnwrap(newest["session_instance_id"] as? Int)
        func live() async throws -> [[String: Any]] {
            let b = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
            return ((b["records"] as? [[String: Any]]) ?? [])
                .filter { ($0["deleted"] as? Bool) != true }
                .sorted { ($0["order_position"] as? String ?? "") < ($1["order_position"] as? String ?? "") }
        }
        let before = Set(try await live().compactMap { $0["session_instance_tune_id"] as? Int })
        func added() async throws -> [[String: Any]] {
            try await live().filter { ($0["record_type"] as? String) == "tune" && !before.contains($0["session_instance_tune_id"] as? Int ?? -1) }
        }
        func waitFor(_ what: String, _ check: ([[String: Any]]) -> Bool) async throws {
            for _ in 0..<40 {
                if check(try await added()) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("the server never showed: \(what) — added: \(try await added().map { "\($0["name"] ?? "?") #\($0["tune_id"] ?? "-")" })")
        }
        func linked(_ rs: [[String: Any]], _ name: String) -> Bool {
            rs.contains { ($0["name"] as? String) == name && $0["tune_id"] is Int }
        }
        addTeardownBlock { await Self.clearAdded(api, instanceID, keeping: before) }
        try await findingSteps(waitFor: waitFor, linked: linked)
    }

    /// Remove every row added to a night since `keeping` was taken (a teardown block, so
    /// it runs even when a failed tap stops the test).
    static func clearAdded(_ api: TestAPI, _ instanceID: Int, keeping: Set<Int>) async {
        func rows() async -> [[String: Any]] {
            let b = (try? await api.get("/api/live/instances/\(instanceID)/bootstrap")) ?? [:]
            return ((b["records"] as? [[String: Any]]) ?? []).filter { ($0["deleted"] as? Bool) != true }
        }
        let ops = "/api/live/instances/\(instanceID)/ops"
        let tunes = await rows().filter { ($0["record_type"] as? String) == "tune" }
            .compactMap { $0["session_instance_tune_id"] as? Int }.filter { !keeping.contains($0) }
        if !tunes.isEmpty {
            _ = try? await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "remove_tunes", "record_ids": tunes])
        }
        for r in await rows() where (r["record_type"] as? String) == "break" {
            if let id = r["session_instance_tune_id"] as? Int, !keeping.contains(id) {
                _ = try? await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "set_break", "action": "remove", "record_id": id])
            }
        }
    }

    @MainActor
    private func findingSteps(
        waitFor: (String, ([[String: Any]]) -> Bool) async throws -> Void,
        linked: @escaping ([[String: Any]], String) -> Bool
    ) async throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        showAllNights(app)
        let night = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[0-9]+ tunes?.*'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        night.tap()
        editLog(app)
        let input = app.textFields["log.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        // A set of our own (an open set could merge a repeated tune), and the vocabulary.
        if app.buttons["log.endSet"].exists { app.buttons["log.endSet"].tap() }
        try await Task.sleep(for: .seconds(1.5))

        // A name the session knows: logged, linked, at once.
        input.tap()
        input.typeText("drowsy maggie\n")
        try await waitFor("Drowsy Maggie, linked") { linked($0, "Drowsy Maggie") }

        // Several match: tap one.
        input.typeText("maid")
        let sligo = app.buttons.matching(identifier: "suggest.row").containing(NSPredicate(format: "label CONTAINS 'Sligo Maid'")).firstMatch
        XCTAssertTrue(sligo.waitForExistence(timeout: 5))
        snapshot("suggestions")
        sligo.tap()
        try await waitFor("Sligo Maid, linked") { linked($0, "Sligo Maid, The") }

        // Enter once the answer is in, with several and none exact: choose.
        input.typeText("maid")
        XCTAssertTrue(sligo.waitForExistence(timeout: 5))
        try await Task.sleep(for: .milliseconds(600))
        app.buttons["log.commit"].tap()
        let asIs = app.buttons["suggest.asIs"]
        XCTAssertTrue(asIs.waitForExistence(timeout: 5), "several matches should ask which")
        snapshot("ambiguous")
        let first = app.buttons.matching(identifier: "suggest.row").containing(NSPredicate(format: "label CONTAINS 'Maid Behind'")).firstMatch
        first.tap()
        try await waitFor("Maid Behind The Bar, linked") { linked($0, "Maid Behind The Bar, The") }

        // Nothing matches: unlinked. Then edit it and relink from the suggestions.
        let odd = "Zzqx Unknown \(Int.random(in: 1000...9999))"
        input.typeText(odd + "\n")
        try await waitFor("the unmatched name, unlinked") { rs in rs.contains { ($0["name"] as? String) == odd && $0["tune_id"] is NSNull } }
        XCTAssertTrue(app.staticTexts[odd].waitForExistence(timeout: 5))
        app.staticTexts[odd].tap()
        XCTAssertTrue(app.buttons["row.edit"].waitForExistence(timeout: 3))
        app.buttons["row.edit"].tap()
        XCTAssertTrue(app.buttons["edit.cancel"].waitForExistence(timeout: 3))
        app.buttons["Clear entry"].tap()
        input.typeText("banish")
        let banish = app.buttons.matching(identifier: "suggest.row").containing(NSPredicate(format: "label CONTAINS 'Banish Misfortune'")).firstMatch
        XCTAssertTrue(banish.waitForExistence(timeout: 5))
        snapshot("editing")
        banish.tap()
        try await waitFor("the unmatched row relinked") { linked($0, "Banish Misfortune") }

        // Deep search.
        input.typeText("silver")
        XCTAssertTrue(app.buttons["log.search"].waitForExistence(timeout: 3))
        app.buttons["log.search"].tap()
        let card = app.buttons.matching(identifier: "deep.result").containing(NSPredicate(format: "label CONTAINS 'Silver Spear'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        snapshot("deep search")
        // The card opens its preview; Log This Tune logs it (the ＋ rail would log at once).
        card.tap()
        let preview = app.buttons["preview.action"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        snapshot("deep search preview")
        preview.tap()
        try await waitFor("Silver Spear from deep search") { linked($0, "Silver Spear, The") }
        app.buttons["night.done"].tap()
    }

    /// Phase 5d: logging without a connection. Offline, two tunes are logged and an
    /// existing one is renamed: all three wait on the phone, marked, and the server has
    /// none of them. The app is quit and reopened, still offline: they're still there.
    /// Meanwhile someone else removes the renamed tune. Back online, the two tunes arrive
    /// in order, and the rename is refused and listed for review.
    @MainActor
    func testLoggingOffline() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let nights = try await api.get("/api/sessions/austin/mueller/logs")
        let years = (nights["sorted_years"] as? [Any])?.compactMap { "\($0)" } ?? []
        let byYear = nights["instances_by_year"] as? [String: [[String: Any]]] ?? [:]
        let newest = try XCTUnwrap(years.first.flatMap { byYear[$0]?.first })
        let instanceID = try XCTUnwrap(newest["session_instance_id"] as? Int)
        let opsPath = "/api/live/instances/\(instanceID)/ops"
        func live() async throws -> [[String: Any]] {
            let b = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
            return ((b["records"] as? [[String: Any]]) ?? []).filter { ($0["deleted"] as? Bool) != true }
                .sorted { ($0["order_position"] as? String ?? "") < ($1["order_position"] as? String ?? "") }
        }
        let before = Set(try await live().compactMap { $0["session_instance_tune_id"] as? Int })
        addTeardownBlock { await Self.clearAdded(api, instanceID, keeping: before) }
        let n = Int.random(in: 1000...9999)
        let (target, one, two, renamed) = ("Off Target \(n)", "Off One \(n)", "Off Two \(n)", "Off Renamed \(n)")
        // A set of our own, holding the tune that will be renamed.
        _ = try await api.post(opsPath, ["op_id": UUID().uuidString.lowercased(), "op_type": "set_break", "action": "insert", "after_record_id": NSNull()])
        let added = try await api.post(opsPath, ["op_id": UUID().uuidString.lowercased(), "op_type": "add_tune", "name": target, "no_match": true])
        let targetID = try XCTUnwrap((added["record"] as? [String: Any])?["session_instance_tune_id"] as? Int)

        let hooks = ["-CeolTestHooks", "YES"]
        var app = launch(extra: hooks)
        signIn(app)
        openNewestMuellerNight(app)
        editLog(app)
        let input = app.textFields["log.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))

        // No signal.
        app.switches["debug.offline"].firstMatch.tap()
        let status = app.descendants(matching: .any)["night.status"]
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Offline'"), object: status)], timeout: 5)
        input.tap()
        input.typeText(one + "\n")
        input.typeText(two + "\n")
        XCTAssertTrue(app.staticTexts[two].waitForExistence(timeout: 5))
        // Rename the existing tune.
        app.staticTexts[target].tap()
        XCTAssertTrue(app.buttons["row.edit"].waitForExistence(timeout: 3))
        app.buttons["row.edit"].tap()
        app.buttons["Clear entry"].tap()
        input.typeText(renamed)
        app.buttons["log.commit"].tap()
        XCTAssertTrue(app.staticTexts[renamed].waitForExistence(timeout: 5))
        let banner = app.staticTexts["queued.banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertTrue(banner.label.contains("3 changes queued"), banner.label)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "row.offline").count, 2)
        snapshot("offline queue")
        var names = try await live().compactMap { $0["name"] as? String }
        XCTAssertFalse(names.contains(one), "nothing should reach the server offline")

        // Quit and come back, still offline: the queue is still there.
        app.terminate()
        app = launch(reset: false, extra: hooks + ["-CeolStartOffline", "YES"])
        openNewestMuellerNight(app)
        XCTAssertTrue(labelled(app, two).waitForExistence(timeout: 10), "the saved copy should show")
        XCTAssertTrue(app.staticTexts["queued.banner"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["queued.banner"].label.contains("3 changes queued"))

        // Someone else removes the tune that was renamed.
        _ = try await api.post(opsPath, ["op_id": UUID().uuidString.lowercased(), "op_type": "remove_tune", "record_id": targetID])

        // Signal again.
        app.switches["debug.offline"].firstMatch.tap()
        XCTAssertTrue(app.buttons["review.ok"].waitForExistence(timeout: 15), "the refused rename should be listed")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Edit “\(renamed)” — it had already been removed")).firstMatch.exists)
        snapshot("review")
        app.buttons["review.ok"].tap()
        for _ in 0..<20 {
            names = try await live().compactMap { $0["name"] as? String }
            if names.contains(two) { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let ours = names.filter { $0.hasSuffix(" \(n)") }
        XCTAssertEqual(ours, [one, two], "both queued tunes, in order, and the removed one stays removed")
        XCTAssertFalse(app.staticTexts["queued.banner"].exists)
        // And on screen: the removed tune isn't brought back by undoing the refused rename.
        XCTAssertTrue(labelled(app, two).exists)
        XCTAssertFalse(labelled(app, target).exists, "the tune someone else removed came back")
        XCTAssertFalse(labelled(app, renamed).exists)
    }

    /// Sessions → Mueller → Logs → a seeded night by its tune count (tonight's,
    /// auto-created and first in the list, reads "0 tunes"): the completed night of
    /// 2026-01-27 ("10 tunes logged") or the open one of 2025-03-27 ("83 tunes logged").
    @MainActor
    private func openMuellerNight(_ app: XCUIApplication, tunes: String, live: Bool) async {
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        showAllNights(app)
        let night = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", tunes)).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        night.tap()
        XCTAssertTrue(app.buttons["night.menu"].waitForExistence(timeout: 15))
        if live {
            let status = app.descendants(matching: .any)["night.status"]
            XCTAssertTrue(status.waitForExistence(timeout: 15))
            await fulfillment(
                of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Live'"), object: status)], timeout: 15)
        } else {
            XCTAssertTrue(app.staticTexts["✓ This session has been fully logged"].waitForExistence(timeout: 15))
        }
    }

    /// Spec 052 Phase 7: finding a tune in a night, the tunebook filter and the menu, on
    /// the completed Mueller night of 2026-01-27 as seeded: four sets, five of its tunes
    /// not on Ian's list, The Maid Behind The Bar in the third set.
    @MainActor
    func testFindingATuneInTheNight() async throws {
        let app = launch()
        signIn(app)
        await openMuellerNight(app, tunes: "10 tunes logged", live: false)
        // The bar holds the menu, not Edit: reading along is the usual thing.
        XCTAssertFalse(app.buttons["night.edit"].exists)
        XCTAssertFalse(app.buttons["night.record"].exists)
        // The search row is tucked under the header until the log is pulled down.
        let search = app.textFields["night.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        await fulfillment(
            of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == false"), object: search)], timeout: 5)
        app.scrollViews.firstMatch.swipeDown(velocity: .slow)
        await fulfillment(
            of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: search)], timeout: 5)
        search.tap()
        search.typeText("maid")
        let shown = app.staticTexts["night.shown"]
        await fulfillment(
            of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '1 of 4 sets'"), object: shown)], timeout: 10)
        XCTAssertTrue(labelled(app, "Maid Behind The Bar, The").exists)
        XCTAssertFalse(labelled(app, "Cooley's").exists)
        snapshot("night search")
        app.buttons["night.pill.search"].tap()
        XCTAssertTrue(app.buttons["night.pill.search"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(labelled(app, "Cooley's").waitForExistence(timeout: 3))
        // The filter: the sets with a tune not on my list, every row marked.
        app.buttons["night.search.filter"].tap()
        XCTAssertTrue(app.buttons["filters.done"].waitForExistence(timeout: 5))
        app.buttons["Not on my list"].firstMatch.tap()
        app.buttons["filters.done"].tap()
        XCTAssertTrue(app.buttons["night.pill.status"].waitForExistence(timeout: 5))
        await fulfillment(
            of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '3 of 4 sets'"), object: shown)], timeout: 15)
        XCTAssertTrue(labelled(app, "Morrison's").exists)
        XCTAssertFalse(labelled(app, "Drowsy Maggie").exists)
        snapshot("night filter")
        app.buttons["night.pill.status"].tap()
        XCTAssertTrue(app.buttons["night.pill.status"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(labelled(app, "Drowsy Maggie").waitForExistence(timeout: 3))
        // The menu on a completed log: details, Re-open (not Edit), Recordings (a
        // system admin), Share.
        app.buttons["night.menu"].tap()
        XCTAssertTrue(app.buttons["night.details"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["night.reopen"].exists)
        XCTAssertFalse(app.buttons["night.edit"].exists)
        XCTAssertTrue(app.buttons["share"].exists)
        app.buttons["night.recordings"].tap()
        XCTAssertTrue(app.buttons["recordings.done"].waitForExistence(timeout: 10))
        snapshot("night recordings")
        app.buttons["recordings.done"].tap()
        XCTAssertFalse(app.buttons["night.editBottom"].exists, "a completed log has no Edit capsule")
    }

    /// Spec 052 Phase 7: the capsule under the log, selecting by your status, and "My
    /// list" on the picked tunes, on the open Mueller night of 2025-03-27 as seeded:
    /// 83 tunes, 82 of them linked and not on Ian's list.
    @MainActor
    func testSettingMyListFromANight() async throws {
        let app = launch()
        signIn(app)
        let api = try await TestAPI.signedIn(server: server)
        // Tobin's Favorite is not on Ian's list as seeded: the test adds it, and takes it off after.
        addTeardownBlock {
            let mine = try await api.get("/api/my-tunes")
            if let m = ((mine["tunes"] as? [[String: Any]]) ?? []).first(where: { ($0["tune_name"] as? String) == "Tobin's Favorite" }),
                let id = m["tune_id"] as? Int
            {
                _ = try? await api.post("/api/my-tunes/ops", ["op_id": UUID().uuidString.lowercased(), "type": "remove", "tune_id": id])
            }
        }
        await openMuellerNight(app, tunes: "83 tunes logged", live: true)
        // Under the last set: Edit log; editing, Listen and log takes its place.
        XCTAssertTrue(app.buttons["night.editBottom"].exists)
        editLog(app)
        XCTAssertTrue(app.textFields["log.input"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["night.listenBottom"].exists)
        XCTAssertFalse(app.buttons["night.editBottom"].exists)
        XCTAssertFalse(app.textFields["night.search"].exists)
        nightMenu(app, "night.select")
        let count = app.descendants(matching: .any)["select.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 3))
        // By status: every tune not on my list; then just Morrison's.
        let byStatus = app.buttons["select.byStatus"]
        XCTAssertTrue(byStatus.waitForExistence(timeout: 10), "your tunebook arrives")
        byStatus.tap()
        let notOnList = app.buttons["select.status.not on list"]
        XCTAssertTrue(notOnList.waitForExistence(timeout: 5))
        notOnList.tap()
        await fulfillment(
            of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '82 selected'"), object: count)], timeout: 5)
        app.buttons["select.none"].tap()
        let row = app.descendants(matching: .any).matching(identifier: "select.row")
            .containing(NSPredicate(format: "label == %@", "Tobin's Favorite")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        row.tap()
        XCTAssertEqual(count.label, "1 selected")
        app.buttons["select.mylist"].tap()
        XCTAssertTrue(app.buttons["mylist.apply"].waitForExistence(timeout: 5))
        app.buttons["Learning"].firstMatch.tap()
        snapshot("my list from a night")
        app.buttons["mylist.apply"].tap()
        XCTAssertTrue(app.staticTexts["Set 1 tune to “Learning”"].waitForExistence(timeout: 10))
        let mine = try await api.get("/api/my-tunes")
        let m = ((mine["tunes"] as? [[String: Any]]) ?? []).first { ($0["tune_name"] as? String) == "Tobin's Favorite" }
        XCTAssertEqual(m?["learn_status"] as? String, "learning")
        app.buttons["select.done"].tap()
        app.buttons["night.done"].tap()
    }

    /// The Logs tab opens on logged nights only, as the web's does; the newest night
    /// (tonight's, say) may have nothing logged yet.
    @MainActor
    private func showAllNights(_ app: XCUIApplication) {
        let filter = app.buttons["logs.search.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        filter.tap()
        let all = app.buttons["All"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        app.buttons["filters.done"].tap()
    }

    private func openNewestMuellerNight(_ app: XCUIApplication) {
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        // showAllNights, inline: this helper is called from nonisolated tests.
        let filter = app.buttons["logs.search.filter"]
        XCTAssertTrue(filter.waitForExistence(timeout: 10))
        filter.tap()
        let all = app.buttons["All"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        app.buttons["filters.done"].tap()
        let night = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[0-9]+ tunes?.*'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        night.tap()
    }

    /// Phase 5e: who's there. Sarah (a second account, over the API) opens the night to
    /// log: her initials appear in the header, and when she types, "Sarah O'Connor is
    /// typing…" shows above the box. From the header's details, someone is checked in and
    /// out, and someone new is added; the server agrees each time.
    @MainActor
    func testWhoIsThere() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let sarah = try await TestAPI.signedIn(server: server, email: "sarah.oconnor@example.com")
        let nights = try await api.get("/api/sessions/austin/mueller/logs")
        let years = (nights["sorted_years"] as? [Any])?.compactMap { "\($0)" } ?? []
        let byYear = nights["instances_by_year"] as? [String: [[String: Any]]] ?? [:]
        let newest = try XCTUnwrap(years.first.flatMap { byYear[$0]?.first })
        let instanceID = try XCTUnwrap(newest["session_instance_id"] as? Int)
        let config = try await api.get("/api/app-config")
        let stream = try XCTUnwrap(config["streaming_base_url"] as? String)
        func people() async throws -> [[String: Any]] {
            (try await api.get("/api/live/instances/\(instanceID)/people")["people"] as? [[String: Any]]) ?? []
        }
        let before = try await people()
        let wasHere = Set(before.filter { $0["attending"] as? Bool == true }.compactMap { $0["person_id"] as? Int })
        addTeardownBlock {
            // Leave attendance as it was: check out whoever this test checked in.
            let now = (try? await api.get("/api/live/instances/\(instanceID)/people")["people"] as? [[String: Any]]) ?? []
            for p in now where (p["attending"] as? Bool) == true {
                if let id = p["person_id"] as? Int, !wasHere.contains(id) {
                    _ = try? await api.post("/api/live/instances/\(instanceID)/ops",
                                            ["op_id": UUID().uuidString.lowercased(), "op_type": "attendance_remove", "person_id": id])
                }
            }
        }

        // Sarah, logging: an edit connection held open.
        var events = URLRequest(url: URL(string: "\(stream)/live/instances/\(instanceID)/events?mode=edit")!)
        events.setValue("Bearer \(sarah.token)", forHTTPHeaderField: "Authorization")
        events.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let open = OpenFlag()
        let held = Task {
            if let (bytes, _) = try? await URLSession.shared.bytes(for: events) {
                open.set()
                for try await _ in bytes {}
            }
        }
        defer { held.cancel() }
        // Her connection is open (so she's on the roster) before the app looks.
        for _ in 0..<60 where !open.isSet { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertTrue(open.isSet, "Sarah's connection to the live-updates server")

        let app = launch()
        signIn(app)
        openNewestMuellerNight(app)
        let presence = app.descendants(matching: .any)["presence"]
        XCTAssertTrue(presence.waitForExistence(timeout: 15))
        let sarahAvatar = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Sarah O")).firstMatch
        XCTAssertTrue(sarahAvatar.waitForExistence(timeout: 10), "Sarah should show as logging")

        // Typing: shown to those logging.
        editLog(app)
        XCTAssertTrue(app.textFields["log.input"].waitForExistence(timeout: 5))
        var typing = URLRequest(url: URL(string: "\(stream)/live/instances/\(instanceID)/typing")!)
        typing.httpMethod = "POST"
        typing.setValue("Bearer \(sarah.token)", forHTTPHeaderField: "Authorization")
        typing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        typing.httpBody = try JSONSerialization.data(withJSONObject: ["typing": true, "anchor": NSNull()])
        _ = try await URLSession.shared.data(for: typing)
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "is typing…")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        XCTAssertTrue(line.label.contains("Sarah"), line.label)
        snapshot("typing")
        typing.httpBody = try JSONSerialization.data(withJSONObject: ["typing": false, "anchor": NSNull()])
        _ = try await URLSession.shared.data(for: typing)
        XCTAssertTrue(line.waitForNonExistence(timeout: 10))

        // Sarah's changes, said in a line each.
        let tune = "Toast Test \(Int.random(in: 1000...9999))"
        let added = try await sarah.post("/api/live/instances/\(instanceID)/ops",
                                         ["op_id": UUID().uuidString.lowercased(), "op_type": "add_tune", "name": tune, "no_match": true])
        // The actor is named as the log names loggers: "Sarah O".
        let said = app.staticTexts["Sarah O added \(tune)"]
        XCTAssertTrue(said.waitForExistence(timeout: 10), "an activity line for Sarah's add")
        snapshot("activity")
        if let id = (added["record"] as? [String: Any])?["session_instance_tune_id"] as? Int {
            _ = try await sarah.post("/api/live/instances/\(instanceID)/ops",
                                     ["op_id": UUID().uuidString.lowercased(), "op_type": "remove_tune", "record_id": id])
            XCTAssertTrue(app.staticTexts["Sarah O removed \(tune)"].waitForExistence(timeout: 10))
        }
        XCTAssertTrue(said.waitForNonExistence(timeout: 8), "the line goes after a few seconds")
        app.buttons["night.done"].tap()

        // Attendance, from the header's details.
        app.descendants(matching: .any)["night.header"].firstMatch.tap()
        XCTAssertTrue(app.buttons["attendance.manage"].waitForExistence(timeout: 10))
        snapshot("details")
        app.buttons["attendance.manage"].tap()
        let absent = try XCTUnwrap(before.first { ($0["attending"] as? Bool) != true && ($0["archived"] as? Bool) != true })
        let name = try XCTUnwrap(absent["display_name"] as? String)
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(name)
        let row = app.buttons.matching(identifier: "people.person").containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        func attending(_ id: Int) async throws -> Bool {
            try await people().first { $0["person_id"] as? Int == id }?["attending"] as? Bool == true
        }
        let id = try XCTUnwrap(absent["person_id"] as? Int)
        for _ in 0..<20 where !(try await attending(id)) { try await Task.sleep(for: .milliseconds(250)) }
        let checkedIn = try await attending(id)
        XCTAssertTrue(checkedIn, "checked in on the server")
        // Check out again.
        search.tap()
        search.typeText(name)
        let out = app.buttons.matching(identifier: "people.checkOut").firstMatch
        XCTAssertTrue(out.waitForExistence(timeout: 5))
        snapshot("attendance")
        out.tap()
        for _ in 0..<20 where try await attending(id) { try await Task.sleep(for: .milliseconds(250)) }
        let stillIn = try await attending(id)
        XCTAssertFalse(stillIn, "checked out on the server")

        // Someone new.
        let newName = "Zed Tester\(Int.random(in: 1000...9999))"
        search.tap()
        if search.buttons["Clear text"].exists { search.buttons["Clear text"].tap() }
        search.typeText(newName)
        XCTAssertTrue(app.buttons["people.add"].waitForExistence(timeout: 5))
        app.buttons["people.add"].tap()
        XCTAssertTrue(app.buttons["newPerson.add"].waitForExistence(timeout: 5))
        app.buttons["newPerson.add"].tap()
        var found = false
        for _ in 0..<20 {
            found = try await people().contains { ($0["display_name"] as? String) == newName && ($0["attending"] as? Bool) == true }
            if found { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(found, "the new person, checked in")
        app.buttons["people.done"].tap()
    }

    /// A long night (found on a real 126-tune production night): tapping Edit brings the
    /// end into view, and a tune logged there is on screen, not behind the keyboard.
    @MainActor
    func testALongNightKeepsTheEndInView() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let date = String(format: "2015-%02d-%02d", Int.random(in: 1...12), Int.random(in: 1...28))
        let made = try await api.post("/api/sessions/austin/mueller/add_instance", ["date": date])
        let instanceID = try XCTUnwrap(made["session_instance_id"] as? Int, "\(made)")
        addTeardownBlock { _ = try? await api.delete("/api/sessions/austin/mueller/\(date)/delete") }
        let ops = "/api/live/instances/\(instanceID)/ops"
        for i in 1...40 {
            _ = try await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "add_tune", "name": "Long Night \(i)", "no_match": true])
            if i % 3 == 0 && i < 40 {
                _ = try await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "set_break", "action": "insert", "after_record_id": NSNull()])
            }
        }
        let app = launch()
        signIn(app)
        // Home offers it: the most recently edited unfinished log.
        let item = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Finish logging' AND label CONTAINS '2015'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        XCTAssertTrue(labelled(app, "Long Night 1").waitForExistence(timeout: 15))
        XCTAssertFalse(labelled(app, "Long Night 40").isHittable, "a long night opens at the top")
        editLog(app)
        let last = app.staticTexts["Long Night 40"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        let shown = NSPredicate(format: "isHittable == true")
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: shown, object: last)], timeout: 5)
        let input = app.textFields["log.input"]
        input.tap()
        input.typeText("Long Night Logged\n")
        let logged = app.staticTexts["Long Night Logged"]
        XCTAssertTrue(logged.waitForExistence(timeout: 10))
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: shown, object: logged)], timeout: 5)
        snapshot("long night")
    }

    /// TestFlight feedback on the logger: a tapped tune opens its details (watching, and
    /// the ⓘ while editing); Edit under the last row; the handle moves a tune without
    /// selection mode; Unlink works on a linked tune; Search while editing relinks; and the
    /// header opens the log's details, where the notes and name save. Checked on the server.
    @MainActor
    func testWorkingOnOneNight() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let date = String(format: "2014-%02d-%02d", Int.random(in: 1...12), Int.random(in: 1...28))
        let made = try await api.post("/api/sessions/austin/mueller/add_instance", ["date": date])
        let instanceID = try XCTUnwrap(made["session_instance_id"] as? Int, "\(made)")
        addTeardownBlock { _ = try? await api.delete("/api/sessions/austin/mueller/\(date)/delete") }
        let ops = "/api/live/instances/\(instanceID)/ops"
        // Three tunes the catalogue knows (so they're linked), then one it doesn't.
        for name in ["Drowsy Maggie", "Banish Misfortune", "Cooley's", "Zzq Mystery Tune"] {
            _ = try await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "add_tune", "name": name, "no_merge": true])
        }
        func records() async throws -> [[String: Any]] {
            let b = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
            return ((b["records"] as? [[String: Any]]) ?? []).filter { ($0["deleted"] as? Bool) != true && ($0["record_type"] as? String) == "tune" }
                .sorted { ($0["order_position"] as? String ?? "") < ($1["order_position"] as? String ?? "") }
        }
        func waitFor(_ what: String, _ check: ([[String: Any]]) -> Bool) async throws {
            for _ in 0..<40 {
                if check(try await records()) { return }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTFail("the server never showed: \(what) — \(try await records().map { "\($0["name"] ?? "?") #\($0["tune_id"] ?? "-")" })")
        }

        let app = launch()
        signIn(app)
        let item = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Finish logging' AND label CONTAINS '2014'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()

        // Watching: a tap on a tune opens its details.
        let maggie = app.buttons.matching(identifier: "night.tune").containing(NSPredicate(format: "label == 'Drowsy Maggie'")).firstMatch
        XCTAssertTrue(maggie.waitForExistence(timeout: 15))
        maggie.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sheet.status"].waitForExistence(timeout: 10), "the tune's details")
        app.buttons["Done"].firstMatch.tap()

        // Edit, from under the last row.
        let bottomEdit = app.buttons["night.editBottom"]
        XCTAssertTrue(bottomEdit.waitForExistence(timeout: 5))
        bottomEdit.tap()
        XCTAssertTrue(app.textFields["log.input"].waitForExistence(timeout: 5))

        // Editing: the ⓘ opens the details in one tap.
        app.buttons.matching(identifier: "row.info").firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sheet.status"].waitForExistence(timeout: 10))
        app.buttons["Done"].firstMatch.tap()

        // The handle moves a tune, no selection mode needed: Cooley's up above Banish Misfortune.
        let cooley = app.staticTexts["Cooley's"]
        let grab = app.buttons.matching(identifier: "row.grab").count > 0
            ? app.buttons.matching(identifier: "row.grab").element(boundBy: 2)
            : app.descendants(matching: .any).matching(identifier: "row.grab").element(boundBy: 2)
        XCTAssertTrue(grab.waitForExistence(timeout: 5))
        let top = app.staticTexts["Drowsy Maggie"].frame
        let banish = app.staticTexts["Banish Misfortune"].frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        grab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.5, thenDragTo: origin.withOffset(CGVector(dx: grab.frame.midX, dy: (top.maxY + banish.minY) / 2)),
                   withVelocity: 300, thenHoldForDuration: 0.4)
        try await waitFor("Cooley's second") { rs in rs.compactMap { $0["name"] as? String }.prefix(3) == ["Drowsy Maggie", "Cooley's", "Banish Misfortune"] }
        XCTAssertTrue(cooley.exists)

        // Unlink a linked tune: it keeps its name.
        app.staticTexts["Drowsy Maggie"].tap()
        app.buttons["row.edit"].tap()
        XCTAssertTrue(app.buttons["edit.unlink"].waitForExistence(timeout: 3))
        app.buttons["edit.unlink"].tap()
        try await waitFor("Drowsy Maggie unlinked") { rs in rs.contains { ($0["name"] as? String) == "Drowsy Maggie" && $0["tune_id"] is NSNull } }

        // Search while editing relinks the unknown tune. (Scrolled up first: the last
        // tune sits behind the box and the keyboard.)
        let mystery = app.staticTexts["Zzq Mystery Tune"]
        for _ in 0..<4 where !mystery.isHittable || mystery.frame.maxY > app.textFields["log.input"].frame.minY {
            app.staticTexts["Drowsy Maggie"].swipeUp(velocity: .slow)
        }
        mystery.tap()
        app.buttons["row.edit"].tap()
        XCTAssertTrue(app.buttons["edit.search"].waitForExistence(timeout: 3))
        app.buttons["Clear entry"].tap()
        app.textFields["log.input"].typeText("silver spear")
        app.buttons["edit.search"].tap()
        let card = app.buttons.matching(identifier: "deep.result").containing(NSPredicate(format: "label CONTAINS 'Silver Spear'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        // Relinking from the ＋ rail: one tap, no preview.
        app.buttons.matching(identifier: "deep.quick").firstMatch.tap()
        try await waitFor("the unknown tune relinked") { rs in
            rs.contains { ($0["name"] as? String)?.contains("Silver Spear") == true && $0["tune_id"] is Int }
                && !rs.contains { ($0["name"] as? String) == "Zzq Mystery Tune" }
        }

        // The log's details: notes and a name save.
        app.buttons["night.done"].tap()
        app.buttons["night.header"].tap()
        XCTAssertTrue(app.buttons["details.name"].waitForExistence(timeout: 5))
        snapshot("log details")
        app.buttons["details.name"].tap()
        let nameField = app.textFields["name.field"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText("Test Night")
        app.buttons["name.save"].tap()
        XCTAssertTrue(nameField.waitForNonExistence(timeout: 10))
        let notes = app.textFields["details.notes"].exists ? app.textFields["details.notes"] : app.textViews["details.notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.tap()
        notes.typeText("Grand night")
        app.buttons["details.saveNotes"].tap()
        var night: [String: Any] = [:]
        for _ in 0..<20 {
            night = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
            if night["notes"] as? String == "Grand night" && night["instance_name"] as? String == "Test Night" { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(night["notes"] as? String, "Grand night")
        XCTAssertEqual(night["instance_name"] as? String, "Test Night")

        // Mark complete, then re-open.
        app.swipeDown(velocity: .fast)  // the keyboard away, the top rows back
        let complete = app.buttons["details.complete"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
        complete.tap()
        app.buttons.matching(NSPredicate(format: "label == 'Mark complete' AND identifier != 'details.complete'")).firstMatch.tap()
        let reopen = app.buttons["details.reopen"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 10))
        night = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
        XCTAssertEqual(night["log_complete"] as? Bool, true)
        reopen.tap()
        app.buttons.matching(NSPredicate(format: "label == 'Re-open log'")).firstMatch.tap()
        XCTAssertTrue(complete.waitForExistence(timeout: 10))
        night = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
        XCTAssertEqual(night["log_complete"] as? Bool, false)
        app.buttons["details.done"].tap()
        XCTAssertTrue(app.buttons["night.editBottom"].waitForExistence(timeout: 10), "editable again")
    }

    /// Hearing a night (spec 050): the seeded recording's night gets three timestamped
    /// tunes (over the segmenter's API); locally there's no S3, so the app plays a test
    /// tone instead (-CeolTestAudioURL). The tunes and their set get ▶ buttons, a tune
    /// plays in the player, next moves on, and stop ends it. The marks go after.
    @MainActor
    func testHearingANight() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let instanceID = 449  // Mueller, 27 March 2025: the seeded recording's night
        let recordingID = 1
        let b = try await api.get("/api/live/instances/\(instanceID)/bootstrap")
        let tunes = ((b["records"] as? [[String: Any]]) ?? [])
            .filter { ($0["deleted"] as? Bool) != true }
            .sorted { ($0["order_position"] as? String ?? "") < ($1["order_position"] as? String ?? "") }
        // The first set's first three tunes.
        var firstSet: [[String: Any]] = []
        for r in tunes {
            if (r["record_type"] as? String) == "break" { break }
            firstSet.append(r)
        }
        let marked = Array(firstSet.prefix(3))
        XCTAssertEqual(marked.count, 3, "the seeded night's first set")
        let ids = marked.compactMap { $0["session_instance_tune_id"] as? Int }
        for (i, id) in ids.enumerated() {
            _ = try await api.put("/api/recordings/\(recordingID)/segments/\(id)", ["start_ms": i * 3000])
        }
        addTeardownBlock {
            for id in ids { _ = try? await api.delete("/api/recordings/\(recordingID)/segments/\(id)") }
        }
        let tone = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "tone.m4a").absoluteString
        let app = launch(extra: ["-CeolTestAudioURL", tone])
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        let night = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mar 27' OR label CONTAINS '27 Mar'")).firstMatch
        for _ in 0..<12 where !night.exists { app.swipeUp() }
        XCTAssertTrue(night.waitForExistence(timeout: 5), "the 27 March 2025 night")
        night.tap()

        let plays = app.buttons.matching(identifier: "tune.play")
        XCTAssertTrue(plays.firstMatch.waitForExistence(timeout: 15), "▶ on the timestamped tunes")
        XCTAssertEqual(plays.count, 3)
        XCTAssertTrue(app.buttons["set.play"].exists, "▶ on their set")
        // The set's ▶ and its tunes' ▶ form one column.
        func aligned(_ when: String) {
            let set = app.buttons["set.play"].frame.midX
            for i in 0..<plays.count {
                XCTAssertEqual(plays.element(boundBy: i).frame.midX, set, accuracy: 1.5, "\(when): tune \(i + 1)")
            }
        }
        aligned("watching")
        plays.firstMatch.tap()
        let player = app.descendants(matching: .any)["player"]
        XCTAssertTrue(player.waitForExistence(timeout: 5), "the player")
        let first = marked[0]["name"] as? String ?? ""
        XCTAssertTrue(app.buttons["player.open"].label.contains(first) || app.staticTexts[first].exists)
        app.buttons["player.open"].tap()
        let position = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' of 3'")).firstMatch
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        snapshot("player")
        // The test tunes are three seconds long, so it may already have moved on: pause,
        // then Next moves one on from wherever it is.
        app.buttons["player.toggle"].tap()
        let here = Int(position.label.prefix { $0.isNumber }) ?? 1
        if here < 3 {
            app.buttons["Next tune"].tap()
            XCTAssertTrue(app.staticTexts["\(here + 1) of 3"].waitForExistence(timeout: 5))
        }
        app.buttons["player.stop"].tap()
        XCTAssertTrue(player.waitForNonExistence(timeout: 5))
        // The set's ▶ plays it; its ■ stops it.
        app.buttons["set.play"].tap()
        XCTAssertTrue(player.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["set.play"].label, "Stop")
        app.buttons["set.play"].tap()
        XCTAssertTrue(player.waitForNonExistence(timeout: 5))
        // And while editing, where each tune also has its ⓘ and handle.
        editLog(app)
        XCTAssertTrue(app.textFields["log.input"].waitForExistence(timeout: 5))
        app.scrollViews.firstMatch.swipeDown(velocity: .fast)
        XCTAssertTrue(plays.firstMatch.waitForExistence(timeout: 5))
        snapshot("play column editing")
        aligned("editing")
    }

    /// Leaving "seam mode" (the yellow line away from the end): End set at the end of a
    /// closed set, and a tap on empty space, both put the cursor back at the end; and
    /// search opens as a panel from the right, swiped away to the right.
    @MainActor
    func testLeavingSeamModeAndSearchFromTheRight() async throws {
        let api = try await TestAPI.signedIn(server: server)
        let date = String(format: "2012-%02d-%02d", Int.random(in: 1...12), Int.random(in: 1...28))
        let made = try await api.post("/api/sessions/austin/mueller/add_instance", ["date": date])
        let instanceID = try XCTUnwrap(made["session_instance_id"] as? Int, "\(made)")
        addTeardownBlock { _ = try? await api.delete("/api/sessions/austin/mueller/\(date)/delete") }
        let ops = "/api/live/instances/\(instanceID)/ops"
        for name in ["Seam Alpha", "Seam Bravo"] {
            _ = try await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "add_tune", "name": name, "no_match": true])
        }
        _ = try await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "set_break", "action": "insert", "after_record_id": NSNull()])
        _ = try await api.post(ops, ["op_id": UUID().uuidString.lowercased(), "op_type": "add_tune", "name": "Seam Charlie", "no_match": true])

        let app = launch()
        signIn(app)
        let item = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Finish logging' AND label CONTAINS '2012'")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15))
        item.tap()
        editLog(app)
        let input = app.textFields["log.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        func atTheEnd() -> Bool { input.placeholderValue == "Tune name" }
        XCTAssertTrue(atTheEnd())

        // After the last tune of the closed first set: End set, back to the end.
        app.staticTexts["Seam Bravo"].tap()
        app.buttons["row.insertBelow"].tap()
        XCTAssertFalse(atTheEnd())
        let endHere = app.buttons["log.endSetHere"]
        XCTAssertTrue(endHere.waitForExistence(timeout: 3), "End set at the end of a closed set")
        snapshot("seam at set end")
        endHere.tap()
        XCTAssertTrue(atTheEnd())

        // Mid-set: a tap on the empty space below the log, back to the end.
        app.staticTexts["Seam Bravo"].tap()
        app.buttons["row.insertAbove"].tap()
        XCTAssertFalse(atTheEnd())
        XCTAssertFalse(app.buttons["log.endSetHere"].exists, "mid-set is not the end of a set")
        // Scroll the empty space below the last set (under the "Listen and log" capsule)
        // clear of the box and keyboard.
        let last = app.staticTexts["Seam Charlie"]
        for _ in 0..<4 where last.frame.maxY + 250 > input.frame.minY {
            app.staticTexts["Seam Alpha"].swipeUp(velocity: .slow)
        }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: last.frame.midX, dy: last.frame.maxY + 230)).tap()
        let back = NSPredicate(format: "placeholderValue == 'Tune name'")
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: back, object: input)], timeout: 3)

        // Search comes from the right, and goes back there.
        input.tap()
        input.typeText("kesh")
        app.buttons["log.search"].tap()
        let cancel = app.buttons["deep.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        snapshot("search panel")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "closed with Done")
        XCTAssertTrue(app.buttons["night.done"].waitForExistence(timeout: 3))
    }

    /// Phase 3d: Me shows the profile and opens it to edit (cancelled: seed data stays put).
    /// Phase 6: what you looked at (and what was fetched ahead) opens with no signal on
    /// the next launch, saying so, and a tunebook change made then waits to be sent.
    @MainActor
    func testTheSecondLaunchOpensWithNoSignal() async throws {
        // Cooley's status as seeded, to put back whatever the test leaves queued.
        let api = try await TestAPI.signedIn(server: server)
        let mine = try await api.get("/api/my-tunes")
        let cooleys = try XCTUnwrap(((mine["tunes"] as? [[String: Any]]) ?? []).first { ($0["tune_name"] as? String)?.hasPrefix("Cooley's") == true })
        let cooleysID = try XCTUnwrap(cooleys["tune_id"] as? Int)
        let seededStatus = try XCTUnwrap(cooleys["learn_status"] as? String)
        addTeardownBlock {
            _ = try? await api.post("/api/my-tunes/ops", ["op_id": UUID().uuidString.lowercased(), "type": "set_status", "tune_id": cooleysID, "learn_status": seededStatus])
        }
        let newStatus = seededStatus == "learned" ? "learning" : "learned"
        let cooleysRow = { (app: XCUIApplication) in app.buttons.containing(NSPredicate(format: "label CONTAINS \"Cooley's\"")).firstMatch }
        let muellerRow = { (app: XCUIApplication) in app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch }

        // Online: look at the Sessions list and the Tunes list, and open the session so
        // its own payloads are surely kept (the prefetcher is filling the rest).
        var app = launch()
        signIn(app)
        app.buttons["tab.sessions"].firstMatch.tap()
        XCTAssertTrue(muellerRow(app).waitForExistence(timeout: 10))
        muellerRow(app).tap()
        XCTAssertTrue(app.buttons["session.tune"].firstMatch.waitForExistence(timeout: 10))
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label MATCHES '.*[1-9][0-9]* tunes.*'")).firstMatch.waitForExistence(timeout: 10))
        app.buttons["tab.tunes"].firstMatch.tap()
        XCTAssertTrue(cooleysRow(app).waitForExistence(timeout: 10))

        // Relaunch with no signal: every one of those opens on what it had, and says so.
        app.terminate()
        app = launch(reset: false, extra: ["-CeolStartOffline", "YES"])
        XCTAssertTrue(app.staticTexts["Welcome back, Ian"].waitForExistence(timeout: 15), "Home from the kept copy")
        let offline = app.descendants(matching: .any)["kept.offline"]
        XCTAssertTrue(offline.waitForExistence(timeout: 10), "the bar says the kept copy is showing")
        XCTAssertTrue(offline.label.localizedCaseInsensitiveContains("offline"), offline.label)
        snapshot("home offline")
        app.buttons["tab.sessions"].firstMatch.tap()
        XCTAssertTrue(muellerRow(app).waitForExistence(timeout: 10), "the kept sessions list")
        muellerRow(app).tap()
        XCTAssertTrue(app.buttons["session.tune"].firstMatch.waitForExistence(timeout: 10), "the kept session page")
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label MATCHES '.*[1-9][0-9]* tunes.*'")).firstMatch.waitForExistence(timeout: 10), "the kept logs")
        snapshot("session offline")

        // A change to the tunebook waits, and shows at once.
        app.buttons["tab.tunes"].firstMatch.tap()
        XCTAssertTrue(cooleysRow(app).waitForExistence(timeout: 10), "the kept tunebook")
        cooleysRow(app).tap()
        XCTAssertTrue(app.descendants(matching: .any)["sheet.offline"].waitForExistence(timeout: 10))
        app.buttons["sheet.status.\(newStatus)"].tap()
        XCTAssertTrue(app.buttons["sheet.status.\(newStatus)"].waitForExistence(timeout: 5))
        app.buttons["Done"].firstMatch.tap()
        let waiting = app.staticTexts["tunes.waiting"]
        XCTAssertTrue(waiting.waitForExistence(timeout: 5))
        XCTAssertTrue(waiting.label.contains("1 change waiting"), waiting.label)
        snapshot("tunes offline")
        // Nothing reached the server.
        let after = try await api.get("/api/my-tunes")
        let now = ((after["tunes"] as? [[String: Any]]) ?? []).first { ($0["tune_id"] as? Int) == cooleysID }?["learn_status"] as? String
        XCTAssertEqual(now, seededStatus)
    }

    /// The whole tune over the whole screen zooms: a pinch makes the staff bigger, a
    /// double tap brings it back, and a tap puts the screen away.
    @MainActor
    func testPinchingTheNotation() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.tunes"].firstMatch.tap()
        let cooleys = app.buttons.containing(NSPredicate(format: "label CONTAINS \"Cooley's\"")).firstMatch
        XCTAssertTrue(cooleys.waitForExistence(timeout: 10))
        cooleys.tap()
        let notation = app.buttons["sheet.notation"]
        XCTAssertTrue(notation.waitForExistence(timeout: 20))
        notation.tap()  // the whole tune
        if app.buttons["OK, Got It!"].waitForExistence(timeout: 3) { app.buttons["OK, Got It!"].tap() }
        let full = app.buttons["sheet.fullScreen"]
        XCTAssertTrue(full.waitForExistence(timeout: 20))
        full.tap()
        let image = app.images.matching(NSPredicate(format: "label BEGINSWITH 'Notation for Cooley'")).firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 5))
        XCTAssertEqual(image.value as? String, "100%")
        func zoom() -> Int { Int((image.value as? String ?? "").dropLast()) ?? -1 }
        image.pinch(withScale: 2.5, velocity: 1)
        snapshot("notation pinched")
        let grown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in zoom() > 150 }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [grown], timeout: 5), .completed, "the staff should be bigger after a pinch: \(image.value ?? "")")
        image.doubleTap()
        let back = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in zoom() == 100 }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [back], timeout: 5), .completed, "a double tap should zoom back out: \(image.value ?? "")")
        app.buttons["Close"].tap()
        XCTAssertTrue(image.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testMeShowsTheProfile() throws {
        let app = launch()
        signIn(app)
        app.buttons["tab.me"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Ian Varley"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS '@ian' AND label CONTAINS 'Austin'")).firstMatch.exists)
        XCTAssertTrue(app.descendants(matching: .any).containing(NSPredicate(format: "label CONTAINS 'Fiddle'")).firstMatch.exists)
        XCTAssertFalse(app.buttons["me.delete"].exists, "not offered to a system admin")
        XCTAssertTrue(app.switches["me.updateEmails"].exists || app.descendants(matching: .any)["me.updateEmails"].exists)
        snapshot("me")
        app.buttons["me.edit"].tap()
        XCTAssertTrue(app.navigationBars["Edit profile"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["First name"].waitForExistence(timeout: 10))
        snapshot("edit")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Edit profile"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testPasswordSignInThenSignOut() throws {
        let app = launch()
        openSignIn(app)

        let email = app.textFields["signin.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 15))
        email.tap()
        email.typeText("ian@ceol.io")
        app.buttons["signin.continue"].tap()

        let password = app.secureTextFields["signin.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        password.tap()
        password.typeText("password123")
        app.buttons["signin.submit"].tap()

        // Signed in: the tabs, and Me knows who we are.
        let me = app.buttons["tab.me"].firstMatch
        XCTAssertTrue(me.waitForExistence(timeout: 10))
        me.tap()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Ian'")).firstMatch.waitForExistence(timeout: 5))

        app.buttons["me.signout"].tap()
        // The confirmation dialog's button, not the list's own (which it covers).
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Sign out' AND identifier != 'me.signout'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // Signed out: a guest again, on Home.
        XCTAssertTrue(app.descendants(matching: .any)["home.welcome"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testAWrongPasswordSaysSo() throws {
        let app = launch()
        openSignIn(app)
        let email = app.textFields["signin.email"]
        XCTAssertTrue(email.waitForExistence(timeout: 15))
        email.tap()
        email.typeText("ian@ceol.io")
        app.buttons["signin.continue"].tap()
        let password = app.secureTextFields["signin.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 10))
        password.tap()
        password.typeText("not-the-password")
        app.buttons["signin.submit"].tap()
        XCTAssertTrue(app.staticTexts["signin.error"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.secureTextFields["signin.password"].exists, "still on the sign-in sheet")
    }

    /// Spec 060: with no account, sessions, their logs, a night and a tune all read as
    /// they do signed in; what needs an account asks you to sign in, and signing in from
    /// there brings you back to where you were.
    @MainActor
    func testBrowsingAsAGuest() throws {
        let app = launch()
        XCTAssertTrue(app.descendants(matching: .any)["home.welcome"].waitForExistence(timeout: 15))
        snapshot("guest home")

        // Home's "Browse session logs" opens Sessions.
        app.buttons["home.sessions"].tap()
        let mueller = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Mueller Session'")).firstMatch
        XCTAssertTrue(mueller.waitForExistence(timeout: 10))
        mueller.tap()
        XCTAssertTrue(app.buttons["session.tune"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'People'")).firstMatch.exists, "no People tab")

        // A tune: its sheet, with a sign-in button where your list's would be.
        app.buttons["session.tune"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sheet.signIn"].waitForExistence(timeout: 10))
        snapshot("guest tune")
        app.buttons["Done"].firstMatch.tap()

        // A night's log, read-only.
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Logs'")).firstMatch.tap()
        let night = app.buttons.matching(NSPredicate(format: "label MATCHES '.*[1-9][0-9]* tunes.*'")).firstMatch
        XCTAssertTrue(night.waitForExistence(timeout: 10))
        night.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Set 1'")).firstMatch.waitForExistence(timeout: 10))
        // Nothing to log with: no Edit log under the sets or in the menu, nothing to mark.
        XCTAssertFalse(app.buttons["night.editBottom"].exists)
        snapshot("guest night")
        app.buttons["night.menu"].tap()
        XCTAssertTrue(app.buttons["night.details"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["night.edit"].exists)
        XCTAssertFalse(app.buttons["night.complete"].exists)
        XCTAssertFalse(app.buttons["night.reopen"].exists)
        app.buttons["night.details"].tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Done"].firstMatch.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Join asks you to sign in; signing in lands back on the session, now with People.
        let join = app.buttons["session.join"]
        XCTAssertTrue(join.waitForExistence(timeout: 10))
        join.tap()
        signInOnSheet(app)
        XCTAssertTrue(app.buttons["session.band"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'People'")).firstMatch.waitForExistence(timeout: 15))
    }

    /// A guest's Tunes tab: the most common tunes, and the catalogue's search.
    @MainActor
    func testGuestTunes() throws {
        let app = launch()
        // Sign In is in every screen's "⋯" while signed out.
        let menu = app.buttons["page.menu"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        let item = app.buttons["menu.signIn"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
        XCTAssertTrue(app.textFields["signin.email"].waitForExistence(timeout: 5))
        app.buttons["signin.close"].tap()
        XCTAssertTrue(app.textFields["signin.email"].waitForNonExistence(timeout: 5))

        app.buttons["tab.tunes"].firstMatch.tap()
        XCTAssertTrue(app.buttons["tunes.signIn"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["tunes.row"].firstMatch.waitForExistence(timeout: 10))
        let search = app.textFields["tunes.search"]
        search.tap()
        search.typeText("cooley")
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS[c] 'Cooley'")).firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testADeadLinkExplainsItself() throws {
        let app = launch(openURL: "\(server!)/auth/login/no-such-token")
        let message = app.staticTexts["signin.linkError"]
        XCTAssertTrue(message.waitForExistence(timeout: 15))
        XCTAssertTrue(message.label.contains("expired"))
    }

    @MainActor
    func testDeletingTheAccount() throws {
        let env = ProcessInfo.processInfo.environment
        guard let token = env["CEOL_TEST_DELETE_TOKEN"], let email = env["CEOL_TEST_DELETE_EMAIL"], !token.isEmpty else {
            throw XCTSkip("No throwaway account (make ios-ui-test creates one).")
        }
        let app = launch(openURL: "\(server!)/auth/login/\(token)")
        let me = app.buttons["tab.me"].firstMatch
        XCTAssertTrue(me.waitForExistence(timeout: 15))
        me.tap()
        app.buttons["me.delete"].tap()

        let confirm = app.buttons["delete.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled, "stays disabled until the email is typed")
        let field = app.textFields["delete.email"]
        field.tap()
        field.typeText(email)
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()

        let notice = app.staticTexts["signin.notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("deleted"))
    }

    @MainActor
    func testAnEmailedLinkSignsIn() throws {
        guard let token = ProcessInfo.processInfo.environment["CEOL_TEST_LOGIN_TOKEN"], !token.isEmpty else {
            throw XCTSkip("No CEOL_TEST_LOGIN_TOKEN (make ios-ui-test mints one).")
        }
        let app = launch(openURL: "\(server!)/auth/login/\(token)")
        XCTAssertTrue(app.buttons["tab.me"].firstMatch.waitForExistence(timeout: 15))
    }
}


/// The server as a second client would use it, for tests that need something to happen
/// while the app watches: signed in with the seeded admin over the API.
struct TestAPI: Sendable {
    let server: String
    let token: String

    static func signedIn(server: String, email: String = "ian@ceol.io") async throws -> TestAPI {
        var r = URLRequest(url: URL(string: server + "/api/auth/login-password")!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue("ios/0.0.0 (ui-test)", forHTTPHeaderField: "X-Ceol-Client")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["email": email, "password": "password123"])
        let (data, _) = try await URLSession.shared.data(for: r)
        let body = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return TestAPI(server: server, token: try XCTUnwrap(body?["token"] as? String))
    }

    func get(_ path: String) async throws -> [String: Any] {
        try await send(URLRequest(url: URL(string: server + path)!))
    }

    func put(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: server + path)!)
        r.httpMethod = "PUT"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(r)
    }

    func delete(_ path: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: server + path)!)
        r.httpMethod = "DELETE"
        return try await send(r)
    }

    func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: server + path)!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await send(r)
    }

    private func send(_ request: URLRequest) async throws -> [String: Any] {
        var r = request
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("ios/0.0.0 (ui-test)", forHTTPHeaderField: "X-Ceol-Client")
        let (data, _) = try await URLSession.shared.data(for: r)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

/// A flag one task sets and another reads.
final class OpenFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// A tune by its name, as text (editing) or as a button (watching, where a tap opens it).
@MainActor
func labelled(_ app: XCUIApplication, _ label: String) -> XCUIElement {
    app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
}
