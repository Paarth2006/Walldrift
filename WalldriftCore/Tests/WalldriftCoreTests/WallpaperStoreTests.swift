import Foundation
import Synchronization
import Testing
@testable import WalldriftCore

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
            try movie.write(to: video(phase))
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

    private func makeStore(_ restarter: FakeRestarter = FakeRestarter(), files: any FileAccess = DiskFiles(),
                           sentinel: FakeSentinel = FakeSentinel()) -> WallpaperStore {
        WallpaperStore(paths: paths, restarter: restarter, sentinel: sentinel, files: files, clock: InstantClock())
    }

    /// Same shape as a real macOS 27.3.1 file.
    private func sample() throws -> [String: Any] {
        ["AllSpacesAndDisplays": ["Linked": try entry(.evening), "Type": "linked"] as [String: Any],
         "Displays": [String: Any](), "Spaces": [String: Any](),
         "SystemDefault": ["Linked": try entry(.evening), "Type": "linked"] as [String: Any]]
    }

    @Test func switchesThroughAllFour() async throws {
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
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

    private func writeManifest(_ text: String) throws {
        try FileManager.default.createDirectory(
            at: paths.manifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: paths.manifest)
    }

    @Test func manifestOverridesKnownAssetID() async throws {
        // An entry without a shotID is skipped rather than spoiling the list.
        try writeManifest(#"{"assets":[{"id":"X"},{"id":"NEW-ID","shotID":"TA_L_002"}]}"#)
        try movie.write(to: paths.videos.appending(path: "NEW-ID.mov"))
        let store = makeStore()
        #expect(try await store.apply(Phase.day.tahoe) == .switched)
        #expect(try IndexEditor(data: Data(contentsOf: paths.index)).activeAssetIDs == ["NEW-ID"])
        #expect(await store.status().active == Phase.day.tahoe)
    }

    @Test func wallpaperRemovedFromTheManifestIsRefused() async throws {
        try writeManifest(#"{"assets":[{"id":"NEW-ID","shotID":"TA_L_002"}]}"#)
        await #expect(throws: WallpaperError.notInManifest("Tahoe Night")) { try await makeStore().apply(Phase.night.tahoe) }
    }

    @Test(arguments: ["not json", "[]", #"{"assets":{}}"#, #"{"assets":[]}"#, #"{"items":[]}"#,
                      #"{"assets":[{"id":"../../x","shotID":"TA_L_002"}]}"#])
    func unfamiliarManifestIsRefused(text: String) async throws {
        try writeManifest(text)
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
        let original = try Data(contentsOf: paths.index)
        #expect(await store.status().problem == .unsupportedManifest)
        await #expect(throws: WallpaperError.unsupportedManifest) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 0)
    }

    /// Every preset and a mix of all three, straight from the catalog the app ships. With Apple's list
    /// present, IDs must come from it: these are made up, so the built-in ones can't pass by accident.
    @Test(arguments: [true, false])
    func everySetAndACustomMixResolve(hasManifest: Bool) async throws {
        let ids = Dictionary(uniqueKeysWithValues: Catalog.all.map { ($0, hasManifest ? UUID().uuidString : $0.knownAssetID) })
        if hasManifest {
            let assets = ids.map { ["shotID": $0.key.id, "id": $0.value] }
            try writeManifest(String(decoding: JSONSerialization.data(withJSONObject: ["assets": assets]), as: UTF8.self))
        }
        for id in ids.values { try movie.write(to: paths.videos.appending(path: "\(id).mov")) }
        let store = makeStore()
        #expect(await store.status().downloaded == Set(Catalog.all))

        let families = WallpaperFamily.allCases
        let mix = Dictionary(uniqueKeysWithValues: zip(Phase.allCases, families + [families[0]]).map { ($0, $1.preset[$0]!) })
        for selection in families.map(\.preset) + [mix] {
            for phase in Phase.allCases {
                let wallpaper = Catalog.wallpaper(for: phase, in: selection)
                #expect(wallpaper.id == selection[phase], "no silent fallback")
                _ = try await store.apply(wallpaper)
                #expect(try IndexEditor(data: Data(contentsOf: paths.index)).activeAssetIDs == [ids[wallpaper]!])
                #expect(await store.status().active == wallpaper)
            }
        }
    }

    @Test func catalogDefinitionsAreConsistent() {
        for family in WallpaperFamily.allCases {
            let own = Set(family.wallpapers.map(\.id))
            #expect(Set(family.preset.keys) == Set(Phase.allCases))
            #expect(own.isSuperset(of: family.preset.values), "\(family.rawValue) uses another set's wallpaper")
        }
        #expect(Set(Catalog.all.map(\.id)).count == Catalog.all.count)
        #expect(Catalog.all.allSatisfy { UUID(uuidString: $0.knownAssetID) != nil })
    }

    @Test func sequoiaWithoutEveryDownloadSaysWhichIsMissing() async throws {
        let ids = WallpaperFamily.sequoia.wallpapers
        try movie.write(to: paths.videos.appending(path: "\(ids[0].knownAssetID).mov"))
        let store = makeStore()
        #expect(try await store.apply(ids[0]) == .switched)
        await #expect(throws: WallpaperError.notDownloaded("Sequoia Night")) { try await store.apply(ids[2]) }
        #expect(await store.status().active == ids[0])
    }

    @Test func preservesUnrelatedKeys() async throws {
        let store = makeStore()
        _ = try await store.apply(Phase.day.tahoe)
        let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: paths.index), format: nil) as! [String: Any]
        #expect(Set(plist.keys) == ["AllSpacesAndDisplays", "Displays", "Spaces", "SystemDefault"])
        let linked = (plist["AllSpacesAndDisplays"] as! [String: Any])["Linked"] as! [String: Any]
        #expect((linked["Content"] as! [String: Any])["EncodedOptionValues"] as? Data == Data([1, 2, 3]))
    }

    @Test func activeWallpaperIsNotRewrittenOrRestarted() async throws {
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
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
        let store = makeStore()
        _ = try await store.apply(Phase.day.tahoe)
        #expect(await store.status().active == Phase.day.tahoe)
        let result = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: paths.index), format: nil) as! [String: Any]
        let idle = (result["AllSpacesAndDisplays"] as! [String: Any])["Idle"] as! NSDictionary
        #expect(idle == (try entry(.night)) as NSDictionary)
    }

    @Test func missingVideoChangesNothing() async throws {
        try FileManager.default.removeItem(at: video(.night))
        let store = makeStore()
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.notDownloaded("Tahoe Night")) { try await store.apply(Phase.night.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(await store.status().downloaded == Set([Phase.morning, .day, .evening].map(\.tahoe)))
        #expect(await store.status().videos[Phase.day.tahoe] == video(.day))

        // Empty or cut off: a download that never finished.
        let cutOffVideo = movie + Data([0, 0, 1, 0] + Array("mdat".utf8) + [1, 2, 3, 4, 5, 6, 7, 8])
        for partial in [Data(), movie.dropLast(), movie.prefix(8), Data("not a movie".utf8), cutOffVideo] {
            try partial.write(to: video(.night))
            #expect(await store.status().videos[Phase.night.tahoe] == nil)
        }
        try movie.write(to: video(.night))
        #expect(await store.status().videos[Phase.night.tahoe] != nil)
    }

    @Test(arguments: ["garbage", "unknown", "broken", "section", "linked", "provider", "configuration", "date"])
    func unfamiliarFilesAreRefusedUntouched(kind: String) async throws {
        switch kind {
        case "garbage": try Data("not a plist".utf8).write(to: paths.index)
        case "unknown": try write(["Something": ["New": true]])
        case "broken": try write(["AllSpacesAndDisplays": ["Linked": ["Content": ["Picks": [Any]()]]]])
        default:
            // One field changes type and everything else stays valid, as a macOS update might do.
            var plist = try sample()
            var entry = try entry(.evening)
            var content = entry["Content"] as! [String: Any]
            var choice = (content["Choices"] as! [[String: Any]])[0]
            switch kind {
            case "section": plist["Spaces"] = [Any]()
            case "provider": choice["Provider"] = 7
            case "configuration": choice["Configuration"] = "text"
            default: entry["LastSet"] = "yesterday"
            }
            content["Choices"] = [choice]
            entry["Content"] = content
            plist["SystemDefault"] = ["Linked": kind == "linked" ? "text" : entry] as [String: Any]
            try write(plist)
        }
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.unsupportedLayout) { try await store.apply(Phase.day.tahoe) }
        #expect(await store.status().problem == .unsupportedLayout)
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 0)
    }

    /// Most of the file is familiar and one place isn't. Nothing may change, not even the familiar part.
    @Test(arguments: ["renamed", "missing", "list", "type", "typeless"])
    func partlyUnfamiliarFilesAreRefusedWhole(kind: String) async throws {
        var plist = try sample()
        let entry = try entry(.evening)
        let space: [String: Any] = switch kind {
        case "renamed": ["Combined": entry, "Type": "linked"]
        case "missing": ["Type": "linked"]
        case "list": ["Wallpapers": [entry]]
        case "type": ["Linked": entry, "Type": 3]
        default: ["Combined": entry]
        }
        plist["Spaces"] = ["A": ["Default": space], "B": ["Default": ["Linked": entry, "Type": "linked"] as [String: Any]]]
        try write(plist)
        let original = try Data(contentsOf: paths.index)
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
        await #expect(throws: WallpaperError.unsupportedLayout) { try await store.apply(Phase.day.tahoe) }
        #expect(await store.status().problem == .unsupportedLayout)
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 0)
        #expect(!FileManager.default.fileExists(atPath: paths.backup.path))
    }

    @Test func testsStayOutOfTheAppsLog() {
        #expect(Log.subsystem == "com.Paarth.Walldrift.tests")
    }

    @Test func failedRestartRollsBack() async throws {
        let restarter = FakeRestarter(results: [false, true])
        let store = makeStore(restarter)
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.rolledBack) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 2, "the rollback needs its own restart")
    }

    @Test func failedRollbackRestartIsReported() async throws {
        let store = makeStore(FakeRestarter(results: [false, false]))
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.rollbackFailed) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
    }

    @Test func corruptionDuringRestartRollsBack() async throws {
        let index = paths.index
        let original = try Data(contentsOf: index)
        let isFirst = Mutex(true)
        let store = makeStore(FakeRestarter {
            guard isFirst.withLock({ let was = $0; $0 = false; return was }) else { return }
            try? Data("corrupt".utf8).write(to: index)
        })
        await #expect(throws: WallpaperError.rolledBack) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: index) == original)
    }

    @Test func rollbackThatDoesNotStickIsReported() async throws {
        let index = paths.index
        let store = makeStore(FakeRestarter {
            try? Data("corrupt".utf8).write(to: index)
        })
        await #expect(throws: WallpaperError.rollbackFailed) { try await store.apply(Phase.day.tahoe) }
    }

    @Test func dryRunWritesNothing() async throws {
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
        let original = try Data(contentsOf: paths.index)
        for phase in Phase.allCases { try await store.dryRun(phase.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(!FileManager.default.fileExists(atPath: paths.backup.path))
        #expect(restarter.count == 0)
    }

    @Test func damagedBackupIsRefused() async throws {
        let store = makeStore()
        await #expect(throws: WallpaperError.noBackup) { try await store.restoreBackup() }
        try await store.replaceBackup()
        try Data("bad".utf8).write(to: paths.backup)
        await #expect(throws: WallpaperError.invalidBackup) { try await store.restoreBackup() }
        #expect(await store.status().active == Phase.evening.tahoe)
    }

    @Test func overlappingSwitchesRunOneAtATime() async throws {
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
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
        let store = makeStore(restarter)
        #expect(try await store.apply(Phase.day.tahoe) == .switched)
        let written = try Data(contentsOf: paths.index)
        for _ in 0..<3 { #expect(try await store.apply(Phase.day.tahoe) == .alreadyActive) }
        #expect(restarter.count == 1)
        #expect(try Data(contentsOf: paths.index) == written)
    }

    @Test func missingIndexIsReported() async throws {
        try FileManager.default.removeItem(at: paths.index)
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
        await #expect(throws: WallpaperError.unreadableIndex) { try await store.apply(Phase.day.tahoe) }
        #expect(await store.status().active == nil)
        #expect(!FileManager.default.fileExists(atPath: paths.index.path))
        #expect(!FileManager.default.fileExists(atPath: paths.backup.path))
        #expect(restarter.count == 0)
    }

    @Test(arguments: [true, false])
    func restoreRepairsMissingOrCorruptIndex(isMissing: Bool) async throws {
        let store = makeStore()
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
        let store = makeStore(restarter)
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
            _ = try await makeStore().apply(phase.tahoe)
        }
        #expect(try Data(contentsOf: paths.backup) == original)
    }

    // MARK: Backup checksum

    @Test func backupWithAChangedWallpaperIsRefused() async throws {
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
        _ = try await store.apply(Phase.day.tahoe)
        // Still a perfectly valid settings file, so only the checksum can tell.
        try encode(["AllSpacesAndDisplays": ["Linked": try entry(.night)]]).write(to: paths.backup)
        let current = try Data(contentsOf: paths.index)
        #expect(await store.status().backup == .damaged)
        #expect(await store.status().problem == .invalidBackup)
        await #expect(throws: WallpaperError.invalidBackup) { try await store.apply(Phase.night.tahoe) }
        await #expect(throws: WallpaperError.invalidBackup) { try await store.restoreBackup() }
        #expect(try Data(contentsOf: paths.index) == current)
        #expect(restarter.count == 1)
    }

    @Test func deletedBackupIsNeverReplacedByChangedSettings() async throws {
        let store = makeStore()
        _ = try await store.apply(Phase.day.tahoe)
        try FileManager.default.removeItem(at: paths.backup)
        #expect(await store.status().backup == .missing)
        await #expect(throws: WallpaperError.missingBackup) { try await store.apply(Phase.night.tahoe) }
        #expect(!FileManager.default.fileExists(atPath: paths.backup.path))
        try await store.replaceBackup()
        #expect(try await store.apply(Phase.night.tahoe) == .switched)
    }

    @Test func version1BackupGetsAChecksum() async throws {
        let original = try Data(contentsOf: paths.index)
        try FileManager.default.createDirectory(at: paths.backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try original.write(to: paths.backup)
        let store = makeStore()
        #expect(try await store.apply(Phase.day.tahoe) == .switched)
        #expect(try Data(contentsOf: paths.backup) == original)
        #expect(try Data(contentsOf: paths.backupChecksum) == Data(BackupVault.digest(original).utf8))
    }

    @Test func checksumIsStandardSHA256() {
        #expect(BackupVault.digest(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    // MARK: Failed writes

    @Test(arguments: ["backup", "backupChecksum", "journal", "index"])
    func failedWriteChangesNothing(target: String) async throws {
        let urls = ["backup": paths.backup, "backupChecksum": paths.backupChecksum, "journal": paths.journal, "index": paths.index]
        let restarter = FakeRestarter()
        let store = makeStore(restarter, files: FaultyFiles(failing: urls[target]!))
        let original = try Data(contentsOf: paths.index)
        await #expect(throws: WallpaperError.writeFailed) { try await store.apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: paths.index) == original)
        #expect(restarter.count == 0)
        #expect(!FileManager.default.fileExists(atPath: paths.journal.path))
    }

    @Test func diskWriteIsAllOrNothing() throws {
        let files = DiskFiles()
        let folder = paths.index.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.index.path)
        try files.replace(paths.index, with: Data("new".utf8))
        #expect(try files.read(paths.index) == Data("new".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: paths.index.path)[.posixPermissions] as? Int
        #expect(mode == 0o600, "permissions are kept")

        // A folder that can't be written to stands in for a full or failing disk.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        #expect(throws: (any Error).self) { try files.replace(paths.index, with: Data("lost".utf8)) }
        #expect(try files.read(paths.index) == Data("new".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Index.plist"], "no temporary files stay")
    }

    @Test func wallpaperPickedMeanwhileIsKept() async throws {
        let index = paths.index
        let theirs = try encode(["AllSpacesAndDisplays": ["Linked": try entry(.night)]])
        let restarter = FakeRestarter()
        // Writing the backup is the last step before the settings are read again.
        let files = FaultyFiles { url in if url.lastPathComponent == "Index.backup.sha256" { try? theirs.write(to: index) } }
        await #expect(throws: WallpaperError.changedElsewhere) { try await makeStore(restarter, files: files).apply(Phase.day.tahoe) }
        #expect(try Data(contentsOf: index) == theirs)
        #expect(restarter.count == 0)
    }

    // MARK: Interrupted switches

    @Test func interruptedSwitchRestartsOnceAndKeepsAValidFile() async throws {
        let restarter = FakeRestarter()
        let store = makeStore(restarter)
        try await store.recoverInterruptedSwitch()
        #expect(restarter.count == 0, "nothing to recover")

        let current = try Data(contentsOf: paths.index)
        let leftover = paths.index.deletingLastPathComponent().appending(path: ".Index.plist.walldrift-123")
        try Data("half".utf8).write(to: leftover)
        try DiskFiles().replace(paths.journal, with: encode(["AllSpacesAndDisplays": ["Linked": try entry(.night)]]))
        for _ in 0..<2 { try await store.recoverInterruptedSwitch() }
        #expect(restarter.count == 1)
        #expect(try Data(contentsOf: paths.index) == current)
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
    }

    @Test func interruptedSwitchRepairsABrokenFile() async throws {
        let previous = try Data(contentsOf: paths.index)
        try DiskFiles().replace(paths.journal, with: previous)
        try Data("broken".utf8).write(to: paths.index)
        try await makeStore().recoverInterruptedSwitch()
        #expect(try Data(contentsOf: paths.index) == previous)
    }

    @Test func lateRewriteByMacOSIsStillConfirmed() async throws {
        // The first reads after the restart find a file that's still being written.
        let files = FaultyFiles(unreadableAfterReplace: 2)
        #expect(try await makeStore(files: files).apply(Phase.day.tahoe) == .switched)
    }
}
