import SwiftUI
import AppKit

@main
struct MultiScriptOCRApp: App {
    @StateObject private var doc = DocumentModel()

    /// The version string baked into the bundle by build.sh (Info.plist key
    /// `CFBundleShortVersionString`). Read once at app launch; the user can
    /// see it in the window title and the toolbar version chip. Never
    /// hardcoded — if `build.sh` and the bundle get out of sync, build.sh's
    /// version-drift guard (added in v0.4.2) refuses to build the wrong bundle.
    static let appVersion: String = {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }()

    static let windowTitle: String = "Multi-Script PDF OCR \(appVersion)"

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(doc)
                .frame(minWidth: 700, minHeight: 600)
                // On macOS, .navigationTitle on the root view of a WindowGroup
                // propagates to the window's title bar. This is what makes the
                // version visible without clicking into a menu.
                .navigationTitle(Self.windowTitle)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open PDF…") { doc.openWithPanel() }
                    .keyboardShortcut("o")
                    .disabled(doc.isBusy)
                Button("Close PDF") { doc.closeDocument() }
                    .keyboardShortcut("w")
                    .disabled(doc.document == nil || doc.isBusy)
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save with OCR…") { doc.saveWithOCR() }
                    .keyboardShortcut("s")
                    .disabled(doc.document == nil || doc.isBusy || doc.ocrPages.isEmpty)
                Button("Save Reduced…") { doc.saveReduced() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(doc.document == nil || doc.isBusy)
            }
            CommandGroup(replacing: .help) {
                Button("Contact Support…") {
                    if let url = URL(string: "mailto:wolfgangrush@gmail.com?subject=Multi-Script%20PDF%20OCR%20Support") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}
