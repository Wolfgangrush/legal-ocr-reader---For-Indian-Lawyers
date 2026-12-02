# Multi-Script PDF OCR

A minimalist, **fully offline** macOS app for opening PDFs, running OCR across 12 Indian scripts (plus mixed-script combinations) and English, and saving searchable or reduced-size copies. Four main actions: **Open · OCR · Save with OCR · Save Reduced**. That is the whole feature set.

---

## Fully offline. No network. No cloud. No account. No API key.

This app makes **zero network calls**. It contains no networking code, no API integration, no cloud service, no analytics, no telemetry, no version-check ping. It can run indefinitely on a Mac with the Wi-Fi turned off.

OCR runs entirely on your Mac:
- **English** — Apple's on-device Vision framework (pinned to `en-US`). Fast.
- **All major Indian languages** — bundled Tesseract 5.5 binary + traineddata, executed locally as a subprocess. The Tesseract binary, its dependent libraries (libleptonica, libarchive, libpng, libjpeg, libtiff, libwebp, libopenjp2, etc.), and the language data files are all packaged inside the app. Nothing is downloaded at runtime. Nothing leaves your Mac.

---

## What it does

- Opens any PDF in a clean PDFKit viewer.
- **OCR** button extracts text from each page using the engine appropriate for the selected language. Result appears in a side panel — selectable, copyable per-page or in bulk.
- **Save with OCR (`cmd+S`)** embeds the recognised text into the saved PDF as an invisible text layer (`Tr 3`) so Spotlight, Preview's `cmd+F`, and `pdftotext` can search inside the saved file, alongside a paired `.txt` sidecar.
- **Save Reduced (`cmd+shift+S`)** saves a reduced-size copy of the PDF using a selective compressor: pages with a real text layer are copied through unchanged (preserves searchability and stays small), and scan / image-only pages are rasterised at 110 DPI / JPEG 0.55. If the source is already optimised, the app refuses to write an inflated "reduced" copy — it reports back instead of silently producing a larger file.

That is the whole feature set.

## Languages supported (all bundled, all offline)

**Apple Vision (fastest, on-device):**
English (`en-US` only).

**Tesseract (bundled, on-device):**
हिन्दी (Hindi), मराठी (Marathi), தமிழ் (Tamil), తెలుగు (Telugu), ಕನ್ನಡ (Kannada), മലയാളം (Malayalam), ગુજરાતી (Gujarati), ਪੰਜਾਬੀ (Punjabi), বাংলা (Bengali), ଓଡ଼ିଆ (Oriya), اردو (Urdu), संस्कृतम् (Sanskrit). Plus mixed-script combinations (`hin+eng`, `mar+eng`) for documents that switch between Devanagari and Latin script line-by-line.

Pick the language from the toolbar drop-down and click **OCR**.

---

## What it does NOT do (and will not)

- Annotations / highlighting / form-filling / signing / page reordering / merging
- Cloud sync, accounts, telemetry, analytics, or any network call of any kind
- Auto-update
- Cloud OCR — no Google, no AWS, no third-party API

If you want any of the above, use a different PDF tool. This app stays small and offline.

---

## Install

1. Download `MultiScriptPDF-OCR-vX.Y.Z-arm64.dmg` (Apple Silicon) or `MultiScriptPDF-OCR-vX.Y.Z-x86_64.dmg` (Intel) from the releases page.
2. Open the DMG; drag *Multi-Script PDF OCR* to your `Applications` folder.
3. **First launch:** if the build is ad-hoc code-signed (not yet notarised by Apple), macOS 15 (Sequoia) and later require opening the app once, dismissing the prompt, and choosing **System Settings → Privacy & Security → Open Anyway** (on macOS 13–14, right-click the app and choose **Open**). Subsequent launches work normally with a double-click.

Requires macOS 13 (Ventura) or newer. Separate Apple Silicon (`arm64`) and Intel (`x86_64`) builds are distributed so the Swift binary, bundled Tesseract, and dependency libraries match your Mac's architecture.

App size: ~58 MB on disk (DMG ~30 MB compressed). The Tesseract binary, its 15 dependency libraries, and 14 traineddata files account for nearly all of this. The Swift code itself is under 1 MB.

## Use

