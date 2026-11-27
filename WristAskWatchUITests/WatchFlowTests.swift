import XCTest

/// Drives the watch app with real taps. It runs in the app's demo mode
/// (`-demoMode YES`): canned replies, no account and no network, so these
/// tests are self-contained.
final class WatchFlowTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// `pinyinKeyboard` controls whether the optional pad opens from Chat,
    /// independent of earlier runs. Pass `nil` to use the stored preference.
    private func launch(
        _ extra: [String] = [], planNoticeShown: Bool = true,
        pinyinKeyboard: Bool? = false, consentVersion: Int? = 1,
        language: String = "zh-Hans"
    ) {
        let keyboard = pinyinKeyboard.map { ["-usePinyinKeyboard", $0 ? "YES" : "NO"] } ?? []
        let consent = consentVersion.map { ["-chatSharingConsentVersion", String($0)] } ?? []
        let sharing = consentVersion == 0 ? ["-providerSharing", "()"] : []
        app.launchArguments = [
            "-demoMode", "YES",
            "-AppleLanguages", "(\(language))",
            "-pairedPhoneLanguage", language,
            "-planNoticeShown", planNoticeShown ? "YES" : "NO",
            "-selectedModel", "demo-sol",
        ] + keyboard + consent + sharing + extra
        app.launch()
    }

    private var chatActions: XCUIElement {
        app.buttons.matching(identifier: "chatActions").firstMatch
    }

    private var modelPicker: XCUIElement {
        app.buttons.matching(identifier: "modelPicker").firstMatch
    }

    private var recentChats: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "recentChatsSettings").firstMatch
    }

    private func openModels() {
        XCTAssertTrue(modelPicker.waitForExistence(timeout: 15))
        modelPicker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["GPT-6.1 Sol"].waitForExistence(timeout: 10))
    }

    private func openChatActions(label: String = "聊天") {
        openModels()
        XCTAssertTrue(chatActions.waitForExistence(timeout: 10))
        XCTAssertEqual(chatActions.label, label)
        chatActions.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(recentChats.waitForExistence(timeout: 10))
    }

    /// Keeps a screenshot in the test report.
    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func text(containing fragment: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
    }

    private func scrollToChatAction(_ element: XCUIElement) {
        // Hold at the end so selection rows are not skipped by scroll momentum.
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
        let bottom = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.69))
        for _ in 0..<12 where !(element.exists && element.isHittable) {
            bottom.press(forDuration: 0.05, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
    }

    func testStartsReadyToAsk() {
        launch()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["ask"].label, "问点什么")
        XCTAssertFalse(chatActions.exists)
        XCTAssertEqual(modelPicker.label, "模型：GPT-6.1 Sol")
    }

    func testEnglishLabelsFollowThePairedPhoneLanguage() {
        launch(language: "en")
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["ask"].label, "Ask a question")
        XCTAssertEqual(modelPicker.label, "Model: GPT-6.1 Sol")
        openChatActions(label: "Chat")
        XCTAssertEqual(recentChats.label, "Recent Chats")
    }

    func testFirstRunNoticeIsShownOnceAndDismissed() {
        launch(planNoticeShown: false)
        let acknowledge = app.buttons["planNoticeOK"]
        XCTAssertTrue(acknowledge.waitForExistence(timeout: 15))
        XCTAssertTrue(text(containing: "ChatGPT 套餐").exists)
        acknowledge.tap()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))
    }

    func testChatSharingCanBeDeclinedAllowedAndWithdrawn() {
        let unsent = "不同意时不发送"
        launch(["-autoAsk", unsent], consentVersion: 0)
        let prompt = app.buttons["chatSharingPrompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["ask"].exists)
        XCTAssertFalse(app.staticTexts[unsent].exists)

        prompt.tap()
        let disclosure = app.staticTexts["chatSharingDisclosure"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 10))
        XCTAssertTrue(disclosure.label.contains("OpenAI"))
        XCTAssertTrue(disclosure.label.contains("24"))
        snapshot("chat-sharing-consent")

        let later = app.buttons["chatSharingLater"]
        for _ in 0..<5 where !(later.exists && later.isHittable) {
            app.swipeUp()
        }
        later.tap()
        XCTAssertTrue(disclosure.waitForNonExistence(timeout: 10))
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["ask"].exists)
        XCTAssertFalse(app.staticTexts[unsent].exists)

        prompt.tap()
        let allow = app.buttons["chatSharingAllow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 10))
        for _ in 0..<5 where !allow.isHittable { app.swipeUp() }
        allow.tap()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts[unsent].exists)

        openChatActions()
        let privacy = app.buttons.matching(identifier: "chatSharingSettings").firstMatch
        scrollToChatAction(privacy)
        XCTAssertTrue(privacy.exists && privacy.isHittable, "the chat privacy row should be reachable from Chat")
        privacy.tap()

        let withdraw = app.buttons["chatSharingWithdraw"]
        XCTAssertTrue(withdraw.waitForExistence(timeout: 10))
        for _ in 0..<5 where !withdraw.isHittable { app.swipeUp() }
        withdraw.tap()

        app.terminate()
        launch(["-autoAsk", unsent], consentVersion: nil)
        XCTAssertTrue(prompt.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["ask"].exists)
        XCTAssertFalse(app.staticTexts[unsent].exists)
    }

    func testSwitchingModelReturnsDirectlyToChat() {
        launch(["-autoAsk", "西红柿炒蛋先放哪个"])
        let answer = text(containing: "汤汁也足")
        XCTAssertTrue(answer.waitForExistence(timeout: 20))
        XCTAssertEqual(modelPicker.label, "模型：GPT-6.1 Sol")
        openModels()

        let luna = app.buttons["GPT-6.1 Luna"]
        XCTAssertTrue(luna.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["GPT-6.1 Sol"].isSelected)
        XCTAssertTrue(chatActions.waitForExistence(timeout: 10))
        XCTAssertFalse(recentChats.exists)
        snapshot("models")
        luna.tap()

        XCTAssertTrue(luna.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))
        XCTAssertFalse(chatActions.exists)
        XCTAssertEqual(modelPicker.label, "模型：GPT-6.1 Luna")
        XCTAssertTrue(answer.exists)
    }

    func testModelAndInputFloatOverTheFullScreenConversation() {
        let question = "西红柿炒蛋先放哪个？" + String(repeating: "请说明每一步的火候和时间。", count: 8)
        launch(["-autoAsk", question])
        let answer = text(containing: "汤汁也足")
        XCTAssertTrue(answer.waitForExistence(timeout: 20))

        let input = app.buttons["ask"]
        let viewport = app.scrollViews.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertTrue(viewport.exists)
        let modelFrame = modelPicker.frame
        let inputFrame = input.frame
        let viewportFrame = viewport.frame
        XCTAssertLessThanOrEqual(modelFrame.maxX, inputFrame.minX + 1)
        XCTAssertEqual(modelFrame.midY, inputFrame.midY, accuracy: 1)
        XCTAssertLessThan(viewportFrame.minY, min(modelFrame.minY, inputFrame.minY))
        XCTAssertGreaterThan(viewportFrame.maxY, max(modelFrame.maxY, inputFrame.maxY))
        XCTAssertLessThanOrEqual(answer.frame.maxY, inputFrame.minY + 1)

        let upper = viewport.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
        let lower = viewport.coordinate(withNormalizedOffset: CGVector(
            dx: 0.5, dy: (inputFrame.minY - 6 - viewportFrame.minY) / viewportFrame.height
        ))
        for _ in 0..<3 { upper.press(forDuration: 0.05, thenDragTo: lower) }
        XCTAssertTrue(modelPicker.isHittable)
        XCTAssertTrue(input.isHittable)
        XCTAssertEqual(modelPicker.frame, modelFrame)
        XCTAssertEqual(input.frame, inputFrame)
    }

    func testStreamedChatCanBeReopenedFromRecentChats() {
        launch(["-autoAsk", "西红柿炒蛋先放哪个"])
        XCTAssertTrue(app.staticTexts["西红柿炒蛋先放哪个"].waitForExistence(timeout: 15))
        XCTAssertTrue(text(containing: "汤汁也足").waitForExistence(timeout: 20), "the full answer should arrive")

        openChatActions()
        let clear = app.descendants(matching: .any).matching(identifier: "newConversation").firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        scrollToChatAction(clear)
        XCTAssertTrue(clear.isHittable && clear.isEnabled)
        clear.tap()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["西红柿炒蛋先放哪个"].exists)

        openChatActions()
        scrollToChatAction(recentChats)
        XCTAssertTrue(recentChats.isHittable)
        recentChats.tap()

        let entry = app.descendants(matching: .any).matching(identifier: "recentChatRow").firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        snapshot("recent-chats")
        entry.tap()

        let resume = app.buttons["continueRecentChat"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["西红柿炒蛋先放哪个"].exists)
        snapshot("recent-chat-preview")
        resume.tap()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))
        XCTAssertTrue(text(containing: "汤汁也足").exists)
    }

    func testUsageLimitIsExplainedAndCanBeRetried() {
        launch(["-autoAsk", "帮我看看用量上限"])
        XCTAssertTrue(text(containing: "已达到用量上限").waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["retry"].exists)
        XCTAssertTrue(app.buttons["ask"].exists, "a new question can still be asked")
    }

    func testCutOffAnswerKeepsWhatArrivedAndOffersRetry() {
        launch(["-autoAsk", "西红柿这题请中断"])
        XCTAssertTrue(text(containing: "回答中断").waitForExistence(timeout: 20))
        XCTAssertTrue(text(containing: "先炒蛋").exists, "the partial answer stays on screen")
        XCTAssertTrue(app.buttons["retry"].exists)
    }

    func testOfflineKeepsTheQuestionAndOffersRetry() {
        launch(["-autoAsk", "现在断网了吗"])
        XCTAssertTrue(text(containing: "网络不可用").waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["现在断网了吗"].exists, "the question is kept for the retry")
        XCTAssertTrue(app.buttons["retry"].exists)
    }

    /// Types when the model has a system keyboard. On Apple Watch SE, the
    /// native sheet instead opens handwriting and dictation.
    private func enterHiAndConfirm(_ name: String) -> Bool {
        let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完成"])).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10), "the system text input should appear")
        snapshot(name)
        let first = app.keys.matching(NSPredicate(format: "label ==[c] %@", "h")).firstMatch
        if !first.waitForExistence(timeout: 3) {
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            XCTAssertTrue(cancel.exists)
            cancel.tap()
            return false
        }

        for letter in ["h", "i"] {
            let key = app.keys.matching(NSPredicate(format: "label ==[c] %@", letter)).firstMatch
            XCTAssertTrue(key.waitForExistence(timeout: 5))
            key.tap()
        }
        XCTAssertTrue(done.isEnabled)
        done.tap()
        return true
    }

    func testInputFieldOpensSystemInputAndSubmitsWhenKeyboardIsAvailable() {
        launch()
        let ask = app.buttons["ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 15))
        ask.tap()
        guard enterHiAndConfirm("native-input") else {
            XCTAssertTrue(ask.waitForExistence(timeout: 10))
            return
        }

        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "hi")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(text(containing: "演示模式的示例回答").waitForExistence(timeout: 20))
    }

    // MARK: The app's own nine-key pinyin pad
    //
    // Optional, turned on from Chat. Apple Watch SE has no system keys at all.

    func testThePinyinKeyboardIsTurnedOnFromChat() {
        launch(pinyinKeyboard: nil)
        openChatActions()
        let toggle = app.switches["pinyinKeyboardToggle"]
        scrollToChatAction(toggle)
        XCTAssertTrue(toggle.exists && toggle.isHittable)
        if toggle.value as? String != "1" { toggle.tap() }
        XCTAssertEqual(toggle.value as? String, "1")
        snapshot("chat-actions-pinyin-on")

        openPinyinFromChatActions()
    }

    private func openKeyboard() {
        openChatActions()
        openPinyinFromChatActions()
    }

    private func openPinyinFromChatActions() {
        let pinyin = app.buttons["type"]
        scrollToChatAction(pinyin)
        XCTAssertTrue(pinyin.exists && pinyin.isHittable)
        pinyin.tap()
        XCTAssertTrue(app.buttons["key-5"].waitForExistence(timeout: 10), "the app’s nine-key pad should appear")
    }

    /// What the pad shows as typed so far. It lives in the toolbar, where
    /// its element type is the system's choice, so it is found by identifier.
    private var typedText: String {
        app.descendants(matching: .any).matching(identifier: "typedText").firstMatch.label
    }

    /// Presses the keys that spell some pinyin: "nihao" is 6-4-4-2-6.
    private func tapKeys(for pinyin: String) {
        let digits: [Character: Character] = [
            "a": "2", "b": "2", "c": "2", "d": "3", "e": "3", "f": "3", "g": "4", "h": "4", "i": "4",
            "j": "5", "k": "5", "l": "5", "m": "6", "n": "6", "o": "6", "p": "7", "q": "7", "r": "7", "s": "7",
            "t": "8", "u": "8", "v": "8", "w": "9", "x": "9", "y": "9", "z": "9",
        ]
        for letter in pinyin {
            app.buttons["key-\(digits[letter]!)"].tap()
        }
    }

    func testNineKeyPinyinIsTurnedIntoChineseAndSent() {
        launch(pinyinKeyboard: true)
        openKeyboard()
        snapshot("keyboard-empty")

        tapKeys(for: "nihao")
        let first = app.buttons["candidate-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 5), "candidates should show while keys are pressed")
        XCTAssertEqual(first.label, "你好")
        XCTAssertEqual(typedText, "nihao", "the pinyin the keys are read as")
        snapshot("keyboard-candidates")
        first.tap()
        XCTAssertEqual(typedText, "你好")

        // 6-2 is "ma" and "na" alike, so the word wanted is picked from the row.
        tapKeys(for: "ma")
        let ma = app.buttons.matching(NSPredicate(format: "label == %@", "吗")).firstMatch
        XCTAssertTrue(ma.waitForExistence(timeout: 5))
        ma.tap()
        // With nothing being composed, the row offers punctuation.
        let mark = app.buttons["mark-？"]
        XCTAssertTrue(mark.waitForExistence(timeout: 5))
        mark.tap()
        XCTAssertEqual(typedText, "你好吗？")
        snapshot("keyboard-typed")
        app.buttons["key-send"].tap()

        XCTAssertTrue(app.staticTexts["你好吗？"].waitForExistence(timeout: 10))
        XCTAssertTrue(text(containing: "演示模式的示例回答").waitForExistence(timeout: 20))
        snapshot("typed-answer")
    }

    /// Sending with keys still being composed takes the best reading of them.
    func testSendingUnfinishedKeysUsesTheFirstCandidate() {
        launch(pinyinKeyboard: true)
        openKeyboard()
        tapKeys(for: "jintiantianqizenmeyang")
        XCTAssertEqual(app.buttons["candidate-0"].label, "今天天气怎么样")
        app.buttons["key-send"].tap()
        XCTAssertTrue(app.staticTexts["今天天气怎么样"].waitForExistence(timeout: 10))
    }

    func testDeleteRemovesKeysThenCharacters() {
        launch(pinyinKeyboard: true)
        openKeyboard()
        tapKeys(for: "nihao")
        app.buttons["candidate-0"].tap()
        tapKeys(for: "wo")
        app.buttons["key-delete"].tap()
        app.buttons["key-delete"].tap()
        XCTAssertEqual(typedText, "你好", "the two keys are gone")
        app.buttons["key-delete"].tap()
        XCTAssertEqual(typedText, "你")
    }

    func testClosingThePadSendsNothingAndKeepsTheText() {
        launch(pinyinKeyboard: true)
        openKeyboard()
        tapKeys(for: "nihao")
        app.buttons["keyboardClose"].tap()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))

        // Opening it again finds the text there, as its best reading.
        openKeyboard()
        XCTAssertEqual(typedText, "你好")
    }

    func testCancellingTheInputSendsNothing() {
        launch()
        let ask = app.buttons["ask"]
        XCTAssertTrue(ask.waitForExistence(timeout: 15))
        ask.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        XCTAssertTrue(app.buttons["ask"].waitForExistence(timeout: 10))
    }

    func testSigningOutReturnsToTheConnectScreen() {
        launch()
        openChatActions()

        let signOut = app.buttons["signOut"]
        scrollToChatAction(signOut)
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        signOut.tap()

        let confirm = app.buttons.matching(NSPredicate(
            format: "label IN %@", ["Sign Out of ChatGPT", "退出 ChatGPT", "登出 ChatGPT"]
        )).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        confirm.tap()

        XCTAssertTrue(app.staticTexts["connectTitle"].waitForExistence(timeout: 15))
        XCTAssertTrue(text(containing: "等待 iPhone").exists)
    }
}
