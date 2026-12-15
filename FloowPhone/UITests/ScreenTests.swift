import XCTest

// Every screen against the stand-in API (FLOOW_FIXTURES): a screenshot of each, and the reader-app rule over each
// screen's visible text.
final class ScreenTests: XCTestCase {
    private static let banned = ["buy", "price", "$", "subscribe", "join", "sign up", "trial", "free", "charged", "http", "www."]

    @MainActor
    private func launch(_ scenario: String, offline: String? = nil, email: String? = nil,
                        arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["FLOOW_FIXTURES"] = scenario
        if let offline { app.launchEnvironment["FLOOW_OFFLINE"] = offline }
        if let email { app.launchEnvironment["FLOOW_EMAIL"] = email }
        app.launchArguments += arguments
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
        dismissSystemBanner()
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

    /// The simulator's own notices, such as "Ready for Apple Intelligence", slide over the top of the app: swiped
    /// away before a screenshot.
    @MainActor
    private func dismissSystemBanner() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any).matching(identifier: "NotificationShortLookView").firstMatch
        guard banner.exists, banner.isHittable else { return }
        // Swiped by coordinates from one frame read, so the gesture never looks the banner up again
        let frame = banner.frame
        let origin = springboard.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: frame.midX, dy: max(0, frame.minY - 100))))
        _ = banner.waitForNonExistence(timeout: 3)
    }

    /// The button sits at least 16pt above the on-screen keyboard, predictive bar included. XCUITest's keyboard element
    /// leaves the bar out, so the top edge is also read from the system's own keyboard frame, which the app shows in a
    /// probe (Fixtures.swift); the higher of the two counts.
    @MainActor
    private func assertAboveKeyboard(_ app: XCUIApplication, _ button: XCUIElement, _ name: String) {
        let keyboard = app.keyboards.firstMatch
        let probe = element(app, "keyboard-top")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "no keyboard")
        XCTAssertTrue(probe.exists, "no keyboard probe")
        XCTAssertTrue(button.exists, name)
        let top = { min(keyboard.frame.minY, (probe.value as? String).flatMap(Double.init).map { CGFloat($0) } ?? .infinity) }
        // The scroll to the button follows the keyboard up
        let clear = NSPredicate { _, _ in top() - button.frame.maxY >= 16 }
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: clear, object: nil)], timeout: 3)
        XCTAssertGreaterThanOrEqual(top() - button.frame.maxY, 16, "\(name) is less than 16pt above the keyboard")
    }

    /// The button spans the screen inside its 16pt margins.
    @MainActor
    private func assertFullWidth(_ app: XCUIApplication, _ button: XCUIElement, _ name: String) {
        XCTAssertTrue(button.exists, name)
        XCTAssertEqual(button.frame.width, app.windows.firstMatch.frame.width - 32, accuracy: 1, "\(name) is not full width")
    }

    @MainActor
    private func signIn(_ app: XCUIApplication, _ address: String, screenshots: Bool, today: String = "Morning flow") throws {
        let email = app.textFields["Email"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        if screenshots {
            assertFullWidth(app, app.buttons["Send code"], "Send code")
            assertFullWidth(app, app.buttons["Sign in with Apple"], "Sign in with Apple")
            try check(app, "01 Sign in")
        }
        email.tap()
        email.typeText(address)
        app.buttons["Send code"].tap()

        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        if screenshots {
            assertFullWidth(app, app.buttons["Sign in"], "Sign in")
            try check(app, "02 Sign in code")
        }
        code.tap()
        code.typeText("123456")
        app.buttons["Sign in"].tap()

        // Today comes first after signing in
        XCTAssertTrue(element(app, "today").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[today].waitForExistence(timeout: 5))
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
        // The paid time and the alternative, as plain text with no button or link
        XCTAssertTrue(app.staticTexts["Your membership is paid until 14 January."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Cancel instead and keep watching until 14 January"].exists)
        XCTAssertFalse(app.buttons["Cancel instead and keep watching until 14 January"].exists)
        XCTAssertFalse(app.links.firstMatch.exists)
        try check(app, "10 Delete account")
    }

    /// The player and the end screen show nothing that counts the member's practice.
    @MainActor
    private func checkNoMetrics(_ app: XCUIApplication, _ name: String) throws {
        for text in try texts(app.snapshot()) {
            let lower = text.lowercased()
            for word in ["streak", "in a row", "practised for", "minutes practised", "total"] where lower.contains(word) {
                XCTFail("\(name): \"\(text)\" has \"\(word)\"")
            }
        }
    }

    // The stand-in TV ("Living room") plays a class 30 times as fast, so a short class reaches its end.
    @MainActor
    func testPlayerScreens() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: false)

        app.buttons["Play Morning flow"].tap()
        XCTAssertTrue(app.staticTexts["Resume from 12:34"].waitForExistence(timeout: 5))
        app.buttons["Play"].tap()
        XCTAssertTrue(element(app, "player-room").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Close the class"].exists)
        XCTAssertTrue(app.buttons["Play on TV"].exists)
        try check(app, "13 Player")
        try checkNoMetrics(app, "13 Player")

        app.buttons["Close the class"].tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        app.buttons["Play on TV"].tap()
        XCTAssertTrue(app.buttons["Stop playing on TV"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Playing on Living room"].exists)
        try check(app, "14 TV room")
        try checkNoMetrics(app, "14 TV room")
        app.buttons["Stop playing on TV"].tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Resume from'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Resume from 12:34"].exists)
        try check(app, "15 Class after the TV")

        // Back to Today, so Done for today lands on it
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "today").waitForExistence(timeout: 5))
        app.tabBars.buttons["Classes"].tap()
        XCTAssertTrue(app.buttons["Class type"].waitForExistence(timeout: 5))
        app.buttons["Class type"].tap()
        XCTAssertTrue(app.buttons["Breathwork"].waitForExistence(timeout: 5))
        app.buttons["Breathwork"].tap()
        app.buttons["Show classes"].tap()
        let arrive = element(app, "class.c-breath-1")
        XCTAssertTrue(arrive.waitForExistence(timeout: 5))
        arrive.tap()
        XCTAssertTrue(app.buttons["Play on TV"].waitForExistence(timeout: 5))
        app.buttons["Play on TV"].tap()

        XCTAssertTrue(app.staticTexts["Thank you for practising today."].waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Next time"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Morning flow"].exists)
        XCTAssertTrue(app.buttons["Done for today"].exists)
        // No autoplay and no way to play another from here
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'play'")).firstMatch.exists)
        try check(app, "16 End screen")
        try checkNoMetrics(app, "16 End screen")

        app.buttons["Done for today"].tap()
        XCTAssertTrue(element(app, "today").waitForExistence(timeout: 5))
    }

    // An account without a membership sees no way to play, only a plain line.
    @MainActor
    func testNonMemberClassPage() throws {
        continueAfterFailure = false
        let app = launch("visitor")
        try signIn(app, "visitor@example.com", screenshots: false, today: "You are not a member yet.")

        app.tabBars.buttons["Classes"].tap()
        let morning = element(app, "class.c-bi-1")
        XCTAssertTrue(morning.waitForExistence(timeout: 5))
        morning.tap()
        XCTAssertTrue(app.staticTexts["Classes play for members."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Play"].exists)
        XCTAssertFalse(app.buttons["Play on TV"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Resume from'")).firstMatch.exists)
        XCTAssertFalse(app.links.firstMatch.exists)
        XCTAssertFalse(element(app, "player-room").exists)
        try check(app, "17 Non-member class")

        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.staticTexts["You are not a member yet."].waitForExistence(timeout: 5))
        try check(app, "18 Non-member account")
    }

    @MainActor
    func testDemoAccountGetsPlainLines() throws {
        continueAfterFailure = false
        let app = launch("demo")
        try signIn(app, "demo@example.com", screenshots: false)

        app.buttons["Play Morning flow"].tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
        // Save is shown, and cannot be pressed
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        try check(app, "11 Demo class")

        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.buttons["Delete account"].waitForExistence(timeout: 5))
        app.buttons["Delete account"].tap()
        let delete = app.buttons["Delete my account"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        // It can be pressed once the paid time has been checked
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: delete)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        // The API refuses the demo account's preview too: that is no reason to warn about paid time
        XCTAssertFalse(app.staticTexts["We could not check whether you have paid time left. Deleting ends any paid time at once."].exists)
        delete.tap()
        XCTAssertTrue(app.staticTexts["This is the demo account, so it cannot be changed."].waitForExistence(timeout: 5))
        try check(app, "12 Demo delete account")
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testFilterScreens() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: false)
        app.tabBars.buttons["Classes"].tap()
        XCTAssertTrue(element(app, "class.c-bi-1").waitForExistence(timeout: 5))

        for (name, option, shot) in [("Length", "20 to 30 min", "04a Length filter"),
                                     ("Body area", "Spine", "04b Body area filter"),
                                     ("Equipment", "Mat", "04c Equipment filter")] {
            app.buttons[name].tap()
            XCTAssertTrue(app.buttons["Show classes"].waitForExistence(timeout: 5), name)
            XCTAssertTrue(app.buttons[option].exists, option)
            try check(app, shot)
            app.buttons["Show classes"].tap()
            XCTAssertTrue(app.buttons["Show classes"].waitForNonExistence(timeout: 5), name)
        }

        // Strength classes for the spine: there are none
        app.buttons["Class type"].tap()
        XCTAssertTrue(app.buttons["Strength"].waitForExistence(timeout: 5))
        app.buttons["Strength"].tap()
        app.buttons["Show classes"].tap()
        XCTAssertTrue(app.buttons["Show classes"].waitForNonExistence(timeout: 5))
        app.buttons["Body area"].tap()
        XCTAssertTrue(app.buttons["Spine"].waitForExistence(timeout: 5))
        app.buttons["Spine"].tap()
        app.buttons["Show classes"].tap()
        XCTAssertTrue(app.staticTexts["No classes match these filters"].waitForExistence(timeout: 5))
        try check(app, "06a Classes no match")
    }

    @MainActor
    func testErrorScreens() throws {
        continueAfterFailure = false
        let app = launch("member", offline: "/api/classes")
        let email = app.textFields["Email"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        email.tap()
        email.typeText("member@example.com")
        app.buttons["Send code"].tap()
        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        code.tap()
        // The stand-in API refuses this one code (Fixtures.swift)
        code.typeText("000000")
        app.buttons["Sign in"].tap()
        XCTAssertTrue(app.staticTexts["That code is not right or has expired. Check the latest email, or send a new code."].waitForExistence(timeout: 5))
        try check(app, "19 Wrong code")

        code.tap()
        code.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "123456")
        app.buttons["Sign in"].tap()
        XCTAssertTrue(element(app, "today").waitForExistence(timeout: 5))
        app.tabBars.buttons["Classes"].tap()
        XCTAssertTrue(app.staticTexts["Classes could not load. Check your connection and pull down to try again."].waitForExistence(timeout: 5))
        try check(app, "20 No network")
    }

    /// Sign in with Apple first, then "or", then email. Send a new code works 30 seconds after each code is sent.
    @MainActor
    func testSignInNewCode() throws {
        continueAfterFailure = false
        let app = launch("member")
        let email = app.textFields["Email"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        let apple = app.buttons["Sign in with Apple"]
        let or = app.staticTexts["or"]
        let send = app.buttons["Send code"]
        XCTAssertTrue(apple.exists, "Sign in with Apple")
        XCTAssertTrue(or.exists, "the or divider")
        XCTAssertTrue(app.staticTexts["Sign in with the email your membership uses."].exists)
        XCTAssertLessThan(apple.frame.maxY, or.frame.minY, "Sign in with Apple comes first")
        XCTAssertLessThan(or.frame.maxY, email.frame.minY, "the divider sits between Apple and email")
        XCTAssertLessThan(email.frame.maxY, send.frame.minY, "Send code follows the email")
        assertFullWidth(app, apple, "Sign in with Apple")
        email.tap()
        email.typeText("member@example.com")
        assertAboveKeyboard(app, send, "Send code")
        send.tap()

        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        let sent = Date()
        let resend = app.buttons["Send a new code"]
        XCTAssertTrue(resend.exists, "Send a new code")
        XCTAssertFalse(resend.isEnabled, "Send a new code waits 30 seconds")
        code.tap()
        code.typeText("12")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: resend)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 45), .completed)
        XCTAssertGreaterThan(Date().timeIntervalSince(sent), 25, "Send a new code came back too soon")
        resend.tap()
        XCTAssertTrue(app.staticTexts["We sent a new code to member@example.com."].waitForExistence(timeout: 5))
        XCTAssertEqual(code.value as? String ?? "", "", "the old code is cleared")
        XCTAssertTrue(code.value(forKey: "hasKeyboardFocus") as? Bool ?? false, "the code box has the cursor")
        XCTAssertFalse(resend.isEnabled, "Send a new code waits again")
        try check(app, "02a Sign in, new code sent")

        code.typeText("000000")
        app.buttons["Sign in"].tap()
        XCTAssertTrue(app.staticTexts["That code is not right or has expired. Check the latest email, or send a new code."].waitForExistence(timeout: 5))
        XCTAssertTrue(resend.exists, "Send a new code after a wrong code")
        try check(app, "02b Sign in, wrong code")
    }

    /// The paid time could not load: Delete waits, with Try again.
    @MainActor
    func testDeleteWhenThePaidTimeCannotLoad() throws {
        continueAfterFailure = false
        let app = launch("member", offline: "/api/account/delete")
        try signIn(app, "member@example.com", screenshots: false)
        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.buttons["Delete account"].waitForExistence(timeout: 5))
        app.buttons["Delete account"].tap()
        XCTAssertTrue(app.staticTexts["We could not check whether you have paid time left. Try again."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Try again"].exists)
        XCTAssertFalse(app.buttons["Delete my account"].isEnabled)
        try check(app, "10a Delete account, paid time not loaded")
    }

    @MainActor
    func testLargeTextScreens() throws {
        continueAfterFailure = false
        let address = "florence.practice.member@example.com"
        let app = launch("member", email: address,
                         arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        try signIn(app, "member@example.com", screenshots: false)
        // Large text makes the move from sign-in to Today slower: the tap waits until the button can take it
        let open = app.buttons["Play Morning flow"]
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: 5), .completed)
        open.tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
        try check(app, "21 Class at accessibility XL")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.staticTexts["Your membership is active."].waitForExistence(timeout: 5))
        // The address stays on one line: about the height of the one-line "This device" in a smaller size, not two lines
        let email = app.staticTexts[address]
        XCTAssertTrue(email.exists)
        XCTAssertLessThan(email.frame.height, 1.8 * app.staticTexts["This device"].frame.height, "the address wraps")
        try check(app, "22 Account at accessibility XL")
    }
}
