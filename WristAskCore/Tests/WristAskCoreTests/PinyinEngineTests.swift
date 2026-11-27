import XCTest
@testable import WristAskCore

/// Runs against the real lexicon the watch app ships, so these tests describe
/// what a person typing on the watch actually gets.
final class PinyinEngineTests: XCTestCase {
    private static let engine: PinyinEngine? = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("WristAskWatch/Resources/pinyin.lex")
        return try? PinyinEngine(contentsOf: url)
    }()

    private var engine: PinyinEngine {
        get throws { try XCTUnwrap(Self.engine, "WristAskWatch/Resources/pinyin.lex is missing; run Tools/build_lexicon.py") }
    }

    private func texts(_ input: String) throws -> [String] {
        try engine.candidates(for: input).map(\.text)
    }

    func testAWholeWordComesFirst() throws {
        XCTAssertEqual(try engine.candidates(for: "nihao").first, PinyinCandidate(text: "你好", consumed: 5))
        XCTAssertEqual(try texts("mingtian").first, "明天")
        XCTAssertEqual(try texts("tianqi").first, "天气")
    }

    func testASingleSyllableListsCharactersByHowCommonTheyAre() throws {
        let candidates = try texts("shi")
        XCTAssertEqual(candidates.first, "是")
        XCTAssertLessThan(try XCTUnwrap(candidates.firstIndex(of: "时")), try XCTUnwrap(candidates.firstIndex(of: "石")))
    }

    func testFirstLettersFindTheWord() throws {
        XCTAssertTrue(try texts("mt").contains("明天"))
        XCTAssertTrue(try texts("zmy").contains("怎么样"))
    }

    func testAnUnfinishedWordIsCompleted() throws {
        let match = try XCTUnwrap(try engine.candidates(for: "mingt").first { $0.text == "明天" })
        XCTAssertEqual(match.consumed, 5, "choosing it uses everything typed so far")
    }

    func testAWholeSentenceIsOfferedFirst() throws {
        XCTAssertEqual(try engine.candidates(for: "mingtianhuixiayuma").first,
                       PinyinCandidate(text: "明天会下雨吗", consumed: 18))
        XCTAssertEqual(try texts("jintiantianqizenmeyang").first, "今天天气怎么样")
    }

    func testALongLineCanBePickedOffWordByWord() throws {
        let candidates = try engine.candidates(for: "jintiantianqi")
        XCTAssertTrue(candidates.contains(PinyinCandidate(text: "今天", consumed: 7)))
        XCTAssertTrue(candidates.contains { $0.text == "今" && $0.consumed == 3 })
    }

    func testCandidatesFollowSyllableBoundaries() throws {
        // "xian" is one syllable (先) or the word 西安; it is never 西 with "an" left over,
        // and "ming" is not read as "min" plus a stray g.
        XCTAssertTrue(try texts("xian").contains("西安"))
        XCTAssertFalse(try engine.candidates(for: "xian").contains { $0.consumed == 2 })
        XCTAssertFalse(try engine.candidates(for: "mingtian").contains { $0.consumed == 3 })
        // "fangan" really is ambiguous, so both readings are on offer.
        let fangan = try engine.candidates(for: "fangan")
        XCTAssertEqual(fangan.first?.text, "方案")
        XCTAssertTrue(fangan.contains { $0.consumed == 3 } && fangan.contains { $0.consumed == 4 })
    }

    func testALineOfFirstLettersIsPickedWordByWordRatherThanGuessedWhole() throws {
        // "bjtq" could be far too many things for one guess to be useful.
        let candidates = try engine.candidates(for: "bjtq")
        XCTAssertTrue(candidates.contains(PinyinCandidate(text: "北京", consumed: 2)))
        XCTAssertFalse(candidates.contains { $0.consumed == 4 })
        XCTAssertTrue(try engine.candidates(for: "tq").contains { $0.text == "天气" })
    }

    func testWordsThatGoOnFromTheSyllableComeBeforeOnesThatLengthenIt() throws {
        // After "ni", 你们 (ni-men) is the same reading; 年 (nian) is another one.
        let candidates = try texts("ni")
        XCTAssertEqual(candidates.first, "你")
        let nimen = try XCTUnwrap(candidates.firstIndex(of: "你们"))
        if let nian = candidates.firstIndex(of: "年") { XCTAssertLessThan(nimen, nian) }
        // With nothing typed exactly, the commonest words simply lead.
        XCTAssertEqual(try texts("zh").first, "这个")
    }

    func testCaseSpacesAndJunkAreTolerated() throws {
        XCTAssertEqual(try texts("Ni Hao").first, "你好")
        XCTAssertEqual(try texts(""), [])
        XCTAssertEqual(try texts("vvv"), [])
        XCTAssertEqual(try texts("123"), [])
    }

    func testCandidatesAreUniqueAndCapped() throws {
        let candidates = try texts("yi")
        XCTAssertEqual(Set(candidates).count, candidates.count)
        XCTAssertLessThanOrEqual(candidates.count, 48)
        XCTAssertLessThanOrEqual(try engine.candidates(for: "yi", limit: 5).count, 5)
    }

    func testALongInputStaysFastEnoughToTypeAgainst() throws {
        let engine = try engine
        let input = "womingtianxiawuyaoqubeijingkaihuinizhidaoma"
        let started = Date()
        var count = 0
        for length in 1...input.count {
            count += engine.candidates(for: String(input.prefix(length))).count
        }
        let perKey = Date().timeIntervalSince(started) / Double(input.count)
        print("pinyin: \(String(format: "%.2f", perKey * 1000)) ms per key over \(input.count) keys; last: \(engine.candidates(for: input).first?.text ?? "-")")
        XCTAssertGreaterThan(count, 0)
        XCTAssertLessThan(perKey, 0.05, "unoptimized build on a Mac; the watch is a few times slower")
    }

    // MARK: Nine-key pad

    private func keys(_ pinyin: String) -> String { PinyinEngine.nineKeys(for: pinyin) }

    func testLettersMapToTheKeysOfANineKeyPad() {
        XCTAssertEqual(PinyinEngine.nineKeys(for: "nihao"), "64426")
        XCTAssertEqual(PinyinEngine.nineKeys(for: "abc def ghi jkl mno pqrs tuv wxyz"), "22233344455566677778889999")
    }

    func testNineKeysFindTheWordAndShowItsPinyin() throws {
        let composition = try engine.composition(forKeys: "64426")
        XCTAssertEqual(composition.candidates.first, PinyinCandidate(text: "你好", consumed: 5))
        XCTAssertEqual(composition.reading, "nihao")
    }

    func testNineKeysReadAWholeSentence() throws {
        XCTAssertEqual(try engine.composition(forKeys: keys("jintiantianqizenmeyang")).candidates.first?.text, "今天天气怎么样")
        XCTAssertEqual(try engine.composition(forKeys: keys("meiguodeshoudushinali")).candidates.first?.text, "美国的首都是哪里")
        let long = try engine.composition(forKeys: keys("xianzaijidianle"))
        XCTAssertEqual(long.candidates.first, PinyinCandidate(text: "现在几点了", consumed: 15))
        XCTAssertEqual(long.reading, "xianzaijidianle")
    }

    func testNineKeysOfferTheOtherWordsThatShareTheKeys() throws {
        // 6-2 is "ma" and "na" alike, so both 吗 and 那 have to be on offer.
        let candidates = try engine.composition(forKeys: "62").candidates.map(\.text)
        XCTAssertTrue(candidates.contains("吗") && candidates.contains("那"), "\(candidates.prefix(8))")
    }

    func testNineKeysCompleteAnUnfinishedWordAndCutALongLine() throws {
        let unfinished = try engine.composition(forKeys: keys("mingt"))
        XCTAssertEqual(unfinished.candidates.first, PinyinCandidate(text: "明天", consumed: 5))
        XCTAssertEqual(unfinished.reading, "mingt", "only as much pinyin as has been typed")
        XCTAssertTrue(try engine.composition(forKeys: keys("jintiantianqi")).candidates
            .contains(PinyinCandidate(text: "今天", consumed: 7)))
    }

    func testNineKeysIgnoreAnythingThatIsNotAKey() throws {
        XCTAssertEqual(try engine.composition(forKeys: ""), .empty)
        XCTAssertEqual(try engine.composition(forKeys: "1 0 abc"), .empty)
        XCTAssertEqual(try engine.composition(forKeys: "6-4 4,2 6").candidates.first?.text, "你好")
    }

    func testNineKeysStayFastEnoughToTypeAgainst() throws {
        let engine = try engine
        let input = keys("womingtianxiawuyaoqubeijingkaihuinizhidaoma")
        let started = Date()
        for length in 1...input.count { _ = engine.composition(forKeys: String(input.prefix(length))) }
        let perKey = Date().timeIntervalSince(started) / Double(input.count)
        XCTAssertEqual(engine.composition(forKeys: input).candidates.first?.text, "我明天下午要去北京开会你知道吗")
        XCTAssertLessThan(perKey, 0.05, "unoptimized build on a Mac; the watch is a few times slower")
    }

    func testABrokenFileIsRejected() {
        XCTAssertThrowsError(try PinyinEngine(data: Data("not a lexicon".utf8)))
        XCTAssertThrowsError(try PinyinEngine(data: Data(count: 64)))
    }
}
