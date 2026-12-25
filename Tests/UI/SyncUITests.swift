import XCTest

/// The reading sync in the running app. The server is `MockReadova` inside the
/// test runner; the simulator reaches it on 127.0.0.1.
@MainActor
final class SyncUITests: XCTestCase {
    /// Words from the middle of `SyncFixture.story`, as a page would show them.
    private let page = "When she looked up the window had gone completely dark and the cranes were no longer "
        + "where they had been standing. The soup, she decided, would have to wait until morning"
    /// Where the first of these words is spoken in the fixture transcript.
    private let pageTime = 48.8

    private var mock: MockReadova!

    override func setUp() async throws {
        continueAfterFailure = false
        mock = MockReadova(token: "rdv_7f3a91c2")
        mock.add(id: 12, "Project Hail Mary: A Novel", ["Andy Weir"])
        mock.add(id: 3, "Piranesi", ["Another Writer"])
        mock.add(id: 7, "The Swarm", ["Frank Schätzing"])
        mock.add(id: 9, "The Dawn of Everything: A New History of Humanity", ["David Graeber", "David Wengrow"])
        try mock.start()
    }

    override func tearDown() async throws { mock.stop() }

    private func launch(connected: Bool = true, _ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-uitest", "-mockengine", "-synctranscript"] + more
        if connected { app.launchArguments += ["-readova", mock.address, mock.token] }
        app.launch()
        return app
    }

    private func button(_ app: XCUIApplication, startingWith prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func text(_ app: XCUIApplication, containing part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func isGone(_ element: XCUIElement) -> Bool { element.waitForNonExistence(timeout: 8) }

    /// The elapsed time under the scrubber.
    private func clock(_ app: XCUIApplication) -> Double {
        let label = app.staticTexts.matching(
            NSPredicate(format: "label MATCHES %@", "^[0-9]+:[0-9]{2}:[0-9]{2}$")).firstMatch.label
        return label.split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
    }

    private func wait(_ seconds: TimeInterval = 8, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            usleep(200_000)
        }
        return condition()
    }

    private func fill(_ field: XCUIElement, _ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText(text)
    }

    // MARK: settings

    func testConnectingFailsWithAReasonThenWorks() {
        let app = launch(connected: false)
        app.buttons["Reading sync"].tap()
        fill(app.textFields["Server address"], mock.address)
        fill(app.secureTextFields["Token"], "rdv_wrong")
        app.buttons["Connect"].tap()
        XCTAssertTrue(text(app, containing: "The token is wrong or was removed").waitForExistence(timeout: 8))

        fill(app.secureTextFields["Token"], String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + mock.token)
        app.buttons["Connect"].tap()
        XCTAssertTrue(text(app, containing: "Last sync just now").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Project Hail Mary, Matched: Project Hail Mary: A Novel"].exists)
        XCTAssertTrue(button(app, startingWith: "The Dawn of Everything, Matched").exists)
        XCTAssertTrue(app.buttons["Piranesi, Is it Piranesi?"].exists)
        XCTAssertTrue(app.buttons["Der Schwarm, No e-book chosen"].exists, "a translation is never guessed")

        app.buttons["Test connection"].tap()
        XCTAssertTrue(text(app, containing: "The connection works.").waitForExistence(timeout: 8))

        mock.tokenIsValid = false
        app.buttons["Sync now"].tap()
        XCTAssertTrue(text(app, containing: "The token is wrong or was removed").waitForExistence(timeout: 8))
        XCTAssertTrue(app.secureTextFields["Token"].exists, "a refused token can be replaced in place")

        app.buttons["Disconnect"].tap()
        XCTAssertTrue(text(app, containing: "a server you run yourself").waitForExistence(timeout: 6))
    }

    func testAServerThatIsGoneIsSaidAndHarmsNothing() {
        let app = launch()
        app.buttons["Reading sync"].tap()
        XCTAssertTrue(text(app, containing: "Last sync").waitForExistence(timeout: 10))
        mock.stop()
        app.buttons["Sync now"].tap()
        XCTAssertTrue(text(app, containing: "cannot be reached").waitForExistence(timeout: 10))
        app.swipeDown(velocity: .fast)
        button(app, startingWith: "Project Hail Mary by").tap()
        app.buttons["Play"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 4), "playing needs no server")
    }

    // MARK: the offer

    func testJumpToThePageAndBack() {
        mock.read(12, fraction: 0.51, ago: 700, text: page)
        let app = launch()
        XCTAssertTrue(button(app, startingWith: "Project Hail Mary by Andy Weir, Audiobook · Kindle at 51 %")
            .waitForExistence(timeout: 10), "the library says it quietly")
        button(app, startingWith: "Project Hail Mary by").tap()
        XCTAssertTrue(app.staticTexts["Your Kindle is further on"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Found by the words on the page."].exists)
        XCTAssertEqual(clock(app), 40, "nothing moves before the tap")

        app.buttons["Jump there"].tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 6))
        XCTAssertEqual(clock(app), pageTime, accuracy: 2)
        XCTAssertTrue(mock.writes.isEmpty)

        app.buttons["Back"].tap()
        XCTAssertTrue(isGone(app.buttons["Back"]))
        XCTAssertEqual(clock(app), 40, accuracy: 1)
        XCTAssertTrue(wait { self.mock.position(of: 12)?["source"] as? String == "app" },
                      "going back is told to the reader")
    }

    func testStayHereTellsTheReader() throws {
        mock.read(12, fraction: 0.9, ago: 700, chapter: ["index": 9, "count": 40, "title": "0008", "fraction": 0.5])
        let app = launch(["-tab", "audiobook"])
        XCTAssertTrue(text(app, containing: "Found by the chapter").waitForExistence(timeout: 10))
        XCTAssertTrue(text(app, containing: "Chapter 8 · 0:01:28").exists)
        app.buttons["Stay here"].tap()
        XCTAssertTrue(isGone(app.buttons["Stay here"]))
        XCTAssertEqual(clock(app), 40)
        XCTAssertTrue(wait { self.mock.position(of: 12)?["source"] as? String == "app" })
        let sent = try XCTUnwrap(mock.position(of: 12))
        XCTAssertEqual(try XCTUnwrap(sent["fraction"] as? Double), 40.0 / 96, accuracy: 0.01)
        XCTAssertTrue((sent["text"] as? String ?? "").contains("She wrote the numbers"), "the spoken words go along")
    }

    // MARK: choosing

    func testChoosingByHandWithSearchAndRemovingTheLink() {
        let app = launch()
        button(app, startingWith: "Der Schwarm by").tap()
        let glyph = app.buttons["Choose the e-book"]
        XCTAssertTrue(glyph.waitForExistence(timeout: 10))
        glyph.tap()
        fill(app.textFields["Search your e-books"], "swrm")
        XCTAssertTrue(app.staticTexts["Nothing matches."].waitForExistence(timeout: 4), "four letters allow no typo")
        app.buttons["Clear search"].tap()
        fill(app.textFields["Search your e-books"], "schatz")
        button(app, startingWith: "The Swarm by Frank").tap()

        let linked = app.buttons["E-book: The Swarm"]
        XCTAssertTrue(linked.waitForExistence(timeout: 6))
        linked.tap()
        app.buttons["Remove link"].tap()
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.buttons["Choose the e-book"].waitForExistence(timeout: 6))
    }

