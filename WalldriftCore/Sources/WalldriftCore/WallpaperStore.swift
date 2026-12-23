import Foundation

public struct WallpaperPaths: Sendable {
    public let index: URL
    public let manifest: URL
    public let videos: URL
    public let thumbnails: URL
    public let backup: URL
    public let backupChecksum: URL
    /// The previous settings, kept only while a switch is in progress.
    public let journal: URL

    /// There is deliberately no default: tests must pass a throwaway folder.
    public init(wallpaperRoot: URL, backupFolder: URL) {
        index = wallpaperRoot.appending(path: "Store/Index.plist")
        manifest = wallpaperRoot.appending(path: "aerials/manifest/entries.json")
        videos = wallpaperRoot.appending(path: "aerials/videos")
        thumbnails = wallpaperRoot.appending(path: "aerials/thumbnails")
        backup = backupFolder.appending(path: "Index.backup.plist")
        backupChecksum = backupFolder.appending(path: "Index.backup.sha256")
        journal = backupFolder.appending(path: "Switch.journal.plist")
    }
}

public enum SwitchOutcome: Equatable, Sendable {
    case switched, alreadyActive
}

/// Steps after the new settings are written.
public enum SwitchStage: Sendable {
    case verifying, rollingBack
}

public struct StoreStatus: Equatable, Sendable {
    /// Nil when something outside the catalog is showing.
    public var active: Wallpaper?
    /// Only fully downloaded videos.
    public var videos: [Wallpaper: URL] = [:]
    public var downloaded: Set<Wallpaper> { Set(videos.keys) }
    public var thumbnails: [Wallpaper: URL] = [:]
    public var backup = BackupHealth.none
    /// Anything that would stop every switch. Nothing is written while this is set.
    public var problem: WallpaperError?

    public init() {}
}

