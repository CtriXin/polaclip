import XCTest
@testable import PolaClip

final class TextTokenizerTests: XCTestCase {
    func testCharacterModeKeepsEnglishWordsAndSplitsChineseChars() {
        let sample = "L3B 第十讲背诵单词\ncontinent 大洲/陆\nNew York 纽约"
        let tokens = TextTokenizer.explode(sample, granularity: .character)
        let texts = tokens.map(\.text)
        XCTAssertTrue(texts.contains("L3B"))
        XCTAssertTrue(texts.contains("第"))
        XCTAssertTrue(texts.contains("十"))
        XCTAssertTrue(texts.contains("continent"))
        XCTAssertTrue(texts.contains("大"))
        XCTAssertTrue(texts.contains("洲"))
        XCTAssertTrue(texts.contains("/"))
        XCTAssertTrue(texts.contains("New"))
        XCTAssertTrue(texts.contains("York"))

        // Select "L3B 第 十 讲" + "New York 纽 约"
        let firstLine = tokens.filter { $0.lineIndex == 0 }.prefix(4)
        let thirdLine = tokens.filter { $0.lineIndex == 2 }
        let selected = Set(firstLine.map(\.id) + thirdLine.map(\.id))
        let joined = TextTokenizer.joinSelected(tokens, selectedIDs: selected)
        XCTAssertEqual(joined, "L3B 第十讲\nNew York 纽约")
    }

    func testWordModeAndSmartJoinPreservesSpacingAndLineBreaks() {
        let sample = "Europe 欧洲\nLondon 伦敦"
        let tokens = TextTokenizer.explode(sample, granularity: .word)
        let allIDs = Set(tokens.map(\.id))
        let joined = TextTokenizer.joinSelected(tokens, selectedIDs: allIDs)
        XCTAssertEqual(joined, "Europe 欧洲\nLondon 伦敦")

        // Empty selection yields empty string.
        XCTAssertEqual(TextTokenizer.joinSelected(tokens, selectedIDs: []), "")
    }
}
