import Foundation
import Synchronization
import Testing
@testable import WalldriftCore

/// The engine with real files in a temporary folder, a fake wallpaper process and a clock that
/// only moves when told to. Nothing here waits for real time.
@MainActor @Suite final class SwitchEngineTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "WalldriftEngine-\(UUID().uuidString)")
    let paths: WallpaperPaths
    let memory = MemoryDefaults()
    let sentinel = FakeSentinel()
    let clock = ManualClock(at("12:00"))

    /// Fixed times: Morning 6:00, Day 10:00, Evening 17:00, Night 20:00.
    nonisolated static func at(_ time: String, day: Int = 22) -> Date {
        try! Date("2026-12-\(day)T\(time):00Z", strategy: .iso8601)
    }

    init() throws {
        paths = WallpaperPaths(wallpaperRoot: root.appending(path: "wallpaper"), backupFolder: root.appending(path: "backup"))
        for folder in [paths.index.deletingLastPathComponent(), paths.videos] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for phase in Phase.allCases { try movie.write(to: video(phase)) }
        try index(.evening).write(to: paths.index)
        memory.set(true, forKey: "isAutomatic")
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func video(_ phase: Phase) -> URL { paths.videos.appending(path: "\(phase.tahoe.knownAssetID).mov") }

    private func index(_ phase: Phase) throws -> Data {
        func encode(_ value: Any) throws -> Data { try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) }
        let choice: [String: Any] = ["Configuration": try encode(["assetID": phase.tahoe.knownAssetID]), "Files": [Any](),
                                     "Provider": "com.apple.wallpaper.choice.aerials"]
        return try encode(["AllSpacesAndDisplays": ["Linked": ["Content": ["Choices": [choice], "Shuffle": "$null"]]]])
    }

    private func makeEngine(_ restarter: FakeRestarter) -> SwitchEngine {
        SwitchEngine(store: WallpaperStore(paths: paths, restarter: restarter, sentinel: sentinel, clock: InstantClock()), memory: memory, clock: clock)
    }

    private func started(_ restarter: FakeRestarter) async -> SwitchEngine {
        let engine = makeEngine(restarter)
        engine.start()
        await finish(engine)
        return engine
    }

    /// Moves the clock and waits for whatever the timer sets off.
    private func advance(_ engine: SwitchEngine, to date: Date) async {
        await waitForTimer(engine)
        let timer = engine.timer
        let isDue = clock.alarms.contains { $0 <= date }
        clock.set(date)
        // Firing replaces or clears the timer. One that isn't due yet must not be waited for.
        if isDue { await wait(for: "the timer to fire") { engine.timer != timer } }
        await finish(engine)
    }

    /// A new timer is a task, and on a busy Mac it can take a while to reach the clock.
    private func waitForTimer(_ engine: SwitchEngine) async {
        await wait(for: "the timer to start") { engine.timer == nil || !clock.alarms.isEmpty }
    }

    private func finish(_ engine: SwitchEngine) async {
        let isDone = Mutex(false)
        Task {
            await engine.finish()
            isDone.withLock { $0 = true }
        }
        await wait(for: "the engine to finish") { isDone.withLock { $0 } }
    }

    /// Fails the test after 30 seconds instead of hanging. Passing tests never get close to it.
    private func wait(for event: String, sourceLocation: SourceLocation = #_sourceLocation, until isDone: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(30)
        while !isDone() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(event)", sourceLocation: sourceLocation)
                return
            }
            await Task.yield()
        }
    }

    /// Lets newly created tasks reach their first suspension.
    private func letTasksStart() async { for _ in 0..<50 { await Task.yield() } }

    // MARK: Normal days

    @Test func followsAWholeDayWithOneTimer() async throws {
        let restarter = FakeRestarter()
        let engine = await started(restarter)
        #expect(engine.status.active == Phase.day.tahoe)
        #expect(engine.state == .scheduled(Self.at("17:00")))
        for (time, day, phase, next) in [("17:00", 22, Phase.evening, Self.at("20:00")), ("20:00", 22, .night, Self.at("06:00", day: 23)),
                                         ("06:00", 23, .morning, Self.at("10:00", day: 23))] {
            await waitForTimer(engine)
            #expect(clock.alarms.count == 1)
            await advance(engine, to: Self.at(time, day: day) + 0.5)
            #expect(engine.status.active == phase.tahoe)
            #expect(engine.state == .scheduled(next))
        }
        #expect(restarter.count == 4)
    }

    @Test func pausedDoesNothingAndHasNoTimer() async throws {
        memory.set(false, forKey: "isAutomatic")
        let original = try Data(contentsOf: paths.index)
        let restarter = FakeRestarter()
        let engine = await started(restarter)
        await letTasksStart()
        #expect(engine.state == .paused)
        #expect(clock.alarms.isEmpty)
        #expect(engine.timer == nil)
        #expect(restarter.count == 0)
        #expect(try Data(contentsOf: paths.index) == original)
    }

    @Test func pausingCancelsTheTimer() async {
        let engine = await started(FakeRestarter())
        await waitForTimer(engine)
        #expect(clock.alarms.count == 1)
        engine.isAutomatic = false
        await engine.finish()
        #expect(clock.alarms.isEmpty)
        #expect(engine.state == .paused)
    }

    @Test func releasingTheEngineCancelsTheTimer() async {
        var engine: SwitchEngine? = await started(FakeRestarter())
        weak let released = engine
        await wait(for: "the timer to start") { !clock.alarms.isEmpty }
        #expect(clock.alarms.count == 1)
        engine = nil
        await wait(for: "the engine to go away") { released == nil && clock.alarms.isEmpty }
        #expect(released == nil)
        #expect(clock.alarms.isEmpty)
    }

    @Test func wallpaperPickedByHandSurvivesUntilTheNextTransition() async throws {
        let restarter = FakeRestarter()
        let engine = await started(restarter)
        engine.switchManually(to: .night)
        await engine.finish()
        #expect(engine.status.active == Phase.night.tahoe)
        engine.signal("wake")
        await advance(engine, to: Self.at("14:00"))
        #expect(engine.status.active == Phase.night.tahoe)
        await advance(engine, to: Self.at("17:01"))
        #expect(engine.status.active == Phase.evening.tahoe)
    }

    // MARK: Bursts and races

    @Test func burstOfEventsBecomesOneCheck() async throws {
        let restarter = FakeRestarter()
        let engine = await started(restarter)
        #expect(restarter.count == 1)
        // The Mac slept from midday until after midnight and moved time zone on the way.
        clock.set(Self.at("16:59"))
        for reason in ["wake", "screen wake", "midnight", "time zone", "clock"] { engine.signal(reason) }
        await waitForTimer(engine)
        #expect(clock.alarms == [Self.at("16:59") + SwitchEngine.burstDelay], "one timer, however many events")
        var kolkata = utc
        kolkata.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        clock.set(kolkata)
        await advance(engine, to: Self.at("17:00", day: 23))
        #expect(restarter.count == 2)
        // 17:00 UTC is 22:30 in India.
        #expect(engine.status.active == Phase.night.tahoe)
        await waitForTimer(engine)
        #expect(clock.alarms.count == 1)
    }

    @Test func eventsDuringASwitchAreNotLost() async throws {
        let clock = clock
        let restarter = FakeRestarter { if clock.now < Self.at("17:00") { clock.set(Self.at("17:00") + 1) } }
        // The Evening transition passes while Day is still being applied.
        let engine = await started(restarter)
        #expect(restarter.count == 2)
        #expect(restarter.mostAtOnce == 1)
        #expect(engine.status.active == Phase.evening.tahoe)
    }

    @Test func rapidClicksRunInOrderAndTheLastOneWins() async {
        let restarter = FakeRestarter()
        let engine = await started(restarter)
        for phase in [Phase.morning, .night, .day, .morning] { engine.switchManually(to: phase) }
        engine.signal("wake")
        await engine.finish()
        #expect(restarter.mostAtOnce == 1)
        #expect(engine.status.active == Phase.morning.tahoe)
        #expect(!engine.state.isActive)
    }

    @Test func settingsChangedDuringASwitchAreApplied() async {
        let restarter = FakeRestarter()
        let engine = makeEngine(restarter)
        engine.start()
        await letTasksStart()
        engine.selection[.day] = Phase.night.tahoe.id
        await engine.finish()
        await waitForTimer(engine)
        #expect(clock.alarms == [Self.at("12:00") + SwitchEngine.settingsDelay])
        await advance(engine, to: Self.at("12:01"))
        #expect(engine.status.active == Phase.night.tahoe)
    }

    @Test func nothingSwitchesBeforeStart() async throws {
        let restarter = FakeRestarter()
        let engine = makeEngine(restarter)
        await engine.refresh()
        engine.selection[.day] = Phase.night.tahoe.id
        await engine.finish()
        await letTasksStart()
        await advance(engine, to: Self.at("18:00"))
        #expect(restarter.count == 0)
        #expect(engine.status.active == Phase.evening.tahoe, "but it still shows what's there")
        #expect(clock.alarms.isEmpty)
    }

    @Test(arguments: [true, false])
    func pickMadeDuringASwitchStaysUntilTheNextTransition(isAnotherWallpaper: Bool) async throws {
        // Either a real pick, or macOS rewriting the same wallpaper in another file format.
        let theirs = isAnotherWallpaper ? try index(.night) : try PropertyListSerialization.data(
            fromPropertyList: PropertyListSerialization.propertyList(from: index(.evening), format: nil), format: .xml, options: 0)
        let index = paths.index
        let files = FaultyFiles { if $0.lastPathComponent == "Index.backup.sha256" { try? theirs.write(to: index) } }
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter(), sentinel: sentinel, files: files, clock: InstantClock())
        let engine = SwitchEngine(store: store, memory: memory, clock: clock)
        engine.start()
        await engine.finish()
        #expect(try Data(contentsOf: index) == theirs)
        await advance(engine, to: Self.at("12:02"))
        #expect(engine.status.active == (isAnotherWallpaper ? Phase.night : .day).tahoe)
        await advance(engine, to: Self.at("17:01"))
        #expect(engine.status.active == Phase.evening.tahoe)
    }

    /// The restart fails, or macOS keeps another wallpaper, while the person picks Night.
    @Test(arguments: [false, true])
    func pickMadeDuringAFailingSwitchIsNotRolledBack(restartWorks: Bool) async throws {
        let theirs = try index(.night), index = paths.index
        let restarter = FakeRestarter(results: [restartWorks]) { try? theirs.write(to: index) }
        let engine = await started(restarter)
        #expect(try Data(contentsOf: index) == theirs)
        #expect(restarter.count == 1, "a rollback would restart again")
        #expect(engine.breaker == CircuitBreaker())
        #expect(engine.state == .scheduled(Self.at("17:00")))
        #expect(!FileManager.default.fileExists(atPath: paths.journal.path))
    }

    @Test func deletedBackupAndChecksumAskForReplaceBackup() async throws {
        let restarter = FakeRestarter()
        let engine = await started(restarter)
        #expect(sentinel.backupEverCreated)
        for file in [paths.backup, paths.backupChecksum] { try FileManager.default.removeItem(at: file) }
        let current = try Data(contentsOf: paths.index)

        // A new launch, so nothing is remembered except the flag.
        let relaunched = await started(restarter)
        relaunched.switchManually(to: .night)
        await relaunched.finish()
        #expect(relaunched.state == .degraded(.missingBackup, retry: Self.at("17:00")))
        #expect(WallpaperError.missingBackup.localizedDescription.contains("Replace Backup"))
        #expect(try Data(contentsOf: paths.index) == current)
        #expect(restarter.count == 1)
        #expect(!FileManager.default.fileExists(atPath: paths.backup.path))

        relaunched.replaceBackup()
        relaunched.switchManually(to: .night)
        await relaunched.finish()
        #expect(relaunched.status.active == Phase.night.tahoe)
        _ = engine
    }

    // MARK: Failures

    @Test func repeatedFailuresBackOffThenStop() async throws {
        let original = try Data(contentsOf: paths.index)
        // Every switch fails and every rollback works.
        let restarter = FakeRestarter(results: Array(repeating: [false, true], count: 20).flatMap(\.self))
        let engine = makeEngine(restarter)
        var alerts: [WallpaperError] = []
        engine.onFailure = { alerts.append($0) }
        engine.start()
        await engine.finish()
        #expect(engine.state == .degraded(.rolledBack, retry: Self.at("12:15")))
        #expect(engine.isAutomatic)

        // Events and early checks can't cut the wait short.
        engine.signal("wake")
        await advance(engine, to: Self.at("12:05"))
        #expect(restarter.count == 2)

        await advance(engine, to: Self.at("12:16"))
        #expect(restarter.count == 4)
        #expect(engine.state == .degraded(.rolledBack, retry: Self.at("13:16")))
        await advance(engine, to: Self.at("13:17"))
        #expect(restarter.count == 6)
        #expect(engine.state == .degraded(.rolledBack, retry: nil))
        #expect(engine.timer == nil)

        for hour in 14..<24 {
            engine.signal("wake")
            await advance(engine, to: Self.at("\(hour):00"))
        }
        #expect(restarter.count == 6, "three attempts, then nothing until the person steps in")
        #expect(alerts == [.rolledBack])
        #expect(try Data(contentsOf: paths.index) == original)
    }

    @Test func relaunchingDoesNotResetTheRetryLimit() async throws {
        let restarter = FakeRestarter(results: Array(repeating: [false, true], count: 20).flatMap(\.self))
        _ = await started(restarter)
        for _ in 0..<5 {
            let engine = await started(restarter)
            #expect(engine.state == .degraded(.rolledBack, retry: Self.at("12:15")))
        }
        #expect(restarter.count == 2)
    }

    @Test func failedRollbackStopsAtOnceAndTryAgainRecovers() async throws {
        let restarter = FakeRestarter(results: [false, false])
        let engine = await started(restarter)
        #expect(engine.state == .degraded(.rollbackFailed, retry: nil))
        engine.signal("wake")
        await advance(engine, to: Self.at("18:00"))
        #expect(restarter.count == 2)
        engine.tryAgain()
        await engine.finish()
        #expect(engine.state == .scheduled(Self.at("20:00")))
        #expect(engine.status.active == Phase.evening.tahoe)
        #expect(engine.breaker == CircuitBreaker())
    }

    @Test func clockSetBackCannotStretchTheWait() {
        var breaker = CircuitBreaker()
        breaker.recordFailure(at: Self.at("12:00"), stops: false)
        #expect(breaker.nextAttempt(after: Self.at("12:01")) == Self.at("12:15"))
        #expect(breaker.nextAttempt(after: Self.at("06:00")) == Self.at("06:15"))
        #expect(breaker.nextAttempt(after: Self.at("13:00")) == Self.at("13:00"))
    }

    @Test func unfamiliarSettingsAreReadOnlyUntilTheyMakeSense() async throws {
        let strange = Data("a new format".utf8)
        try strange.write(to: paths.index)
        let restarter = FakeRestarter()
        let engine = await started(restarter)
        #expect(engine.state == .degraded(.unsupportedLayout, retry: Self.at("13:00")))
        await advance(engine, to: Self.at("13:01"))
        #expect(restarter.count == 0)
        #expect(try Data(contentsOf: paths.index) == strange)

        try index(.evening).write(to: paths.index)
        await engine.refresh()
        await engine.finish()
        #expect(engine.status.active == Phase.day.tahoe)
        #expect(engine.state == .scheduled(Self.at("17:00")))
    }

    @Test func missingDownloadIsAppliedOnceItArrives() async throws {
        try FileManager.default.removeItem(at: video(.day))
        let restarter = FakeRestarter()
        let engine = makeEngine(restarter)
        var alerts = 0
        engine.onFailure = { _ in alerts += 1 }
        engine.start()
        await engine.finish()
        #expect(engine.state == .degraded(.notDownloaded("Tahoe Day"), retry: Self.at("12:10")))
        await advance(engine, to: Self.at("12:11"))
        #expect(alerts == 1, "one message, not one every ten minutes")

        try movie.write(to: video(.day))
        await engine.refresh()
        await engine.finish()
        #expect(engine.status.active == Phase.day.tahoe)
        #expect(engine.state == .scheduled(Self.at("17:00")))
        #expect(restarter.count == 1)
    }

    @Test func problemsShowWhilePausedToo() async throws {
        let engine = await started(FakeRestarter())
        engine.isAutomatic = false
        await engine.finish()
        try Data("bad".utf8).write(to: paths.backup)
        await engine.refresh()
        await engine.finish()
        #expect(engine.state == .degraded(.invalidBackup, retry: nil))
        engine.replaceBackup()
        await engine.finish()
        #expect(engine.state == .paused)
    }

    @Test func restoringPausesAndPutsTheOriginalBack() async throws {
        let original = try Data(contentsOf: paths.index)
        let engine = await started(FakeRestarter())
        #expect(engine.status.active == Phase.day.tahoe)
        engine.restoreBackup()
        await engine.finish()
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(!engine.isAutomatic)
        #expect(engine.state == .paused)
    }

    // MARK: States

    /// Walks a real engine into each state, then asks it for changes that must never happen.
    @Test(arguments: [
        ([], [.verifying, .rollingBack]),
        ([.paused], [.verifying, .rollingBack]),
        ([.degraded(.rolledBack, retry: nil)], [.verifying, .rollingBack]),
        ([.switching], [.switching]),
        ([.switching, .verifying], [.switching, .verifying]),
        ([.switching, .rollingBack], [.switching, .verifying, .rollingBack]),
        ([.switching, .verifying, .rollingBack], [.switching, .verifying, .rollingBack]),
    ] as [([SwitchState], [SwitchState])])
    func forbiddenStateChangesAreRefused(path: [SwitchState], forbidden: [SwitchState]) {
        let engine = makeEngine(FakeRestarter())
        for step in path { #expect(engine.move(to: step)) }
        let before = engine.state
        for next in forbidden {
            #expect(!engine.move(to: next), "\(before.name) to \(next.name)")
            #expect(engine.state == before)
        }
    }

    @Test func aSecondSwitchIsRefusedWhileOneIsRunning() async {
        let refused = Mutex<Bool?>(nil)
        let box = Mutex<SwitchEngine?>(nil)
        let engine = makeEngine(FakeRestarter {
            let engine = box.withLock { $0 }
            let result = await engine?.move(to: .switching)
            refused.withLock { $0 = result == false }
        })
        box.withLock { $0 = engine }
        engine.start()
        await engine.finish()
        #expect(refused.withLock { $0 } == true)
        #expect(engine.status.active == Phase.day.tahoe)
        box.withLock { $0 = nil }
    }

    @Test func diagnosticsLeaveOutTheLocation() async {
        let engine = await started(FakeRestarter())
        engine.schedule.mode = .solar
        engine.schedule.place = Place(name: "Dehradun", coordinate: Coordinate(latitude: 30.32, longitude: 78.03), isCurrentLocation: true)
        await engine.refresh()
        await engine.finish()
        let report = Diagnostics(appVersion: "1.1 (4)", systemVersion: "macOS 27").report(for: engine)
        #expect(report.contains("Tahoe Day") && report.contains("Backup: intact"))
        for secret in ["Dehradun", "30.3", "78.0", NSHomeDirectory()] { #expect(!report.contains(secret)) }
        // Switch times follow the sun, so no clock time may appear at all.
        #expect(report.contains("Switched to Tahoe Day"))
        #expect(!report.contains(/\d\d?:\d\d/))
        #expect(Diagnostics.redact("/Users/someone/Library", home: "/Users/someone") == "~/Library")
    }
}
