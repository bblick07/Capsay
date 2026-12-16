import os

/// Timings and errors only. Dictated text is never logged.
enum Log {
    private static let subsystem = "local.capsay.app"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let keys = Logger(subsystem: subsystem, category: "keys")
    static let audio = Logger(subsystem: subsystem, category: "audio")
    static let pipeline = Logger(subsystem: subsystem, category: "pipeline")
}
