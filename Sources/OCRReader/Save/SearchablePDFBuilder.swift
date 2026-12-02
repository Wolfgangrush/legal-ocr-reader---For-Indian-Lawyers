import Foundation
import CoreGraphics
import CoreText
import AppKit
import PDFKit

/// Builds a "searchable PDF" by copying each page of a source PDF and overlaying
/// the recognised text as an *invisible* text layer (PDF text rendering mode 3,
/// `Tr 3`).
///
/// Why invisible mode and not PDFAnnotation?
///   v0.1 of this app tried embedding OCR text via PDFAnnotation freeText, and
///   PDFKit rendered those annotations with an opaque background regardless of
///   clear-colour settings — visible black rectangles in user testing. Removed
///   in v0.1.1. This implementation writes the recognised text straight into
///   the page content stream with `Tr 3`, so the text is in the file (and
///   indexed by Spotlight, Preview's cmd+F, `pdftotext`, etc.) but is never
///   stroked or filled.
///
/// Coordinate-mapping design:
///   Vision (and `TesseractOCREngine.parseTSV`) returns `boundingBox` as a
///   CGRect normalised in [0,1] with origin at the bottom-left of the IMAGE
///   rendered by `PDFOCRService.renderPage` (which is already in upright
///   display orientation). `outCtx.drawPDFPage(cgPage)` likewise draws each
///   page upright into an unrotated output frame whose `kCGPDFContextMediaBox`
///   is `(0, 0, displayW, displayH)`. Mapping OCR rects directly into upright
///   display coordinates aligns the invisible text layer across all rotations
///   (0/90/180/270), mixed page sizes, and non-zero source mediaBox origins.
public enum SearchablePDFBuilder {

    public struct SearchablePDFError: Error, LocalizedError {
        let msg: String
        public var errorDescription: String? { msg }
    }

    /// Builds the searchable PDF.
    /// - Parameters:
    ///   - sourceURL: PDF to copy page content from.
    ///   - pageBoxes: One array per source page (index-aligned). Each entry is
    ///     the per-line OCR results. Empty array for a page is fine (no overlay).
    ///   - outputURL: Where the new PDF is written.
    /// - Throws: `SearchablePDFError` on I/O or context creation failure.
    public static func build(
        sourceURL: URL,
        pageBoxes: [[RecognizedText]],
        outputURL: URL
    ) throws {
        // Use PDFKit for the read side — it gives us page.rotation (CGPDFPage
        // does not, and we need it for the rotation-aware mapping below).
        guard let pdfDoc = PDFDocument(url: sourceURL), pdfDoc.pageCount > 0 else {
            throw SearchablePDFError(msg: "Could not open source PDF for searchable build")
        }
        if pdfDoc.isLocked {
            throw SearchablePDFError(msg: "Source PDF is encrypted or password-protected")
        }

        // Write to a staging file first so overwriting sourceURL or failing
        // mid-build never destroys the source or existing destination file.
        let stagingDir = (try? FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: outputURL,
            create: true
        )) ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("searchable-pdf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let stagedURL = stagingDir.appendingPathComponent(outputURL.lastPathComponent)

        guard let firstPage = pdfDoc.page(at: 0) else {
            throw SearchablePDFError(msg: "Source PDF has no first page")
        }
        let firstDisplaySize = displaySize(
            for: firstPage.bounds(for: .mediaBox),
            rotation: firstPage.rotation
        )
        var defaultBox = CGRect(origin: .zero, size: firstDisplaySize)

        guard let outCtx = CGContext(stagedURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw SearchablePDFError(msg: "Could not create output PDF context")
        }

        for i in 0..<pdfDoc.pageCount {
            guard let page = pdfDoc.page(at: i) else { continue }
            let mediaBox = page.bounds(for: .mediaBox)
            let rotation = page.rotation
            let pageDisplaySize = displaySize(for: mediaBox, rotation: rotation)

            var pageBox = CGRect(origin: .zero, size: pageDisplaySize)
            let boxData = withUnsafeBytes(of: &pageBox) { Data($0) } as CFData
            let pageInfo: [CFString: Any] = [kCGPDFContextMediaBox: boxData]

            outCtx.beginPDFPage(pageInfo as CFDictionary)
            defer { outCtx.endPDFPage() }

            // Copy the source page (drawPDFPage honours rotation internally
            // and translates the box origin to (0, 0), so the page is drawn
            // upright into our unrotated display-sized output frame).
            if let cgPage = page.pageRef {
                outCtx.drawPDFPage(cgPage)
            }

            // Overlay invisible OCR text. Empty boxes = skip overlay (page
            // is just a clean copy of the source).
            let boxes = (i < pageBoxes.count) ? pageBoxes[i] : []
            guard !boxes.isEmpty else { continue }

            for box in boxes {
                let pdfRect = mapToDisplayRect(
                    normalizedBottomLeftRect: box.rect,
                    displaySize: pageDisplaySize
                )
                drawInvisibleText(in: outCtx, text: box.text, at: pdfRect)
            }
        }
        outCtx.closePDF()

        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            _ = try fm.replaceItemAt(outputURL, withItemAt: stagedURL)
        } else {
            try fm.moveItem(at: stagedURL, to: outputURL)
        }
    }

    // MARK: - Coordinate mapping

    internal static func displaySize(for mediaBox: CGRect, rotation: Int) -> CGSize {
        let normalizedRotation = ((rotation % 360) + 360) % 360
        return (normalizedRotation == 90 || normalizedRotation == 270)
            ? CGSize(width: mediaBox.height, height: mediaBox.width)
            : CGSize(width: mediaBox.width, height: mediaBox.height)
    }

    /// Maps a normalised [0,1] bottom-left OCR rect from the upright rendered
    /// display image directly into the upright `(0, 0, displayW, displayH)`
    /// output PDF page frame.
    internal static func mapToDisplayRect(
        normalizedBottomLeftRect visionRect: CGRect,
        displaySize: CGSize
    ) -> CGRect {
        CGRect(
            x: visionRect.origin.x * displaySize.width,
            y: visionRect.origin.y * displaySize.height,
            width: visionRect.width * displaySize.width,
            height: visionRect.height * displaySize.height
        )
    }

    // MARK: - Invisible text drawing

    /// Draws `text` at `rect` in PDF coords using Tr=3 (invisible) mode.
    /// The text is still in the page content stream (so Spotlight / Preview /
    /// `pdftotext` all index it for search) but is not stroked or filled.
    private static func drawInvisibleText(in ctx: CGContext, text: String, at rect: CGRect) {
        guard !text.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Font size proportional to the box height. 0.75 leaves descender room.
        let fontSize = max(rect.height * 0.75, 6)
        // Helvetica is bundled with macOS; CoreText handles fallback to the
        // system font substitution chain for non-Latin glyphs.
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: CGColor(gray: 0, alpha: 1)
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attributed)

        ctx.setTextDrawingMode(.invisible)
        ctx.textMatrix = .identity
        // Anchor the line's baseline at the box's bottom-left.
        ctx.textPosition = rect.origin
        CTLineDraw(line, ctx)
    }
}
