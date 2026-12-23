import Foundation
import os

/// Unified logging. Read it with:
/// `log show --last 1d --predicate 'subsystem == "com.Paarth.Walldrift"'`
public enum Log {
    private static let appID = "com.Paarth.Walldrift"
    /// Tests run in another process, so their events stay out of the app's log.
    static let subsystem = Bundle.main.bundleIdentifier == appID ? appID : appID + ".tests"

    public static let store = Logger(subsystem: subsystem, category: "store")
    public static let engine = Logger(subsystem: subsystem, category: "engine")
    public static let app = Logger(subsystem: subsystem, category: "app")
}
