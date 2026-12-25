import Foundation

/// The level that separates a voice from its room, learned while listening.
///
/// The end of a word fades below any fixed level, and how far depends on the voice, the
/// microphone and the distance. The quietest moments of the dictation say what the room sounds like.
struct VoiceThreshold {
    /// Anything this loud counts as sound in every room.
    static let loudest: Float = 0.07
    /// Quieter than this is noise of the microphone itself.
    static let quietest: Float = 0.012

    private static let step: Float = 0.001
    /// How many times each level was heard. The last one holds everything louder.
    private var counts = [Int](repeating: 0, count: 72)
    private var total = 0

    mutating func add(_ level: Float) {
        // A microphone that is starting sends exact zeros, which say nothing about the room.
        guard level.isFinite, level > 0 else { return }
        counts[Int(min(level / Self.step, Float(counts.count - 1)))] += 1
        total += 1
    }

    /// Far enough above the room, which is the level that 5% of the dictation does not reach.
    var level: Float {
        var heard = 0
        for (index, count) in counts.enumerated() {
            heard += count
            if heard * 20 >= total, heard > 0 {
                return min(Self.loudest, max(Self.quietest, Float(index) * Self.step * 2.5))
            }
        }
        return Self.loudest
    }
}
