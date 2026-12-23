import Foundation
import Observation

/// Decides when to switch and runs one operation at a time.
///
/// Everything that can happen (a timer, waking up, a click) becomes an `Operation` in a queue, so
/// switches can't overlap. There is one timer, used both for the next switch and for letting
/// bursts of events settle.
@MainActor @Observable
public final class SwitchEngine {
    enum Operation: Equatable {
        case recover, evaluate, switchTo(Phase), restore, replaceBackup
    }

    static let burstDelay: TimeInterval = 1
    static let settingsDelay: TimeInterval = 1.5
    static let fileRetry: TimeInterval = 3600
    static let conflictRetry: TimeInterval = 60

    // MARK: Settings

    public var schedule: ScheduleSettings {
        didSet {
            guard schedule != oldValue else { return }
            save(schedule, "schedule")
            settingsChanged()
        }
    }

    /// Wallpaper ID for each phase.
    public var selection: [Phase: String] {
        didSet {
            guard selection != oldValue else { return }
            save(selection, "selection")
            record = nil
            forgetFailures()
            settingsChanged()
        }
    }

    /// Off until the person turns it on, so a first launch never changes anything.
    public var isAutomatic: Bool {
        didSet {
            guard isAutomatic != oldValue else { return }
            memory.set(isAutomatic, forKey: "isAutomatic")
            if isAutomatic {
                record = nil
                forgetFailures()
            }
            enqueue(.evaluate)
        }
    }

    // MARK: State

    public private(set) var state = SwitchState.idle
    public private(set) var status = StoreStatus()
    public private(set) var now: Date
    /// Recent events for diagnostics. Holds no locations or paths.
    @ObservationIgnored public private(set) var history: [String] = []
    @ObservationIgnored public private(set) var breaker: CircuitBreaker { didSet { save(breaker, "breaker") } }

    /// Called after an automatic switch, and after one fails.
    @ObservationIgnored public var onSwitch: ((Wallpaper) -> Void)?
    @ObservationIgnored public var onFailure: ((WallpaperError) -> Void)?

    private var problem: WallpaperError?
    @ObservationIgnored private let store: WallpaperStore
    @ObservationIgnored private let clock: any WallClock
    @ObservationIgnored private let memory: any KeyValueStoring
    @ObservationIgnored private var record: SwitchRecord? { didSet { save(record, "record") } }
    @ObservationIgnored private var queue: [Operation] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private(set) var timer: Task<Void, Never>?
    /// True while the timer is waiting for a burst to settle rather than for the next switch.
    @ObservationIgnored private var isSettling = false
    /// Nothing switches by itself before `start()`. Xcode previews never call it.
    @ObservationIgnored private var isStarted = false

    public init(store: WallpaperStore, memory: any KeyValueStoring, clock: any WallClock = SystemClock()) {
        func load<T: Decodable>(_ key: String) -> T? {
            memory.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
        }
        self.store = store
        self.memory = memory
        self.clock = clock
        now = clock.now
        schedule = load("schedule") ?? ScheduleSettings()
        selection = load("selection") ?? WallpaperFamily.tahoe.preset
        record = load("record")
        breaker = load("breaker") ?? CircuitBreaker()
        isAutomatic = memory.bool(forKey: "isAutomatic")
    }

    isolated deinit { timer?.cancel() }

    public var plan: Schedule { Schedule(settings: schedule, calendar: clock.calendar) }

    public func wallpaper(for phase: Phase) -> Wallpaper { Catalog.wallpaper(for: phase, in: selection) }

    // MARK: Requests

    public func start() {
        isStarted = true
        enqueue(.recover)
        enqueue(.evaluate)
    }

    /// Something happened that could make a switch due. Waking up sends several of these at
    /// once, and they become one check.
    public func signal(_ reason: String) {
        log("Event: \(reason)")
        guard !isSettling else { return }
        setTimer(for: clock.now.addingTimeInterval(Self.burstDelay), isSettling: true)
    }

