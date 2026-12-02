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

    func testOCRLayoutLinesMergeSameRowDetectParagraphGapAndIndentation() {
        let blocks: [ImageOCR.LineBlock] = [
            // Row 0: two fragments on the exact same horizontal line (left + right)
            .init(text: "Worked for", box: CGRect(x: 0.10, y: 0.88, width: 0.20, height: 0.04)),
            .init(text: "8m 17s", box: CGRect(x: 0.34, y: 0.88, width: 0.14, height: 0.04)),
            // Big vertical gap (> 0.80 * 0.04 = 0.032) -> paragraph break before Row 1
            .init(text: "1. 标注栏居中", box: CGRect(x: 0.10, y: 0.76, width: 0.36, height: 0.04)),
            // Small gap (0.01) + indented X (+0.06 >= 0.85 * 0.04) -> same paragraph, indent level 1
            .init(text: "28pt 高度对齐", box: CGRect(x: 0.16, y: 0.71, width: 0.32, height: 0.04)),
        ]

        let lines = ImageOCR.layoutLines(from: blocks)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].text, "Worked for 8m 17s")
        XCTAssertEqual(lines[0].blockIndices, [0, 1])
        XCTAssertFalse(lines[0].paragraphBreakBefore)
        XCTAssertEqual(lines[0].indentLevel, 0)

        XCTAssertEqual(lines[1].text, "1. 标注栏居中")
        XCTAssertTrue(lines[1].paragraphBreakBefore)
        XCTAssertEqual(lines[1].indentLevel, 0)

        XCTAssertEqual(lines[2].text, "28pt 高度对齐")
        XCTAssertFalse(lines[2].paragraphBreakBefore)
        XCTAssertEqual(lines[2].indentLevel, 1)

        let formatted = ImageOCR.formatStructuredText(from: blocks)
        XCTAssertEqual(formatted, "Worked for 8m 17s\n\n1. 标注栏居中\n28pt 高度对齐")

        let exploded = TextTokenizer.explode(structuredLines: lines, granularity: .word)
        let joinedAll = TextTokenizer.joinSelected(exploded, selectedIDs: Set(exploded.map(\.id)))
        XCTAssertTrue(joinedAll.contains("Worked for 8m 17s\n\n"))
        XCTAssertTrue(exploded.contains { $0.indentLevel == 1 && $0.paragraphIndex == 1 })
    }
}
