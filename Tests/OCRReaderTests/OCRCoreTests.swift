import XCTest
import Foundation
import CoreGraphics
import CoreText
import PDFKit
@testable import OCRReader

private final class LockedResult<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ initial: T) {
        self.value = initial
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private struct MockOCREngine: OCREngine {
    let preservesReadingOrder: Bool
    let boxes: [RecognizedText]

    func recognize(cgImage: CGImage) async throws -> [RecognizedText] {
        boxes
    }
}

final class OCRCoreTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("OCRCoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Helpers

    private func makePDF(
        textLines: [String] = [],
        imageSize: CGSize? = nil,
        password: String? = nil,
        name: String = "sample.pdf"
    ) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        var auxInfo: [CFString: Any]? = nil
        if let password {
            auxInfo = [
                kCGPDFContextUserPassword: password,
                kCGPDFContextOwnerPassword: password
            ]
        }
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, auxInfo as CFDictionary?) else {
            throw NSError(domain: "OCRCoreTests", code: 1)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(mediaBox)

        if let imgSize = imageSize {
            let w = Int(imgSize.width)
            let h = Int(imgSize.height)
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            var seed: UInt64 = 0x1234_5678_9abc_def0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                pixels[i] = UInt8((seed >> 56) & 0xff)
                pixels[i + 1] = UInt8((seed >> 48) & 0xff)
                pixels[i + 2] = UInt8((seed >> 40) & 0xff)
                pixels[i + 3] = 255
            }
            if let provider = CGDataProvider(data: Data(pixels) as CFData),
               let cgImg = CGImage(
                   width: w,
                   height: h,
                   bitsPerComponent: 8,
                   bitsPerPixel: 32,
                   bytesPerRow: w * 4,
                   space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider,
                   decode: nil,
                   shouldInterpolate: false,
                   intent: .defaultIntent
               ) {
                ctx.draw(cgImg, in: mediaBox)
            }
        }

        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for (idx, text) in textLines.enumerated() {
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: 50, y: CGFloat(720 - idx * 24))
            CTLineDraw(line, ctx)
        }

        ctx.endPDFPage()
        ctx.closePDF()
        return url
    }

    // MARK: - F-01 & F-10: writeOCRBundle + locked PDFs

    func testWriteOCRBundleOverwritesSourceInPlaceWithoutDataLoss() throws {
        let url = try makePDF(imageSize: CGSize(width: 100, height: 100), name: "inplace.pdf")
        let boxes: [[RecognizedText]] = [[
            RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.05), text: "OVERWRITE_SAFE")
        ]]

        let size = try DocumentModel.writeOCRBundle(
            sourceURL: url,
            outputURL: url,
            ocrText: "OVERWRITE_SAFE",
            ocrBoxes: boxes,
            writeSidecar: true
        )
        XCTAssertGreaterThan(size, 0)

        let doc = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(doc.pageCount, 1)
        XCTAssertTrue((doc.page(at: 0)?.string ?? "").contains("OVERWRITE_SAFE"))

        let sidecarURL = url.deletingPathExtension().appendingPathExtension("txt")
        let sidecarText = try String(contentsOf: sidecarURL, encoding: .utf8)
        XCTAssertEqual(sidecarText, "OVERWRITE_SAFE")
    }

    func testWriteOCRBundlePreservesExistingTxtWhenSidecarDisabled() throws {
        let pdfURL = try makePDF(imageSize: CGSize(width: 80, height: 80), name: "keep-txt.pdf")
        let txtURL = pdfURL.deletingPathExtension().appendingPathExtension("txt")
        try "USER_NOTES_KEEP".write(to: txtURL, atomically: true, encoding: .utf8)

        let boxes: [[RecognizedText]] = [[
            RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.4, height: 0.05), text: "PDF_ONLY")
        ]]
        _ = try DocumentModel.writeOCRBundle(
            sourceURL: pdfURL,
            outputURL: pdfURL,
            ocrText: "NEW_OCR_TEXT",
            ocrBoxes: boxes,
            writeSidecar: false
        )

        let preserved = try String(contentsOf: txtURL, encoding: .utf8)
        XCTAssertEqual(preserved, "USER_NOTES_KEEP")
    }

    func testWriteOCRBundlePropagatesSearchableBuildErrors() {
        let missing = tempDir.appendingPathComponent("missing.pdf")
        let out = tempDir.appendingPathComponent("out.pdf")
        let boxes: [[RecognizedText]] = [[
            RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.4, height: 0.05), text: "FAIL")
        ]]
        XCTAssertThrowsError(
            try DocumentModel.writeOCRBundle(
                sourceURL: missing,
                outputURL: out,
                ocrText: "FAIL",
                ocrBoxes: boxes,
                writeSidecar: true
            )
        )
    }

    func testEncryptedPDFIsRejectedAcrossBuilderReducerAndOCRService() async throws {
        let lockedURL = try makePDF(textLines: ["Secret"], password: "pw", name: "locked.pdf")
        let lockedDoc = try XCTUnwrap(PDFDocument(url: lockedURL))
        XCTAssertTrue(lockedDoc.isLocked)

        let outURL = tempDir.appendingPathComponent("locked-out.pdf")
        XCTAssertThrowsError(
            try SearchablePDFBuilder.build(sourceURL: lockedURL, pageBoxes: [[]], outputURL: outURL)
        )
        XCTAssertThrowsError(
            try PDFReducer.shared.reduce(pdf: lockedDoc, sourceURL: lockedURL, outputURL: outURL)
        )

        let service = PDFOCRService(engine: MockOCREngine(preservesReadingOrder: false, boxes: []))
        do {
            try await service.process(
                sourceURL: lockedURL,
                progress: { _ in },
                pageText: { _, _ in },
                pageBoxes: { _, _ in }
            )
            XCTFail("Expected PDFOCRService.process to throw for locked PDF")
        } catch {
            // Expected
        }
    }

    // MARK: - F-02: Tesseract large stdout (>64 KB) pipe handling

    func testRunTesseractDrainsLargeStdoutWithoutDeadlock() throws {
        let scriptURL = tempDir.appendingPathComponent("mock-tesseract.sh")
        let script = """
        #!/bin/sh
        awk 'BEGIN {
            printf "level\\tpage_num\\tblock_num\\tpar_num\\tline_num\\tword_num\\tleft\\ttop\\twidth\\theight\\tconf\\ttext\\n"
            for (i = 1; i <= 2500; i++) {
                printf "4\\t1\\t1\\t1\\t%d\\t0\\t10\\t10\\t100\\t20\\t-1\\t\\n", i
                printf "5\\t1\\t1\\t1\\t%d\\t1\\t10\\t10\\t100\\t20\\t95.0\\tword_%04d\\n", i, i
            }
        }'
        echo "Info: processed 2500 lines" >&2
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let dummyImg = tempDir.appendingPathComponent("dummy.png")
        try Data().write(to: dummyImg)

        let exp = expectation(description: "runTesseract finishes without pipe deadlock")
        let resultBox = LockedResult<Result<String, Error>?>(nil)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let output = try TesseractOCREngine.runTesseract(
                    binary: scriptURL,
                    inputImage: dummyImg,
                    tessdataDir: self.tempDir,
                    language: "eng",
                    outputFormat: "tsv"
                )
                resultBox.withLock { $0 = .success(output) }
            } catch {
                resultBox.withLock { $0 = .failure(error) }
            }
            exp.fulfill()
        }

        wait(for: [exp], timeout: 5.0)
        let outcome = try XCTUnwrap(resultBox.withLock { $0 })
        let tsv = try outcome.get()
        XCTAssertGreaterThan(tsv.utf8.count, 100_000)
        XCTAssertTrue(tsv.contains("word_2500"))
    }

    // MARK: - F-08 & F-09: PDFOCRService sorting and reading-order preservation

    func testSortBoxesForReadingOrderSatisfiesStrictWeakOrdering() {
        // Values spaced by 0.006 created an A < B < C < A cycle under the old
        // abs(y1 - y2) > 0.01 tolerance comparator.
        let input = [
            RecognizedText(rect: CGRect(x: 0.9, y: 0.512, width: 0.05, height: 0.02), text: "C"),
            RecognizedText(rect: CGRect(x: 0.5, y: 0.506, width: 0.05, height: 0.02), text: "B"),
            RecognizedText(rect: CGRect(x: 0.1, y: 0.500, width: 0.05, height: 0.02), text: "A"),
            RecognizedText(rect: CGRect(x: 0.4, y: 0.802, width: 0.05, height: 0.02), text: "TOP_RIGHT"),
            RecognizedText(rect: CGRect(x: 0.1, y: 0.804, width: 0.05, height: 0.02), text: "TOP_LEFT")
        ]

        let sortedOnce = PDFOCRService.sortBoxesForReadingOrder(input)
        let sortedTwice = PDFOCRService.sortBoxesForReadingOrder(sortedOnce)

        XCTAssertEqual(sortedOnce.map(\.text), sortedTwice.map(\.text))
        XCTAssertEqual(sortedOnce.prefix(2).map(\.text), ["TOP_LEFT", "TOP_RIGHT"])
    }

    func testPDFOCRServicePreservesTesseractTwoColumnOrder() async throws {
        let pdfURL = try makePDF(textLines: ["Two column"], name: "two-col.pdf")
        let twoColumnBoxes = [
            RecognizedText(rect: CGRect(x: 0.1, y: 0.8, width: 0.3, height: 0.04), text: "COL1_LINE1"),
            RecognizedText(rect: CGRect(x: 0.1, y: 0.7, width: 0.3, height: 0.04), text: "COL1_LINE2"),
            RecognizedText(rect: CGRect(x: 0.6, y: 0.8, width: 0.3, height: 0.04), text: "COL2_LINE1"),
            RecognizedText(rect: CGRect(x: 0.6, y: 0.7, width: 0.3, height: 0.04), text: "COL2_LINE2")
        ]
        let service = PDFOCRService(engine: MockOCREngine(preservesReadingOrder: true, boxes: twoColumnBoxes))
        let collected = LockedResult<String>("")

        try await service.process(
            sourceURL: pdfURL,
            progress: { _ in },
            pageText: { _, text in collected.withLock { $0 = text } },
            pageBoxes: { _, _ in }
        )

        XCTAssertEqual(
            collected.withLock { $0 },
            "COL1_LINE1\nCOL1_LINE2\nCOL2_LINE1\nCOL2_LINE2"
        )
    }

    // MARK: - F-14: PDFReducer unit tests

    func testPDFReducerRasterisesLargeImageOnlyPDF() throws {
        let srcURL = try makePDF(
            imageSize: CGSize(width: 1200, height: 1600),
            name: "large-scan.pdf"
        )
        let outURL = tempDir.appendingPathComponent("reduced.pdf")
        let doc = try XCTUnwrap(PDFDocument(url: srcURL))

        let result = try PDFReducer.shared.reduce(pdf: doc, sourceURL: srcURL, outputURL: outURL)
        XCTAssertEqual(result.pagesRasterised, 1)
        XCTAssertEqual(result.pagesPreserved, 0)
        XCTAssertLessThan(result.outputBytes, result.inputBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        XCTAssertEqual(PDFDocument(url: outURL)?.pageCount, 1)
    }

    func testPDFReducerRefusesToWriteAlreadyOptimisedTextPDF() throws {
        let longLine = String(repeating: "Meaningful legal text layer content ", count: 4)
        let srcURL = try makePDF(textLines: [longLine], name: "digital-text.pdf")
        let outURL = tempDir.appendingPathComponent("should-not-exist.pdf")
        let doc = try XCTUnwrap(PDFDocument(url: srcURL))

        do {
            _ = try PDFReducer.shared.reduce(pdf: doc, sourceURL: srcURL, outputURL: outURL)
            XCTFail("Expected OCRError.alreadyOptimised")
        } catch OCRError.alreadyOptimised {
            XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))
        }
    }
}
