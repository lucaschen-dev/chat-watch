import XCTest
@testable import WristAskCore

final class MarkdownLiteTests: XCTestCase {
    /// The rendered text plus which characters carry which style.
    private func runs(_ markdown: String) -> [(String, InlinePresentationIntent?)] {
        let rendered = MarkdownLite.render(markdown)
        return rendered.runs.map { (String(rendered[$0.range].characters), $0.inlinePresentationIntent) }
    }

    private func plain(_ markdown: String) -> String {
        String(MarkdownLite.render(markdown).characters)
    }

    func testBoldRightBeforeChineseTextIsStyledAndMarkersDisappear() {
        let result = runs("**先炒蛋。**蛋液下锅")
        XCTAssertEqual(result.map(\.0), ["先炒蛋。", "蛋液下锅"])
        XCTAssertEqual(result[0].1, .stronglyEmphasized)
        XCTAssertNil(result[1].1)
    }

    func testBoldLabelFollowedByColonAndText() {
        XCTAssertEqual(plain("**结论：**可以。**注意**两点"), "结论：可以。注意两点")
    }

    func testInlineCodeAndItalics() {
        let result = runs("用 `git status` 看 *状态*")
        XCTAssertEqual(result.map(\.0), ["用 ", "git status", " 看 ", "状态"])
        XCTAssertEqual(result[1].1, .code)
        XCTAssertEqual(result[3].1, .emphasized)
    }

    func testArithmeticAndStrayMarkersAreLeftAlone() {
        XCTAssertEqual(plain("2 * 3 * 4 = 24"), "2 * 3 * 4 = 24")
        XCTAssertEqual(plain("5 * 6"), "5 * 6")
        XCTAssertEqual(plain("还没写完的 **加粗"), "还没写完的 **加粗", "an unfinished marker stays visible while streaming")
        XCTAssertEqual(plain("a ` b"), "a ` b")
    }

    func testHeadingsBulletsAndLineBreaks() {
        let result = runs("## 步骤\n- 打蛋\n* 炒 **西红柿**\n\n完成")
        XCTAssertEqual(result.map(\.0).joined(), "步骤\n• 打蛋\n• 炒 西红柿\n\n完成")
        XCTAssertEqual(result.first?.1, .stronglyEmphasized)
        XCTAssertTrue(result.contains { $0.0 == "西红柿" && $0.1 == .stronglyEmphasized })
    }

    func testCodeFencesAreHiddenAndTheirContentKeptVerbatim() {
        let result = runs("看这个：\n```swift\nlet a = 1 * 2 * 3\n```\n好了")
        XCTAssertEqual(result.map(\.0).joined(), "看这个：\nlet a = 1 * 2 * 3\n好了")
        XCTAssertTrue(result.contains { $0.0 == "let a = 1 * 2 * 3" && $0.1 == .code })
    }

    func testPlainTextPassesThrough() {
        XCTAssertEqual(plain("你好，世界！\nHello."), "你好，世界！\nHello.")
        XCTAssertEqual(plain(""), "")
    }
}
