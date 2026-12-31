import Foundation
import OpenScreensCore
import Testing

/// When the page that sells OpenScreens Pro opens by itself.
@Suite struct ProPromptTests {
    private typealias Rule = ProPrompt.Rule
    private let day: TimeInterval = 24 * 60 * 60
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func itOpensAFewTimesAWeekApartAndThenNeverAgain() {
        var prompt = ProPrompt()
        for week in 0..<Rule.times {
            let now = start + Double(week) * 7 * day
            #expect(prompt.isDue(at: now))
            prompt.wasSeen(at: now)
            #expect(!prompt.isDue(at: now))
            #expect(!prompt.isDue(at: now + 7 * day - 1))
        }
        #expect(!prompt.isDue(at: start + 1000 * day))
    }

    /// Whoever went to look for themselves is not shown it again an hour
    /// later, and whoever did so often enough never is.
    @Test func whoeverHasBeenToThePageHasSeenIt() {
        var prompt = ProPrompt()
        for look in 0..<Rule.times + 3 { prompt.wasSeen(at: start + Double(look) * 60) }
        #expect(!prompt.isDue(at: start + 100 * day))
        #expect(prompt.timesSeen == Rule.times)
    }

    /// The first time a look at High Performance is enough. Later it takes a
    /// day on which much of it was used.
    @Test func itTakesMoreOfAReasonTheSecondTime() {
        var allowance = HighPerformanceAllowance()
        var prompt = ProPrompt()
        #expect(!prompt.isReason(allowance, at: start))
        allowance.use(HighPerformanceAllowance.Rule.tried, at: start)
        #expect(prompt.isReason(allowance, at: start))
        prompt.wasSeen(at: start)
        #expect(!prompt.isReason(allowance, at: start))
        allowance.use(HighPerformanceAllowance.Rule.perDay / 2, at: start)
        #expect(prompt.isReason(allowance, at: start))
    }

    /// Whoever puts the notice away each time the day's is used up has said
    /// no each time, and no page asks them once more.
    @Test func aNoCountsForAWeek() {
        var prompt = ProPrompt()
        prompt.wasDeclined(at: start)
        #expect(!prompt.isDue(at: start + 60 * 60))
        prompt.wasDeclined(at: start + 6 * day)
        #expect(!prompt.isDue(at: start + 12 * day))
        // They have not seen the page yet.
        #expect(prompt.timesSeen == 0)
        #expect(prompt.isDue(at: start + 13 * day))
    }

    @Test func itOutlastsTheAppBeingClosed() throws {
        var prompt = ProPrompt()
        prompt.wasSeen(at: start)
        let saved = try JSONEncoder().encode(prompt)
        #expect(try JSONDecoder().decode(ProPrompt.self, from: saved) == prompt)
        #expect(try JSONDecoder().decode(ProPrompt.self, from: Data("{}".utf8)) == ProPrompt())
    }
}
