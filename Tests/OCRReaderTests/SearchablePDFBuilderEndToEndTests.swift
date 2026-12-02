import XCTest
import CoreGraphics
import CoreText
import AppKit
import PDFKit
import ImageIO
import UniformTypeIdentifiers
@testable import OCRReader

/// End-to-end tests: synthetic scanned PDF → build searchable PDF →
/// verify text extraction from the rendered overlay.
///
/// These tests do NOT exercise the Tesseract subprocess — they hand-roll
/// fake `RecognizedText` arrays and feed them into `SearchablePDFBuilder.build`
/// to test the coordinate-mapping + invisible-text-drawing logic in isolation.
///
/// The Devanagari tests use `pdftotext` for the final extraction check. We tried
/// three approaches for "extract the text we just wrote into the PDF":
///
/// 1. `PDFKit.page.string` — works for ASCII; for Devanagari it decomposes
///    combining marks in ways that mangle some consonant clusters (e.g.
///    `कार्यक्रम` comes back as `कायर्क्रम`).
///
/// 2. Direct content-stream regex — fails because the content stream is
///    FlateDecode-compressed and uses Marked Content (`/ActualText`) spans
///    to carry the Unicode mapping; the per-glyph `(...) Tj` operands are
///    not the original Unicode bytes.
///
/// 3. `pdftotext` — understands the full PDF model (compressed streams,
///    /ActualText, font CID mappings) and recovers the exact Unicode we put
///    in. This matches what the user sees when they run `pdftotext` on the
///    saved PDF, so it is the right oracle.
final class SearchablePDFBuilderEndToEndTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("OCRReaderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - helpers

    /// Run `pdftotext` (Poppler) on the PDF and return the recovered text.
    /// Skips the test (with a clear message) if pdftotext isn't on PATH — this
    /// is a CI-time dependency, not a code dependency, so it's acceptable to
    /// gate the e2e Devanagari checks on its presence.
    private func pdftotext(_ url: URL) -> String? {
        let pdftotextPath = "/opt/homebrew/bin/pdftotext"
        guard FileManager.default.isExecutableFile(atPath: pdftotextPath) else {
            // Try /usr/local/bin too for Intel Macs.
            let alt = "/usr/local/bin/pdftotext"
            guard FileManager.default.isExecutableFile(atPath: alt) else {
                return nil
            }
            return runPdftotext(alt, url: url)
        }
        return runPdftotext(pdftotextPath, url: url)
    }

    private func runPdftotext(_ bin: String, url: URL) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = [url.path, "-"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do { try proc.run() } catch { return nil }
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }

    /// Write a single-page PDF containing the given lines of text.
    private func makeTextPDF(lines: [(String, CGFloat, CGFloat, CGFloat)],
                            fontName: String = "Helvetica",
                            pageW: CGFloat = 612, pageH: CGFloat = 792) throws -> URL {
        var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let url = tempDir.appendingPathComponent("text-\(UUID().uuidString).pdf")
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "test", code: 1)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pageW, height: pageH))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for (txt, x, y, sz) in lines {
            let font = CTFontCreateWithName(fontName as CFString, sz, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: CGColor(gray: 0, alpha: 1)
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: txt, attributes: attrs))
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    /// Write a single-page PDF where the page content is a single rasterised
    /// image of the given lines (simulates a scanned page).
    private func makeScannedPDF(lines: [(String, CGFloat, CGFloat, CGFloat)],
                                  fontName: String = "Helvetica",
                                  pageW: CGFloat = 612, pageH: CGFloat = 792) throws -> URL {
        let scale: CGFloat = 2.0
        let pxW = Int(pageW * scale), pxH = Int(pageH * scale)
        guard let bmpCtx = CGContext(
            data: nil, width: pxW, height: pxH,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw NSError(domain: "test", code: 2) }
        bmpCtx.setFillColor(CGColor(gray: 1, alpha: 1))
        bmpCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        bmpCtx.setFillColor(CGColor(gray: 0, alpha: 1))
        bmpCtx.scaleBy(x: scale, y: scale)
        for (txt, x, y, sz) in lines {
            let font = CTFontCreateWithName(fontName as CFString, sz, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: CGColor(gray: 0, alpha: 1)
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: txt, attributes: attrs))
            bmpCtx.textMatrix = .identity
            bmpCtx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, bmpCtx)
        }
        guard let img = bmpCtx.makeImage() else { throw NSError(domain: "test", code: 3) }
        var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let url = tempDir.appendingPathComponent("scan-\(UUID().uuidString).pdf")
        guard let pdfCtx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "test", code: 4)
        }
        pdfCtx.beginPDFPage(nil)
        pdfCtx.draw(img, in: CGRect(x: 0, y: 0, width: pageW, height: pageH))
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()
        return url
    }

    // MARK: - tests

    /// Empty pageBoxes array → builder still produces a valid PDF (just a copy
    /// of the source), with no overlay text.
    func testEmptyBoxesFallbackProducesCleanCopy() throws {
        let src = try makeScannedPDF(lines: [
            ("Original page text", 100, 700, 18)
        ])
        let dst = tempDir.appendingPathComponent("empty.pdf")
        try SearchablePDFBuilder.build(
            sourceURL: src, pageBoxes: [[]], outputURL: dst
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: dst.path))
        // Source was image-only, no overlay was added → still no text.
        try XCTSkipIf(pdftotext(dst) == nil, "pdftotext not installed; skipping")
        let text = pdftotext(dst)!
        XCTAssertEqual(text.trimmingCharacters(in: .whitespacesAndNewlines), "")
    }

    /// Fully populated boxes → overlay text is recoverable. ASCII test via
    /// PDFKit and pdftotext (when available).
    func testOverlayTextIsRecoverableASCII() throws {
        let src = try makeScannedPDF(lines: [("Placeholder", 100, 700, 18)])
        let dst = tempDir.appendingPathComponent("overlay.pdf")
        let boxes: [[RecognizedText]] = [[
            RecognizedText(
                rect: CGRect(x: 0.15, y: 0.85, width: 0.6, height: 0.05),
                text: "SEARCHABLE_TEXT"
            )
        ]]
        try SearchablePDFBuilder.build(
            sourceURL: src, pageBoxes: boxes, outputURL: dst
        )
        let pdfText = PDFDocument(url: dst)?.page(at: 0)?.string ?? ""
        XCTAssertTrue(pdfText.contains("SEARCHABLE_TEXT"),
                      "Expected overlay text in PDFKit; got: \(pdfText)")
        if let text = pdftotext(dst) {
            XCTAssertTrue(text.contains("SEARCHABLE_TEXT"),
                          "Expected overlay text in pdftotext; got: \(text)")
        }
    }

    /// Devanagari text round-trips byte-for-byte even when the visible font
    /// (Helvetica) can't render it. We use `pdftotext` for the assertion
    /// because it understands the PDF Marked Content /ActualText structure
    /// that CGPDFContext emits when CTLine writes Unicode into a font that
    /// uses single-byte encodings. PDFKit's `page.string` decomposes combining
    /// marks and produces wrong-looking (but textually recoverable) output;
    /// pdftotext reads the actual content stream bytes verbatim.
    func testDevanagariRoundTripsThroughInvisibleOverlay() throws {
        let lines: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("नमुना दस्तऐवज मजकूर", 100, 700, 24),
            ("चाचणी ओळ दुसरी", 100, 660, 20)
        ]
        // The scanned source uses the Devanagari-capable font so the image
        // actually contains Devanagari glyphs (visual match).
        let src = try makeScannedPDF(lines: lines, fontName: "Devanagari Sangam MN")
        let dst = tempDir.appendingPathComponent("devanagari.pdf")
        let boxes: [[RecognizedText]] = [[
            RecognizedText(
                rect: CGRect(x: 0.15, y: 0.85, width: 0.7, height: 0.05),
                text: "नमुना दस्तऐवज मजकूर"
            ),
            RecognizedText(
                rect: CGRect(x: 0.15, y: 0.80, width: 0.7, height: 0.04),
                text: "चाचणी ओळ दुसरी"
            )
        ]]
        try SearchablePDFBuilder.build(
            sourceURL: src, pageBoxes: boxes, outputURL: dst
        )
        try XCTSkipIf(pdftotext(dst) == nil, "pdftotext not installed; skipping Devanagari e2e")
        let recovered = pdftotext(dst)!
        XCTAssertTrue(recovered.contains("नमुना दस्तऐवज मजकूर"),
                      "Devanagari line 1 missing; got: \(recovered)")
        XCTAssertTrue(recovered.contains("चाचणी ओळ दुसरी"),
                      "Devanagari line 2 missing; got: \(recovered)")
    }

    func testMultiplePagesEachGetTheirOwnBoxesAndSizes() throws {
        let page1 = try makeScannedPDF(lines: [("p1", 50, 300, 16)], pageW: 300, pageH: 400)
        let page2 = try makeScannedPDF(lines: [("p2", 100, 700, 16)], pageW: 612, pageH: 792)
        let combinedDoc = PDFDocument()
        combinedDoc.insert(PDFDocument(url: page1)!.page(at: 0)!, at: 0)
        combinedDoc.insert(PDFDocument(url: page2)!.page(at: 0)!, at: 1)
        let src = tempDir.appendingPathComponent("multi-src.pdf")
        XCTAssertTrue(combinedDoc.write(to: src))

        let dst = tempDir.appendingPathComponent("multi.pdf")
        let boxes: [[RecognizedText]] = [
            [RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.05), text: "PAGEONE")],
            [RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.05), text: "PAGETWO")]
        ]
        try SearchablePDFBuilder.build(
            sourceURL: src, pageBoxes: boxes, outputURL: dst
        )

        let outDoc = try XCTUnwrap(PDFDocument(url: dst))
        XCTAssertEqual(outDoc.pageCount, 2)
        let p0 = try XCTUnwrap(outDoc.page(at: 0))
        let p1 = try XCTUnwrap(outDoc.page(at: 1))
        XCTAssertEqual(p0.bounds(for: .mediaBox).size.width, 300, accuracy: 0.5)
        XCTAssertEqual(p0.bounds(for: .mediaBox).size.height, 400, accuracy: 0.5)
        XCTAssertEqual(p1.bounds(for: .mediaBox).size.width, 612, accuracy: 0.5)
        XCTAssertEqual(p1.bounds(for: .mediaBox).size.height, 792, accuracy: 0.5)
        XCTAssertTrue((p0.string ?? "").contains("PAGEONE"))
        XCTAssertFalse((p0.string ?? "").contains("PAGETWO"))
        XCTAssertTrue((p1.string ?? "").contains("PAGETWO"))
        XCTAssertFalse((p1.string ?? "").contains("PAGEONE"))

        if let recovered = pdftotext(dst) {
            XCTAssertTrue(recovered.contains("PAGEONE"))
            XCTAssertTrue(recovered.contains("PAGETWO"))
        }
    }

    func testRotatedPagesPreserveDisplayBoundsAndRecoverFullText() throws {
        let base = try makeScannedPDF(lines: [("Scan", 100, 700, 16)], pageW: 612, pageH: 792)
        let baseDoc = try XCTUnwrap(PDFDocument(url: base))
        let rotatedDoc = PDFDocument()
        for (idx, angle) in [90, 180, 270].enumerated() {
            let pageCopy = try XCTUnwrap(baseDoc.page(at: 0)?.copy() as? PDFPage)
            pageCopy.rotation = angle
            rotatedDoc.insert(pageCopy, at: idx)
        }
        let src = tempDir.appendingPathComponent("rotated-src.pdf")
        XCTAssertTrue(rotatedDoc.write(to: src))

        let dst = tempDir.appendingPathComponent("rotated-out.pdf")
        let boxes: [[RecognizedText]] = [
            [RecognizedText(rect: CGRect(x: 0.1, y: 0.85, width: 0.6, height: 0.05), text: "ROTATED_90_TEXT")],
            [RecognizedText(rect: CGRect(x: 0.1, y: 0.85, width: 0.6, height: 0.05), text: "ROTATED_180_TEXT")],
            [RecognizedText(rect: CGRect(x: 0.1, y: 0.85, width: 0.6, height: 0.05), text: "ROTATED_270_TEXT")]
        ]
        try SearchablePDFBuilder.build(sourceURL: src, pageBoxes: boxes, outputURL: dst)

        let outDoc = try XCTUnwrap(PDFDocument(url: dst))
        XCTAssertEqual(outDoc.pageCount, 3)

        let p0 = try XCTUnwrap(outDoc.page(at: 0))
        XCTAssertEqual(p0.bounds(for: .mediaBox).size.width, 792, accuracy: 0.5)
        XCTAssertEqual(p0.bounds(for: .mediaBox).size.height, 612, accuracy: 0.5)
        XCTAssertTrue((p0.string ?? "").contains("ROTATED_90_TEXT"))

        let p1 = try XCTUnwrap(outDoc.page(at: 1))
        XCTAssertEqual(p1.bounds(for: .mediaBox).size.width, 612, accuracy: 0.5)
        XCTAssertEqual(p1.bounds(for: .mediaBox).size.height, 792, accuracy: 0.5)
        XCTAssertTrue((p1.string ?? "").contains("ROTATED_180_TEXT"))

        let p2 = try XCTUnwrap(outDoc.page(at: 2))
        XCTAssertEqual(p2.bounds(for: .mediaBox).size.width, 792, accuracy: 0.5)
        XCTAssertEqual(p2.bounds(for: .mediaBox).size.height, 612, accuracy: 0.5)
        XCTAssertTrue((p2.string ?? "").contains("ROTATED_270_TEXT"))

        if let recovered = pdftotext(dst) {
            XCTAssertTrue(recovered.contains("ROTATED_90_TEXT"))
            XCTAssertTrue(recovered.contains("ROTATED_180_TEXT"))
            XCTAssertTrue(recovered.contains("ROTATED_270_TEXT"))
        }
    }

    func testNonZeroMediaBoxOriginMapsInsideOutputBounds() throws {
        var mediaBox = CGRect(x: 100, y: 150, width: 400, height: 500)
        let src = tempDir.appendingPathComponent("nonzero-origin.pdf")
        guard let ctx = CGContext(src as CFURL, mediaBox: &mediaBox, nil) else {
            XCTFail("Could not create PDF context")
            return
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(mediaBox)
        ctx.endPDFPage()
        ctx.closePDF()

        let dst = tempDir.appendingPathComponent("nonzero-out.pdf")
        let boxes: [[RecognizedText]] = [[
            RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.05), text: "ORIGIN_OFFSET_OK")
        ]]
        try SearchablePDFBuilder.build(sourceURL: src, pageBoxes: boxes, outputURL: dst)

        let outDoc = try XCTUnwrap(PDFDocument(url: dst))
        let p0 = try XCTUnwrap(outDoc.page(at: 0))
        let outBounds = p0.bounds(for: .mediaBox)
        XCTAssertEqual(outBounds.origin.x, 0, accuracy: 0.5)
        XCTAssertEqual(outBounds.origin.y, 0, accuracy: 0.5)
        XCTAssertEqual(outBounds.size.width, 400, accuracy: 0.5)
        XCTAssertEqual(outBounds.size.height, 500, accuracy: 0.5)
        XCTAssertTrue((p0.string ?? "").contains("ORIGIN_OFFSET_OK"))
    }

    func testOverwriteSourceURLInPlacePreservesPDFAndAddsOverlay() throws {
        let url = try makeScannedPDF(lines: [("Scan", 100, 700, 18)])
        let boxes: [[RecognizedText]] = [[
            RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.05), text: "IN_PLACE_OK")
        ]]
        try SearchablePDFBuilder.build(sourceURL: url, pageBoxes: boxes, outputURL: url)

        let doc = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(doc.pageCount, 1)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("IN_PLACE_OK"))
    }

    func testMissingSourceThrows() {
        let bogus = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString).pdf")
        let dst = tempDir.appendingPathComponent("out.pdf")
        XCTAssertThrowsError(
            try SearchablePDFBuilder.build(
                sourceURL: bogus, pageBoxes: [[]], outputURL: dst
            )
        )
    }
}
