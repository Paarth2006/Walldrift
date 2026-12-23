import AppKit
import Observation
import os
import SwiftUI
import WalldriftCore

/// Connects the switching engine to the interface and to macOS. All switching decisions are the engine's.
@Observable
final class AppModel {
    struct TestResult: Identifiable {
        let phase: Phase
        let wallpaper: Wallpaper
        let problem: String?
        var id: Phase { phase }
    }

    private(set) var notifies: Bool
    /// True when notifications are on here but turned off for Walldrift in System Settings.
    private(set) var notificationsBlocked = false
    private(set) var loginItem = LoginItemStatus.off
    /// True when following the current location, but macOS no longer allows it.
    private(set) var locationBlocked = false
    private(set) var isLocating = false
    private(set) var testResults: [TestResult] = []
    /// Problems outside switching, such as a city that wasn't found.
    private(set) var errorMessage: String?

    private let engine: SwitchEngine
    private let defaults: UserDefaults
    @ObservationIgnored private let events: any SystemEventSource
    @ObservationIgnored private let login: any LoginItemManaging
    @ObservationIgnored private let notifier: any Notifying
    @ObservationIgnored private let location: any LocationProviding
    @ObservationIgnored private var isRefreshingLocation = false

    init(store: WallpaperStore, defaults: UserDefaults, events: any SystemEventSource = WorkspaceEvents(),
         login: any LoginItemManaging = LoginItem(), notifier: any Notifying = Notifier(),
         location: any LocationProviding = LocationService()) {
        engine = SwitchEngine(store: store, memory: defaults)
        self.defaults = defaults
        self.events = events
        self.login = login
        self.notifier = notifier
        self.location = location
        notifies = defaults.bool(forKey: "notifies")
    }

    static func live() -> AppModel {
        let paths = WallpaperPaths(
            wallpaperRoot: .applicationSupportDirectory.appending(path: "com.apple.wallpaper"),
            backupFolder: .applicationSupportDirectory.appending(path: "Walldrift"))
        return AppModel(store: WallpaperStore(paths: paths, restarter: WallpaperAgentRestarter(), sentinel: DefaultsBackupSentinel()),
                        defaults: .standard)
    }

    // MARK: From the engine

    var schedule: ScheduleSettings {
        get { engine.schedule }
        set { engine.schedule = newValue }
    }
    var selection: [Phase: String] {
        get { engine.selection }
        set { engine.selection = newValue }
    }
    var isAutomatic: Bool {
        get { engine.isAutomatic }
        set { engine.isAutomatic = newValue }
    }
    var state: SwitchState { engine.state }
    var status: StoreStatus { engine.status }
    var now: Date { engine.now }
    var isSwitching: Bool { engine.state.isActive }

    var plan: Schedule { engine.plan }
    var currentPhase: Phase { plan.current(at: now)?.phase ?? .day }
    var next: PhaseChange? { plan.next(after: now) }

    /// The phase whose wallpaper is showing. Sets can reuse a wallpaper, so the current phase wins.
    var activePhase: Phase? {
        guard let active = status.active else { return nil }
        if wallpaper(for: currentPhase) == active { return currentPhase }
        return Phase.allCases.first { wallpaper(for: $0) == active }
    }

    func wallpaper(for phase: Phase) -> Wallpaper { engine.wallpaper(for: phase) }

    /// Nil when the choices are a custom mix.
    var family: WallpaperFamily? {
        get { WallpaperFamily.allCases.first { $0.preset == selection } }
        set { if let newValue { selection = newValue.preset } }
    }

    /// True when retrying has stopped and only the person can start it again.
    var needsAttention: Bool {
        if case .degraded(_, retry: nil) = state { true } else { false }
    }

    var switchProblem: String? {
        guard case .degraded(let error, let retry) = state else { return nil }
        guard error.countsAsFailedSwitch, isAutomatic else { return error.localizedDescription }
        guard let retry else { return error.localizedDescription + " Automatic switching is on hold until you try again." }
        return error.localizedDescription + " Next try at \(retry.formatted(date: .omitted, time: .shortened))."
    }

    // MARK: Lifecycle

