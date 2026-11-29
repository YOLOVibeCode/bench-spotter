import Foundation

/// Tells voice from quiet by how loud the microphone is, for the hearing set-ups that give the phone sound.
///
/// It follows the room's own level slowly and calls a stretch "voice" when it is well above that. It answers one
/// question, in clock time: when did the wearer last make a sound? A recogniser's text can lag seconds behind.
public struct EnergyVAD: Sendable {
    public enum Event: Sendable, Equatable {
        case voiceStarted(at: TimeInterval)
        /// `at` is the time of the last loud stretch, reported `hangover` later.
        case voiceEnded(at: TimeInterval)
    }

    /// Quiet this long ends a stretch of voice.
    public var hangover: TimeInterval
    /// A stretch is voice when it is this far above the room's level, in decibels.
    public var marginDb: Double
    /// Nothing quieter than this is voice.
    public var floorDb: Double

    /// The room's own level, as followed so far.
    public private(set) var roomDb: Double = -60
    public private(set) var isVoice = false
    /// The end of the last loud stretch.
    public private(set) var lastLoudAt: TimeInterval?
    /// When a level last arrived at all.
    public private(set) var lastLevelAt: TimeInterval?

    public init(hangover: TimeInterval = 0.3, marginDb: Double = 12, floorDb: Double = -50) {
        self.hangover = hangover
        self.marginDb = marginDb
        self.floorDb = floorDb
    }

    public init(settings: SpotterSettings) {
        self.init(
            hangover: settings.voiceHangoverSeconds, marginDb: settings.voiceMarginDb, floorDb: settings.voiceFloorDb)
    }

    @discardableResult
    public mutating func push(_ level: AudioLevel) -> Event? {
        let passed = min(max(level.time - (lastLevelAt ?? level.time), 0), 0.5)
        lastLevelAt = level.time
        let loud = level.db > max(roomDb + marginDb, floorDb)

        // Follow the room: quickly down, slowly up, and very slowly up while it is loud. The last of these
        // is what lets a fan that has just come on stop counting as a voice after a few seconds.
        let seconds = level.db < roomDb ? 0.5 : (loud ? 10.0 : 5.0)
        roomDb += (level.db - roomDb) * (1 - exp(-passed / seconds))

        if loud {
            lastLoudAt = level.time
            if !isVoice {
                isVoice = true
                return .voiceStarted(at: level.time)
            }
            return nil
        }
        if isVoice, let last = lastLoudAt, level.time - last >= hangover {
            isVoice = false
            return .voiceEnded(at: last)
        }
        return nil
    }
}
