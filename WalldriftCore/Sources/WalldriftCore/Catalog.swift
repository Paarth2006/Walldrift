/// One of Apple's built-in live wallpapers.
public struct Wallpaper: Hashable, Sendable, Identifiable {
    /// Apple's `shotID`, which is stable and doesn't depend on language.
    public let id: String
    public let name: String
    /// Asset ID on macOS 27.3.1. Used when Apple's manifest can't be read.
    public let knownAssetID: String
}

public enum WallpaperFamily: String, CaseIterable, Sendable, Identifiable {
    case tahoe = "Tahoe"
    case goldenGate = "Golden Gate"
    case sequoia = "Sequoia"

    public var id: String { rawValue }

    public var wallpapers: [Wallpaper] {
        switch self {
        case .tahoe: [
            Wallpaper(id: "TA_L_001", name: "Tahoe Morning", knownAssetID: "B2FC91ED-6891-4DEB-85A1-268B2B4160B6"),
            Wallpaper(id: "TA_L_002", name: "Tahoe Day", knownAssetID: "4C108785-A7BA-422E-9C79-B0129F1D5550"),
            Wallpaper(id: "TA_D_001", name: "Tahoe Evening", knownAssetID: "52ACB9B8-75FC-4516-BC60-4550CFF3B661"),
            Wallpaper(id: "TA_D_002", name: "Tahoe Night", knownAssetID: "CF6347E2-4F81-4410-8892-4830991B6C5A"),
        ]
        case .goldenGate: [
            Wallpaper(id: "GG_A_DAY", name: "Golden Gate Day", knownAssetID: "6511D2B5-E185-4886-9505-B4004E920D27"),
            Wallpaper(id: "GG_A_SUNSET", name: "Golden Gate Sunset", knownAssetID: "4207734D-74FE-4F92-B5E1-6EC8DEE24A15"),
            Wallpaper(id: "GG_A_EVENING", name: "Golden Gate Evening", knownAssetID: "3FD9FD5C-6DC5-4362-9932-4087C942F1C5"),
            Wallpaper(id: "GG_A_NIGHT", name: "Golden Gate Night", knownAssetID: "86E89C23-C39B-44C8-A985-E56EEA6456FE"),
        ]
        case .sequoia: [
            Wallpaper(id: "A007_C0001", name: "Sequoia Sunrise", knownAssetID: "6D6834A4-2F0F-479A-B053-7D4DC5CB8EB7"),
            Wallpaper(id: "A010_C0005", name: "Sequoia Morning", knownAssetID: "F88CDF4A-9681-4D1F-88FE-34F1A3C6A62B"),
            Wallpaper(id: "A018_C0002", name: "Sequoia Night", knownAssetID: "97C3047F-ED39-472C-9778-CABF25D8682D"),
        ]
        }
    }

    /// Wallpaper IDs for each phase. Families without a match for every phase reuse one.
    public var preset: [Phase: String] {
        switch self {
        case .tahoe: [.morning: "TA_L_001", .day: "TA_L_002", .evening: "TA_D_001", .night: "TA_D_002"]
        case .goldenGate: [.morning: "GG_A_DAY", .day: "GG_A_DAY", .evening: "GG_A_SUNSET", .night: "GG_A_NIGHT"]
        case .sequoia: [.morning: "A007_C0001", .day: "A010_C0005", .evening: "A018_C0002", .night: "A018_C0002"]
        }
    }
}

public enum Catalog {
    public static let all = WallpaperFamily.allCases.flatMap(\.wallpapers)

    public static func wallpaper(id: String?) -> Wallpaper? {
        all.first { $0.id == id }
    }

    /// The wallpaper chosen for a phase, falling back to Tahoe if the saved choice is unknown.
    public static func wallpaper(for phase: Phase, in selection: [Phase: String]) -> Wallpaper {
        wallpaper(id: selection[phase]) ?? wallpaper(id: WallpaperFamily.tahoe.preset[phase])!
    }
}