    /// Switches now. Stays until the next scheduled transition.
    public func switchManually(to phase: Phase) {
        forgetFailures()
        enqueue(.switchTo(phase))
        // Picks up a transition that came due while this switch was running.
        enqueue(.evaluate)
    }

    public func tryAgain() {
        forgetFailures()
        enqueue(.evaluate)
    }

    public func restoreBackup() {
        isAutomatic = false
        forgetFailures()
        enqueue(.restore)
        enqueue(.evaluate)
    }

    public func replaceBackup() {
        forgetFailures()
        enqueue(.replaceBackup)
        enqueue(.evaluate)
    }

    /// Checks one switch in memory. Writes nothing and restarts nothing.
    public func dryRun(_ phase: Phase) async -> WallpaperError? {
        do {
            try await store.dryRun(wallpaper(for: phase))
            return nil
        } catch {
            return Self.wallpaperError(error)
        }
    }

    /// Re-reads the files for display.
    public func refresh() async {
        let latest = await store.status()
        now = clock.now
        guard latest != status else { return }
        status = latest
        // A problem that appeared, or a download that finished, should count at once.
        enqueue(.evaluate)
    }

    /// Waits until nothing is queued or running.
    func finish() async {
        while let worker { await worker.value }
    }

    // MARK: Timer

    private func setTimer(for date: Date, isSettling: Bool) {
        timer?.cancel()
        self.isSettling = isSettling
        timer = Task { [weak self, clock] in
            await clock.sleep(until: date)
            guard !Task.isCancelled else { return }
            self?.timerFired()
        }
    }

    private func timerFired() {
        timer = nil
        isSettling = false
        enqueue(.evaluate)
    }

    /// Waits for sliders and pickers to settle before acting.
    private func settingsChanged() {
        now = clock.now
        setTimer(for: clock.now.addingTimeInterval(Self.settingsDelay), isSettling: true)
    }

    // MARK: Queue

    private func enqueue(_ operation: Operation) {
        // Only the last check matters, and it has to come after everything else.
        if operation == .evaluate { queue.removeAll { $0 == .evaluate } }
        queue.append(operation)
        guard worker == nil else { return }
        worker = Task {
            while !queue.isEmpty { await perform(queue.removeFirst()) }
            worker = nil
        }
    }

    private func perform(_ operation: Operation) async {
        switch operation {
        case .evaluate: await evaluate()
        case .switchTo(let phase): await switchTo(phase, isScheduled: false)
        case .recover:
            await attempt { try await self.store.recoverInterruptedSwitch() }
        case .restore:
            move(to: .switching)
            await attempt {
                try await self.store.restoreBackup { [weak self] in await self?.report($0) }
                self.log("Backup restored")
            }
        case .replaceBackup:
            await attempt {
                try await self.store.replaceBackup()
                self.log("Backup replaced")
            }
        }
    }

    /// Applies the wallpaper for the current time if a transition has passed, then waits for the next one.
    private func evaluate() async {
        // Twice, in case another transition passes during the first switch.
        for _ in 0..<2 {
            now = clock.now
            guard isStarted, let due = plan.decision(at: now, last: record, isAutomatic: isAutomatic).due,
                  let allowed = breaker.nextAttempt(after: now), allowed <= now,
                  await switchTo(due.phase, isScheduled: true) else { break }
        }
        status = await store.status()
        now = clock.now
        settle()
    }

    @discardableResult
    private func switchTo(_ phase: Phase, isScheduled: Bool) async -> Bool {
        let wallpaper = wallpaper(for: phase)
        let started = clock.now
        move(to: .switching)
        return await attempt(isScheduled: isScheduled) {
            let record = SwitchRecord(phase: self.plan.current(at: started)?.phase ?? phase, date: started)
            let outcome: SwitchOutcome
            do {
                outcome = try await self.store.apply(wallpaper) { [weak self] in await self?.report($0) }
            } catch WallpaperError.changedElsewhere where isScheduled {
                // A wallpaper picked by hand stays until the next transition, like any other.
                self.record = record
                self.log("Kept a wallpaper picked elsewhere")
                return
            }
            self.forgetFailures()
            self.record = record
            self.log("\(outcome == .switched ? "Switched to" : "Already showing") \(wallpaper.name)")
            if outcome == .switched, isScheduled { self.onSwitch?(wallpaper) }
        }
    }

