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
/// Coordinate-mapping trap (the v0.4 regression risk):
///   Vision returns `boundingBox` as a CGRect normalised in [0,1] with origin
///   at the bottom-left of the IMAGE we rendered. For a page with rotation 0,
///   the image's bottom-left == the page's bottom-left, so a normalised rect
///   maps directly to (x*pageW, y*pageH, w*pageW, h*pageH) in PDF coordinates
///   (PDF is also bottom-left origin).
///   For pages with rotation 90/180/270, the renderer in `PDFOCRService` swaps
///   width and height to render the page upright, and Vision's coordinates are
///   in that rotated/display frame. To get back to the un-rotated page we have
///   to swap axes (90/270) or flip both (180). Verified empirically — naive
///   mapping for rotation=90 places the text in the wrong place so `pdftotext`
///   can't find it (we observed only "SR" surviving in a sideways page).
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

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        guard let firstPage = pdfDoc.page(at: 0) else {
            throw SearchablePDFError(msg: "Source PDF has no first page")
        }
        var defaultBox = firstPage.bounds(for: .mediaBox)

        guard let outCtx = CGContext(outputURL as CFURL, mediaBox: &defaultBox, nil) else {
            throw SearchablePDFError(msg: "Could not create output PDF context")
        }

        for i in 0..<pdfDoc.pageCount {
            guard let page = pdfDoc.page(at: i) else { continue }
            let mediaBox = page.bounds(for: .mediaBox)
            let rotation = page.rotation

            outCtx.beginPDFPage(nil)
            defer { outCtx.endPDFPage() }

            // Copy the source page (drawPDFPage honours rotation internally,
            // so the page is drawn upright into our unrotated output frame).
            if let cgPage = page.pageRef {
                outCtx.drawPDFPage(cgPage)
            }

            // Overlay invisible OCR text. Empty boxes = skip overlay (page
            // is just a clean copy of the source).
            let boxes = (i < pageBoxes.count) ? pageBoxes[i] : []
            guard !boxes.isEmpty else { continue }

            for box in boxes {
                let pdfRect = mapToPDFPageRect(
                    normalizedBottomLeftRect: box.rect,
                    pageMediaBox: mediaBox,
                    pageRotation: rotation
                )
                drawInvisibleText(in: outCtx, text: box.text, at: pdfRect)
            }
        }
        outCtx.closePDF()
    }

    // MARK: - Coordinate mapping

    /// Vision's `boundingBox` is a CGRect normalised [0,1] with origin at the
    /// bottom-left of the rendered IMAGE (in *display* orientation).
    /// PDF page coordinates are bottom-left origin too — so the mapping is the
    /// identity for an unrotated page. For 90/180/270, the image dimensions
    /// are swapped, and we have to remap.
    internal static func mapToPDFPageRect(
        normalizedBottomLeftRect visionRect: CGRect,
        pageMediaBox: CGRect,
        pageRotation: Int
    ) -> CGRect {
        let W = pageMediaBox.width
        let H = pageMediaBox.height
        // Image dimensions after rotation correction in PDFOCRService.renderPage.
        let imageW: CGFloat = (pageRotation == 90 || pageRotation == 270) ? H : W
        let imageH: CGFloat = (pageRotation == 90 || pageRotation == 270) ? W : H

        // Vision's rect in image (display) pixel space.
        let imgX = visionRect.origin.x * imageW
        let imgY = visionRect.origin.y * imageH
        let imgW = visionRect.width  * imageW
        let imgH = visionRect.height * imageH

        switch pageRotation {
        case 0:
            return CGRect(x: imgX, y: imgY, width: imgW, height: imgH)
        case 180:
            return CGRect(
                x: W - imgX - imgW,
                y: H - imgY - imgH,
                width: imgW, height: imgH
            )
        case 90:
            // Image's x-axis → page's y-axis (positive direction).
            // Image's y-axis → page's x-axis (positive direction).
            // Image dimensions swap with page dimensions.
            return CGRect(x: imgY, y: imgX, width: imgH, height: imgW)
        case 270:
            return CGRect(
                x: H - imgY - imgH,
                y: W - imgX - imgW,
                width: imgH, height: imgW
            )
        default:
            return CGRect(x: imgX, y: imgY, width: imgW, height: imgH)
        }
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
