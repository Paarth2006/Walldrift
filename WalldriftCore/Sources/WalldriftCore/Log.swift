import os

/// Unified logging. Read it with:
/// `log show --last 1d --predicate 'subsystem == "com.Paarth.Walldrift"'`
public enum Log {
    private static let subsystem = "com.Paarth.Walldrift"

    public static let store = Logger(subsystem: subsystem, category: "store")
    public static let engine = Logger(subsystem: subsystem, category: "engine")
    public static let app = Logger(subsystem: subsystem, category: "app")
}
