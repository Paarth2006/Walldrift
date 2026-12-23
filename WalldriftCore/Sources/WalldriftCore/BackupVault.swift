import CryptoKit
import Foundation

public enum BackupHealth: Equatable, Sendable {
    /// Nothing has been switched yet.
    case none
    case intact(Date)
    case damaged
    /// There was a backup, and it's gone.
    case missing

    var problem: WallpaperError? {
        switch self {
        case .none, .intact: nil
        case .damaged: .invalidBackup
        case .missing: .missingBackup
        }
    }
}

/// The settings from before Walldrift's first change, with a SHA-256 checksum beside them.
struct BackupVault {
    let backup: URL
    let checksum: URL
    let files: any FileAccess

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    var health: BackupHealth {
        guard let info = files.info(backup) else { return files.info(checksum) == nil ? .none : .missing }
        return (try? read()) == nil ? .damaged : .intact(info.modified)
    }

    func read() throws -> Data {
        guard files.info(backup) != nil else {
            throw files.info(checksum) == nil ? WallpaperError.noBackup : .missingBackup
        }
        guard let data = try? files.read(backup), (try? IndexEditor(data: data)) != nil else { throw WallpaperError.invalidBackup }
        // Version 1.0 saved no checksum. `prepare` adds one before the next change.
        guard files.info(checksum) != nil else { return data }
        guard let saved = try? files.read(checksum), saved == Data(Self.digest(data).utf8) else { throw WallpaperError.invalidBackup }
        return data
    }

    /// Makes sure an intact backup with a checksum exists. Throws rather than carry on without one.
    func prepare(original: Data) throws {
        if case .none = health { return try write(original) }
        let data = try read()
        if files.info(checksum) == nil { try save(Data(Self.digest(data).utf8), to: checksum) }
    }

    func write(_ data: Data) throws {
        try save(data, to: backup)
        try save(Data(Self.digest(data).utf8), to: checksum)
    }

    private func save(_ data: Data, to url: URL) throws {
        do { try files.replace(url, with: data) } catch { throw WallpaperError.writeFailed }
    }
}