1. **Open** — `cmd+O` or click `Open`.
2. **Select language** in the toolbar drop-down. English (Vision) is the default and is the fastest. Indian languages use Tesseract — slower (~2–5 seconds per page on a clean 300-DPI scan) but fully on-device.
3. **OCR** — click `OCR`. Recognised text appears in a side panel on the right. Toggle with `Show Text` / `Hide Text`.
4. **Copy** — each page in the panel has a copy button. The `Copy All` button copies the entire document's text with page-number headers.
5. **Save with OCR** — `cmd+S` (or click `Save with OCR`) opens a save panel. Choose a destination to write a searchable PDF with an invisible OCR text layer plus a paired `.txt` sidecar.
6. **Save reduced** — `cmd+shift+S` (or click `Save Reduced`) opens a save panel. Choose a destination; a banner reports the achieved reduction (e.g. *"15.2 MB → 3.6 MB · 24% of original · 8 rasterised · 2 preserved"*). If the source is already well-optimised, the app refuses to write a larger output and reports back instead.

---

## Privacy

- The app collects nothing.
- Nothing leaves your Mac. The app contains no networking code and makes no network calls of any kind.
- Note: the app runs **unsandboxed** with `com.apple.security.cs.disable-library-validation` so it can execute the bundled Tesseract subprocess and its bundled dylibs; offline behaviour comes from having no networking code rather than an OS-enforced sandbox restriction.
- There is no API key, no account, no third-party service.
- The bundled Tesseract subprocess runs locally on local files and does not make network calls.

That is the entire privacy story.

---

## Build from source

```
git clone https://github.com/Wolfgangrush/multi-script-pdf-ocr.git
cd multi-script-pdf-ocr
brew install tesseract tesseract-lang dylibbundler   # required for build
bash build.sh
```

Produces `~/Downloads/Dmgs/MultiScriptPDF-OCR-vX.Y.Z-<arch>.dmg` matching the build host's architecture (`arm64` or `x86_64`).

The build script:
1. Builds the Swift package for the host architecture (`arm64` or `x86_64`) in release configuration.
2. Assembles the `.app` bundle and writes Info.plist.
3. Copies the system-installed Tesseract binary into the bundle, runs `dylibbundler` to copy and re-link all transitive dylib dependencies relative to the bundle, copies the traineddata files for the bundled languages, and copies third-party license/NOTICE files into `Contents/Resources/Licenses/`.
4. Strips extended attributes and ad-hoc code-signs the binaries (nested first, then the app).
5. Builds the DMG via `create-dmg` (if installed) or `hdiutil` (default fallback).

Requires Xcode command-line tools (`xcode-select --install`).

## Tech stack

Swift 5.9 · SwiftUI · PDFKit · Vision · ImageIO · Quartz · Swift Package Manager · Tesseract 5.5 (bundled) · dylibbundler (build-time) · ad-hoc codesign · `hdiutil` DMG. No external Swift dependencies.

---

## Roadmap

- **v0.5** — watch-folder mode: drop a PDF into a designated folder, the app OCRs it automatically with the language you chose previously.
- **v0.6** — automatic script detection: if you select "Auto" the app probes each page's Unicode range and routes Hindi/Marathi pages to Tesseract, English pages to Vision, in the same OCR run.

---

## Contributing

Issues and pull requests welcome. PRs that introduce a network call, telemetry, or any cloud dependency will be closed without merge — the offline-only character of this app is non-negotiable.

## Support

Contact: [wolfgangrush@gmail.com](mailto:wolfgangrush@gmail.com). Available inside the app via **Help → Contact Support**.

## License

MIT. See `LICENSE`.

The bundled Tesseract OCR engine is © 2006 Google Inc. and others, distributed under the Apache License 2.0. Leptonica is © 2001 Leptonica and contributors, distributed under a BSD-2-Clause license. The bundled traineddata files are © 2017 Google Inc. (tessdata) under the Apache License 2.0. Copies of these licenses (and those of the bundled dependency libraries) live in `Contents/Resources/Licenses/` of the installed app and in the Tesseract project documentation.

---

## Disclaimer

This software is provided as a utility. It is not a substitute for any form of professional judgment. The author and contributors disclaim all liability for any consequence arising from the use of this software.