public actor WallpaperStore {
    public typealias Progress = @Sendable (SwitchStage) async -> Void

    public let paths: WallpaperPaths
    private let restarter: any WallpaperRestarting
    private let files: any FileAccess
    private let clock: any WallClock
    private let vault: BackupVault
    private var library: AssetLibrary
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(paths: WallpaperPaths, restarter: any WallpaperRestarting, sentinel: any BackupSentinel,
                files: any FileAccess = DiskFiles(), clock: any WallClock = SystemClock()) {
        self.paths = paths
        self.restarter = restarter
        self.files = files
        self.clock = clock
        vault = BackupVault(backup: paths.backup, checksum: paths.backupChecksum, files: files, sentinel: sentinel)
        library = AssetLibrary(paths: paths, files: files)
    }

    // MARK: Reading

    public func status() -> StoreStatus {
        var status = StoreStatus()
        var active: Set<String> = []
        do { active = try readIndex().editor.activeAssetIDs } catch { status.problem = error as? WallpaperError }
        for wallpaper in Catalog.all {
            // Pictures are harmless, so they may use the known ID when Apple's list can't be read.
            let id = try? library.assetID(for: wallpaper)
            status.thumbnails[wallpaper] = library.thumbnail(id ?? wallpaper.knownAssetID)
            guard let id else { continue }
            status.videos[wallpaper] = library.video(id)
            if active == [id] { status.active = wallpaper }
        }
        status.backup = vault.health
        if status.problem == nil {
            status.problem = library.manifest() == .unfamiliar ? .unsupportedManifest : status.backup.problem
        }
        return status
    }

    /// Runs every check a real switch runs, in memory only. Writes nothing and restarts nothing.
    public func dryRun(_ wallpaper: Wallpaper) throws {
        _ = try preparedChange(for: wallpaper)
    }

    // MARK: Writing

    public func apply(_ wallpaper: Wallpaper, progress: Progress = { _ in }) async throws -> SwitchOutcome {
        await acquire()
        defer { release() }
        guard let change = try preparedChange(for: wallpaper) else { return .alreadyActive }
        try vault.prepare(original: change.original)
        try await commit(change.updated, replacing: change.original, progress: progress)
        return .switched
    }

    public func restoreBackup(progress: Progress = { _ in }) async throws {
        await acquire()
        defer { release() }
        let backup = try vault.read()
        // A missing or damaged settings file is exactly when a restore matters most.
        let original = try? files.read(paths.index)
        guard original != backup else { return }
        try await commit(backup, replacing: original, progress: progress)
    }

    /// Replaces the saved backup with the current settings.
    public func replaceBackup() async throws {
        await acquire()
        defer { release() }
        try vault.write(readIndex().data)
    }

    /// Finishes a switch that was cut short because the app was killed or the Mac lost power.
    /// Otherwise the settings file and the desktop could disagree until the next login.
    public func recoverInterruptedSwitch() async throws {
        await acquire()
        defer { release() }
        files.removeLeftovers(of: paths.index)
        vault.rememberExistingBackup()
        guard let previous = try? files.read(paths.journal) else { return }
        // Removed first, so a crash here can't turn into a restart at every launch.
        try? files.remove(paths.journal)
        Log.store.notice("Recovering an interrupted switch")
        if (try? readIndex()) == nil {
            guard (try? IndexEditor(data: previous)) != nil, (try? await writeAndConfirm(previous)) == true
            else { throw WallpaperError.rollbackFailed }
        } else {
            _ = await restarter.restart()
        }
    }

    private func readIndex() throws -> (data: Data, editor: IndexEditor) {
        guard let data = try? files.read(paths.index) else { throw WallpaperError.unreadableIndex }
        return (data, try IndexEditor(data: data))
    }

    /// Returns nil if the wallpaper is already active.
    private func preparedChange(for wallpaper: Wallpaper) throws -> (original: Data, updated: Data)? {
        var (original, editor) = try readIndex()
        let id = try library.assetID(for: wallpaper)
        guard library.video(id) != nil else { throw WallpaperError.notDownloaded(wallpaper.name) }
        if editor.activeAssetIDs == [id] { return nil }
        // Never change anything while the only way back is damaged or gone.
        if let problem = vault.health.problem { throw problem }
        try editor.setAsset(id, at: clock.now)
        let updated = try editor.serialized()
        guard try IndexEditor(data: updated).activeAssetIDs == [id] else { throw WallpaperError.unsupportedLayout }
        return (original, updated)
    }

    /// Writes, restarts, then checks the result. Puts the old file back on failure.
    private func commit(_ data: Data, replacing original: Data?, progress: Progress) async throws {
        if let original {
            // Someone may have picked a wallpaper in System Settings since the file was read.
            let current = try? files.read(paths.index)
            if current != original {
                let picked = current.flatMap { try? IndexEditor(data: $0).activeAssetIDs }
                let isSame = picked == nil || picked == (try? IndexEditor(data: original).activeAssetIDs)
                throw isSame ? WallpaperError.settingsBusy : .changedElsewhere
            }
            do { try files.replace(paths.journal, with: original) } catch { throw WallpaperError.writeFailed }
        }
        defer { try? files.remove(paths.journal) }

        do {
            if try await writeAndConfirm(data, progress: progress) { return }
        } catch {
            Log.store.error("Couldn’t write the wallpaper settings: \(error.localizedDescription, privacy: .private)")
            throw WallpaperError.writeFailed
        }
        // A third wallpaper means someone picked it during the switch. Undoing that would undo their choice.
        if wasPickedElsewhere(notIn: [data, original]) { throw WallpaperError.changedElsewhere }
        Log.store.error("Switch failed verification, rolling back")
        await progress(.rollingBack)
        guard let original, (try? await writeAndConfirm(original)) == true else {
            Log.store.fault("Rollback failed")
            throw WallpaperError.rollbackFailed
        }
        throw WallpaperError.rolledBack
    }

    /// True once the wallpaper process has restarted and the file still holds the same wallpapers.
    private func writeAndConfirm(_ data: Data, progress: Progress = { _ in }) async throws -> Bool {
        try files.replace(paths.index, with: data)
        guard await restarter.restart() else { return false }
        await progress(.verifying)
        for attempt in 0..<4 {
            if attempt > 0 { await clock.sleep(until: clock.now.addingTimeInterval(0.5)) }
            if holds(data) { return true }
        }
        return false
    }

    /// True when the file is readable and shows wallpapers that none of `versions` has.
    private func wasPickedElsewhere(notIn versions: [Data?]) -> Bool {
        guard let current = try? readIndex().editor.activeAssetIDs else { return false }
        return !versions.contains { $0.flatMap { try? IndexEditor(data: $0).activeAssetIDs } == current }
    }

    /// macOS may rewrite the file, so this compares the wallpapers rather than the bytes.
    private func holds(_ data: Data) -> Bool {
        guard let written = try? files.read(paths.index) else { return false }
        if written == data { return true }
        guard let expected = try? IndexEditor(data: data).activeAssetIDs else { return false }
        return (try? IndexEditor(data: written).activeAssetIDs) == expected
    }

    // Actors are re-entrant across `await`, so writes take an explicit turn.
    private func acquire() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            isBusy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
