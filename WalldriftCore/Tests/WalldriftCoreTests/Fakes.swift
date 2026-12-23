import Foundation
import Synchronization
@testable import WalldriftCore

/// Counts restarts and never touches a real process.
final class FakeRestarter: WallpaperRestarting {
    private let results: Mutex<[Bool]>
    private let calls = Mutex(0)
    private let running = Mutex((now: 0, most: 0))
    let onRestart: (@Sendable () async -> Void)?

    init(results: [Bool] = [], onRestart: (@Sendable () async -> Void)? = nil) {
        self.results = Mutex(results)
        self.onRestart = onRestart
    }

    var count: Int { calls.withLock { $0 } }

    /// The most restarts that were ever in progress together.
    var mostAtOnce: Int { running.withLock { $0.most } }

    func restart() async -> Bool {
        calls.withLock { $0 += 1 }
        running.withLock { $0 = ($0.now + 1, max($0.most, $0.now + 1)) }
        defer { running.withLock { $0.now -= 1 } }
        // Suspends like the real one, so overlapping switches get a chance to interleave.
        for _ in 0..<20 { await Task.yield() }
        await onRestart?()
        return results.withLock { $0.isEmpty ? true : $0.removeFirst() }
    }
}

/// Never waits.
struct InstantClock: WallClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var calendar: Calendar { utc }
    func sleep(until date: Date) async {}
}

let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

/// Time moves only when a test says so.
final class ManualClock: WallClock {
    private struct Sleeper {
        let date: Date
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var now: Date
        var calendar: Calendar
        var sleepers: [UUID: Sleeper] = [:]
        var cancelled: Set<UUID> = []
    }

    private let state: Mutex<State>

    init(_ now: Date, calendar: Calendar = utc) { state = Mutex(State(now: now, calendar: calendar)) }

    var now: Date { state.withLock { $0.now } }
    var calendar: Calendar { state.withLock { $0.calendar } }

    /// When each sleeping task wants to wake.
    var alarms: [Date] { state.withLock { $0.sleepers.values.map(\.date).sorted() } }

    func set(_ calendar: Calendar) { state.withLock { $0.calendar = calendar } }

    func set(_ now: Date) {
        let due = state.withLock { state in
            state.now = now
            let due = state.sleepers.filter { $0.value.date <= now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.map(\.continuation)
        }
        for continuation in due { continuation.resume() }
    }

    func sleep(until date: Date) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isDone = state.withLock { state in
                    if state.now >= date || state.cancelled.contains(id) { return true }
                    state.sleepers[id] = Sleeper(date: date, continuation: continuation)
                    return false
                }
                if isDone { continuation.resume() }
            }
        } onCancel: {
            state.withLock { state in
                state.cancelled.insert(id)
                return state.sleepers.removeValue(forKey: id)?.continuation
            }?.resume()
        }
    }
}

/// Real files in a temporary folder, with failures on request.
final class FaultyFiles: FileAccess {
    private let disk = DiskFiles()
    private let failing: URL?
    private let unreadableAfterReplace: Int
    private let unreadable = Mutex<[URL: Int]>([:])
    private let onReplace: (@Sendable (URL) -> Void)?

    init(failing: URL? = nil, unreadableAfterReplace: Int = 0, onReplace: (@Sendable (URL) -> Void)? = nil) {
        self.failing = failing
        self.unreadableAfterReplace = unreadableAfterReplace
        self.onReplace = onReplace
    }

    func read(_ url: URL) throws -> Data {
        let isUnreadable = unreadable.withLock { counts in
            guard let count = counts[url], count > 0 else { return false }
            counts[url] = count - 1
            return true
        }
        if isUnreadable { throw CocoaError(.fileReadUnknown) }
        return try disk.read(url)
    }

    func replace(_ url: URL, with data: Data) throws {
        if url == failing { throw CocoaError(.fileWriteOutOfSpace) }
        try disk.replace(url, with: data)
        if url.lastPathComponent == "Index.plist" { unreadable.withLock { $0[url] = unreadableAfterReplace } }
        onReplace?(url)
    }

    func info(_ url: URL) -> FileInfo? { disk.info(url) }
    func remove(_ url: URL) throws { try disk.remove(url) }
    func removeLeftovers(of url: URL) { disk.removeLeftovers(of: url) }
    func isCompleteMovie(_ url: URL) -> Bool { disk.isCompleteMovie(url) }
}

final class MemoryDefaults: KeyValueStoring {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

final class FakeSentinel: BackupSentinel {
    private let flag: Mutex<Bool>
    init(_ isSet: Bool = false) { flag = Mutex(isSet) }
    var backupEverCreated: Bool { flag.withLock { $0 } }
    func rememberBackup() { flag.withLock { $0 = true } }
}

/// The smallest complete QuickTime file: a type box and an empty index.
let movie = Data([0, 0, 0, 8] + Array("ftyp".utf8) + [0, 0, 0, 8] + Array("moov".utf8))

extension Phase {
    var tahoe: Wallpaper { Catalog.wallpaper(for: self, in: WallpaperFamily.tahoe.preset) }
}
