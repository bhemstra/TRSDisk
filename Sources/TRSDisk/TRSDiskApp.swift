import AppKit
import SwiftUI

@main
struct TRSDiskApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The first scene opens at launch: a welcome window instead of a
        // new, untitled disk
        Window("Welcome to TRSDisk", id: WelcomeView.id) {
            WelcomeView()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        DocumentGroup(newDocument: { DiskDocument() }) { file in
            ContentView(document: file.document)
                .frame(minWidth: 760, minHeight: 460)
        }
        .commands {
            // The help page on trs80.nl (its source is Scripts/Help.md)
            CommandGroup(replacing: .help) {
                Button("TRSDisk Help") {
                    NSWorkspace.shared.open(URL(string: "https://trs80.nl/software/TRSDisk/help/")!)
                }
                .keyboardShortcut("?", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Opens the welcome window; set by the SwiftUI side
    static var showWelcome: (() -> Void)?

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon with no windows open brings the welcome back
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { Self.showWelcome?() }
        return false
    }
}

/// Shown at launch: create a disk, open one, or pick a recent one.
struct WelcomeView: View {
    static let id = "welcome"

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var recent: [URL] = []

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)
                Text(appName).font(.largeTitle.bold())
                Text(appName == "TRSDisk" ? "LS-DOS and LDOS floppies (DMK, JV3) and hard disks (HDV)"
                     : "LS-DOS, LDOS and MyDOS/80 floppies (DMK, JV3) and hard disks (HDV)")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                VStack(spacing: 8) {
                    Button { NSDocumentController.shared.newDocument(nil) } label: {
                        Label("New Disk…", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    Button { NSDocumentController.shared.openDocument(nil) } label: {
                        Label("Open Disk…", systemImage: "folder").frame(maxWidth: .infinity)
                    }
                }
                .controlSize(.large)
                .frame(width: 200)
                .padding(.top, 8)
            }
            .padding(32)
            .frame(width: 320)

            if !recent.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.headline).padding(.horizontal, 8)
                    List(recent, id: \.self) { url in
                        Button { open(url) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(url.lastPathComponent)
                                Text(url.deletingLastPathComponent().path(percentEncoded: false)
                                        .replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.sidebar)
                }
                .padding(.vertical, 16)
                .frame(width: 300)
            }
        }
        .frame(height: 340)
        .onAppear {
            recent = NSDocumentController.shared.recentDocumentURLs
            AppDelegate.showWelcome = { [openWindow] in openWindow(id: WelcomeView.id) }
        }
        // a disk window opened (from here, the File menu or the Finder)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let w = note.object as? NSWindow, w.windowController?.document != nil {
                dismissWindow(id: WelcomeView.id)
            }
        }
    }

    func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }
}

/// The app's name from its bundle: TRSDisk, or TRSDisk80 for the MyDOS/80 test version
let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "TRSDisk"
