import Foundation

// Everything the core needs from the outside world, so tests can replace all of it.

public protocol WallClock: Sendable {
    var now: Date { get }
    var calendar: Calendar { get }
    /// Returns early when the task is cancelled.
    func sleep(until date: Date) async
}

public struct SystemClock: WallClock {
    public init() {}
    public var now: Date { .now }
    public var calendar: Calendar { .current }

    public func sleep(until date: Date) async {
        // Keeps counting while the Mac sleeps.
        try? await Task.sleep(for: .seconds(max(date.timeIntervalSinceNow, 0)), tolerance: .seconds(1))
    }
}

/// Restarts the process that draws the wallpaper. The real one lives in the app target,
/// so nothing in this package can touch a running system process.
public protocol WallpaperRestarting: Sendable {
    /// Returns true once a fresh wallpaper process is running.
    func restart() async -> Bool
}

/// Where settings are remembered between launches.
public protocol KeyValueStoring: AnyObject {
    func data(forKey key: String) -> Data?
    func bool(forKey key: String) -> Bool
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: KeyValueStoring {}

/// Remembers, away from the backup itself, that a backup was made. Without it, deleting the backup
/// and its checksum together would look like a first launch.
public protocol BackupSentinel: Sendable {
    var backupEverCreated: Bool { get }
    func rememberBackup()
}

/// Kept in the app's own settings.
public struct DefaultsBackupSentinel: BackupSentinel {
    private static let key = "backupEverCreated"

    public init() {}
    public var backupEverCreated: Bool { UserDefaults.standard.bool(forKey: Self.key) }
    public func rememberBackup() { UserDefaults.standard.set(true, forKey: Self.key) }
}

public struct FileInfo: Equatable, Sendable {
    public let size: Int
    public let modified: Date

    public init(size: Int, modified: Date) {
        self.size = size
        self.modified = modified
    }
}

public protocol FileAccess: Sendable {
    func read(_ url: URL) throws -> Data
    /// Nil when there is no file.
    func info(_ url: URL) -> FileInfo?
    /// All or nothing: on failure the old file is still there, unchanged.
    func replace(_ url: URL, with data: Data) throws
    func remove(_ url: URL) throws
    /// Deletes temporary files left behind if the app was killed during `replace`.
    func removeLeftovers(of url: URL)
    /// False for a download that stopped partway.
    func isCompleteMovie(_ url: URL) -> Bool
}

public struct DiskFiles: FileAccess {
    public init() {}

    public func read(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    public func info(_ url: URL) -> FileInfo? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date
        else { return nil }
        return FileInfo(size: size, modified: modified)
    }

    public func remove(_ url: URL) throws { try FileManager.default.removeItem(at: url) }

    /// Writes a sibling file, flushes it to the disk, reads it back, then renames it into place.
    public func replace(_ url: URL, with data: Data) throws {
        let target = url.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let temporary = folder.appending(path: Self.prefix(for: target) + UUID().uuidString)
        let mode = (try? FileManager.default.attributesOfItem(atPath: target.path))?[.posixPermissions] as? Int ?? 0o644
        let file = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Self.posixError() }
        do {
            let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            guard fchmod(file, mode_t(mode)) == 0 else { throw Self.posixError() }
            // F_FULLFSYNC reaches the disk itself. Some volumes only support fsync.
            guard fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 else { throw Self.posixError() }
            try handle.close()
            guard try Data(contentsOf: temporary) == data else { throw CocoaError(.fileWriteUnknown) }
            guard rename(temporary.path, target.path) == 0 else { throw Self.posixError() }
        } catch {
            unlink(temporary.path)
            throw error
        }
        // Makes the rename itself durable.
        let directory = open(folder.path, O_RDONLY | O_CLOEXEC)
        if directory >= 0 {
            fsync(directory)
            close(directory)
        }
    }

    public func removeLeftovers(of url: URL) {
        let target = url.resolvingSymlinksInPath()
        let folder = target.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(Self.prefix(for: target)) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// Walks the top-level boxes of a QuickTime file. A cut-off download ends in the middle of
    /// one or has no index ("moov"). Reads a few bytes per box, never the video itself.
    public func isCompleteMovie(_ url: URL) -> Bool {
        guard let size = info(url)?.size, size > 0, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var offset = 0
        var hasIndex = false
        while offset < size {
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let header = try? handle.read(upToCount: 16), header.count >= 8 else { return false }
            let bytes = [UInt8](header)
            func number(_ range: Range<Int>) -> UInt64 { bytes[range].reduce(0) { $0 << 8 | UInt64($1) } }
            var length = number(0..<4)
            if length == 0 { length = UInt64(size - offset) }  // Runs to the end of the file.
            if length == 1 {
                guard bytes.count == 16 else { return false }
                length = number(8..<16)
            }
            guard length >= 8, length <= UInt64(size - offset) else { return false }
            if bytes[4..<8].elementsEqual("moov".utf8) { hasIndex = true }
            offset += Int(length)
        }
        return hasIndex
    }

    private static func prefix(for url: URL) -> String { ".\(url.lastPathComponent).walldrift-" }
    private static func posixError() -> any Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
