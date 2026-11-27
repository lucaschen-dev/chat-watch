import XCTest

final class SignInFlowTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testShowsWhatTheAppDoesAndTheSignInButton() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Chat Watch"].waitForExistence(timeout: 15))
        let start = app.buttons["continueWithChatGPT"]
        let reconnect = app.buttons["reconnect"]
        XCTAssertTrue(start.exists || reconnect.exists)

        app.buttons["privacyPolicy"].tap()
        XCTAssertTrue(app.navigationBars["隐私政策"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["登录与账号"].exists)
    }

    func testAPIKeyEntryIsSecure() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let gemini = app.buttons["provider-gemini"]
        XCTAssertTrue(gemini.waitForExistence(timeout: 10))
        gemini.tap()

        let field = app.secureTextFields["apiKeyField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let save = app.buttons["saveAPIKey"]
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled)
        XCTAssertTrue(app.switches["apiAgeConfirmation"].exists)
    }

    func testOpenAIAPIKeyAndChatGPTSignInAreSeparate() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let openAI = app.buttons["provider-openai"]
        XCTAssertTrue(openAI.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["continueWithChatGPT"].exists || app.buttons["reconnect"].exists)
        openAI.tap()

        XCTAssertTrue(app.secureTextFields["apiKeyField"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Manage API usage and keys on the OpenAI API platform."].exists)
    }

    func testRecentChatSyncCanBeToggled() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let history = app.buttons["recentChats"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        history.tap()

        let sync = app.switches["syncRecentChats"]
        XCTAssertTrue(sync.waitForExistence(timeout: 10))
        let initialValue = sync.value as? String
        XCTAssertTrue(initialValue == "0" || initialValue == "1")
        sync.tap()
        XCTAssertEqual(sync.value as? String, initialValue == "0" ? "1" : "0")
        sync.tap()
        XCTAssertEqual(sync.value as? String, initialValue)
    }

    /// The whole first-time connection with real taps, against the local mock:
    /// tap the button, accept the system's sign-in prompt, approve on the web
    /// page, and wait for the watch to report that it is connected.
    ///
    /// Needs `python3 Tools/mock_openai.py` running and a paired watch simulator
    /// whose app has been opened once. The watch app does not have to be open
    /// during the test: the system wakes it to receive the result. Run through
    /// `Tools/run_checks.sh`, which sets everything up; on its own the test is skipped.
    func testSignInAgainstTheMockConnectsTheWatch() throws {
        guard let port = ProcessInfo.processInfo.environment["MOCK_PORT"], !port.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MOCK_PORT to run the sign-in against Tools/mock_openai.py")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-mockPort", port, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let start = app.buttons["continueWithChatGPT"]
        let reconnect = app.buttons["reconnect"]
        XCTAssertTrue(start.waitForExistence(timeout: 15) || reconnect.exists)
        if start.exists {
            let ready = app.staticTexts.containing(NSPredicate(
                format: "identifier == %@ AND label == %@", "watchReadyStatus", "Your watch is ready."
            )).firstMatch
            XCTAssertTrue(ready.waitForExistence(timeout: 150), "the watch app has to be opened once on the paired watch simulator")
            start.tap()
        } else {
            reconnect.tap()
        }

        // iOS asks before a web sign-in sheet may share Safari's session.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let consent = springboard.alerts.buttons.matching(
            NSPredicate(format: "label IN %@", ["Continue", "继续"])
        ).firstMatch
        if consent.waitForExistence(timeout: 10) {
            consent.tap()
        }

        // The mock's consent page (absent when it runs with --auto-approve).
        let allow = app.webViews.links["Allow"]
        if allow.waitForExistence(timeout: 10) {
            allow.tap()
        }

        XCTAssertTrue(
            app.staticTexts["connectedTitle"].waitForExistence(timeout: 90),
            "the watch should finish the sign-in and report back"
        )
        XCTAssertTrue(app.staticTexts["tester@example.com"].exists)
        XCTAssertFalse(app.webViews.firstMatch.exists, "the sign-in sheet should have closed itself")
    }
}
