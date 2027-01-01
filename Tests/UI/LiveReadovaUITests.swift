import XCTest

/// The whole way through the app against a real Readova server with demo data:
/// pair, automatic link, offer, jump, back, and the place read back with GET.
/// Runs only with `LISTNR_READOVA_URL` and `LISTNR_READOVA_TOKEN` set. With
/// `LISTNR_READOVA_CODE` it pairs by that code, which works once. With
/// `LISTNR_FILM=1` it walks slowly, for `scripts/walkthrough.sh`.
@MainActor
final class LiveReadovaUITests: XCTestCase {
    private var server = ""
    private var token = ""
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
        server = environment["LISTNR_READOVA_URL"] ?? ""
        token = environment["LISTNR_READOVA_TOKEN"] ?? ""
        try XCTSkipIf(server.isEmpty || token.isEmpty, "no live server given")
    }

    private func pause(_ seconds: UInt32) {
        if environment["LISTNR_FILM"] == "1" { sleep(seconds) }
    }

    private func button(_ app: XCUIApplication, startingWith prefix: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func text(_ app: XCUIApplication, containing part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func fill(_ field: XCUIElement, _ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText(text)
    }

    private func call(_ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: try XCTUnwrap(URL(string: server + "/api/v1/" + path)))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "PUT"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, String(decoding: data, as: UTF8.self))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// The id of "Walden", standing at 70 %. A former run left its own place
    /// there; then the demo token puts the reader's place back on top.
    private func waldenAtSeventyPercent() async throws -> Int {
        let list = try await call("positions")
        let books = try XCTUnwrap(list["books"] as? [[String: Any]])
        let walden = try XCTUnwrap(books.first { $0["title"] as? String == "Walden" })
        let id = try XCTUnwrap(walden["id"] as? Int)
        if (walden["position"] as? [String: Any])?["fraction"] as? Double != 0.7 {
            _ = try await call("positions/\(id)", body: [
                "ts": Int(Date().timeIntervalSince1970), "fraction": 0.7,
                "chapter": ["index": 14, "count": 18, "title": "Former Inhabitants; and Winter Visitors",
                            "fraction": 0.61],
                "text": "I weathered some merry snow-storms, and spent some cheerful winter evenings by my fireside",
            ])
        }
        return id
    }

    func testTheWholeWay() async throws {
        let walden = try await waldenAtSeventyPercent()
        let started = Int(Date().timeIntervalSince1970)
        let app = XCUIApplication()
        app.launchArguments += ["-uitest", "-mockengine", "-publicdomain"]
        app.launch()

        // Pair.
        XCTAssertTrue(app.buttons["Reading sync"].waitForExistence(timeout: 10))
        pause(2)
        app.buttons["Reading sync"].tap()
        pause(2)
        fill(app.textFields["Server address"], server)
        fill(app.textFields["Code"], environment["LISTNR_READOVA_CODE"]?.lowercased() ?? token)
        pause(1)
        app.buttons["Connect"].tap()
        XCTAssertTrue(text(app, containing: "Last sync just now").waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Walden, Matched: Walden"].exists)
        XCTAssertTrue(app.buttons["Dracula (Ungekürzt), Matched: Dracula"].exists)
        XCTAssertTrue(app.buttons["The Time Machine, Is it The Time Machine?"].exists, "no author, so a question")
        pause(4)
        // The second sync finds an unchanged list.
        app.buttons["Test connection"].tap()
        XCTAssertTrue(text(app, containing: "The connection works.").waitForExistence(timeout: 10))
        pause(2)

        // By hand: a German audiobook and its English e-book.
        app.buttons["Stolz und Vorurteil, No e-book chosen"].tap()
        XCTAssertTrue(button(app, startingWith: "Pride and Prejudice by").waitForExistence(timeout: 8))
        pause(3)
        fill(app.textFields["Search your e-books"], "pride")
        pause(2)
        button(app, startingWith: "Pride and Prejudice by").tap()
        XCTAssertTrue(app.buttons["Stolz und Vorurteil, Chosen by you: Pride and Prejudice"]
            .waitForExistence(timeout: 8))
        pause(3)
        app.swipeDown(velocity: .fast)
        pause(3)

        // A likely one is asked about.
        button(app, startingWith: "The Time Machine by").tap()
        XCTAssertTrue(app.staticTexts["Is this your e-book?"].waitForExistence(timeout: 8))
        pause(3)
        app.buttons["Yes"].tap()
        pause(2)
        app.tabBars.firstMatch.buttons["Library"].tap()
        pause(1)

        // The offer, the jump, and back.
        button(app, startingWith: "Walden by").tap()
        XCTAssertTrue(text(app, containing: "is further on").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Found by the words on the page."].exists)
        XCTAssertTrue(app.staticTexts["0:00:10"].exists, "nothing moves before the tap")
        pause(5)
        app.buttons["Jump there"].tap()
        XCTAssertTrue(app.staticTexts["0:01:24"].waitForExistence(timeout: 6))
        pause(4)
        app.buttons["Back"].tap()
        XCTAssertTrue(app.staticTexts["0:00:10"].waitForExistence(timeout: 6))
        pause(3)

        // Going back is this phone's newest place; the server has it now.
        var position: [String: Any] = [:]
        for _ in 0..<20 {
            let entry = try await call("positions/\(walden)")
            position = try XCTUnwrap(entry["position"] as? [String: Any])
            if position["fraction"] as? Double != 0.7 { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(try XCTUnwrap(position["fraction"] as? Double), 10.0 / 120, accuracy: 0.001)
        XCTAssertEqual(position["source"] as? String, "app")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(position["ts"] as? Int), started)
        XCTAssertEqual((position["chapter"] as? [String: Any])?["title"] as? String, "Economy")
        let spoken = position["text"] as? String ?? ""
        XCTAssertTrue(spoken.hasPrefix("alone, in the woods, a mile from any neighbor"), spoken)
        XCTAssertTrue(spoken.hasSuffix("by the labor of my hands only."), spoken)
    }
}
