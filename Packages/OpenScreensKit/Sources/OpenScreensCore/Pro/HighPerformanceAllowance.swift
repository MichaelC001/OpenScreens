import Foundation

/// How much High Performance there is in a day without OpenScreens Pro, and
/// how much of today's has been used.
///
/// This holds the rule. It is for the app from the App Store alone: the Mac
/// app, and an app somebody builds from the source, have all of it. What is
/// counted here is counted on this device and stays on it.
public struct HighPerformanceAllowance: Codable, Equatable, Sendable {
    /// The numbers the rule goes by.
    public enum Rule {
        /// What there is each day.
        public static let perDay: TimeInterval = 20 * 60
        /// What there has to be left for a session to start in it. With less,
        /// the session would be interrupted about as soon as it is up.
        public static let leastToStart: TimeInterval = 60
        /// What is left when a session says that the day's is running out, so
        /// that it does not end in the middle of something unannounced.
        public static let runningLow: TimeInterval = 5 * 60
        /// What somebody has to have seen of it to know what it is.
        public static let tried: TimeInterval = 3 * 60
    }

    /// When some was last used, which says what day ``used`` is about.
    private var lastUsed: Date?
    /// Used on that day.
    private var used: TimeInterval = 0
    /// Whether the person was told on that day that it is used up.
    private var hasSaidUsedUp = false

    public init() {}

    /// What is left of today's.
    public func left(at now: Date = .now, calendar: Calendar = .current) -> TimeInterval {
        isAbout(now, calendar) ? max(0, Rule.perDay - used) : Rule.perDay
    }

    /// Whether there is enough left for a session to start in it.
    public func mayStart(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        left(at: now, calendar: calendar) >= Rule.leastToStart
    }

    /// High Performance was on screen for this long, up to now.
    ///
    /// A stretch that went past midnight counts for the new day, and is at
    /// most as long as whoever measures it waits between two looks.
    public mutating func use(
        _ duration: TimeInterval, at now: Date = .now, calendar: Calendar = .current
    ) {
        if !isAbout(now, calendar) {
            used = 0
            hasSaidUsedUp = false
        }
        used = min(Rule.perDay, used + max(0, duration))
        lastUsed = now
    }

    /// Whether today's is running out: there is some left, and little.
    public func isRunningLow(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        let left = left(at: now, calendar: calendar)
        return left > 0 && left <= Rule.runningLow
    }

    /// Whether enough of today's is used to know what it is.
    public func isTried(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        left(at: now, calendar: calendar) <= Rule.perDay - Rule.tried
    }

    /// Whether at least half of today's is used. Somebody who does that may
    /// well want more than there is in a day, and somebody who had a look at
    /// it, or uses it for a moment now and then, does not.
    public func isHalfUsed(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        left(at: now, calendar: calendar) <= Rule.perDay / 2
    }

    /// Whether the person has yet to be told that today's is used up. Kept
    /// with the rest, so that it is not said again each time the app starts.
    public func isToSayUsedUp(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        !(isAbout(now, calendar) && hasSaidUsedUp)
    }

    /// The person has been told.
    public mutating func usedUpWasSaid(at now: Date = .now, calendar: Calendar = .current) {
        if isAbout(now, calendar) { hasSaidUsedUp = true }
    }

    private func isAbout(_ now: Date, _ calendar: Calendar) -> Bool {
        guard let lastUsed else { return false }
        return calendar.isDate(lastUsed, inSameDayAs: now)
    }

    // What was saved by a version that knew less is read as far as it goes.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        lastUsed = try values.decodeIfPresent(Date.self, forKey: .lastUsed)
        used = try values.decodeIfPresent(TimeInterval.self, forKey: .used) ?? 0
        hasSaidUsedUp = try values.decodeIfPresent(Bool.self, forKey: .hasSaidUsedUp) ?? false
    }
}
