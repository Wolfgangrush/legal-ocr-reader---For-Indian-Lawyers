# Privacy Policy — Multi-Script PDF OCR

_Last updated: 13 May 2026_

## Summary
**This app collects no data.** It runs entirely offline. Nothing leaves your Mac.

## Data Collection
None. No analytics, no telemetry, no crash reporting, no user identifiers, no behavioural tracking. The app makes zero network requests in normal operation.

## Data Storage
PDF files you open are processed entirely on your Mac. File contents are never uploaded, shared, or transmitted. OCR uses Apple Vision and bundled Tesseract — both run locally.

## Network Use
The app contains no networking code (no `URLSession`, sockets, analytics, telemetry, or external API calls). Note that the app runs unsandboxed, so offline behaviour comes from having no network code rather than an OS-enforced sandbox network restriction.

## Third-Party Services
None.

## Children's Privacy
The app collects no data from anyone, including children under 13.

## Permissions Used
The app runs **unsandboxed** (macOS App Sandbox was removed in v0.2.0 because executing the bundled Tesseract subprocess is incompatible with the App Sandbox):
- `com.apple.security.cs.disable-library-validation` — required under Hardened Runtime so the bundled Tesseract subprocess can load its bundled dylibs from `Contents/Frameworks/`

Files are only opened or saved at paths you explicitly choose via standard macOS file panels.

## Contact
Open an issue at https://github.com/Wolfgangrush/multi-script-pdf-ocr/issues

## Changes to This Policy
Changes to this policy will be reflected in this file's commit history at the repository above.
