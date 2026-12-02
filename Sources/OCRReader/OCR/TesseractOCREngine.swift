import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Spawns the bundled Tesseract binary as a subprocess.
///
/// Layout inside the .app:
///   Contents/MacOS/tesseract           (the binary, copied from Homebrew)
///   Contents/Frameworks/*.dylib        (transitive dylib deps, paths fixed by dylibbundler)
///   Contents/Resources/tessdata/*.traineddata  (language data)
///
/// Sandbox is disabled because subprocess execution is incompatible with sandbox.
/// The app makes no network calls; offline-only is preserved.
///
/// v0.4 change: per-line bounding boxes are now returned alongside the text by
/// parsing Tesseract's TSV output. Used by SearchablePDFBuilder to embed the
/// text as an invisible (Tr=3) layer in the saved PDF — Spotlight / Preview /
/// `pdftotext` can then index the recognised words. Without boxes, the saved
/// PDF would only get a flat string with no positional data.
public struct TesseractOCREngine: OCREngine {
    public let language: OCRLanguage

    public var preservesReadingOrder: Bool { true }

    public init(language: OCRLanguage) {
        self.language = language
    }

    public func recognize(cgImage: CGImage) async throws -> [RecognizedText] {
        guard let langCode = language.tesseractCode else {
            throw OCRError.engineFailure("Tesseract called for non-Tesseract language")
        }
        let bundle = Bundle.main
        guard let resourcePath = bundle.resourcePath else {
            throw OCRError.engineFailure("Bundle resourcePath unavailable")
        }
        let bundlePath = bundle.bundlePath  // .../Multi-Script PDF OCR.app
        let tesseractURL = URL(fileURLWithPath: bundlePath)
            .appendingPathComponent("Contents/MacOS/tesseract")
        let tessdataDir = URL(fileURLWithPath: resourcePath)
            .appendingPathComponent("tessdata")

        guard FileManager.default.isExecutableFile(atPath: tesseractURL.path) else {
            throw OCRError.toolMissing("Bundled Tesseract not found at \(tesseractURL.path)")
        }

        // Encode page to a temp PNG.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("ocr-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw OCRError.engineFailure("PNG encoder unavailable")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw OCRError.engineFailure("PNG encoding failed")
        }

