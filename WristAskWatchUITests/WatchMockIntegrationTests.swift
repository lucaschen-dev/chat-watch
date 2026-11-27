import XCTest

/// The watch app against the local mock service instead of demo mode: a real
/// HTTP round trip, the real Keychain, and a real sign-out.
///
/// Needs `python3 Tools/mock_openai.py` running and the watch already connected
/// through the iPhone app (see `SignInFlowTests`). Run with
/// `TEST_RUNNER_MOCK_PORT=8787 xcodebuild test …`; otherwise it is skipped.
final class WatchMockIntegrationTests: XCTestCase {
    func testAsksThroughTheServiceThenSignsOut() throws {
        guard let port = ProcessInfo.processInfo.environment["MOCK_PORT"], !port.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_MOCK_PORT to run against Tools/mock_openai.py")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        let arguments = ["-mockPort", port, "-planNoticeShown", "YES", "-autoAsk", "你好，手表"]
        app.launchArguments = arguments + ["-chatSharingConsentVersion", "0", "-providerSharing", "()"]
        app.launch()

        let prompt = app.buttons["chatSharingPrompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["你好，手表"].exists)
        prompt.tap()
        let allow = app.buttons["chatSharingAllow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 10))
        for _ in 0..<5 where !allow.isHittable { app.swipeUp() }
        allow.tap()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))

        app.terminate()
        app.launchArguments = arguments
        app.launch()

        let answer = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "模拟回答")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 30), "the watch should be connected and get an answer from the mock")
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 30))

        let modelPicker = app.buttons["modelPicker"]
        XCTAssertTrue(modelPicker.waitForExistence(timeout: 10))
        modelPicker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["GPT-6.1 Sol"].waitForExistence(timeout: 15))
        let chatActions = app.buttons.matching(identifier: "chatActions").firstMatch
        XCTAssertTrue(chatActions.waitForExistence(timeout: 10))
        chatActions.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let recentChats = app.descendants(matching: .any).matching(identifier: "recentChatsSettings").firstMatch
        XCTAssertTrue(recentChats.waitForExistence(timeout: 10))
        let signOut = app.buttons["signOut"]
        for _ in 0..<8 where !(signOut.exists && signOut.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        signOut.tap()
        let confirm = app.buttons.matching(NSPredicate(
            format: "label IN %@", ["Sign Out of ChatGPT", "退出 ChatGPT", "登出 ChatGPT"]
        )).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()

        XCTAssertTrue(app.staticTexts["connectTitle"].waitForExistence(timeout: 20))
    }
}
