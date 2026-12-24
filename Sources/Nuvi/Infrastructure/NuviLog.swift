import os

/// Log lines that can be read back with `log show`: macOS hides whatever `NSLog` prints.
///
/// They are public on this Mac. Never pass dictated text, clipboard contents or field values.
enum NuviLog {
    private static let logger = Logger(subsystem: "com.nuvi.app", category: "session")

    static func write(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }
}
