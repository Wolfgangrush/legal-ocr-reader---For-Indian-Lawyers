import XCTest
@testable import OCRReader

/// Tests for `TesseractOCREngine.parseTSV`. The parser is the easy-to-break
/// piece in v0.4: it MUST use a composite (block, par, line) key, because
/// `line_num` restarts at 1 within each block in Tesseract output. Using
/// `line_num` alone collapses every block into one giant bounding box.
final class TesseractTSVParserTests: XCTestCase {

    // Tesseract TSV column layout (tab-separated):
    //   level page_num block_num par_num line_num word_num
    //   left top width height conf text
    private static let header = "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext"

    func testEmptyInputReturnsEmptyArray() {
        let boxes = TesseractOCREngine.parseTSV(
            tsv: "", imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 0)
    }

    func testHeaderOnlyReturnsEmptyArray() {
        let boxes = TesseractOCREngine.parseTSV(
            tsv: Self.header, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 0)
    }

    func testSingleLineSingleWord() {
        // Level 4 = line header; level 5 = word.
        // Word at (100, 100) sized 50x20 in a 1000x1000 image → bottom-left norm
        // y = (1000 - 100 - 20) / 1000 = 0.88
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t50\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t50\t20\t95.0\thello
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].text, "hello")
        XCTAssertEqual(boxes[0].rect.origin.x, 0.1, accuracy: 0.0001)
        XCTAssertEqual(boxes[0].rect.origin.y, 0.88, accuracy: 0.0001)
        XCTAssertEqual(boxes[0].rect.width, 0.05, accuracy: 0.0001)
        XCTAssertEqual(boxes[0].rect.height, 0.02, accuracy: 0.0001)
    }

    func testMultipleWordsOnSameLineJoinWithSpace() {
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t200\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t50\t20\t95.0\thello
        5\t1\t1\t1\t1\t2\t160\t100\t50\t20\t95.0\tworld
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].text, "hello world")
    }

    func testWhitespaceOnlyWordsAreDropped() {
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t200\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t50\t20\t95.0\thello
        5\t1\t1\t1\t1\t2\t160\t100\t50\t20\t95.0\t   
        5\t1\t1\t1\t1\t3\t220\t100\t50\t20\t95.0\tworld
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].text, "hello world")
    }

    /// REGRESSION GUARD — the v0.4 bug. `line_num` restarts at 1 within each
    /// block in Tesseract output. Using line_num alone merges lines from
    /// different blocks into one giant rect. Composite key (block, par, line)
    /// keeps them separate.
    func testLineNumRestartAcrossBlocksDoesNotCollapse() {
        // Two blocks, each has its own line 1. Without composite keying, the
        // first block's line 1 would be overwritten/merged with the second's.
        // We expect two lines, each with its own bbox.
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t200\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t200\t20\t95.0\tfirst
        4\t1\t2\t1\t1\t0\t100\t300\t250\t20\t-1
        5\t1\t2\t1\t1\t1\t100\t300\t250\t20\t95.0\tsecond
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 2)
        let allTexts = boxes.map { $0.text }
        XCTAssertTrue(allTexts.contains("first"))
        XCTAssertTrue(allTexts.contains("second"))
        // And the boxes must have distinct origins (they live at different y values).
        let ys = Set(boxes.map { $0.rect.origin.y })
        XCTAssertEqual(ys.count, 2, "Expected distinct y origins, got \(ys)")
    }

    func testReadingOrderPreservesFirstSeenOrder() {
        // Two lines in block 1, then a separate block. Order should be the
        // Tesseract order: line 1, line 2 of block 1, then line 1 of block 2.
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t200\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t200\t20\t95.0\tone
        4\t1\t1\t1\t2\t0\t100\t200\t200\t20\t-1
        5\t1\t1\t1\t2\t1\t100\t200\t200\t20\t95.0\ttwo
        4\t1\t2\t1\t1\t0\t100\t300\t200\t20\t-1
        5\t1\t2\t1\t1\t1\t100\t300\t200\t20\t95.0\tthree
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 3)
        XCTAssertEqual(boxes[0].text, "one")
        XCTAssertEqual(boxes[1].text, "two")
        XCTAssertEqual(boxes[2].text, "three")
    }

    func testLineWithNoTextIsSkipped() {
        // Line header but no words (all whitespace) → skip.
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t200\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t200\t20\t95.0\t   
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 0)
    }

    func testZeroImageDimensionsReturnsEmpty() {
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t200\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t200\t20\t95.0\thello
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 0, imageHeight: 0
        )
        XCTAssertEqual(boxes.count, 0)
    }

    func testDevanagariWordsArePreservedInTextField() {
        // Devanagari word — verify the Unicode round-trips through the parser
        // and is NOT decoded as Latin-1 garbage.
        let tsv = """
        \(Self.header)
        4\t1\t1\t1\t1\t0\t100\t100\t200\t20\t-1
        5\t1\t1\t1\t1\t1\t100\t100\t200\t20\t95.0\tनमुना
        """
        let boxes = TesseractOCREngine.parseTSV(
            tsv: tsv, imageWidth: 1000, imageHeight: 1000
        )
        XCTAssertEqual(boxes.count, 1)
        XCTAssertEqual(boxes[0].text, "नमुना")
    }
}