    func start() {
        engine.onSwitch = { [weak self] in self?.notify(title: "Wallpaper changed", body: "Now showing \($0.name).") }
        engine.onFailure = { [weak self] in self?.notify(title: "Wallpaper not changed", body: $0.localizedDescription) }
        events.observe { [weak self] event in
            guard let self else { return }
            engine.signal(event.reason)
            if event.refreshesLocation { Task { await self.refreshLocationQuietly() } }
        }
        engine.start()
        Task { await refreshPermissions() }
    }

    func refresh() async {
        await engine.refresh()
        await refreshPermissions()
    }

    private func refreshPermissions() async {
        loginItem = login.status
        locationBlocked = schedule.mode == .solar && schedule.place?.isCurrentLocation == true && location.isDenied
        let isBlocked = await notifier.isBlocked()
        notificationsBlocked = notifies && isBlocked
    }

    // MARK: Actions

    /// Switches now. Stays until the next scheduled transition.
    func switchManually(to phase: Phase) { engine.switchManually(to: phase) }
    func tryAgain() { engine.tryAgain() }
    func restoreBackup() { engine.restoreBackup() }
    func replaceBackup() { engine.replaceBackup() }

    /// Checks all four switches in memory. Writes nothing and restarts nothing.
    func runDryTest() async {
        var results: [TestResult] = []
        for phase in Phase.allCases {
            let problem = await engine.dryRun(phase)
            results.append(TestResult(phase: phase, wallpaper: wallpaper(for: phase), problem: problem?.localizedDescription))
        }
        testResults = results
        await refresh()
    }

    func useCurrentLocation() {
        Task {
            isLocating = true
            defer { isLocating = false }
            do {
                schedule.place = try await location.currentPlace()
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
            await refreshPermissions()
        }
    }

    func places(matching text: String) async -> [Place] {
        isLocating = true
        defer { isLocating = false }
        do {
            let places = try await location.places(matching: text)
            errorMessage = nil
            return places
        } catch {
            errorMessage = error.localizedDescription
            return []
        }
    }

    private func refreshLocationQuietly() async {
        guard schedule.mode == .solar, schedule.place?.isCurrentLocation == true, location.isAuthorized,
              !isRefreshingLocation else { return }
        isRefreshingLocation = true
        defer { isRefreshingLocation = false }
        do {
            let place = try await location.currentPlace()
            // The lookup can take a while. Don't replace a city chosen in the meantime.
            if schedule.place?.isCurrentLocation == true { schedule.place = place }
        } catch {
            // The last known place still gives good sun times.
            Log.app.info("Location not updated: \(error.localizedDescription, privacy: .public)")
        }
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            try login.setEnabled(enabled)
            errorMessage = nil
        } catch {
            errorMessage = "Launch at Login couldn’t be changed: \(error.localizedDescription)"
            Log.app.error("Login item: \(error.localizedDescription, privacy: .public)")
        }
        loginItem = login.status
    }

    func openLoginItemSettings() { login.openSettings() }

    func setNotifies(_ enabled: Bool) {
        // Keeps the choice even if macOS blocks it, so allowing it later is enough.
        notifies = enabled
        defaults.set(enabled, forKey: "notifies")
        Task {
            if enabled { await notifier.requestPermission() }
            await refreshPermissions()
        }
    }

    func openNotificationSettings() {
        openSettings("com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
    }

    func openWallpaperSettings() { openSettings("com.apple.Wallpaper-Settings.extension") }

    private func openSettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    private func notify(title: String, body: String) {
        guard notifies else { return }
        Task { await notifier.send(title: title, body: body) }
    }

    /// Copies a summary for bug reports. It leaves out the location and the home folder's name.
    func copyDebugInfo() {
        let info = Bundle.main.infoDictionary ?? [:]
        var diagnostics = Diagnostics(
            appVersion: "\(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))",
            systemVersion: "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        diagnostics.facts = [
            ("Displays", "\(NSScreen.screens.count)"),
            ("Launch at login", "\(loginItem)"),
            ("Notifications", notifies ? (notificationsBlocked ? "blocked" : "on") : "off"),
            ("Location blocked", locationBlocked ? "yes" : "no"),
        ]
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnostics.report(for: engine), forType: .string)
    }
}

extension Phase {
    var symbol: String {
        switch self {
        case .morning: "sunrise.fill"
        case .day: "sun.max.fill"
        case .evening: "sunset.fill"
        case .night: "moon.stars.fill"
        }
    }

    var tint: Color {
        switch self {
        case .morning: .orange
        case .day: .blue
        case .evening: .pink
        case .night: .indigo
        }
    }
}
