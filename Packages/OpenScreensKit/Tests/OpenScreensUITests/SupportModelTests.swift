import Foundation
import OpenScreensCore
import Testing
@testable import OpenScreensUI

/// The app's asking for a star, as the library and the settings see it.
@Suite struct SupportModelTests {
    private let useful = SupportPrompt.Rule.usefulSessionLength

    private func makeSettings() throws -> AppSettings {
        // Named by a path in the temporary directory: a plain name would
        // become a file in ~/Library/Preferences for every run.
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        return AppSettings(defaults: try #require(UserDefaults(suiteName: suite)))
    }

    /// Settings in which the question is due.
    private func makeSettingsWithTheQuestionDue() throws -> AppSettings {
        let settings = try makeSettings()
        var prompt = SupportPrompt()
        let start = Date.now - 10 * 24 * 60 * 60
        for index in 0..<SupportPrompt.Rule.sessionsBeforeAsking {
            prompt.sessionUsed(connectedFor: useful, at: start + Double(index) * 2 * 24 * 60 * 60)
        }
        #expect(prompt.isAsking)
        settings.supportPrompt = prompt
        return settings
    }

    @Test func nothingIsOnShowUntilTheQuestionIsDue() throws {
        let settings = try makeSettings()
        let support = SupportModel(settings: settings, isQuiet: false)
        #expect(support.showing == nil)
        #expect(!support.hasFollowedStarLink)

        // One session is counted and is not enough.
        #expect(support.sessionUsed(connectedFor: useful))
        #expect(settings.supportPrompt.usefulSessions == 1)
        #expect(support.showing == nil)
        // A look is not counted, and says so.
        #expect(!support.sessionUsed(connectedFor: useful - 1))
        #expect(settings.supportPrompt.usefulSessions == 1)
    }

    @Test func aQuestionThatIsDueIsShownAndNotNowPutsItAway() throws {
        let settings = try makeSettingsWithTheQuestionDue()
        let support = SupportModel(settings: settings, isQuiet: false)
        #expect(support.showing == .question)

        support.notNow()
        #expect(support.showing == nil)
        #expect(settings.supportPrompt.timesDeclined == 1)
        // It is put away for the next launch as well.
        #expect(SupportModel(settings: settings, isQuiet: false).showing == nil)
    }

    @Test func followingTheLinkFromTheQuestionSaysThanksUntilItIsRead() throws {
        let settings = try makeSettingsWithTheQuestionDue()
        let support = SupportModel(settings: settings, isQuiet: false)

        support.followedStarLink(fromQuestion: true)
        #expect(support.showing == .thanks)
        #expect(support.hasFollowedStarLink)
        #expect(!settings.supportPrompt.isAsking)

        support.done()
        #expect(support.showing == nil)
        // The thanks are for the moment, and are not there at the next launch.
        #expect(SupportModel(settings: settings, isQuiet: false).showing == nil)
    }

    @Test func followingTheLinkFromSettingsAnswersTheQuestionWithoutThanks() throws {
        let settings = try makeSettingsWithTheQuestionDue()
        let support = SupportModel(settings: settings, isQuiet: false)
        #expect(support.showing == .question)

        support.followedStarLink()
        #expect(support.showing == nil)
        #expect(support.hasFollowedStarLink)
    }

    @Test func onceInARunOfTheAppIsEnough() throws {
        let settings = try makeSettingsWithTheQuestionDue()
        let support = SupportModel(settings: settings, isQuiet: false)
        // What is new after an update has asked already.
        support.hasAskedThisRun = true
        #expect(support.showing == nil)
        // The question is still there for the next run.
        #expect(settings.supportPrompt.isAsking)
        #expect(SupportModel(settings: settings, isQuiet: false).showing == .question)
    }

    @Test func aTestOrADemonstrationCountsNothingAndAsksNothing() throws {
        let settings = try makeSettingsWithTheQuestionDue()
        let due = settings.supportPrompt
        let support = SupportModel(settings: settings, isQuiet: true)
        // Not even a question that was already due.
        #expect(support.showing == nil)

        #expect(!support.sessionUsed(connectedFor: 3600))
        support.notNow()
        support.followedStarLink()
        #expect(settings.supportPrompt == due)
        #expect(support.showing == nil)

        let fresh = try makeSettings()
        let quiet = SupportModel(settings: fresh, isQuiet: true)
        for _ in 0..<20 {
            #expect(!quiet.sessionUsed(connectedFor: 3600))
        }
        #expect(fresh.supportPrompt == SupportPrompt())
    }

    private func makeModel(settings: AppSettings) -> AppModel {
        AppModel(
            library: LibraryStore(fileURL: nil, backupsDirectory: nil),
            settings: settings,
            credentials: CredentialStore(storage: InMemorySecretStorage()))
    }

    /// The models the tests and the previews make are their own worlds, and
    /// must never ask anyone anything.
    @Test func aModelWithItsOwnStoresIsQuiet() throws {
        // Not even a question that was due before it was made.
        #expect(makeModel(settings: try makeSettingsWithTheQuestionDue()).support.showing == nil)

        // And it counts nothing of its own.
        let settings = try makeSettings()
        let model = makeModel(settings: settings)
        let counts = try #require(model.sessions.sessionCountsAsUse)
        #expect(!counts(3600))
        #expect(settings.supportPrompt == SupportPrompt())
    }

    /// What the app does for everyone else: the sessions its session manager
    /// tells of are counted in the settings, and bring the question.
    @Test func theSessionsOfAModelThatIsNotQuietAreCountedAndBringTheQuestion() throws {
        let settings = try makeSettings()
        let model = makeModel(settings: settings)
        model.support.isQuiet = false
        let counts = try #require(model.sessions.sessionCountsAsUse)

        #expect(!counts(useful - 1))
        #expect(settings.supportPrompt.usefulSessions == 0)
        #expect(counts(useful))
        #expect(settings.supportPrompt.usefulSessions == 1)
        #expect(model.support.showing == nil)

        // The rest of what the rule wants, as if the first had been a while
        // ago: the model shows the question as soon as the settings hold it.
        var prompt = SupportPrompt()
        let start = Date.now - 3 * 24 * 60 * 60
        for index in 0..<SupportPrompt.Rule.sessionsBeforeAsking - 1 {
            prompt.sessionUsed(connectedFor: useful, at: start + Double(index) * 3600)
        }
        settings.supportPrompt = prompt
        #expect(model.support.showing == nil)
        #expect(counts(useful))
        #expect(model.support.showing == .question)
        // With the question on show nothing more is counted.
        #expect(!counts(useful))
    }
}

/// Where the app sends people. A link that does not parse stops the app at
/// launch, and one with a tracking tail tells the other side who sent them.
@Suite struct AppLinksTests {
    @Test func everyLinkIsASecureAddressWithNothingTackedOn() throws {
        let links: [URL] = [
            AppLinks.repository, AppLinks.files, AppLinks.issues, AppLinks.documentation, AppLinks.support,
            AppLinks.privacyPolicy, AppLinks.releases, AppLinks.latestRelease, AppLinks.tailscaleKeys,
            AppLinks.developerOnGitHub, AppLinks.developerOnX, AppLinks.developerOnLinkedIn,
        ]
        for link in links {
            let parts = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
            #expect(parts.scheme == "https", "\(link)")
            #expect(!(parts.host ?? "").isEmpty, "\(link)")
            #expect(parts.query == nil, "\(link)")
            #expect(parts.user == nil, "\(link)")
            // Plain ASCII as it is written, so that every browser and every
            // toolkit reads the same address.
            #expect(link.absoluteString.allSatisfy { $0.isASCII }, "\(link)")
        }
    }

