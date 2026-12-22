import Foundation

public struct WallpaperPaths: Sendable {
    public let index: URL
    public let manifest: URL
    public let videos: URL
    public let thumbnails: URL
    public let backup: URL

    /// There is deliberately no default: tests must pass a throwaway folder.
    public init(wallpaperRoot: URL, backupFolder: URL) {
        index = wallpaperRoot.appending(path: "Store/Index.plist")
        manifest = wallpaperRoot.appending(path: "aerials/manifest/entries.json")
        videos = wallpaperRoot.appending(path: "aerials/videos")
        thumbnails = wallpaperRoot.appending(path: "aerials/thumbnails")
        backup = backupFolder.appending(path: "Index.backup.plist")
    }
}

/// Restarts the process that draws the wallpaper. The real one lives in the app target,
/// so nothing in this package can touch a running system process.
public protocol WallpaperRestarting: Sendable {
    /// Returns true once a fresh wallpaper process is running.
    func restart() async -> Bool
}

public enum WallpaperError: LocalizedError, Equatable {
    case unreadableIndex
    case unsupportedLayout
    case notDownloaded(String)
    case noBackup
    case invalidBackup
    case rolledBack
    case rollbackFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableIndex: "The macOS wallpaper settings file couldn’t be read. Nothing was changed."
        case .unsupportedLayout: "The macOS wallpaper settings have an unfamiliar layout. Nothing was changed."
        case .notDownloaded(let name): "\(name) isn’t downloaded. Nothing was changed."
        case .noBackup: "There is no backup to restore."
        case .invalidBackup: "The backup is damaged. Nothing was changed."
        case .rolledBack: "macOS didn’t accept the change, so your previous wallpaper settings were put back."
        case .rollbackFailed: "The change failed and couldn’t be undone automatically. Choose a wallpaper in System Settings."
        }
    }
}

public enum SwitchOutcome: Equatable, Sendable {
    case switched, alreadyActive
}

public struct StoreStatus: Equatable, Sendable {
    /// Nil when something outside the catalog is showing.
    public var active: Wallpaper?
    public var downloaded: Set<Wallpaper> = []
    public var thumbnails: [Wallpaper: URL] = [:]
    public var backupDate: Date?

    public init() {}
}

public actor WallpaperStore {
    public let paths: WallpaperPaths
    private let restarter: any WallpaperRestarting
    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(paths: WallpaperPaths, restarter: any WallpaperRestarting) {
        self.paths = paths
        self.restarter = restarter
    }

    // MARK: Reading

    public func status() -> StoreStatus {
        let ids = assetIDs()
        var status = StoreStatus()
        status.downloaded = Set(Catalog.all.filter { isDownloaded(ids[$0]!) })
        for wallpaper in Catalog.all {
            let file = paths.thumbnails.appending(path: "\(ids[wallpaper]!).png")
            if FileManager.default.fileExists(atPath: file.path) { status.thumbnails[wallpaper] = file }
        }
        if let data = try? Data(contentsOf: paths.index),
           let active = try? IndexEditor(data: data).activeAssetIDs, active.count == 1 {
            status.active = Catalog.all.first { ids[$0] == active.first }
        }
        status.backupDate = (try? FileManager.default.attributesOfItem(atPath: paths.backup.path))?[.modificationDate] as? Date
        return status
    }

    public func assetIDs() -> [Wallpaper: String] {
        struct Manifest: Decodable {
            struct Asset: Decodable {
                let id: String
                let shotID: String?
            }
            let assets: [Asset]
        }
        let assets = (try? Data(contentsOf: paths.manifest))
            .flatMap { try? JSONDecoder().decode(Manifest.self, from: $0) }?.assets ?? []
        return Dictionary(uniqueKeysWithValues: Catalog.all.map { wallpaper in
            (wallpaper, assets.first { $0.shotID == wallpaper.id }?.id ?? wallpaper.knownAssetID)
        })
    }

    private func isDownloaded(_ id: String) -> Bool {
        let file = paths.videos.appending(path: "\(id).mov")
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
        return size > 0
    }

    /// Runs every check a real switch runs, in memory only. Writes nothing and restarts nothing.
    public func dryRun(_ wallpaper: Wallpaper) throws {
        _ = try preparedChange(for: wallpaper)
    }

    // MARK: Writing

    public func apply(_ wallpaper: Wallpaper) async throws -> SwitchOutcome {
        await acquire()
        defer { release() }
        guard let change = try preparedChange(for: wallpaper) else { return .alreadyActive }
        try createBackupIfNeeded(from: change.original)
        try await commit(change.updated, replacing: change.original)
        return .switched
    }

    public func restoreBackup() async throws {
        await acquire()
        defer { release() }
        guard let backup = try? Data(contentsOf: paths.backup) else { throw WallpaperError.noBackup }
        guard (try? IndexEditor(data: backup)) != nil else { throw WallpaperError.invalidBackup }
        guard let original = try? Data(contentsOf: paths.index) else { throw WallpaperError.unreadableIndex }
        guard original != backup else { return }
        try await commit(backup, replacing: original)
    }

    /// Replaces the saved backup with the current settings.
    public func replaceBackup() async throws {
        await acquire()
        defer { release() }
        guard let data = try? Data(contentsOf: paths.index) else { throw WallpaperError.unreadableIndex }
        _ = try IndexEditor(data: data)
        try writeBackup(data)
    }

    /// Returns nil if the wallpaper is already active.
    private func preparedChange(for wallpaper: Wallpaper) throws -> (original: Data, updated: Data)? {
        guard let original = try? Data(contentsOf: paths.index) else { throw WallpaperError.unreadableIndex }
        let id = assetIDs()[wallpaper]!
        guard isDownloaded(id) else { throw WallpaperError.notDownloaded(wallpaper.name) }
        var editor = try IndexEditor(data: original)
        if editor.activeAssetIDs == [id] { return nil }
        try editor.setAsset(id)
        let updated = try editor.serialized()
        guard try IndexEditor(data: updated).activeAssetIDs == [id] else { throw WallpaperError.unsupportedLayout }
        return (original, updated)
    }

    /// Writes atomically, restarts, then checks the result. Puts the old file back on failure.
    private func commit(_ data: Data, replacing original: Data) async throws {
        let expected = try IndexEditor(data: data).activeAssetIDs
        try data.write(to: paths.index, options: .atomic)
        if await restarter.restart(),
           let written = try? Data(contentsOf: paths.index),
           (try? IndexEditor(data: written).activeAssetIDs) == expected {
            return
        }
        do {
            try original.write(to: paths.index, options: .atomic)
        } catch {
            throw WallpaperError.rollbackFailed
        }
        guard await restarter.restart() else { throw WallpaperError.rollbackFailed }
        throw WallpaperError.rolledBack
    }

    private func createBackupIfNeeded(from data: Data) throws {
        guard !FileManager.default.fileExists(atPath: paths.backup.path) else { return }
        try writeBackup(data)
    }

    private func writeBackup(_ data: Data) throws {
        try FileManager.default.createDirectory(
            at: paths.backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: paths.backup, options: .atomic)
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
