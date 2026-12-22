import AppKit
import Observation
import ServiceManagement
import SwiftUI
import UserNotifications
import WalldriftCore

@Observable
final class AppModel {
    struct TestResult: Identifiable {
        let phase: Phase
        let wallpaper: Wallpaper
        let problem: String?
        var id: Phase { phase }
    }

    var schedule: ScheduleSettings {
        didSet {
            guard schedule != oldValue else { return }
            save(schedule, "schedule")
            settingsChanged()
        }
    }

    /// Wallpaper ID for each phase.
    var selection: [Phase: String] {
        didSet {
            guard selection != oldValue else { return }
            save(selection, "selection")
            record = nil
            settingsChanged()
        }
    }

    /// Off until the person turns it on, so a first launch never changes anything.
    var isAutomatic: Bool {
        didSet {
            guard isAutomatic != oldValue else { return }
            defaults.set(isAutomatic, forKey: "isAutomatic")
            if isAutomatic {
                record = nil
                Task { await evaluate() }
            } else {
                timer?.cancel()
            }
        }
    }

    private(set) var notifies: Bool
    /// True when notifications are on here but turned off for Walldrift in System Settings.
    private(set) var notificationsBlocked = false
    private(set) var status = StoreStatus()
    private(set) var now = Date()
    /// Counts overlapping work, so one finishing early doesn't look like all of it finishing.
    private var activeOperations = 0
    var isSwitching: Bool { activeOperations > 0 }
    private(set) var isLocating = false
    private(set) var testResults: [TestResult] = []
    private(set) var launchesAtLogin = false
    var errorMessage: String?

    private let store: WallpaperStore
    private let defaults: UserDefaults
    private let location = LocationService()
    private var record: SwitchRecord? { didSet { save(record, "record") } }
    private var timer: Task<Void, Never>?
    private var pendingChange: Task<Void, Never>?
    private var observers: [any NSObjectProtocol] = []

    init(store: WallpaperStore, defaults: UserDefaults) {
        func load<T: Decodable>(_ key: String) -> T? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        self.store = store
        self.defaults = defaults
        schedule = load("schedule") ?? ScheduleSettings()
        selection = load("selection") ?? WallpaperFamily.tahoe.preset
        record = load("record")
        isAutomatic = defaults.bool(forKey: "isAutomatic")
        notifies = defaults.bool(forKey: "notifies")
    }

    static func live() -> AppModel {
        let paths = WallpaperPaths(
            wallpaperRoot: .applicationSupportDirectory.appending(path: "com.apple.wallpaper"),
            backupFolder: .applicationSupportDirectory.appending(path: "Walldrift"))
        return AppModel(store: WallpaperStore(paths: paths, restarter: WallpaperAgentRestarter()),
                        defaults: .standard)
    }

    // MARK: Derived state

    var plan: Schedule { Schedule(settings: schedule) }
    var currentPhase: Phase { plan.current(at: now)?.phase ?? .day }
    var next: PhaseChange? { plan.next(after: now) }

    /// The phase whose wallpaper is showing. Sets can reuse a wallpaper, so the current phase wins.
    var activePhase: Phase? {
        guard let active = status.active else { return nil }
        if wallpaper(for: currentPhase) == active { return currentPhase }
        return Phase.allCases.first { wallpaper(for: $0) == active }
    }

    func wallpaper(for phase: Phase) -> Wallpaper { Catalog.wallpaper(for: phase, in: selection) }

    /// Nil when the choices are a custom mix.
    var family: WallpaperFamily? {
        get { WallpaperFamily.allCases.first { $0.preset == selection } }
        set { if let newValue { selection = newValue.preset } }
    }

