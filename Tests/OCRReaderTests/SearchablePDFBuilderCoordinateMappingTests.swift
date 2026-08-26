import XCTest
import CoreGraphics
@testable import OCRReader

/// Tests for `SearchablePDFBuilder.mapToPDFPageRect` — the coordinate transform
/// from Vision's normalised bottom-left image rect to PDF page coords.
///
/// The maths is the easy-to-get-wrong piece in v0.4 (the brief calls out the
/// rotation-90 "SR" regression specifically). These tests pin every rotation
/// case and the non-zero-origin mediaBox case.
final class SearchablePDFBuilderCoordinateMappingTests: XCTestCase {

    // 612 x 792 = US Letter, origin at (0, 0)
    private let letterMediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)

    func testIdentityMappingForUnrotatedPage() {
        let vision = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)  // bottom-left normalised
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: letterMediaBox,
            pageRotation: 0
        )
        XCTAssertEqual(pdf.origin.x, 61.2, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 158.4, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 183.6, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 79.2, accuracy: 0.001)
    }

    func testIdentityMappingAtTopRightCornerForUnrotatedPage() {
        let vision = CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: letterMediaBox,
            pageRotation: 0
        )
        XCTAssertEqual(pdf.origin.x, 306.0, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 396.0, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 306.0, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 396.0, accuracy: 0.001)
    }

    func testRotation180MirrorsBothAxes() {
        // For a 180-rotated page, the image's bottom-left == page's top-right,
        // so the mapping is a 180° rotation about the page centre.
        let vision = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: letterMediaBox,
            pageRotation: 180
        )
        // expected: x = W - (x + w) = 612 - (61.2 + 183.6) = 367.2
        //           y = H - (y + h) = 792 - (158.4 + 79.2) = 554.4
        XCTAssertEqual(pdf.origin.x, 367.2, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 554.4, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 183.6, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 79.2, accuracy: 0.001)
    }

    func testRotation90SwapsAxes() {
        // For a 90-rotated page, the renderer drew the rotated image upright
        // into a (height x width) canvas. Vision's image-x maps to page-y.
        let vision = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: letterMediaBox,
            pageRotation: 90
        )
        // image is 792 wide, 612 tall. imgX = 79.2, imgY = 122.4, imgW = 237.6, imgH = 61.2
        // pdfRect.x = imgY = 122.4
        // pdfRect.y = imgX = 79.2
        // pdfRect.w = imgH = 61.2
        // pdfRect.h = imgW = 237.6
        XCTAssertEqual(pdf.origin.x, 122.4, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 79.2, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 61.2, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 237.6, accuracy: 0.001)
    }

    func testRotation270SwapsAxes() {
        let vision = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1)
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: letterMediaBox,
            pageRotation: 270
        )
        // image is 792 wide, 612 tall. imgX = 79.2, imgY = 122.4, imgW = 237.6, imgH = 61.2
        // pdfRect.x = H - imgY - imgH = 792 - 122.4 - 61.2 = 608.4
        // pdfRect.y = W - imgX - imgW = 612 - 79.2 - 237.6 = 295.2
        // pdfRect.w = imgH = 61.2
        // pdfRect.h = imgW = 237.6
        XCTAssertEqual(pdf.origin.x, 608.4, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 295.2, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 61.2, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 237.6, accuracy: 0.001)
    }

    func testNonZeroMediaBoxOrigin() {
        // Cropped mediaBox e.g. from a scanned page where the origin is shifted.
        let mediaBox = CGRect(x: 50, y: 100, width: 612, height: 792)
        let vision = CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5)
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: mediaBox,
            pageRotation: 0
        )
        // Mapping uses W and H from mediaBox, not origin offset. Output rect
        // is relative to mediaBox origin which the PDFContext then draws within.
        // pdfRect = (0, 0, 306, 396)
        XCTAssertEqual(pdf.origin.x, 0.0, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 0.0, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 306.0, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 396.0, accuracy: 0.001)
    }

    func testNonZeroMediaBoxOriginWithRotation180() {
        let mediaBox = CGRect(x: 50, y: 100, width: 612, height: 792)
        let vision = CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: mediaBox,
            pageRotation: 180
        )
        // vision covers full image; with rotation 180 it should cover the
        // entire mediaBox.
        XCTAssertEqual(pdf.origin.x, 0.0, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 0.0, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 612.0, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 792.0, accuracy: 0.001)
    }

    func testUnknownRotationFallsBackToIdentity() {
        let vision = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let pdf = SearchablePDFBuilder.mapToPDFPageRect(
            normalizedBottomLeftRect: vision,
            pageMediaBox: letterMediaBox,
            pageRotation: 45  // not a valid PDF rotation; should fall through to identity
        )
        // Identity: x = 153, y = 198, w = 306, h = 396
        XCTAssertEqual(pdf.origin.x, 153.0, accuracy: 0.001)
        XCTAssertEqual(pdf.origin.y, 198.0, accuracy: 0.001)
        XCTAssertEqual(pdf.width, 306.0, accuracy: 0.001)
        XCTAssertEqual(pdf.height, 396.0, accuracy: 0.001)
    }
}