    /// App Store Connect sends people to these two as well, and neither
    /// Apple nor anybody else is to find nothing there.
    @Test func theProjectsOwnPagesAreThere() throws {
        var root = URL(filePath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        for link in [AppLinks.support, AppLinks.privacyPolicy] {
            #expect(link.absoluteString.hasPrefix(AppLinks.files.absoluteString))
            let page = root.appending(path: link.lastPathComponent)
            #expect(try String(contentsOf: page, encoding: .utf8).hasPrefix("# "), "\(page.path) is not there")
        }
    }

    @Test func thePlacesToFollowGoWhereTheySay() {
        #expect(FollowPlace.allCases.count == 3)
        #expect(FollowPlace.gitHub.url.host == "github.com")
        #expect(FollowPlace.x.url.host == "x.com")
        #expect(FollowPlace.linkedIn.url.host == "www.linkedin.com")
        #expect(FollowPlace.linkedIn.url.path(percentEncoded: false) == "/in/burak-göncü-66a01086")
        for place in FollowPlace.allCases {
            #expect(!place.name.isEmpty)
            #expect(!place.handle.isEmpty)
            // One letter by itself would read as a button that closes.
            #expect(place.name.count > 1)
        }
        #expect(!AppLinks.developerName.isEmpty)
    }
}
