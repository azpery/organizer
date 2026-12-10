import SwiftUI
import AppKit

@main
struct OrganizerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store.shared

    var body: some Scene {
        WindowGroup("Organizer", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 640, minHeight: 480)
        }
        .windowToolbarStyle(.unified(showsTitle: true))

        WindowGroup("Tâche", id: "task", for: String.self) { $taskId in
            if let taskId {
                TaskDetailView(taskId: taskId)
                    .environmentObject(store)
                    .frame(minWidth: 640, minHeight: 480)
            }
        }
        .defaultSize(width: 1180, height: 820)

        WindowGroup("Ressource", id: "resource", for: String.self) { $artifactId in
            if let artifactId {
                ResourceViewerView(artifactId: artifactId)
                    .environmentObject(store)
                    .frame(minWidth: 480, minHeight: 360)
            }
        }
        .defaultSize(width: 1180, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nouvel onglet") { WindowTabs.open(as: .tab) }
                    .keyboardShortcut("t")
                Button("Nouvelle fenêtre") { WindowTabs.open(as: .window) }
                    .keyboardShortcut("n")
            }
            CommandGroup(before: .windowArrangement) {
                Button("Ouvrir à côté") { WindowTabs.open(as: .side) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button("Placer côte à côte") { WindowTabs.sideBySide() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .control])
                Button("Détacher l’onglet dans une fenêtre") { WindowTabs.detach() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Divider()
            }
            CommandMenu("Chrono") {
                Button(store.runningEntry == nil ? "Démarrer le chrono" : "Arrêter le chrono") {
                    if store.runningEntry != nil { store.stopTimer() }
                    else { store.startTimer(description: "", projectId: nil, taskId: nil) }
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            Store.shared.startAPI()
            StatusItemController.shared = StatusItemController(store: Store.shared)
            Demo.start()
            MeetingCenter.shared.recoverInterrupted()
            guard !Demo.active else { return }
            Store.shared.startGitLabPolling()
            Store.shared.startCalendarPolling()
            Store.shared.startMailPolling()
            Store.shared.startJiraPolling()
        }
    }

    /// "+" button of the native tab bar.
    @objc func newWindowForTab(_ sender: Any?) {
        Task { @MainActor in WindowTabs.open(as: .tab) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MailSource.terminateRunning()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Task { @MainActor in WindowOpener.showMain() } }
        return true
    }
}
