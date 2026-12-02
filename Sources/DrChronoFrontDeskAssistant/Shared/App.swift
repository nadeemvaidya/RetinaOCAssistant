import AppKit
import SwiftUI
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// The main window's title, as given to its `Window` scene.
    static let mainWindowTitle = "RetinaOC Assistant"
    /// Opens the main window, or brings it forward. Set by the app when it starts.
    static var showMain: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Notifier.available else { return }
        UNUserNotificationCenter.current().delegate = self
        Notifier.askPermission()
    }

    /// Closing the windows does not stop the folder watching; the app keeps running, in the Dock and the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the app in the Dock opens the main window again when it has been closed.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let mainIsOpen = sender.windows.contains { $0.title == AppDelegate.mainWindowTitle && ($0.isVisible || $0.isMiniaturized) }
        if !mainIsOpen { AppDelegate.showMain?() }
        return true
    }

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

/// The menu bar item: the app keeps running here when its windows are closed, and this reopens them.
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
        AppDelegate.showMain = { session.open("main") }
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
            // In the app's own menu, under About.
            CommandGroup(replacing: .appSettings) {
                Button("Show Schedule Window") { session.open("main") }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Settings…") { session.open("settings") }
                    .keyboardShortcut(",", modifiers: .command)
            }
            // And at the top of the Window menu.
            CommandGroup(before: .windowList) {
                Button("Schedule (Main Window)") { session.open("main") }
                Button("Chart Filer") { session.open("filer") }
                Button("Square Payments") { session.open("payments") }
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
