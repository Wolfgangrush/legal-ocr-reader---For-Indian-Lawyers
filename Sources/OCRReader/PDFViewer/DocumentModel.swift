import Foundation
import SwiftUI
import PDFKit
import AppKit
import UniformTypeIdentifiers

enum BannerLevel {
    case success
    case info
    case error
}

struct BannerMessage: Equatable {
    let text: String
    let level: BannerLevel
    let autoDismiss: Bool
    let id = UUID()

    static func == (lhs: BannerMessage, rhs: BannerMessage) -> Bool { lhs.id == rhs.id }
}

@MainActor
final class DocumentModel: ObservableObject {
    @Published var document: PDFDocument?
    @Published var fileURL: URL?
    @Published var isRunningOCR = false
    @Published var ocrProgressText = ""
    @Published var isSavingReduced = false
    @Published var isSavingWithOCR = false
    @Published var banner: BannerMessage?

    @Published var ocrPages: [String] = []
    @Published var showOCRSidebar = false

    // v0.4: per-line OCR bounding boxes, one array per page, index-aligned
    // with `ocrPages`. Used by Save with OCR to embed an invisible (Tr=3)
    // text layer in the saved PDF via SearchablePDFBuilder, so Spotlight /
    // Preview's cmd+F can find OCR'd content inside the saved file.
    @Published var ocrBoxes: [[RecognizedText]] = []

    @Published var selectedLanguage: OCRLanguage = .english

    private var ocrTask: Task<Void, Never>?

    var isBusy: Bool { isRunningOCR || isSavingWithOCR || isSavingReduced }

    var fileName: String? { fileURL?.lastPathComponent }

    var ocrAllText: String {
        ocrPages.enumerated().map { "── Page \($0.offset + 1) ──\n\($0.element)" }.joined(separator: "\n\n")
    }

