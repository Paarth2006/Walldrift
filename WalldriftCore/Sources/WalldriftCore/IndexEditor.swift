import Foundation

/// Reads and edits Apple's wallpaper `Index.plist`.
///
/// Every place a wallpaper is stored (all Spaces, each display, each Space, system default)
/// is a dictionary holding either "Linked" (wallpaper and screen saver together) or
/// "Desktop" plus "Idle". Only "Linked" and "Desktop" are edited, so a separate screen
/// saver is left alone. Anything unrecognised is an error rather than a guess.
struct IndexEditor {
    private static let provider = "com.apple.wallpaper.choice.aerials"
    private static let desktopKeys: Set<String> = ["Linked", "Desktop"]

    private static let sections = ["AllSpacesAndDisplays", "SystemDefault", "Spaces", "Displays"]

    private var root: [String: Any]
    /// One entry per stored wallpaper. Nil means something other than an aerial.
    private(set) var assets: [String?] = []

    /// Asset IDs in use. A wallpaper that isn't an aerial shows up as an empty string.
    var activeAssetIDs: Set<String> { Set(assets.map { $0 ?? "" }) }

    init(data: Data) throws {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              root["AllSpacesAndDisplays"] is [String: Any] || root["SystemDefault"] is [String: Any],
              // Every section holding wallpapers must still be a dictionary.
              Self.sections.allSatisfy({ root[$0] == nil || root[$0] is [String: Any] })
        else { throw WallpaperError.unsupportedLayout }
        self.root = root
        _ = try visit(root, newAsset: nil)
        guard !assets.isEmpty else { throw WallpaperError.unsupportedLayout }
    }

    mutating func setAsset(_ id: String, at date: Date) throws {
        let configuration = try PropertyListSerialization.data(
            fromPropertyList: ["assetID": id], format: .binary, options: 0)
        assets = []
        root = try visit(root, newAsset: (configuration, date))
    }

    func serialized() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
    }

    private mutating func visit(_ node: [String: Any], newAsset: (configuration: Data, date: Date)?) throws -> [String: Any] {
        var node = node
        for (key, value) in node where key != "Idle" {
            guard let child = value as? [String: Any] else {
                if Self.desktopKeys.contains(key) { throw WallpaperError.unsupportedLayout }
                continue
            }
            node[key] = Self.desktopKeys.contains(key)
                ? try edit(child, newAsset: newAsset)
                : try visit(child, newAsset: newAsset)
        }
        return node
    }

    private mutating func edit(_ entry: [String: Any], newAsset: (configuration: Data, date: Date)?) throws -> [String: Any] {
        guard var content = entry["Content"] as? [String: Any],
              let choices = content["Choices"] as? [[String: Any]], !choices.isEmpty,
              // The fields about to be written must still have the types macOS uses for them.
              choices.allSatisfy({
                  $0["Provider"] is String && ($0["Configuration"] == nil || $0["Configuration"] is Data)
                      && ($0["Files"] == nil || $0["Files"] is [Any])
              }),
              ["LastSet", "LastUse"].allSatisfy({ entry[$0] == nil || entry[$0] is Date })
        else { throw WallpaperError.unsupportedLayout }

        guard let newAsset else {
            assets.append(Self.assetID(in: choices, shuffle: content["Shuffle"]))
            return entry
        }
        let choice: [String: Any] = ["Configuration": newAsset.configuration, "Files": [Any](), "Provider": Self.provider]
        content["Choices"] = [choice]
        content["Shuffle"] = "$null"
        assets.append(Self.assetID(in: [choice], shuffle: "$null"))

        var entry = entry
        entry["Content"] = content
        entry["LastSet"] = newAsset.date
        entry["LastUse"] = newAsset.date
        return entry
    }

    private static func assetID(in choices: [[String: Any]], shuffle: Any?) -> String? {
        guard choices.count == 1, choices[0]["Provider"] as? String == provider,
              shuffle == nil || shuffle as? String == "$null",
              let data = choices[0]["Configuration"] as? Data,
              let configuration = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return configuration["assetID"] as? String
    }
}
