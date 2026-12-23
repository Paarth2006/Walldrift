import Foundation

/// Finds Apple's wallpapers on disk: their asset IDs, videos and thumbnails.
struct AssetLibrary {
    enum Manifest: Equatable {
        /// Asset ID for each `shotID`.
        case known([String: String])
        case missing
        case unfamiliar
    }

    let paths: WallpaperPaths
    let files: any FileAccess
    // Both files are large and rarely change, so results are kept until the file does.
    private var manifestCache: (info: FileInfo, manifest: Manifest)?
    private var movieCache: [URL: (info: FileInfo, isComplete: Bool)] = [:]

    init(paths: WallpaperPaths, files: any FileAccess) {
        self.paths = paths
        self.files = files
    }

    mutating func manifest() -> Manifest {
        guard let info = files.info(paths.manifest) else { return .missing }
        if let manifestCache, manifestCache.info == info { return manifestCache.manifest }
        let manifest = (try? files.read(paths.manifest)).map(Self.parse) ?? .unfamiliar
        manifestCache = (info, manifest)
        return manifest
    }

    /// One odd entry is skipped, but a file with no usable entries is unfamiliar.
    private static func parse(_ data: Data) -> Manifest {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let assets = root["assets"] as? [[String: Any]] else { return .unfamiliar }
        var ids: [String: String] = [:]
        for asset in assets {
            guard let shot = asset["shotID"] as? String, let id = asset["id"] as? String,
                  // The ID becomes a file name.
                  !id.isEmpty, !id.contains("/"), !id.hasPrefix("."), ids[shot] == nil else { continue }
            ids[shot] = id
        }
        return ids.isEmpty ? .unfamiliar : .known(ids)
    }

    /// The known ID is only a stand-in for a missing manifest. If Apple's list is there and doesn't
    /// have the wallpaper, or can't be understood, guessing could leave the desktop blank.
    mutating func assetID(for wallpaper: Wallpaper) throws -> String {
        switch manifest() {
        case .known(let ids):
            guard let id = ids[wallpaper.id] else { throw WallpaperError.notInManifest(wallpaper.name) }
            return id
        case .missing: return wallpaper.knownAssetID
        case .unfamiliar: throw WallpaperError.unsupportedManifest
        }
    }

    /// Nil unless the whole video is there.
    mutating func video(_ id: String) -> URL? {
        let url = paths.videos.appending(path: "\(id).mov")
        guard let info = files.info(url), info.size > 0 else { return nil }
        if let known = movieCache[url], known.info == info { return known.isComplete ? url : nil }
        let isComplete = files.isCompleteMovie(url)
        movieCache[url] = (info, isComplete)
        return isComplete ? url : nil
    }

    func thumbnail(_ id: String) -> URL? {
        let url = paths.thumbnails.appending(path: "\(id).png")
        return files.info(url) == nil ? nil : url
    }
}