    func testALikelyBookIsAskedForOnThePlayer() {
        let app = launch()
        XCTAssertTrue(button(app, startingWith: "Piranesi by").waitForExistence(timeout: 8))
        button(app, startingWith: "Piranesi by").tap()
        XCTAssertTrue(app.staticTexts["Is this your e-book?"].waitForExistence(timeout: 8))
        app.buttons["Yes"].tap()
        XCTAssertTrue(app.buttons["E-book: Piranesi"].waitForExistence(timeout: 6))
        XCTAssertTrue(isGone(app.staticTexts["Is this your e-book?"]))
    }

    // MARK: closing

    func testLeavingTheAppSendsThePlace() throws {
        let app = launch(["-tab", "audiobook"])
        XCTAssertTrue(app.buttons["E-book: Project Hail Mary: A Novel"].waitForExistence(timeout: 10))
        app.buttons["Forward 30 seconds"].tap()
        XCTAssertTrue(mock.writes.isEmpty)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(wait(10) { !self.mock.writes.isEmpty }, "closing must send")
        XCTAssertEqual(
            try XCTUnwrap(mock.position(of: 12)?["fraction"] as? Double), 70.0 / 96, accuracy: 0.01)

        // The reader goes on; coming back shows it.
        sleep(2)
        mock.read(12, fraction: 1)
        app.activate()
        XCTAssertTrue(app.staticTexts["Your Kindle finished this book"].waitForExistence(timeout: 10))
    }

    // MARK: the film

    /// Not a test: the slow walk that `scripts/walkthrough.sh` records.
    func testWalkthrough() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LISTNR_WALKTHROUGH"] == "1", "only for the film")
        mock.read(12, fraction: 0.51, ago: 700, text: page)
        mock.read(7, fraction: 0.63, ago: 90_000, chapter: ["index": 7, "count": 40, "title": "Die Tiefsee", "fraction": 0.4])
        let app = launch(connected: false)
        XCTAssertTrue(app.buttons["Reading sync"].waitForExistence(timeout: 10))
        sleep(2)
        app.buttons["Reading sync"].tap()
        sleep(1)
        fill(app.textFields["Server address"], mock.address)
        fill(app.secureTextFields["Token"], mock.token)
        app.buttons["Connect"].tap()
        XCTAssertTrue(text(app, containing: "Last sync").waitForExistence(timeout: 8))
        sleep(4)
        // By hand: a German audiobook and its English e-book.
        app.buttons["Der Schwarm, No e-book chosen"].tap()
        sleep(2)
        fill(app.textFields["Search your e-books"], "swarm")
        sleep(1)
        button(app, startingWith: "The Swarm by Frank").tap()
        sleep(3)
        app.swipeDown(velocity: .fast)
        sleep(3)
        // The Kindle is further on: go there, and come back.
        button(app, startingWith: "Project Hail Mary by").tap()
        XCTAssertTrue(app.buttons["Jump there"].waitForExistence(timeout: 8))
        sleep(4)
        app.buttons["Jump there"].tap()
        sleep(4)
        app.buttons["Back"].tap()
        sleep(3)
        // A likely e-book is a question.
        app.tabBars.firstMatch.buttons["Library"].tap()
        sleep(1)
        button(app, startingWith: "Piranesi by").tap()
        XCTAssertTrue(app.buttons["Yes"].waitForExistence(timeout: 8))
        sleep(3)
        app.buttons["Yes"].tap()
        sleep(2)
        // The translation has other words, so the chapter leads the way.
        app.tabBars.firstMatch.buttons["Library"].tap()
        sleep(1)
        button(app, startingWith: "Der Schwarm by").tap()
        XCTAssertTrue(app.buttons["Jump there"].waitForExistence(timeout: 8))
        sleep(4)
        app.buttons["Jump there"].tap()
        sleep(4)
    }
}
