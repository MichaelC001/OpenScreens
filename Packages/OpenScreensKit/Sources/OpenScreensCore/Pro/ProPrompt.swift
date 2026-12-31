import Foundation

/// When the page that sells OpenScreens Pro opens by itself.
///
/// It does so once the person is back among their computers, never before a
/// connection and never over one. The first time is after the first session
/// that showed them what High Performance is: that is when they want to know
/// what it costs, and that they can have it for some days for nothing. After
/// that it comes on days on which much of what there is was used, a week or
/// more apart, and a few times in all: whoever gets by with what there is has
/// nothing to buy. Whoever has been to the page of their own accord has seen
/// it, and that counts as one of these times. What is kept here is kept on
/// this device and stays on it.
public struct ProPrompt: Codable, Equatable, Sendable {
    /// The numbers the rule goes by.
    public enum Rule {
        /// How long after the page was last seen, or the person last said no
        /// to it, it may open by itself.
        public static let timeBeforeAgain: TimeInterval = 7 * 24 * 60 * 60
        /// How often it is seen before it no longer opens by itself.
        public static let times = 4
    }

    /// How often the page was seen, however it was opened.
    public private(set) var timesSeen = 0
    /// When the person last saw it, or put a notice away that leads there.
    public private(set) var lastAsked: Date?

    public init() {}

    /// Whether today's High Performance is enough of a reason to: a first look
    /// at it for somebody who has not seen the page, and much of the day's
    /// for somebody who has.
    public func isReason(_ allowance: HighPerformanceAllowance, at now: Date = .now) -> Bool {
        timesSeen == 0 ? allowance.isTried(at: now) : allowance.isHalfUsed(at: now)
    }

    /// Whether the page may open by itself now.
    public func isDue(at now: Date = .now) -> Bool {
        guard timesSeen < Rule.times else { return false }
        guard let lastAsked else { return true }
        return now.timeIntervalSince(lastAsked) >= Rule.timeBeforeAgain
    }

    /// The page was on screen, by itself or because the person opened it.
    public mutating func wasSeen(at now: Date = .now) {
        timesSeen = min(timesSeen + 1, Rule.times)
        lastAsked = now
    }

    /// The person was offered Pro over a session, and put that away. That is
    /// an answer, and a page an hour later would ask for another.
    public mutating func wasDeclined(at now: Date = .now) {
        lastAsked = now
    }

    // What was saved by a version that knew less is read as far as it goes.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        timesSeen = try values.decodeIfPresent(Int.self, forKey: .timesSeen) ?? 0
        lastAsked = try values.decodeIfPresent(Date.self, forKey: .lastAsked)
    }
}
