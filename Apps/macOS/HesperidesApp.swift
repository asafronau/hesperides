import AppKit
import SwiftUI
import VaultCore

@main
struct HesperidesApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #if DEBUG
    @State private var model = UIDemo.isEnabled ? UIDemo.makeModel() : AppModel()
    #else
    @State private var model = AppModel()
    #endif

    var body: some Scene {
        Window("Hesperides", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 520)
                .onAppear { appDelegate.attach(model) }
                #if DEBUG
                .task { if UIDemo.isEnabled { await UIDemo.run(model) } }
                #endif
        }
        .defaultSize(width: 1000, height: 640)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            ForEach(Templates.all) { template in
                Button("New \(template.name)") { model.newRecord(template: template) }
                    .keyboardShortcut(template.id == Templates.login.id ? KeyboardShortcut("n") : nil)
                    .disabled(model.phase != .unlocked || model.isReadOnly)
            }
        }
        CommandMenu("Vault") {
            Button("Sync…") { model.presentation.syncSheet = .sync }
                .disabled(model.phase != .unlocked)
            Button("Password Generator…") { model.presentation.showGenerator = true }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(model.phase != .unlocked)
            Divider()
            Button("Lock") { model.lock() }
                .keyboardShortcut("l")
                .disabled(model.phase != .unlocked)
        }
    }
}

/// macOS lifecycle hooks: activity tracking for auto-lock, lock on sleep / screen lock,
/// quit when the window closes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private weak var model: AppModel?
    private var eventMonitor: Any?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model

        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            self?.model?.noteActivity()
            return event
        }

        let lockNow: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.lock() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main, using: lockNow)))
        }
        // Re-check auto-lock as soon as the app comes back to the front.
        let app = NotificationCenter.default
        observers.append((app, app.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model?.checkInactivity() }
        }))
        let distributed = DistributedNotificationCenter.default()
        observers.append((distributed, distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: lockNow)))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model?.lock()
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        for (center, token) in observers { center.removeObserver(token) }
    }
}
