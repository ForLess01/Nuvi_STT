import Foundation

/// Time shown while Nuvi listens. A limit counts down and then ends the dictation.
public enum ListeningTimer: Int, CaseIterable, Sendable {
    case off = -1
    case elapsed = 0
    case thirtySeconds = 30
    case oneMinute = 60
    case twoMinutes = 120
    case fiveMinutes = 300
    case tenMinutes = 600

    public var limit: TimeInterval? { rawValue > 0 ? TimeInterval(rawValue) : nil }
}

/// The timer of one dictation.
public struct ListeningClock: Equatable, Sendable {
    public let start: Date
    public let limit: TimeInterval?

    /// Whole seconds to show. The margin absorbs a tick that arrives slightly early.
    func seconds(at date: Date) -> Int {
        let elapsed = max(0, date.timeIntervalSince(start)) + 0.05
        guard let limit else { return Int(elapsed) }
        return Int(max(0, limit - elapsed).rounded(.up))
    }

    func text(at date: Date) -> String {
        let seconds = seconds(at: date)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func isEnding(at date: Date) -> Bool { limit != nil && seconds(at: date) <= 10 }
}