    // MARK: Lifecycle

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.didWakeNotification, on: workspace, refreshesLocation: true)
        observe(NSWorkspace.screensDidWakeNotification, on: workspace)
        observe(.NSCalendarDayChanged, on: .default, refreshesLocation: true)
        observe(.NSSystemTimeZoneDidChange, on: .default, refreshesLocation: true)
        observe(.NSSystemClockDidChange, on: .default)
        Task { await evaluate() }
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter, refreshesLocation: Bool = false) {
        observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                await self?.evaluate()
                if refreshesLocation { await self?.refreshLocationQuietly() }
            }
        })
    }

    func refresh() async {
        now = .now
        launchesAtLogin = SMAppService.mainApp.status == .enabled
        status = await store.status()
        await refreshNotificationPermission()
    }

    private func refreshNotificationPermission() async {
        guard notifies else {
            notificationsBlocked = false
            return
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationsBlocked = notifies && settings.authorizationStatus == .denied
    }

    /// Applies the wallpaper for the current time if a transition has passed, then waits for the next one.
    private func evaluate() async {
        await refresh()
        let moment = Date()
        if let due = plan.decision(at: moment, last: record, isAutomatic: isAutomatic).due {
            await switchTo(due.phase, isScheduled: true)
        }
        scheduleTimer(after: moment)
    }

    /// Counts from `moment`, so a transition that passed while a switch was running is checked at once.
    private func scheduleTimer(after moment: Date) {
        timer?.cancel()
        guard let check = plan.decision(at: moment, last: record, isAutomatic: isAutomatic).nextCheck else { return }
        let delay = check.timeIntervalSinceNow + 0.5
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(delay, 1)), tolerance: .seconds(1))
            guard !Task.isCancelled else { return }
            // A separate task, so rescheduling can't cancel a switch in progress.
            Task { await self?.evaluate() }
        }
    }

    /// Waits for sliders and pickers to settle before acting.
    private func settingsChanged() {
        now = .now
        pendingChange?.cancel()
        pendingChange = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            Task { await self?.evaluate() }
        }
    }

    // MARK: Actions

    /// Switches now. Stays until the next scheduled transition.
    func switchManually(to phase: Phase) {
        Task {
            await switchTo(phase, isScheduled: false)
            // Picks up a transition that came due while this switch was running.
            await evaluate()
        }
    }

    private func switchTo(_ phase: Phase, isScheduled: Bool) async {
        guard !isSwitching else { return }
        activeOperations += 1
        defer { activeOperations -= 1 }
        let wallpaper = wallpaper(for: phase)
        let started = Date()
        do {
            let outcome = try await store.apply(wallpaper)
            errorMessage = nil
            record = SwitchRecord(phase: plan.current(at: started)?.phase ?? phase, date: started)
            if outcome == .switched, isScheduled { notify(wallpaper) }
        } catch WallpaperError.notDownloaded(let name) {
            errorMessage = WallpaperError.notDownloaded(name).localizedDescription
        } catch {
            // Never keep retrying a change macOS rejected.
            let wasAutomatic = isAutomatic
            isAutomatic = false
            errorMessage = error.localizedDescription + (wasAutomatic ? " Automatic switching is now off." : "")
        }
        await refresh()
    }

    func restoreBackup() {
        isAutomatic = false
        perform { try await $0.restoreBackup() }
    }

    func replaceBackup() {
        perform { try await $0.replaceBackup() }
    }

    private func perform(_ action: @escaping (WallpaperStore) async throws -> Void) {
        Task {
            activeOperations += 1
            do {
                try await action(store)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
            activeOperations -= 1
            await evaluate()
        }
    }

    /// Checks all four switches in memory. Writes nothing and restarts nothing.
    func runDryTest() async {
        var results: [TestResult] = []
        for phase in Phase.allCases {
            let wallpaper = wallpaper(for: phase)
            var problem: String?
            do { try await store.dryRun(wallpaper) } catch { problem = error.localizedDescription }
            results.append(TestResult(phase: phase, wallpaper: wallpaper, problem: problem))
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
              let place = try? await location.currentPlace(),
              // The lookup can take a while. Don't replace a city chosen in the meantime.
              schedule.place?.isCurrentLocation == true else { return }
        schedule.place = place
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = "Launch at Login couldn’t be changed: \(error.localizedDescription)"
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
        if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func setNotifies(_ enabled: Bool) {
        // Keeps the choice even if macOS blocks it, so allowing it later is enough.
        notifies = enabled
        defaults.set(enabled, forKey: "notifies")
        Task {
            if enabled {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            }
            await refreshNotificationPermission()
        }
    }

    func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!)
    }

    func openWallpaperSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!)
    }

    private func notify(_ wallpaper: Wallpaper) {
        guard notifies else { return }
        let content = UNMutableNotificationContent()
        content.title = "Wallpaper changed"
        content.body = "Now showing \(wallpaper.name)."
        let request = UNNotificationRequest(identifier: "switch", content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }

    private func save(_ value: some Encodable, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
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
