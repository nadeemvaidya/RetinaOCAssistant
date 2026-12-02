import AppKit
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// The main window's title, as given to its `Window` scene.
    static let mainWindowTitle = "RetinaOC Assistant"

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Closing the main window quits the app. The other windows (Settings, Chart Filer, Payments)
        // close without quitting.
        _ = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as AnyObject?
            Task { @MainActor in
                guard let window = closing as? NSWindow, window.title == AppDelegate.mainWindowTitle else { return }
                NSApp.terminate(nil)
            }
        }
        guard Notifier.available else { return }
        UNUserNotificationCenter.current().delegate = self
        Notifier.askPermission()
    }

    /// Only the main window ends the app (above): closing a last smaller window does not.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Show the notification even when this app is the one in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// Clicking the notification brings the app forward.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        completionHandler()
    }
}

/// The menu bar item: a quick way to the app's windows while it is running.
struct MenuContent: View {
    @EnvironmentObject var session: Session
    @EnvironmentObject var filer: FilerModel
    @Environment(\.openWindow) private var openWindow

    private func show(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        Text(session.signedIn ? "Chart Filer: \(filer.status)" : "Not signed in to DrChrono")
        Divider()
        Button("Open RetinaOC Assistant") { show("main") }
        Button(filer.waiting > 0 ? "Open Chart Filer (\(filer.waiting) waiting)" : "Open Chart Filer") { show("filer") }
        Button("Settings…") { show("settings") }
        Divider()
        Button("Quit RetinaOC Assistant") { NSApp.terminate(nil) }
    }
}

@main
struct FrontDeskAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var session: Session
    @StateObject private var copay: CopayStore
    @StateObject private var letters: LettersModel
    @StateObject private var filer: FilerModel
    @StateObject private var docs: DocumentsModel
    @StateObject private var payments: PaymentsModel

    @MainActor
    init() {
        // Needed so the window comes to the front when run from Xcode or `swift run`.
        NSApplication.shared.setActivationPolicy(.regular)
        // Before anything is loaded: bring over what the three separate apps kept on this Mac.
        Migration.runOnce()
        let session = Session()
        _session = StateObject(wrappedValue: session)
        _copay = StateObject(wrappedValue: CopayStore(session: session))
        let letters = LettersModel(session: session)
        _letters = StateObject(wrappedValue: letters)
        _docs = StateObject(wrappedValue: DocumentsModel(session: session, letters: letters))
        _filer = StateObject(wrappedValue: FilerModel(session: session))
        _payments = StateObject(wrappedValue: PaymentsModel(session: session))
    }

    var body: some Scene {
        // The main view: the day's schedule with the estimates. Opening a visit shows its codes and the
        // buttons for its documents.
        Window(AppDelegate.mainWindowTitle, id: "main") {
            ContentView()
                .environmentObject(session)
                .environmentObject(copay)
                .environmentObject(letters)
                .environmentObject(docs)
                .environmentObject(filer)
                .environmentObject(payments)
                .frame(minWidth: 1080, minHeight: 560)
                .onAppear { NSApplication.shared.activate(ignoringOtherApps: true) }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { session.open("settings") }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }

        // Opens by itself when a PDF lands in the watched folder.
        Window("Chart Filer", id: "filer") {
            FilerWindow()
                .environmentObject(session)
                .environmentObject(filer)
        }

        // Square payments waiting for a person, and what has been posted.
        Window("Square Payments", id: "payments") {
            PaymentsWindow()
                .environmentObject(session)
                .environmentObject(payments)
        }

        Window("Settings", id: "settings") {
            SettingsView()
                .environmentObject(session)
                .environmentObject(copay)
                .environmentObject(letters)
                .environmentObject(docs)
                .environmentObject(filer)
                .environmentObject(payments)
        }

        MenuBarExtra("RetinaOC Assistant", systemImage: "doc.text.magnifyingglass") {
            MenuContent()
                .environmentObject(session)
                .environmentObject(filer)
        }
    }
}
