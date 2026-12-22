import Foundation
import Synchronization
import Testing
@testable import WalldriftCore

/// Counts restarts and never touches a real process.
private final class FakeRestarter: WallpaperRestarting {
    private let results: Mutex<[Bool]>
    private let calls = Mutex(0)
    private let running = Mutex((now: 0, most: 0))
    let onRestart: (@Sendable () -> Void)?

    init(results: [Bool] = [], onRestart: (@Sendable () -> Void)? = nil) {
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
        try? await Task.sleep(for: .milliseconds(5))
        onRestart?()
        return results.withLock { $0.isEmpty ? true : $0.removeFirst() }
    }
}

private extension Phase {
    var tahoe: Wallpaper { Catalog.wallpaper(for: self, in: WallpaperFamily.tahoe.preset) }
}

/// Every test runs in its own temporary folder.
@Suite final class WallpaperStoreTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "WalldriftTests-\(UUID().uuidString)")
    let paths: WallpaperPaths

    init() throws {
        paths = WallpaperPaths(wallpaperRoot: root.appending(path: "wallpaper"),
                               backupFolder: root.appending(path: "backup"))
        for folder in [paths.index.deletingLastPathComponent(), paths.videos] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for phase in Phase.allCases {
            try Data("video".utf8).write(to: video(phase))
        }
        try write(sample())
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    private func video(_ phase: Phase) -> URL { paths.videos.appending(path: "\(phase.tahoe.knownAssetID).mov") }
    private func write(_ plist: [String: Any]) throws { try encode(plist).write(to: paths.index) }
    private func encode(_ plist: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
    }

    private func entry(_ phase: Phase) throws -> [String: Any] {
        ["Content": ["Choices": [["Configuration": try encode(["assetID": phase.tahoe.knownAssetID]),
                                  "Files": [Any](), "Provider": "com.apple.wallpaper.choice.aerials"]],
                     "EncodedOptionValues": Data([1, 2, 3]), "Shuffle": "$null"] as [String: Any],
         "LastSet": Date(timeIntervalSince1970: 0), "LastUse": Date(timeIntervalSince1970: 0)]
    }

    /// Same shape as a real macOS 27.3.1 file.
    private func sample() throws -> [String: Any] {
        ["AllSpacesAndDisplays": ["Linked": try entry(.evening), "Type": "linked"] as [String: Any],
         "Displays": [String: Any](), "Spaces": [String: Any](),
         "SystemDefault": ["Linked": try entry(.evening), "Type": "linked"] as [String: Any]]
    }

    @Test func switchesThroughAllFour() async throws {
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        let original = try Data(contentsOf: paths.index)
        for phase in Phase.allCases {
            #expect(try await store.apply(phase.tahoe) == .switched)
            #expect(await store.status().active == phase.tahoe)
        }
        #expect(restarter.count == 4)
        #expect(try Data(contentsOf: paths.backup) == original, "backup keeps the first original")

        try await store.restoreBackup()
        #expect(try Data(contentsOf: paths.index) == original)
    }

    @Test func presetsOnlyUseCatalogWallpapers() {
        for family in WallpaperFamily.allCases {
            #expect(Phase.allCases.allSatisfy { Catalog.wallpaper(id: family.preset[$0]) != nil })
        }
        #expect(Set(Catalog.all.map(\.knownAssetID)).count == Catalog.all.count)
    }

    @Test func manifestOverridesKnownAssetID() async throws {
        try FileManager.default.createDirectory(
            at: paths.manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"assets":[{"id":"NEW-ID","shotID":"TA_L_002"}]}"#.utf8).write(to: paths.manifest)
        let ids = await WallpaperStore(paths: paths, restarter: FakeRestarter()).assetIDs()
        #expect(ids[Phase.day.tahoe] == "NEW-ID")
        #expect(ids[Phase.night.tahoe] == Phase.night.tahoe.knownAssetID)
    }

    @Test func preservesUnrelatedKeys() async throws {
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter())
        _ = try await store.apply(Phase.day.tahoe)
        let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: paths.index), format: nil) as! [String: Any]
        #expect(Set(plist.keys) == ["AllSpacesAndDisplays", "Displays", "Spaces", "SystemDefault"])
        let linked = (plist["AllSpacesAndDisplays"] as! [String: Any])["Linked"] as! [String: Any]
        #expect((linked["Content"] as! [String: Any])["EncodedOptionValues"] as? Data == Data([1, 2, 3]))
    }

    @Test func activeWallpaperIsNotRewrittenOrRestarted() async throws {
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        let original = try Data(contentsOf: paths.index)
        #expect(try await store.apply(Phase.evening.tahoe) == .alreadyActive)
        #expect(restarter.count == 0)
        #expect(try Data(contentsOf: paths.index) == original)
    }

    @Test func separateScreenSaverIsLeftAlone() async throws {
        var plist = try sample()
        plist["AllSpacesAndDisplays"] = ["Desktop": try entry(.evening), "Idle": try entry(.night),
                                         "Type": "individual"] as [String: Any]
        plist["Spaces"] = ["A": ["Default": ["Desktop": try entry(.morning), "Idle": try entry(.night)]]]
        try write(plist)
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter())
        _ = try await store.apply(Phase.day.tahoe)
        #expect(await store.status().active == Phase.day.tahoe)
        let result = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: paths.index), format: nil) as! [String: Any]
        let idle = (result["AllSpacesAndDisplays"] as! [String: Any])["Idle"] as! NSDictionary
        #expect(idle == (try entry(.night)) as NSDictionary)
    }

    @Test func missingVideoChangesNothing() async throws {
        try FileManager.default.removeItem(at: video(.night))
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter())
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.notDownloaded("Tahoe Night")) { try await store.apply(Phase.night.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(await store.status().downloaded == Set([Phase.morning, .day, .evening].map(\.tahoe)))
        #expect(await store.status().videos[Phase.day.tahoe] == video(.day))

        // An empty file is a download that never finished.
        try Data().write(to: video(.night))
        #expect(await store.status().videos[Phase.night.tahoe] == nil)
    }

    @Test(arguments: ["garbage", "unknown", "broken"])
    func unfamiliarFilesAreRefusedUntouched(kind: String) async throws {
        switch kind {
        case "garbage": try Data("not a plist".utf8).write(to: paths.index)
        case "unknown": try write(["Something": ["New": true]])
        default: try write(["AllSpacesAndDisplays": ["Linked": ["Content": ["Picks": [Any]()]]]])
        }
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.unsupportedLayout) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 0)
    }

    @Test func failedRestartRollsBack() async throws {
        let restarter = FakeRestarter(results: [false, true])
        let store = WallpaperStore(paths: paths, restarter: restarter)
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.rolledBack) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 2, "the rollback needs its own restart")
    }

    @Test func failedRollbackRestartIsReported() async throws {
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter(results: [false, false]))
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.rollbackFailed) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
    }

    @Test func corruptionDuringRestartRollsBack() async throws {
        let index = paths.index
        let original = try Data(contentsOf: index)
        let isFirst = Mutex(true)
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter {
            guard isFirst.withLock({ let was = $0; $0 = false; return was }) else { return }
            try? Data("corrupt".utf8).write(to: index)
        })
        await #expect(throws: WallpaperError.rolledBack) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: index) == original)
    }

    @Test func rollbackThatDoesNotStickIsReported() async throws {
        let index = paths.index
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter {
            try? Data("corrupt".utf8).write(to: index)
        })
        await #expect(throws: WallpaperError.rollbackFailed) { try await store.apply(Phase.day.tahoe) }
    }

    @Test func dryRunWritesNothing() async throws {
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        let original = try Data(contentsOf: paths.index)
        for phase in Phase.allCases { try await store.dryRun(phase.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(!FileManager.default.fileExists(atPath: paths.backup.path))
        #expect(restarter.count == 0)
    }

    @Test func damagedBackupIsRefused() async throws {
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter())
        await #expect(throws: WallpaperError.noBackup) { try await store.restoreBackup() }
        try await store.replaceBackup()
        try Data("bad".utf8).write(to: paths.backup)
        await #expect(throws: WallpaperError.invalidBackup) { try await store.restoreBackup() }
        #expect(await store.status().active == Phase.evening.tahoe)
    }

    @Test func overlappingSwitchesRunOneAtATime() async throws {
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for phase in Phase.allCases + Phase.allCases {
                group.addTask { _ = try await store.apply(phase.tahoe) }
            }
            try await group.waitForAll()
        }
        #expect(restarter.count > 1)
        #expect(restarter.mostAtOnce == 1)
        #expect(await store.status().active != nil)
    }

    @Test func repeatedSwitchRestartsOnce() async throws {
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        #expect(try await store.apply(Phase.day.tahoe) == .switched)
        let written = try Data(contentsOf: paths.index)
        for _ in 0..<3 { #expect(try await store.apply(Phase.day.tahoe) == .alreadyActive) }
        #expect(restarter.count == 1)
        #expect(try Data(contentsOf: paths.index) == written)
    }

    @Test func missingIndexIsReported() async throws {
        try FileManager.default.removeItem(at: paths.index)
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        await #expect(throws: WallpaperError.unreadableIndex) { try await store.apply(Phase.day.tahoe) }
        #expect(await store.status().active == nil)
        #expect(!FileManager.default.fileExists(atPath: paths.index.path))
        #expect(!FileManager.default.fileExists(atPath: paths.backup.path))
        #expect(restarter.count == 0)
    }

    @Test(arguments: [true, false])
    func restoreRepairsMissingOrCorruptIndex(isMissing: Bool) async throws {
        let store = WallpaperStore(paths: paths, restarter: FakeRestarter())
        let original = try Data(contentsOf: paths.index)
        try await store.replaceBackup()
        if isMissing {
            try FileManager.default.removeItem(at: paths.index.deletingLastPathComponent())
        } else {
            try Data("corrupt".utf8).write(to: paths.index)
        }
        try await store.restoreBackup()
        #expect(try Data(contentsOf: paths.index) == original)
    }

    @Test func damagedBackupBlocksSwitching() async throws {
        let restarter = FakeRestarter()
        let store = WallpaperStore(paths: paths, restarter: restarter)
        let original = try Data(contentsOf: paths.index)
        try await store.replaceBackup()
        try Data("bad".utf8).write(to: paths.backup)
        await #expect(throws: WallpaperError.invalidBackup) { try await store.apply(Phase.day.tahoe) }
        await #expect(throws: WallpaperError.invalidBackup) { try await store.dryRun(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 0)

        try await store.replaceBackup()
        #expect(try await store.apply(Phase.day.tahoe) == .switched)
    }

    @Test func backupSurvivesRelaunch() async throws {
        let original = try Data(contentsOf: paths.index)
        for phase in [Phase.day, .night, .morning] {
            _ = try await WallpaperStore(paths: paths, restarter: FakeRestarter()).apply(phase.tahoe)
        }
        #expect(try Data(contentsOf: paths.backup) == original)
    }
}
