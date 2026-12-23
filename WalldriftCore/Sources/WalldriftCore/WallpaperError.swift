import Foundation

public enum WallpaperError: LocalizedError, Equatable, Sendable {
    case unreadableIndex
    case unsupportedLayout
    case unsupportedManifest
    case notInManifest(String)
    case notDownloaded(String)
    case noBackup
    case invalidBackup
    case missingBackup
    case writeFailed
    /// Someone picked another wallpaper while a switch was being prepared.
    case changedElsewhere
    /// macOS was writing the file, but the wallpapers are the same. Worth another try soon.
    case settingsBusy
    case rolledBack
    case rollbackFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableIndex: "The macOS wallpaper settings file couldn’t be read. Nothing was changed."
        case .unsupportedLayout: "The macOS wallpaper settings have an unfamiliar layout, perhaps after an update. Nothing was changed."
        case .unsupportedManifest: "Apple’s wallpaper list has an unfamiliar layout, perhaps after an update. Nothing was changed."
        case .notInManifest(let name): "\(name) is no longer in Apple’s wallpaper list. Choose another wallpaper in Settings."
        case .notDownloaded(let name): "\(name) isn’t downloaded. Nothing was changed."
        case .noBackup: "There is no backup to restore."
        case .invalidBackup: "The backup is damaged, so nothing was changed. Use Replace Backup in Settings to save a new one."
        case .missingBackup: "The backup is missing, so nothing was changed. Use Replace Backup in Settings to save a new one."
        case .writeFailed: "The change couldn’t be saved. Nothing was changed. Check that your Mac has free space."
        case .changedElsewhere: "The wallpaper settings changed at the same moment, so Walldrift left them alone."
        case .settingsBusy: "macOS was updating the wallpaper settings, so nothing was changed."
        case .rolledBack: "macOS didn’t accept the change, so your previous wallpaper settings were put back."
        case .rollbackFailed: "The change failed and couldn’t be undone automatically. Choose a wallpaper in System Settings."
        }
    }

    /// Problems with the files themselves. Found by reading, so checking again is free.
    var isAboutFiles: Bool {
        switch self {
        case .unreadableIndex, .unsupportedLayout, .unsupportedManifest, .invalidBackup, .missingBackup: true
        default: false
        }
    }

    /// The wallpaper process was restarted and the change still failed. Repeating this makes the desktop flicker.
    public var countsAsFailedSwitch: Bool { self == .rolledBack || self == .rollbackFailed }

    /// A short name for logs and diagnostics.
    public var code: String { String(describing: self).prefix { $0 != "(" }.description }
}
