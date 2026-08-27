# Changelog

## v0.4.2 — 2026-08-27

- **Bundle filename now matches the visible app name.** The `.app` directory is now built as `Multi-Script PDF OCR.app` so what is on disk agrees with what Finder shows in the title bar and Get Info. Previously the on-disk name was `OCRReader.app` but Finder displayed it as `Multi-Script PDF OCR` (driven by `CFBundleName`), so a user scanning `/Applications` saw two PDF-ish apps with no obvious way to tell which was theirs. `build.sh` now splits the bundle directory name (`APP_DIR_NAME`) from the Mach-O executable name (`APP_NAME`); `CFBundleExecutable` still points at the real binary so the app launches normally. The bundle identifier `net.wolfgangrush.MultiScriptOCR` is unchanged, so existing preferences and Launch Services registration are preserved.
- **Visible build version.** The main window title now reads `Multi-Script PDF OCR <version>` (e.g. `Multi-Script PDF OCR 0.4.2`), and the toolbar carries a small always-visible `v0.4.2` chip. Both read `CFBundleShortVersionString` from the live bundle at launch via `Bundle.main.infoDictionary` — never hardcoded — so the displayed version can never silently drift from the bundle.
- **Build-time version-drift guard.** `build.sh` now parses the newest `## vX.Y.Z` heading from `CHANGELOG.md` and refuses to build if it does not match the `VERSION=` line in the script itself. This is the actual prevention for the v0.4.0-vs-v0.4.1 confusion: a human remembering to bump two files was not enough, so now the build script enforces it.

## v0.4.1 — 2026-08-26

- **True searchable PDF output.** `Save with OCR` now embeds the OCR'd text into the saved PDF as an *invisible* text layer (PDF text rendering mode `Tr 3`) via a new `SearchablePDFBuilder`. After OCR, the saved PDF is searchable by Spotlight, Preview's `⌘F`, `pdftotext`, and any other PDF indexer — the text is in the page content stream but never stroked or filled, so the page renders identically to the source. Closes the v0.3.1 gap where OCR results only lived in the side panel.
- **Implementation choice — `CGPDFContext` + invisible mode, not PDFAnnotation.** v0.1 of this app tried embedding OCR text via `PDFAnnotation freeText`; PDFKit rendered those annotations with an opaque background regardless of clear-colour settings — visible black rectangles in user testing. Removed in v0.1.1. v0.4 writes the text straight into the page content stream with `Tr 3`, so the renderer can never produce a visible box.
- **Coordinate mapping.** Vision's `boundingBox` is a `CGRect` normalised in [0,1] with origin at the bottom-left of the *rendered image* (which is in display orientation after rotation correction). For an unrotated page the image's bottom-left is the page's bottom-left so the mapping is identity (× pageW, × pageH). For pages with rotation 90/180/270 the axes swap / flip. Naive mapping on a rotation-90 page put the text where `pdftotext` could only recover `SR` from "Rotated Ninety Page" — the rotation-aware remap recovers the full string. Verified against synthetic test PDFs at every rotation.
- **Tesseract now returns per-line boxes too.** The OCR service forwarded only concatenated text in v0.3.1; v0.4 forwards a new `pageBoxes` callback that `DocumentModel` captures into `ocrBoxes: [[RecognizedText]]`, index-aligned with `ocrPages`. The Tesseract engine now asks for `tsv` output (instead of plain text) and parses level-4 line-header rows directly, keying by composite `(block, par, line)` so lines from different blocks with the same `line_num` don't merge into one giant rect. The first parser used line_num alone and produced a single bounding box that covered half the page — fixed.
- **Fixed Tesseract TSV invocation that silently returned plain text.** The previous code passed `"tsv"` as a trailing positional arg, which Tesseract treats as a *configfile path* and ignores on lookup failure. Result: every OCR run was producing plain text output (no bounding boxes), so `SearchablePDFBuilder` had no box data to embed and `Save with OCR` was effectively a no-op. The format is now enabled via `-c tessedit_create_tsv=1`, the documented mechanism. Verified end-to-end: a synthetic scanned Marathi PDF round-trips through OCR + invisible overlay, and `pdftotext` recovers the original Devanagari characters byte-for-byte.
- **Devanagari + Hindi round-trip proven.** The previous session assumed Devanagari would round-trip because CoreText does font substitution for visible glyphs. In practice the Unicode is preserved in the PDF content stream regardless of the visible font, so `pdftotext` extracts the original Devanagari even when the Helvetica font used by `drawInvisibleText` can't display it. The invisible (Tr 3) text is in the content stream as Unicode, not glyphs — pdftotext and Spotlight both index the Unicode correctly. Verified with synthetic scanned Marathi, Hindi, and Marathi+English mixed pages.
- **Process cwd workaround for bundled Tesseract.** Tesseract on macOS occasionally fails to open absolute paths to `/tmp` when the parent process's cwd is on a different volume (silent exit 1 with empty stderr). The engine now sets `currentDirectoryURL` to the temp image's parent before launch.
- **Committed test target.** A new `Tests/OCRReaderTests/` Swift package target exercises the coordinate-mapping math (4 rotation cases + non-zero mediaBox origin), the Tesseract TSV parser (including the composite-key case where line_num restarts across blocks), the empty-`ocrBoxes` fallback path, and the end-to-end build → invisible-overlay → pdftotext round-trip for English and Devanagari. Wired into `Package.swift` and runnable via `swift test`.