        // Capture image dimensions (in source pixels) so we can normalise the
        // TSV pixel coordinates to [0,1] in image-space (origin top-left).
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)

        // Run tesseract on a background queue. We ask for TSV output so we get
        // per-line + per-word bounding boxes for the searchable-PDF overlay.
        let tsv: String = try await Task.detached(priority: .userInitiated) {
            try Self.runTesseract(
                binary: tesseractURL,
                inputImage: tmp,
                tessdataDir: tessdataDir,
                language: langCode,
                outputFormat: "tsv"
            )
        }.value

        return Self.parseTSV(tsv: tsv, imageWidth: imgW, imageHeight: imgH)
    }

    /// Runs `tesseract input.png stdout -l <lang> --tessdata-dir <path> --psm 3 [-c tessedit_create_tsv=1]`
    /// and returns the stdout. `outputFormat == "tsv"` sets `tessedit_create_tsv=1`
    /// so the output is tab-separated per-word bounding boxes; otherwise plain text.
    ///
    /// v0.4 fix: the previous implementation passed the format as a trailing
    /// positional argument, which Tesseract interprets as a configfile path. The
    /// format must be enabled via the `-c` config-variable flag, otherwise the
    /// call silently returns the plain-text default (no bounding boxes), and
    /// SearchablePDFBuilder has no box data to embed.
    internal static func runTesseract(
        binary: URL,
        inputImage: URL,
        tessdataDir: URL,
        language: String,
        outputFormat: String
    ) throws -> String {
        var args: [String] = [
            inputImage.path,
            "stdout",
            "-l", language,
            "--tessdata-dir", tessdataDir.path,
            "--psm", "3"  // fully automatic page segmentation, no OSD
        ]
        if outputFormat == "tsv" {
            args.append("-c")
            args.append("tessedit_create_tsv=1")
        }
        let proc = Process()
        proc.executableURL = binary
        proc.arguments = args
        // Tesseract on macOS occasionally fails to open absolute paths to
        // /tmp when the cwd is on a different volume. Run from the parent of
        // the input image so the relative resolution works.
        proc.currentDirectoryURL = inputImage.deletingLastPathComponent()
        let stdout = Pipe()
        let stderr = Pipe()
        proc.standardOutput = stdout
        proc.standardError = stderr

        do {
            try proc.run()
        } catch {
            throw OCRError.engineFailure("Failed to launch Tesseract: \(error.localizedDescription)")
        }

        let outBuf = PipeBuffer()
        let errBuf = PipeBuffer()
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBuf.set(stdout.fileHandleForReading.readDataToEndOfFile())
            ioGroup.leave()
        }

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBuf.set(stderr.fileHandleForReading.readDataToEndOfFile())
            ioGroup.leave()
        }

        proc.waitUntilExit()
        ioGroup.wait()

        let outData = outBuf.get()
        let errData = errBuf.get()

        if proc.terminationStatus != 0 {
            let errStr = String(data: errData, encoding: .utf8) ?? "?"
            throw OCRError.engineFailure("Tesseract exit \(proc.terminationStatus): \(errStr.prefix(300))")
        }

        return String(data: outData, encoding: .utf8) ?? ""
    }

    /// Parses Tesseract TSV output into per-line [RecognizedText] entries
    /// with normalised CGRects.
    ///
    /// TSV columns (one row per word or line-header):
    ///   level page_num block_num par_num line_num word_num
    ///   left top width height conf text
    ///
    /// Levels:
    ///   4 = line (the bbox in the row is the line's bbox; the row's own
    ///       line_num row contains the union of all words on that line)
    ///   5 = word
    ///
    /// IMPORTANT: line_num restarts at 1 within each block — so grouping by
    /// line_num alone merges lines across blocks. We use a composite key
    /// (block_num, par_num, line_num) so each line keeps its own rect.
    ///
    /// Coords are top-left origin in rendered image pixels. We convert to
    /// bottom-left normalised [0,1] in image space to match Vision's
    /// `boundingBox` convention — `SearchablePDFBuilder.mapToDisplayRect`
    /// takes that as input.
    internal static func parseTSV(
        tsv: String,
        imageWidth imgW: CGFloat,
        imageHeight imgH: CGFloat
    ) -> [RecognizedText] {
        guard imgW > 0, imgH > 0 else { return [] }

        struct LineAcc {
            var box: (left: Int, top: Int, width: Int, height: Int)?
            var words: [String] = []
        }
        // Composite key: (block, par, line) — line_num is NOT unique on its own.
        var lines: [String: LineAcc] = [:]
        var order: [String] = []  // preserve reading order

        for raw in tsv.split(separator: "\n") {
            let cols = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            // level page_num block_num par_num line_num word_num left top width height conf text
            guard cols.count >= 12 else { continue }
            guard let level = Int(cols[0]) else { continue }

            // Get the bbox fields regardless of level (cols[6..9]).
            guard let left = Int(cols[6]),
                  let top = Int(cols[7]),
                  let width = Int(cols[8]),
                  let height = Int(cols[9]) else { continue }
            let block = cols[2], par = cols[3], line = cols[4]
            let key = "\(block)|\(par)|\(line)"

            switch level {
            case 4:
                // Line header row — has the union bbox for the line.
                if lines[key] == nil {
                    order.append(key)
                    lines[key] = LineAcc()
                }
                lines[key]!.box = (left, top, width, height)
            case 5:
                // Word row — accumulate text. We use the line bbox if it
                // arrived, otherwise we synthesise from words (less precise).
                if lines[key] == nil {
                    order.append(key)
                    lines[key] = LineAcc()
                }
                var acc = lines[key]!
                if acc.box == nil {
                    acc.box = (left, top, width, height)
                }
                let text = cols[11]
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    acc.words.append(text)
                }
                lines[key] = acc
            default:
                continue
            }
        }

        // Convert each accumulated line into a RecognizedText with
        // bottom-left normalised [0,1] coords.
        var out: [RecognizedText] = []
        for key in order {
            guard let acc = lines[key], let box = acc.box else { continue }
            let joined = acc.words.joined(separator: " ")
            if joined.isEmpty { continue }

            let pxX = CGFloat(box.left)
            let pxYTop = CGFloat(box.top)
            let pxW = CGFloat(box.width)
            let pxH = CGFloat(box.height)
            // Top-left (TSV) → bottom-left (Vision convention) normalised.
            let normalizedX = pxX / imgW
            let normalizedY = (imgH - pxYTop - pxH) / imgH
            let normalizedW = pxW / imgW
            let normalizedH = pxH / imgH
            out.append(RecognizedText(
                rect: CGRect(x: normalizedX, y: normalizedY,
                             width: normalizedW, height: normalizedH),
                text: joined
            ))
        }
        return out
    }
}

private final class PipeBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newData: Data) {
        lock.lock()
        data = newData
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