    func openWithPanel() {
        guard !isBusy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            self?.open(url: url)
        }
    }

    func open(url: URL) {
        ocrTask?.cancel()
        ocrTask = nil
        guard let pdf = PDFDocument(url: url) else {
            showBanner("Could not open PDF.", level: .error)
            return
        }
        if pdf.isLocked {
            showBanner("This PDF is password-protected or encrypted and cannot be opened.", level: .error)
            return
        }
        self.document = pdf
        self.fileURL = url
        self.ocrPages = []
        self.ocrBoxes = []
        self.showOCRSidebar = false
        dismissBanner()
    }

    func closeDocument() {
        guard document != nil, !isBusy else { return }
        ocrTask?.cancel()
        ocrTask = nil
        self.document = nil
        self.fileURL = nil
        self.ocrPages = []
        self.ocrBoxes = []
        self.showOCRSidebar = false
        self.ocrProgressText = ""
        dismissBanner()
    }

    func startOCR() {
        guard !isBusy, ocrTask == nil else { return }
        ocrTask = Task {
            await runOCR()
            ocrTask = nil
        }
    }

    func runOCR() async {
        guard let pdf = document, let srcURL = fileURL else { return }
        guard !isBusy else { return }
        isRunningOCR = true
        defer {
            isRunningOCR = false
            ocrProgressText = ""
        }

        let total = pdf.pageCount
        ocrPages = Array(repeating: "", count: total)
        // v0.4: also stage the boxes array so the [page-1] index is always valid
        // when the pageBoxes callback lands.
        ocrBoxes = Array(repeating: [], count: total)

        let engine: OCREngine = selectedLanguage.usesVision
            ? VisionOCREngine()
            : TesseractOCREngine(language: selectedLanguage)

        let service = PDFOCRService(engine: engine)
        do {
            try await service.process(
                sourceURL: srcURL,
                progress: { [weak self] page in
                    Task { @MainActor in self?.ocrProgressText = "OCR \(page) / \(total)" }
                },
                pageText: { [weak self] page, text in
                    Task { @MainActor in
                        guard let self else { return }
                        if page - 1 < self.ocrPages.count {
                            self.ocrPages[page - 1] = text
                        }
                    }
                },
                pageBoxes: { [weak self] page, boxes in
                    Task { @MainActor in
                        guard let self else { return }
                        if page - 1 < self.ocrBoxes.count {
                            self.ocrBoxes[page - 1] = boxes
                        }
                    }
                }
            )
            self.showOCRSidebar = true
            showBanner(
                "OCR complete on \(total) page\(total == 1 ? "" : "s") · \(selectedLanguage.displayName)",
                level: .success
            )
        } catch is CancellationError {
            showBanner("OCR cancelled.", level: .info)
        } catch OCRError.cancelled {
            showBanner("OCR cancelled.", level: .info)
        } catch OCRError.toolMissing(let msg) {
            showBanner("Tesseract not bundled correctly: \(msg)", level: .error)
        } catch {
            showBanner("OCR failed: \(error.localizedDescription)", level: .error)
        }
    }

    /// v0.3.1: save the OCR'd document without compression.
    /// Writes the PDF plus a paired `.txt` sidecar containing the recognised
    /// text page-by-page.
    ///
    /// v0.4 change: if per-line boxes are available, the saved PDF embeds the
    /// OCR'd text as an invisible (Tr=3) layer via `SearchablePDFBuilder` so
    /// Spotlight / Preview's cmd+F / `pdftotext` can find OCR'd content
    /// inside the saved file. If boxes are missing (legacy data, OCR not run
    /// after a re-open, etc.) we fall back to the v0.3.1 behaviour: a clean
    /// copy of the source PDF plus the .txt sidecar. Either way the sidecar
    /// is written.
    func saveWithOCR() {
        guard document != nil, let src = fileURL else { return }
        if isBusy { return }
        if ocrPages.isEmpty {
            showBanner("Run OCR first, then use Save with OCR.", level: .info)
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = src.deletingPathExtension().lastPathComponent + "-ocr.pdf"
        panel.directoryURL = src.deletingLastPathComponent()
        panel.prompt = "Save with OCR"
        panel.message = "Saves the PDF with an invisible OCR text layer (searchable in Spotlight / Preview) plus a .txt sidecar with the OCR text."
        let textSnapshot = ocrAllText
        let boxesSnapshot = ocrBoxes
        panel.begin { [weak self] resp in
            guard resp == .OK, let outURL = panel.url else { return }
            let txtURL = outURL.deletingPathExtension().appendingPathExtension("txt")
            var writeSidecar = true
            if FileManager.default.fileExists(atPath: txtURL.path) {
                let alert = NSAlert()
                alert.messageText = "\"\(txtURL.lastPathComponent)\" already exists."
                alert.informativeText = "Do you want to replace the existing .txt sidecar file, or save only the PDF?"
                alert.alertStyle = .warning
                alert.addButton(withTitle: "Replace .txt")
                alert.addButton(withTitle: "Save PDF Only")
                alert.addButton(withTitle: "Cancel")
                switch alert.runModal() {
                case .alertFirstButtonReturn:
                    writeSidecar = true
                case .alertSecondButtonReturn:
                    writeSidecar = false
                default:
                    return
                }
            }
            Task { @MainActor [weak self] in
                await self?.performSaveWithOCR(
                    outputURL: outURL,
                    ocrText: textSnapshot,
                    ocrBoxes: boxesSnapshot,
                    sourceURL: src,
                    writeSidecar: writeSidecar
                )
            }
        }
    }

    internal static func writeOCRBundle(
        sourceURL: URL,
        outputURL: URL,
        ocrText: String,
        ocrBoxes: [[RecognizedText]],
        writeSidecar: Bool = true
    ) throws -> Int {
        let hasBoxes = !ocrBoxes.isEmpty && ocrBoxes.contains(where: { !$0.isEmpty })

        if hasBoxes {
            // SearchablePDFBuilder stages output in a temporary file and
            // atomically replaces outputURL, so sourceURL == outputURL is safe
            // and build errors propagate instead of silently dropping the
            // invisible text layer.
            try SearchablePDFBuilder.build(
                sourceURL: sourceURL,
                pageBoxes: ocrBoxes,
                outputURL: outputURL
            )
        } else {
            guard let freshDoc = PDFDocument(url: sourceURL) else {
                throw OCRError.engineFailure("Could not re-open source PDF")
            }
            if freshDoc.isLocked {
                throw OCRError.engineFailure("Source PDF is encrypted or password-protected")
            }
            guard let pdfData = freshDoc.dataRepresentation() else {
                throw OCRError.engineFailure("Could not serialise PDF")
            }
            try pdfData.write(to: outputURL, options: .atomic)
        }

        if writeSidecar {
            let txtURL = outputURL.deletingPathExtension().appendingPathExtension("txt")
            try ocrText.write(to: txtURL, atomically: true, encoding: .utf8)
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        let size = (attrs[.size] as? Int64) ?? 0
        return Int(size)
    }

    private func performSaveWithOCR(
        outputURL: URL,
        ocrText: String,
        ocrBoxes: [[RecognizedText]],
        sourceURL: URL,
        writeSidecar: Bool
    ) async {
        isSavingWithOCR = true
        showBanner("Saving \(outputURL.lastPathComponent)…", level: .info, autoDismiss: false)
        await Task.yield()
        defer { isSavingWithOCR = false }

        do {
            // Off-actor serialise + re-open from disk: the live view mutates the
            // PDFDocument on main, so the task never touches it (captures only Sendable URLs).
            // v0.4: if boxes are available we use SearchablePDFBuilder to embed
            // an invisible (Tr=3) text layer; otherwise we fall back to a clean
            // copy of the source (preserves v0.3.1 behaviour for legacy data).
            let pdfByteCount: Int = try await Task.detached(priority: .utility) { [outputURL, ocrText, ocrBoxes, sourceURL, writeSidecar] in
                try Self.writeOCRBundle(
                    sourceURL: sourceURL,
                    outputURL: outputURL,
                    ocrText: ocrText,
                    ocrBoxes: ocrBoxes,
                    writeSidecar: writeSidecar
                )
            }.value

            let bcf = ByteCountFormatter()
            bcf.allowedUnits = [.useMB, .useKB]
            bcf.countStyle = .file
            let pdfSize = bcf.string(fromByteCount: Int64(pdfByteCount))
            let txtSize = bcf.string(fromByteCount: Int64(ocrText.utf8.count))
            let txtName = outputURL.deletingPathExtension().appendingPathExtension("txt").lastPathComponent
            if writeSidecar {
                showBanner(
                    "Saved \(outputURL.lastPathComponent) (\(pdfSize)) + \(txtName) (\(txtSize))",
                    level: .success
                )
            } else {
                showBanner(
                    "Saved \(outputURL.lastPathComponent) (\(pdfSize)) (existing \(txtName) preserved)",
                    level: .success
                )
            }
        } catch {
            showBanner("Save failed: \(error.localizedDescription)", level: .error)
        }
    }

    func saveReduced() {
        guard document != nil, let src = fileURL else { return }
        if isBusy { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = src.deletingPathExtension().lastPathComponent + "-reduced.pdf"
        panel.directoryURL = src.deletingLastPathComponent()
        panel.prompt = "Save Reduced PDF"
        panel.message = "Choose where to save the reduced-size PDF."
        panel.begin { [weak self] resp in
            guard resp == .OK, let outURL = panel.url else { return }
            Task { @MainActor [weak self] in
                await self?.performSaveReduced(sourceURL: src, outputURL: outURL)
            }
        }
    }

    private func performSaveReduced(sourceURL: URL, outputURL: URL) async {
        isSavingReduced = true
        showBanner("Compressing \(sourceURL.lastPathComponent)…", level: .info, autoDismiss: false)
        await Task.yield()
        defer { isSavingReduced = false }

        do {
            // Off-actor + re-open from disk (not the live view's document → no race);
            // memory bounded per-page inside PDFReducer via autoreleasepool.
            let result = try await Task.detached(priority: .utility) { [sourceURL, outputURL] in
                guard let freshDoc = PDFDocument(url: sourceURL) else {
                    throw OCRError.engineFailure("Could not re-open source PDF")
                }
                return try PDFReducer.shared.reduce(pdf: freshDoc, sourceURL: sourceURL, outputURL: outputURL)
            }.value
            let pages = "\(result.pagesRasterised) rasterised · \(result.pagesPreserved) preserved"
            showBanner(
                "Saved \(outputURL.lastPathComponent) — \(result.ratioPercent)% of original (\(result.formatted)) · \(pages)",
                level: .success
            )
        } catch OCRError.alreadyOptimised(let msg) {
            showBanner(msg, level: .info)
        } catch {
            showBanner("Save failed: \(error.localizedDescription)", level: .error)
        }
    }

    func copyOCRText() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(ocrAllText, forType: .string)
        showBanner("OCR text copied to clipboard.", level: .success)
    }

    // MARK: - Banner

    private func showBanner(_ text: String, level: BannerLevel, autoDismiss: Bool? = nil) {
        let auto = autoDismiss ?? (level == .success)
        let message = BannerMessage(text: text, level: level, autoDismiss: auto)
        banner = message
        if auto {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await MainActor.run {
                    guard let self else { return }
                    if self.banner?.id == message.id { self.banner = nil }
                }
            }
        }
    }

    func dismissBanner() {
        banner = nil
    }
}
