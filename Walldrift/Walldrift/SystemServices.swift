import AppKit
import os
import ServiceManagement
import UserNotifications
import WalldriftCore

// The parts of macOS the app talks to, behind protocols so they can be replaced.

struct SystemEvent {
    let reason: String
    /// The Mac may have moved since the last time.
    var refreshesLocation = false
}

protocol SystemEventSource: AnyObject {
    func observe(_ handler: @escaping @MainActor (SystemEvent) -> Void)
}

/// Sleep, clock, calendar and time zone changes.
final class WorkspaceEvents: SystemEventSource {
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    func observe(_ handler: @escaping @MainActor (SystemEvent) -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        add(NSWorkspace.didWakeNotification, on: workspace, SystemEvent(reason: "wake", refreshesLocation: true), handler)
        add(NSWorkspace.screensDidWakeNotification, on: workspace, SystemEvent(reason: "screens woke"), handler)
        add(.NSCalendarDayChanged, on: .default, SystemEvent(reason: "new day", refreshesLocation: true), handler)
        add(.NSSystemTimeZoneDidChange, on: .default, SystemEvent(reason: "time zone changed", refreshesLocation: true), handler)
        add(.NSSystemClockDidChange, on: .default, SystemEvent(reason: "clock changed"), handler)
    }

    private func add(_ name: Notification.Name, on center: NotificationCenter, _ event: SystemEvent,
                     _ handler: @escaping @MainActor (SystemEvent) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler(event) }
        }
        tokens.append((center, token))
    }

    isolated deinit { for (center, token) in tokens { center.removeObserver(token) } }
}

enum LoginItemStatus {
    case on, off
    /// Turned on here, but macOS is waiting for approval in System Settings.
    case needsApproval
}

protocol LoginItemManaging {
    var status: LoginItemStatus { get }
    func setEnabled(_ enabled: Bool) throws
    func openSettings()
}

struct LoginItem: LoginItemManaging {
    var status: LoginItemStatus {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

protocol Notifying {
    func isBlocked() async -> Bool
    func requestPermission() async
    func send(title: String, body: String) async
}

struct Notifier: Notifying {
    func isBlocked() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
    }

    func send(title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "switch", content: content, trigger: nil))
        } catch {
            Log.app.error("Notification not sent: \(error.localizedDescription, privacy: .public)")
        }
    }
}
