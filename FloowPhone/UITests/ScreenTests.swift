import XCTest

// Every screen against the stand-in API (FLOOW_FIXTURES): a screenshot of each, and the reader-app rule over each
// screen's visible text.
final class ScreenTests: XCTestCase {
    private static let banned = ["buy", "price", "$", "subscribe", "join", "sign up", "trial", "free", "charged", "http", "www."]

    @MainActor
    private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["FLOOW_FIXTURES"] = scenario
        app.launch()
        return app
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    @MainActor
    private func texts(_ s: any XCUIElementSnapshot) -> [String] {
        [s.label, s.title, s.value as? String, s.placeholderValue].compactMap { $0 }.filter { !$0.isEmpty }
            + s.children.flatMap { texts($0) }
    }

    @MainActor
    private func check(_ app: XCUIApplication, _ name: String) throws {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        for text in try texts(app.snapshot()) {
            let lower = text.lowercased()
            for word in Self.banned where lower.contains(word) {
                XCTFail("\(name): \"\(text)\" has \"\(word)\"")
            }
        }
    }

    /// The button sits fully above the on-screen keyboard.
    @MainActor
    private func assertAboveKeyboard(_ app: XCUIApplication, _ button: XCUIElement, _ name: String) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "no keyboard")
        XCTAssertTrue(button.exists, name)
        XCTAssertLessThanOrEqual(button.frame.maxY, keyboard.frame.minY, "\(name) is under the keyboard")
    }

    @MainActor
    private func signIn(_ app: XCUIApplication, _ address: String, screenshots: Bool) throws {
        let email = app.textFields["Email"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        if screenshots { try check(app, "01 Sign in") }
        email.tap()
        email.typeText(address)
        app.buttons["Send code"].tap()

        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        if screenshots { try check(app, "02 Sign in code") }
        code.tap()
        code.typeText("123456")
        app.buttons["Sign in"].tap()

        // Today comes first after signing in
        XCTAssertTrue(element(app, "today").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Morning flow"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testMemberScreens() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: true)
        try check(app, "03 Today")

        app.tabBars.buttons["Classes"].tap()
        XCTAssertTrue(app.buttons["Class type"].waitForExistence(timeout: 5))
        for name in ["Length", "Body area", "Equipment"] {
            XCTAssertTrue(app.buttons[name].exists, name)
        }
        XCTAssertTrue(element(app, "class.c-bi-1").waitForExistence(timeout: 5))
        try check(app, "04 Classes")

        app.buttons["Class type"].tap()
        for type in ["Body Intelligence", "Strength", "Breathwork", "Sound"] {
            XCTAssertTrue(app.buttons[type].waitForExistence(timeout: 5), type)
        }
        try check(app, "05 Class type filter")
        app.buttons["Strength"].tap()
        app.buttons["Show classes"].tap()
        let strength = element(app, "class.c-strength-1")
        XCTAssertTrue(strength.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove Strength"].exists)
        XCTAssertFalse(element(app, "class.c-bi-1").exists)
        try check(app, "06 Classes filtered")

        strength.tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Long strength"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Save"].exists)
        try check(app, "07 Class")

        app.buttons["Message Florence about this class"].tap()
        let message = app.textViews["Your message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.tap()
        message.typeText("How deep should the hold go?")
        let send = app.buttons["Send message"]
        assertAboveKeyboard(app, send, "Send message")
        try check(app, "07a Class message")
        app.buttons["Send message"].tap()
        XCTAssertTrue(app.staticTexts["Thanks for writing. A person will reply within one working day."].waitForExistence(timeout: 5))
        try check(app, "07b Class message sent")

        app.tabBars.buttons["Your practice"].tap()
        XCTAssertTrue(element(app, "class.c-bi-2").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["History"].exists)
        try check(app, "08 Your practice")

        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.staticTexts["Your membership is active."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["This device"].exists)
        try check(app, "09 Account")
        app.buttons["Sign out Web browser"].tap()
        XCTAssertTrue(app.buttons["Sign out Web browser"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Sign out Living room"].exists)
        let note = app.textViews["Your note to us"]
        XCTAssertTrue(note.exists)
        note.tap()
        note.typeText("Hello")
        assertAboveKeyboard(app, app.buttons["Send"], "Send")
        try check(app, "09a Write to us")
        app.buttons["Send"].tap()
        XCTAssertTrue(app.staticTexts["Thank you, we have your note"].waitForExistence(timeout: 5))

        app.buttons["Delete account"].tap()
        XCTAssertTrue(app.buttons["Delete my account"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Cancel instead"].exists)
        try check(app, "10 Delete account")
    }

    @MainActor
    func testDemoAccountGetsPlainLines() throws {
        continueAfterFailure = false
        let app = launch("demo")
        try signIn(app, "demo@example.com", screenshots: false)

        app.buttons["Play Morning flow"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["This is the demo account, so it cannot save classes."].waitForExistence(timeout: 5))
        try check(app, "11 Demo class")

        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.buttons["Delete account"].waitForExistence(timeout: 5))
        app.buttons["Delete account"].tap()
        XCTAssertTrue(app.buttons["Delete my account"].waitForExistence(timeout: 5))
        app.buttons["Delete my account"].tap()
        XCTAssertTrue(app.staticTexts["This is the demo account, so it cannot be changed."].waitForExistence(timeout: 5))
        try check(app, "12 Demo delete account")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
