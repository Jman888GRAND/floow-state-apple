import UIKit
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
        app.buttons["Show 2 classes"].tap()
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
        XCTAssertTrue(app.staticTexts["If you cancel instead, you keep watching until 14 January and your class history is kept."].exists)
        XCTAssertFalse(app.buttons["If you cancel instead, you keep watching until 14 January and your class history is kept."].exists)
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

        app.buttons["Continue Morning flow"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Start from the beginning"].exists)
        app.buttons["Continue"].tap()
        XCTAssertTrue(element(app, "player-room").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Close the class"].exists)
        XCTAssertTrue(app.buttons["Play on TV"].exists)
        try check(app, "13 Player")
        try checkNoMetrics(app, "13 Player")

        app.buttons["Close the class"].tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        app.buttons["Play on TV"].tap()
        XCTAssertTrue(app.buttons["Chromecast"].waitForExistence(timeout: 5))
        app.buttons["Chromecast"].tap()
        XCTAssertTrue(app.buttons["Stop playing on TV"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Playing on Living room"].exists)
        try check(app, "14 TV room")
        try checkNoMetrics(app, "14 TV room")
        app.buttons["Stop playing on TV"].tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Start from the beginning"].exists)
        try check(app, "15 Class after the TV")

        // Back to Today, so Done for today lands on it
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element(app, "today").waitForExistence(timeout: 5))
        app.tabBars.buttons["Classes"].tap()
        XCTAssertTrue(app.buttons["Class type"].waitForExistence(timeout: 5))
        app.buttons["Class type"].tap()
        XCTAssertTrue(app.buttons["Breathwork"].waitForExistence(timeout: 5))
        app.buttons["Breathwork"].tap()
        app.buttons["Show 1 class"].tap()
        let arrive = element(app, "class.c-breath-1")
        XCTAssertTrue(arrive.waitForExistence(timeout: 5))
        arrive.tap()
        XCTAssertTrue(app.buttons["Play on TV"].waitForExistence(timeout: 5))
        app.buttons["Play on TV"].tap()
        XCTAssertTrue(app.buttons["Chromecast"].waitForExistence(timeout: 5))
        app.buttons["Chromecast"].tap()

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
        XCTAssertFalse(app.buttons["Continue"].exists)
        XCTAssertFalse(app.buttons["Start from the beginning"].exists)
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

        app.buttons["Continue Morning flow"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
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
            XCTAssertTrue(app.buttons["Show 6 classes"].waitForExistence(timeout: 5), name)
            XCTAssertTrue(app.buttons[option].exists, option)
            try check(app, shot)
            app.buttons["Show 6 classes"].tap()
            XCTAssertTrue(app.buttons["Show 6 classes"].waitForNonExistence(timeout: 5), name)
        }

        // Strength classes for the spine: there are none
        app.buttons["Class type"].tap()
        XCTAssertTrue(app.buttons["Strength"].waitForExistence(timeout: 5))
        app.buttons["Strength"].tap()
        app.buttons["Show 2 classes"].tap()
        XCTAssertTrue(app.buttons["Show 2 classes"].waitForNonExistence(timeout: 5))
        app.buttons["Body area"].tap()
        XCTAssertTrue(app.buttons["Spine"].waitForExistence(timeout: 5))
        app.buttons["Spine"].tap()
        app.buttons["Show 0 classes"].tap()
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
        XCTAssertTrue(app.staticTexts["Classes could not load. Check your connection and try again."].waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.staticTexts["We could not check whether you have paid time left."].waitForExistence(timeout: 5))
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
        let open = app.buttons["Continue Morning flow"]
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: 5), .completed)
        open.tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        try check(app, "21 Class at accessibility XL")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.staticTexts["Your membership is active."].waitForExistence(timeout: 5))
        // The address wraps to at most two lines at full size and is not cut: against the one-line "This device" in a
        // smaller size, more than one line and under three, inside the page's margins
        let email = app.staticTexts[address]
        XCTAssertTrue(email.exists)
        let line = app.staticTexts["This device"].frame.height
        XCTAssertGreaterThan(email.frame.height, 1.5 * line, "the address is squeezed onto one line")
        XCTAssertLessThan(email.frame.height, 2.8 * line, "the address takes more than two lines")
        XCTAssertLessThanOrEqual(email.frame.maxX, app.windows.firstMatch.frame.width - 15, "the address runs past the margin")
        try check(app, "22 Account at accessibility XL")
    }

    /// Signs in with a code and waits for Today, whatever Today then shows.
    @MainActor
    private func enter(_ app: XCUIApplication, _ address: String) {
        let email = app.textFields["Email"]
        XCTAssertTrue(email.waitForExistence(timeout: 20))
        email.tap()
        email.typeText(address)
        app.buttons["Send code"].tap()
        let code = app.textFields["Code"]
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        code.tap()
        code.typeText("123456")
        app.buttons["Sign in"].tap()
        XCTAssertTrue(element(app, "today").waitForExistence(timeout: 5))
    }

    /// The tab bar: each place's symbol above its name, and the chosen one selected.
    @MainActor
    func testTabBar() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: false)
        let places = ["Today", "Classes", "Your practice", "Account"]
        XCTAssertTrue(app.tabBars.buttons["Today"].isSelected)
        for place in places.dropFirst() + ["Today"] {
            let tab = app.tabBars.buttons[place]
            tab.tap()
            XCTAssertTrue(tab.waitForExistence(timeout: 5), place)
            XCTAssertTrue(tab.isSelected, "\(place) is not selected")
            for other in places where other != place {
                XCTAssertFalse(app.tabBars.buttons[other].isSelected, "\(other) is selected too")
            }
        }
        try check(app, "03a Tab bar")
    }

    /// While the API answers, each page shows placeholder shapes in its own layout, then the page.
    @MainActor
    func testLoadingScreens() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FLOOW_FIXTURES"] = "member"
        app.launchEnvironment["FLOOW_SLOW"] = "/api/me,/api/classes,/api/practice"
        app.launch()
        enter(app, "member@example.com")
        let loading = element(app, "loading")

        XCTAssertTrue(loading.waitForExistence(timeout: 5), "Today")
        try check(app, "23 Today loading")
        XCTAssertTrue(app.buttons["Continue Morning flow"].waitForExistence(timeout: 30))
        XCTAssertFalse(loading.exists)

        app.buttons["Continue Morning flow"].tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        XCTAssertTrue(loading.waitForExistence(timeout: 5), "class page")
        try check(app, "24 Class loading")
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 30))
        XCTAssertFalse(loading.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        for (place, shown, shot) in [("Classes", "class.c-bi-1", "25 Classes loading"),
                                     ("Your practice", "class.c-bi-2", "26 Your practice loading")] {
            app.tabBars.buttons[place].tap()
            XCTAssertTrue(loading.waitForExistence(timeout: 5), place)
            try check(app, shot)
            XCTAssertTrue(element(app, shown).waitForExistence(timeout: 30), place)
            XCTAssertFalse(loading.exists, place)
        }

        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(loading.waitForExistence(timeout: 5), "Account")
        try check(app, "27 Account loading")
        XCTAssertTrue(app.staticTexts["Your membership is active."].waitForExistence(timeout: 30))
        XCTAssertFalse(loading.exists)
    }

    /// A page that cannot load says so in the error box, with Try again inside it.
    @MainActor
    private func assertError(_ app: XCUIApplication, _ line: String, _ shot: String) throws {
        XCTAssertTrue(app.staticTexts[line].waitForExistence(timeout: 5), line)
        let retry = app.buttons["Try again"]
        XCTAssertTrue(retry.exists, "no Try again under \(line)")
        XCTAssertGreaterThan(retry.frame.minY, app.staticTexts[line].frame.maxY, "Try again is not under \(line)")
        try check(app, shot)
        // Still offline: the page tries again and says so again
        retry.tap()
        XCTAssertTrue(app.staticTexts[line].waitForExistence(timeout: 5), line)
        XCTAssertTrue(app.buttons["Try again"].exists)
    }

    @MainActor
    func testPageErrors() throws {
        continueAfterFailure = false
        let app = launch("member", offline: "/api/me,/api/practice")
        enter(app, "member@example.com")
        try assertError(app, "Today could not load. Check your connection and try again.", "28 Today error")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'pull down'")).firstMatch.exists)

        app.tabBars.buttons["Classes"].tap()
        let morning = element(app, "class.c-bi-1")
        XCTAssertTrue(morning.waitForExistence(timeout: 5))
        morning.tap()
        XCTAssertTrue(element(app, "class-page").waitForExistence(timeout: 5))
        try assertError(app, "This class could not load. Check your connection and try again.", "29 Class error")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.tabBars.buttons["Your practice"].tap()
        try assertError(app, "Your practice could not load. Check your connection and try again.", "30 Your practice error")

        app.tabBars.buttons["Account"].tap()
        try assertError(app, "Your account could not load. Check your connection and try again.", "31 Account error")
    }

    /// The devices list could not load; and what deleting the account means.
    @MainActor
    func testAccountErrorsAndDeleteWording() throws {
        continueAfterFailure = false
        let app = launch("member", offline: "/api/account/devices")
        try signIn(app, "member@example.com", screenshots: false)
        app.tabBars.buttons["Account"].tap()
        XCTAssertTrue(app.staticTexts["Your membership is active."].waitForExistence(timeout: 5))
        try assertError(app, "Your devices could not load. Check your connection and try again.", "32 Devices error")

        // No grey line under Write to us
        XCTAssertFalse(app.staticTexts["About a class? Use \"Message Florence about this class\" on the class page."].exists)

        app.buttons["Delete account"].tap()
        XCTAssertTrue(app.buttons["Delete my account"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Your membership is paid until 14 January."].waitForExistence(timeout: 5))
        let instead = "If you cancel instead, you keep watching until 14 January and your class history is kept."
        XCTAssertTrue(app.staticTexts[instead].exists)
        XCTAssertFalse(app.buttons[instead].exists)
        XCTAssertTrue(app.staticTexts["Deleting also stops your payments."].exists)
        XCTAssertFalse(app.links.firstMatch.exists)
        try check(app, "10b Delete account, payments stop")
    }

    /// The filter sheet counts the classes it will show as boxes are ticked; no match leaves one Clear all.
    @MainActor
    func testFilterCounts() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: false)
        app.tabBars.buttons["Classes"].tap()
        XCTAssertTrue(element(app, "class.c-bi-1").waitForExistence(timeout: 5))

        app.buttons["Class type"].tap()
        XCTAssertTrue(app.buttons["Show 6 classes"].waitForExistence(timeout: 5))
        app.buttons["Strength"].tap()
        XCTAssertTrue(app.buttons["Show 2 classes"].waitForExistence(timeout: 5))
        app.buttons["Breathwork"].tap()
        XCTAssertTrue(app.buttons["Show 3 classes"].waitForExistence(timeout: 5))
        try check(app, "05a Class type filter, counted")
        app.buttons["Show 3 classes"].tap()
        XCTAssertTrue(element(app, "class.c-breath-1").waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Class type"].value as? String, "2 selected")
        XCTAssertEqual(app.buttons["Length"].value as? String ?? "", "")

        app.buttons["Body area"].tap()
        XCTAssertTrue(app.buttons["Spine"].waitForExistence(timeout: 5))
        app.buttons["Spine"].tap()
        XCTAssertTrue(app.buttons["Show 0 classes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Show 0 classes"].isEnabled)
        app.buttons["Show 0 classes"].tap()
        XCTAssertTrue(app.staticTexts["No classes match these filters"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Clear all'")).count, 1)
        try check(app, "06b Classes no match, one Clear all")
        app.buttons["Clear all"].tap()
        XCTAssertTrue(element(app, "class.c-bi-1").waitForExistence(timeout: 5))
    }

    /// Someone without a membership sees which account they are signed in to, and can sign in with another email.
    @MainActor
    private func checkSignedInAs(_ scenario: String, _ address: String, _ line: String, _ shots: String) throws {
        continueAfterFailure = false
        let app = launch(scenario)
        try signIn(app, address, screenshots: false, today: "You are not a member yet.")
        XCTAssertTrue(app.staticTexts[line].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Use a different email"].exists)
        try check(app, "\(shots)a Non-member Today")

        app.tabBars.buttons["Classes"].tap()
        let morning = element(app, "class.c-bi-1")
        XCTAssertTrue(morning.waitForExistence(timeout: 5))
        morning.tap()
        XCTAssertTrue(app.staticTexts["Classes play for members."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[line].exists)
        XCTAssertFalse(app.links.firstMatch.exists)
        try check(app, "\(shots)b Non-member class")

        app.buttons["Use a different email"].tap()
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testNonMemberWithEmailCanUseAnother() throws {
        try checkSignedInAs("visitor", "visitor@example.com", "You are signed in as visitor@example.com.", "17")
    }

    @MainActor
    func testNonMemberWithAppleOnlyCanUseAnEmail() throws {
        try checkSignedInAs("appleOnly", "apple@example.com", "You are signed in with Apple.", "17c")
    }

    @MainActor
    func testDemoSaveSaysWhy() throws {
        continueAfterFailure = false
        let app = launch("demo")
        try signIn(app, "demo@example.com", screenshots: false)
        app.buttons["Continue Morning flow"].tap()
        XCTAssertTrue(app.staticTexts["This is the demo account, so it cannot save classes."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        try check(app, "11a Demo class, Save says why")
    }

    /// A class left part way carries on, or starts from the beginning; no time is shown.
    @MainActor
    func testClassPageContinue() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: false)
        app.buttons["Continue Morning flow"].tap()
        let carryOn = app.buttons["Continue"]
        XCTAssertTrue(carryOn.waitForExistence(timeout: 5))
        let start = app.buttons["Start from the beginning"]
        XCTAssertTrue(start.exists)
        XCTAssertLessThan(carryOn.frame.minY, start.frame.minY, "Start from the beginning is not under Continue")
        XCTAssertFalse(app.buttons["Play"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '12:34'")).firstMatch.exists)
        try check(app, "33 Class with Continue")
        start.tap()
        XCTAssertTrue(element(app, "player-room").waitForExistence(timeout: 5))
    }

    /// Play on TV offers the TVs. The class on the TV has a remote with the TV's volume, and a bar above the tab bar on
    /// every other screen opens it.
    @MainActor
    func testTvRemoteAndBar() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: false)
        app.buttons["Continue Morning flow"].tap()
        let playOnTv = app.buttons["Play on TV"]
        XCTAssertTrue(playOnTv.waitForExistence(timeout: 5))
        playOnTv.tap()

        XCTAssertTrue(app.staticTexts["Choose a TV"].waitForExistence(timeout: 5))
        let chromecast = app.buttons["Chromecast"]
        let airPlay = app.buttons["Apple TV (AirPlay)"]
        XCTAssertTrue(chromecast.exists, "Chromecast")
        XCTAssertTrue(airPlay.exists, "Apple TV (AirPlay)")
        // The rows are built at 56pt; iOS 26 draws the half-height sheet floating 8pt in from each side, scaled by
        // (width - 16) / width
        let width = app.windows.firstMatch.frame.width
        let row = max(48, 56 * (width - 16) / width - 0.5)
        let settled = NSPredicate { _, _ in chromecast.frame.height >= row && airPlay.frame.height >= row }
        _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 5)
        XCTAssertGreaterThanOrEqual(chromecast.frame.height, row, "the Chromecast row is under 56pt")
        XCTAssertGreaterThanOrEqual(airPlay.frame.height, row, "the AirPlay row is under 56pt")
        try check(app, "34 Choose a TV")
        chromecast.tap()

        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        // Paused, so the stand-in TV does not reach the end of the class during the test
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
        for name in ["Back 15 seconds", "Forward 15 seconds", "Stop playing on TV"] {
            XCTAssertTrue(app.buttons[name].exists, name)
        }
        XCTAssertTrue(app.sliders["TV volume"].exists, "TV volume")
        XCTAssertTrue(element(app, "Where the class is").exists, "Where the class is")
        XCTAssertTrue(app.staticTexts["Playing on Living room"].exists)
        XCTAssertFalse(app.buttons["Continue"].exists)
        XCTAssertFalse(app.buttons["Start from the beginning"].exists)
        XCTAssertFalse(element(app, "cast-bar").exists)
        // The shot shows the volume, which sits below the first screen
        let stop = app.buttons["Stop playing on TV"]
        for _ in 0..<6 where !stop.isHittable {
            element(app, "class-page").swipeUp(velocity: .slow)
        }
        XCTAssertTrue(app.sliders["TV volume"].isHittable, "TV volume never came on screen")
        try check(app, "35 TV remote")

        app.tabBars.buttons["Classes"].tap()
        let bar = app.buttons["Morning flow on Living room"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "cast-bar").exists)
        XCTAssertLessThanOrEqual(element(app, "cast-bar").frame.maxY, app.tabBars.firstMatch.frame.minY + 1,
                                 "the bar is not above the tab bar")
        XCTAssertGreaterThanOrEqual(element(app, "cast-bar").frame.height, 63, "the bar is under 64pt")
        try check(app, "36 Bar on Classes")

        bar.tap()
        XCTAssertTrue(app.sliders["TV volume"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Stop playing on TV"].exists)
        XCTAssertTrue(app.staticTexts["Morning flow"].exists)
        XCTAssertFalse(element(app, "cast-bar").exists)
        try check(app, "37 TV remote from the bar")
        app.buttons["Stop playing on TV"].tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "cast-bar").exists)
    }

    /// The bar opens the remote even when the class page cannot load: Pause and Stop sit above the error.
    @MainActor
    func testBarOpensTheRemoteWhenTheClassCannotLoad() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FLOOW_FIXTURES"] = "member"
        app.launchEnvironment["FLOOW_OFFLINE_ON_TV"] = "/api/classes/c-bi-1,/api/practice,/api/progress/c-bi-1,/api/me"
        app.launch()
        try signIn(app, "member@example.com", screenshots: false)
        app.buttons["Continue Morning flow"].tap()
        let playOnTv = app.buttons["Play on TV"]
        XCTAssertTrue(playOnTv.waitForExistence(timeout: 5))
        playOnTv.tap()
        let chromecast = app.buttons["Chromecast"]
        XCTAssertTrue(chromecast.waitForExistence(timeout: 5))
        chromecast.tap()
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        // Paused, so the stand-in TV does not reach the end of the class during the test
        pause.tap()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))

        app.tabBars.buttons["Classes"].tap()
        let bar = app.buttons["Morning flow on Living room"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        let retry = app.buttons["Try again"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        let stop = app.buttons["Stop playing on TV"]
        XCTAssertTrue(stop.exists, "Stop playing on TV")
        XCTAssertTrue(app.buttons["Play"].exists, "Play")
        XCTAssertTrue(app.staticTexts["Playing on Living room"].exists)
        XCTAssertTrue(app.staticTexts["Morning flow"].exists)
        XCTAssertLessThanOrEqual(stop.frame.maxY, retry.frame.minY, "the remote is not above the error")
        try check(app, "38 TV remote while the class cannot load")
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 5))
        XCTAssertFalse(element(app, "cast-bar").exists)
    }

    /// The player's own Play on TV offers the TVs too. A TV this phone is already joined to, playing another phone's
    /// class, gets nothing until it is chosen.
    @MainActor
    func testPlayerPlayOnTvOffersTheTvs() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["FLOOW_FIXTURES"] = "member"
        app.launchEnvironment["FLOOW_TV"] = "Living room"
        app.launch()
        try signIn(app, "member@example.com", screenshots: false)
        app.buttons["Continue Morning flow"].tap()
        let carryOn = app.buttons["Continue"]
        XCTAssertTrue(carryOn.waitForExistence(timeout: 5))
        carryOn.tap()
        XCTAssertTrue(element(app, "player-room").waitForExistence(timeout: 5))
        app.buttons["Play on TV"].tap()

        let title = app.staticTexts["Choose a TV"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Play on Living room"].exists)
        // Closed without a choice: the class stays here and nothing goes to the TV
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)))
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(element(app, "player-room").exists)
        XCTAssertFalse(app.staticTexts["Playing on Living room"].exists)
        XCTAssertFalse(app.buttons["Stop playing on TV"].exists)
    }

    /// At accessibility sizes Play on TV and Save each take the full width, one above the other.
    @MainActor
    func testLargeTextClassButtonsStack() throws {
        continueAfterFailure = false
        let app = launch("member", arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        try signIn(app, "member@example.com", screenshots: false)
        let open = app.buttons["Continue Morning flow"]
        let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: open)
        XCTAssertEqual(XCTWaiter.wait(for: [hittable], timeout: 5), .completed)
        open.tap()
        let tv = app.buttons["Play on TV"]
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        assertFullWidth(app, tv, "Play on TV")
        assertFullWidth(app, save, "Save")
        XCTAssertLessThanOrEqual(tv.frame.maxY, save.frame.minY, "Play on TV is not above Save")
        // The shot shows the buttons, which large text pushes below the first screen
        for _ in 0..<6 where !save.isHittable {
            element(app, "class-page").swipeUp(velocity: .slow)
        }
        XCTAssertTrue(save.isHittable, "Save never came on screen")
        XCTAssertTrue(tv.isHittable, "Play on TV is not on screen with Save")
        try check(app, "21a Class buttons at accessibility XL")
    }

    // MARK: Pictures and Continue marks

    /// The colour on screen at a point, as sRGB 0 to 255.
    @MainActor
    private func colour(_ app: XCUIApplication, at point: CGPoint) -> [Int] {
        let image = app.screenshot().image
        guard let cg = image.cgImage else { return [] }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            // The image drawn so the pixel under the point lands on the context's one pixel
            let x = (point.x * image.scale).rounded(.down)
            let y = (point.y * image.scale).rounded(.down)
            context.draw(cg, in: CGRect(x: -x, y: y + 1 - CGFloat(cg.height), width: CGFloat(cg.width), height: CGFloat(cg.height)))
        }
        return pixel.prefix(3).map(Int.init)
    }

    /// A class picture shows at the point: the stand-in's stills are dark at their edges, the grey block is light.
    @MainActor
    private func assertPicture(_ app: XCUIApplication, at point: CGPoint, _ name: String) {
        let dark = NSPredicate { _, _ in (self.colour(app, at: point).max() ?? 255) < 140 }
        let shown = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: dark, object: nil)], timeout: 5)
        XCTAssertEqual(shown, .completed, "\(name): no picture at \(point), \(colour(app, at: point))")
    }

    /// The grey block, Palette.shade (#DCD5C8), shows at the point.
    @MainActor
    private func assertGrey(_ app: XCUIApplication, at point: CGPoint, _ name: String) {
        let seen = colour(app, at: point)
        XCTAssertEqual(seen.count, 3, name)
        for (channel, grey) in zip(seen, [0xDC, 0xD5, 0xC8]) {
            XCTAssertEqual(Double(channel), Double(grey), accuracy: 12, "\(name): not the grey block at \(point), \(seen)")
        }
    }

    /// Each page shows its class pictures from the API, a picture that cannot load leaves the grey block, and Your
    /// practice marks the class left part way.
    @MainActor
    func testClassPicturesAndContinueMarks() throws {
        continueAfterFailure = false
        let app = launch("member")
        try signIn(app, "member@example.com", screenshots: false)

        // Today: the picture sits 16pt above the class name
        let todayName = element(app, "today").staticTexts["Morning flow"]
        XCTAssertTrue(todayName.waitForExistence(timeout: 5))
        assertPicture(app, at: CGPoint(x: todayName.frame.minX + 12, y: todayName.frame.minY - 28), "Today")
        try check(app, "40 Today with pictures")

        // Saved, so Your practice has a saved class left part way
        app.buttons["Continue Morning flow"].tap()
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.buttons["Saved"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.tabBars.buttons["Classes"].tap()
        let morning = element(app, "class.c-bi-1")
        XCTAssertTrue(morning.waitForExistence(timeout: 5))
        assertPicture(app, at: CGPoint(x: morning.frame.minX + 12, y: morning.frame.minY + 12), "Classes")
        try check(app, "41 Classes with pictures")
        // Bowl rest's still is missing on purpose (Fixtures.swift)
        let bowl = element(app, "class.c-sound-1")
        XCTAssertTrue(bowl.exists)
        for _ in 0..<8 where !bowl.isHittable {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertGreaterThan(bowl.frame.minY, app.navigationBars.firstMatch.frame.maxY, "Bowl rest's picture is under the bar")
        assertGrey(app, at: CGPoint(x: bowl.frame.minX + 12, y: bowl.frame.minY + 12), "Bowl rest")

        app.tabBars.buttons["Your practice"].tap()
        let hips = element(app, "class.c-bi-2")
        XCTAssertTrue(hips.waitForExistence(timeout: 5))
        assertPicture(app, at: CGPoint(x: hips.frame.minX + 12, y: hips.frame.midY), "Your practice")
        // Morning flow: saved, and played twice
        let rows = app.buttons.matching(identifier: "class.c-bi-1")
        XCTAssertEqual(rows.count, 3)
        let labels = rows.allElementsBoundByIndex.map(\.label)
        XCTAssertEqual(labels.filter { $0.hasPrefix("Continue") }.count, 1, "Continue above the saved class: \(labels)")
        XCTAssertEqual(labels.filter { $0.contains(" · Continue") }.count, 1, "Continue on the newest play only: \(labels)")
        // Long strength was played to its end
        XCTAssertFalse(element(app, "class.c-strength-1").label.contains("Continue"))
        try check(app, "42 Your practice with pictures")

        // The class page loads its class on its own
        hips.tap()
        let type = element(app, "class-page").staticTexts["Body Intelligence"]
        XCTAssertTrue(type.waitForExistence(timeout: 5))
        assertPicture(app, at: CGPoint(x: type.frame.minX + 12, y: type.frame.minY - 28), "Class page")
        try check(app, "43 Class with picture")
    }

    /// The end card's next class has its picture, and its name on two lines at the largest text size rather than cut.
    @MainActor
    func testEndCardAtLargestText() throws {
        continueAfterFailure = false
        // Long enough for two lines beside the picture at this size: "Morning flow" alone fits on one
        let title = "Morning flow, slowly"
        let app = XCUIApplication()
        app.launchEnvironment["FLOOW_FIXTURES"] = "member"
        app.launchEnvironment["FLOOW_TODAY_TITLE"] = title
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        try signIn(app, "member@example.com", screenshots: false, today: title)
        app.tabBars.buttons["Classes"].tap()
        let arrive = element(app, "class.c-breath-1")
        XCTAssertTrue(arrive.waitForExistence(timeout: 5))
        for _ in 0..<12 where !arrive.isHittable {
            app.swipeUp(velocity: .slow)
        }
        arrive.tap()
        let tv = app.buttons["Play on TV"]
        XCTAssertTrue(tv.waitForExistence(timeout: 5))
        for _ in 0..<8 where !tv.isHittable {
            element(app, "class-page").swipeUp(velocity: .slow)
        }
        tv.tap()
        let chromecast = app.buttons["Chromecast"]
        XCTAssertTrue(chromecast.waitForExistence(timeout: 5))
        chromecast.tap()

        // Arrive plays to its end on the stand-in TV; today's class is next
        let end = element(app, "end-screen")
        XCTAssertTrue(end.staticTexts["Next time"].waitForExistence(timeout: 40))
        let name = end.staticTexts[title]
        let meta = end.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Spine'")).firstMatch
        XCTAssertTrue(name.exists)
        XCTAssertTrue(meta.exists)
        for _ in 0..<6 where !(name.isHittable && meta.isHittable) {
            end.swipeUp(velocity: .slow)
        }
        try check(app, "44 End card at accessibility XXXL")
        // One line of the name is under 1.5 times its font size, two lines over 2
        let size = UIFontMetrics(forTextStyle: .headline).scaledValue(
            for: 18, compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge))
        let frames = "name \(name.frame), details \(meta.frame), Next time \(end.staticTexts["Next time"].frame), "
            + "end screen \(end.frame); the name is built with lineLimit(2)"
        XCTAssertGreaterThan(name.frame.height, 1.8 * size, "the name is cut to one line: \(frames)")
        XCTAssertLessThan(name.frame.height, 3.2 * size, "the name takes more than two lines")
        XCTAssertLessThanOrEqual(name.frame.maxX, app.windows.firstMatch.frame.width - 15, "the name runs past the margin")
        // The picture sits at the card's left, level with the middle of the name and its details
        assertPicture(app, at: CGPoint(x: name.frame.minX - 16 - 84, y: (name.frame.minY + meta.frame.maxY) / 2), "End card")
    }
}