## v0.3.1 — 2026-05-25

- **Fixed CPU pegging / overheating / occasional crash on large PDFs.** `PDFOCRService.renderPage` was annotated `@MainActor` in v0.3.0, which meant the bitmap render for every page ran on the UI thread. On high-DPI scans of long PDFs (≥ 50 pages) page.draw could occupy main for 2-5s per page, blocking input + redraw, heating the chassis, and very occasionally tripping the AppKit watchdog into killing the app. The renderer now runs on the `PDFOCRService` actor's executor (off main). PDFKit allows render access from any thread provided no concurrent mutation — the actor already serialises page access, so this is safe.
- **Added thermal breathing room between pages.** A 60ms `Task.sleep` now interleaves between page-OCR iterations. The cumulative cost is ≈ 3s on a 50-page run, but it caps thermal load and lets UI redraw / user input slot in without the loop pinning a CPU core continuously.
- **New `Save with OCR` toolbar button** (and `⌘S` menu entry — Save Reduced moved to `⇧⌘S`). After running OCR, this saves the PDF **uncompressed** (clean copy, no rasterisation, layout preserved) plus a paired `.txt` sidecar with the recognised text page-by-page. Closes the gap where the only persistence path forced compression. Use when you want a searchable record without the size-reduction cost. Disabled until OCR has been run.

## v0.3.0 — 2026-05-13

- **App icon added.** Custom AppIcon.icns (16/32/128/256/512 + @2x retina) generated from a 1024×1024 source and wired via `CFBundleIconFile`. The icon shows a document with an `अ` glyph and OCR magnifier — signalling the multi-script PDF OCR purpose.
- **Close PDF button + ⌘W shortcut.** Toolbar now has an `xmark.circle` button next to the filename. Also surfaced as `File → Close PDF` in the menu bar. Closing clears the document, OCR pages, sidebar, and any banner. Disabled while OCR or compression is in progress.
- **Banner UX overhauled.** Success messages auto-dismiss after 4s. Info and error messages are persistent until the user clicks the close button — fixes the case where a 3-second banner flashed past while the user was looking at Finder for the output file. Banner now carries an icon (✓ / i / ⚠) and outline colour per level (green / blue / orange).
- **Save Reduced shows progress.** The toolbar button now displays a spinner with "Compressing…" while the compressor runs, and is disabled to prevent double-clicks. Compression yields to the run-loop so the spinner renders before PDFKit starts crunching.
- **Friendlier "already optimised" path.** Instead of `Save failed: Already optimised…`, the banner now reads `PDF already well-compressed — no reduction possible. Source is X MB; a re-encoded copy would be Y MB. No file written.` It is shown as info (blue), not error.
- **OCR rendering honours page rotation.** `PDFOCRService.renderPage` previously allocated a bitmap with unrotated mediaBox dimensions — rotated scans (common from phone-captured pages) were rendered into a mis-shaped canvas and OCR'd sideways. Now uses display dimensions.
- **Fixed Apple Vision Thai-fallback bug.** Vision was running with `automaticallyDetectsLanguage = true`, which caused it to fit unsupported Indic scripts onto the closest visually-similar supported script — typically Thai — producing garbage like `สาย / ดิ / อะ` instead of returning nothing for Devanagari glyphs. Vision is now pinned to `en-US` only. Non-Latin glyphs are skipped cleanly. For Devanagari documents (including mixed Marathi + English), users should pick a Tesseract option from the language picker.
- **Renamed to *Multi-Script PDF OCR*** (from *Legal OCR Reader*). Bundle identifier changed to `net.wolfgangrush.MultiScriptOCR`. App is positioned as a generic offline multi-script PDF OCR tool — legal documents are one supported use case among many (government documents, scanned books, research papers, business contracts, historical archives).
- **Compressor rewritten — selective rasteriser.** The v0.2 compressor rasterised every page at 150 DPI / JPEG 0.7, which inflated digital-text PDFs and many low-DPI scans (output ended up larger than input). v0.3 detects whether each page has a real text layer:
  - Pages with text are copied through unchanged (preserves searchability and stays tiny).
  - Image-only / scan pages are rasterised at 110 DPI, JPEG 0.55, honouring page rotation so output displays upright.
  - If the resulting PDF would be ≥ the input size, the app refuses to write and reports "already optimised — no further reduction possible" instead of silently producing a larger copy.
