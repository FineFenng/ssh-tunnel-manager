import SwiftUI
import Darwin
import UserNotifications

@main
struct SSHTunnelManagerApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @State private var menuIcon = MenuPlaneAnimation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some Scene {
        // Menu Bar
        MenuBarExtra {
            MenuBarView()
                .environment(appDelegate.tunnelManager)
        } label: {
            Image(nsImage: menuIcon.image)
                .renderingMode(.template)
                .accessibilityLabel("SSH Tunnel Manager")
        }
        .menuBarExtraStyle(.window)
        .onChange(of: MenuPlaneAnimation.State(
            pending: appDelegate.tunnelManager.pendingConnectionIDs,
            failed: appDelegate.tunnelManager.failedConnectionIDs,
            reduceMotion: reduceMotion
        ), initial: true) { previous, current in
            menuIcon.update(from: previous, to: current)
        }

        // Main Settings Window
        Window("SSH Tunnel Manager", id: "main") {
            ContentView()
                .environment(appDelegate.tunnelManager)
                .frame(minWidth: 600, minHeight: 400)
                .onAppear {
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate()
                }
                .onDisappear {
                    NSApp.setActivationPolicy(.accessory)
                }
        }
        .windowStyle(.automatic)
        .windowResizability(.contentSize)
        .defaultSize(width: 1080, height: 730)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tunnel") {
                    openWindow(id: "main")
                    appDelegate.tunnelManager.newTunnelRequested = true
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let tunnelManager = TunnelManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // LSUIElement starts us in the menu bar until the management window opens.
        // Disable Sudden Termination - ensures cleanup handlers run
        ProcessInfo.processInfo.disableSuddenTermination()

        // Deliver connect/disconnect notifications as banners even while the app
        // is the active app (otherwise the system suppresses foreground alerts).
        UNUserNotificationCenter.current().delegate = self

        // Register for additional termination signals
        setupSignalHandlers()

        // Register for workspace notifications (logout, shutdown, restart)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )
    }

    @objc private func workspaceWillPowerOff(_ notification: Notification) {
        tunnelManager.disconnectAll()
    }

    private func setupSignalHandlers() {
        // Handle common termination signals
        let signals: [Int32] = [SIGTERM, SIGINT, SIGHUP]

        for sig in signals {
            signal(sig) { _ in
                // Signal handlers must be synchronous and non-blocking
                // Use the sync version that reads PIDs from file
                if let delegate = NSApplication.shared.delegate as? AppDelegate {
                    delegate.tunnelManager.disconnectAllSync()
                }
                exit(0)
            }
        }
    }

    // Show notifications as banners even when this app is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    func applicationWillTerminate(_ notification: Notification) {
        tunnelManager.disconnectAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Cleanup before termination is confirmed
        tunnelManager.disconnectAll()
        return .terminateNow
    }
}