    @discardableResult
    private func attempt(isScheduled: Bool = false, _ work: () async throws -> Void) async -> Bool {
        // Leaves the active states, so the next operation starts from a resting one.
        defer { if state.isActive { move(to: problem.map { .degraded($0, retry: nil) } ?? .idle) } }
        do {
            try await work()
            problem = nil
            return true
        } catch {
            let error = Self.wallpaperError(error)
            let isNew = problem != error
            problem = error
            if error.countsAsFailedSwitch { breaker.recordFailure(at: clock.now, stops: error == .rollbackFailed) }
            log("Failed: \(error.code)")
            Log.engine.error("Operation failed: \(error.code, privacy: .public), failures \(self.breaker.failures)")
            // Once per problem. A retry every ten minutes shouldn't send a message every ten minutes.
            if isScheduled, isNew { onFailure?(error) }
            return false
        }
    }

    private func forgetFailures() {
        problem = nil
        if breaker != CircuitBreaker() { breaker = CircuitBreaker() }
    }

    // MARK: State changes

    /// Picks the resting state and the next check from what is known now.
    private func settle() {
        if let found = status.problem {
            problem = found
        } else if problem?.isAboutFiles == true {
            problem = nil
        }
        // Failures are remembered after a relaunch, but the message isn't.
        if problem == nil, breaker.failures > 0 { problem = .rolledBack }
        if case .notDownloaded(let name) = problem, status.downloaded.contains(where: { $0.name == name }) { problem = nil }

        let check = nextCheck()
        if let problem {
            move(to: .degraded(problem, retry: isAutomatic ? check : nil))
        } else if !isAutomatic {
            move(to: .paused)
        } else {
            move(to: check.map(SwitchState.scheduled) ?? .idle)
        }

        // A settling burst already leads to another check, which will set the timer again.
        guard !isSettling else { return }
        if let check {
            // Slightly late, so the check never lands just before the transition.
            setTimer(for: check.addingTimeInterval(0.5), isSettling: false)
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    private func nextCheck() -> Date? {
        guard isStarted else { return nil }
        let decision = plan.decision(at: now, last: record, isAutomatic: isAutomatic)
        guard let check = decision.nextCheck, decision.due != nil else { return decision.nextCheck }
        if breaker.failures > 0 { return breaker.nextAttempt(after: now) }
        switch problem {
        case .settingsBusy: return min(check, now.addingTimeInterval(Self.conflictRetry))
        case let problem? where problem.isAboutFiles: return plan.next(after: now).map { min($0.date, now.addingTimeInterval(Self.fileRetry)) }
        default: return check
        }
    }

    private func report(_ stage: SwitchStage) {
        switch stage {
        case .verifying: move(to: .verifying)
        case .rollingBack:
            move(to: .rollingBack)
            log("Rolling back")
        }
    }

    /// The only way the state changes. A forbidden change is refused and logged.
    @discardableResult
    func move(to next: SwitchState) -> Bool {
        guard next != state || next.isActive else { return true }
        guard state.canMove(to: next) else {
            Log.engine.fault("Impossible state change: \(self.state.name, privacy: .public) to \(next.name, privacy: .public)")
            return false
        }
        Log.engine.info("\(self.state.name, privacy: .public) to \(next.name, privacy: .public)")
        state = next
        return true
    }

    private func log(_ text: String) {
        history.append(text)
        if history.count > 40 { history.removeFirst() }
        Log.engine.notice("\(text, privacy: .public)")
    }

    private static func wallpaperError(_ error: any Error) -> WallpaperError { error as? WallpaperError ?? .writeFailed }

    private func save(_ value: some Encodable, _ key: String) {
        memory.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