- Banner now reports rasterised vs preserved page counts alongside the size reduction.
- Removed dead `Reduce-File-Size.qfilter` resource (unused since v0.1.1 replaced the Quartz-filter approach).
- Added **Help → Contact Support** menu item that opens a mailto link to `wolfgangrush@gmail.com`.
- Info.plist now carries `NSHumanReadableCopyright` with the support email.

## v0.2.0 — 2026-05-09

- **Bundled Tesseract 5.5 for offline Indian-language OCR.** All 12 major Indian-script traineddata files are now bundled into the app: Hindi, Marathi, Tamil, Telugu, Kannada, Malayalam, Gujarati, Punjabi, Bengali, Oriya, Urdu, Sanskrit. Plus mixed-script combinations (`hin+eng`, `mar+eng`) for documents that switch between Devanagari and Latin script.
- The Tesseract binary, its 15 dependent dylibs (libleptonica, libarchive, libpng, libjpeg, libtiff, libwebp, libopenjp2, etc.), and the traineddata are all packaged inside the `.app`. Path resolution uses `@executable_path/../Frameworks/` so the app is fully self-contained — no Homebrew install required by the user.
- Added a language picker in the toolbar. English continues to use Apple Vision (fast, on-device, native). Selecting any Indian language routes to the bundled Tesseract subprocess.
- Build script now runs `dylibbundler` to relocate transitive dylib deps + ad-hoc signs nested binaries (dylibs, the bundled Tesseract, then the app) before signing the app. Strips extended attributes that codesign rejects.
- App size grew from ~500 KB to ~58 MB (DMG ~30 MB) — almost entirely the Tesseract runtime + traineddata. Swift code remains under 1 MB.
- App sandbox dropped — incompatible with subprocess execution. Network entitlement remains absent. The app is offline-only and now self-contained.

## v0.1.2 — 2026-05-09

- Renamed app to **Legal OCR Reader** (bundle name + DMG volume name).
- **Removed Gemini API integration entirely.** App is now strictly offline. No network entitlement, no API key, no Preferences window, no Keychain storage. Architectural simplification — the app's value proposition is local-only PDF processing for legal-practice workflows where confidentiality and DPDP-compliance considerations make any cloud route inappropriate by default.
- Removed `GeminiOCREngine.swift`, `PreferencesView.swift`, `KeychainStore.swift`, and the network entitlement.
- Removed warning sheets; with no Gemini path, no warning is necessary.
- README rewritten as short user-facing guide.

## v0.1.1 — 2026-05-09

- Removed the v0.1.0 attempt to embed OCR text directly into the PDF as invisible PDFAnnotation overlays. The annotations rendered with opaque backgrounds in PDFKit regardless of clear-colour settings, producing visible black rectangles. OCR results are now displayed in a side panel on the right of the window with per-page sections, individual copy buttons, and a "Copy All" action. The PDF itself is left untouched.
- Replaced the v0.1.0 reduce-size implementation. The previous implementation depended on the `"QuartzFilter"` `CGContext` options key, which is not a public API. The replacement rasterises each page at 150 DPI and JPEG-recompresses at quality 0.7. Reduction is typically 60–85% on scanned bundles and 30–50% on PDFs that were already digital.
- Save operation now uses `NSSavePanel` so the user explicitly authorises the output URL.
- Banner now reports the actual size reduction achieved.

## v0.1.0 — 2026-05-09

- Initial public release.
- PDF viewer (PDFKit).
- OCR via Apple Vision and Gemini 2.5 Flash (Gemini removed in v0.1.2).
- Save reduced PDF.
- Universal binary, sandboxed, ad-hoc code-signed, DMG distribution.
