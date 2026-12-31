import Foundation
import Observation
import OpenScreensCore
import rootshellVNC

/// What ``HighPerformanceMeter`` watches: a session, or a stand-in in tests.
protocol HighPerformanceUser: AnyObject {
    /// Whether High Performance is on screen, or in Picture in Picture.
    var showsHighPerformance: Bool { get }
    /// Goes on in Standard, which has no limit, or ends if it cannot.
    func goOnWithoutHighPerformance()
    /// Goes back to High Performance, if it was only left for the limit.
    func takeUpHighPerformanceAgain()
    /// What the person was told there of the day's running out, if anything.
    var toldItRunsLow: ToldItRunsLow? { get set }
    /// Whether it went on without High Performance in the middle of things,
    /// and the person has not been told.
    var lostHighPerformance: Bool { get }
    func acknowledgeLostHighPerformance()
    /// Whether it is on in Standard, for want of High Performance today.
    var goesOnWithoutHighPerformance: Bool { get }
}

/// That a person was told that the day's High Performance is running out.
struct ToldItRunsLow: Equatable {
    var date: Date
    /// The minutes there were left then.
    var minutes: Int
}

/// Counts the High Performance that is on screen, where there is only so
/// much of it in a day, and says when the day's runs out.
///
/// ``HighPerformanceAllowance`` holds the rule and ``ProModel`` says whether
/// it applies. Where it does not, nothing is counted. No session is kept from
/// connecting by this, and one that runs goes on in Standard. Only one that
/// Standard has no equal to ends: see ``RemoteSession/hasOwnSession``.
@Observable
public final class HighPerformanceMeter {
    /// The minutes there are in a day without Pro.
    static let minutesPerDay = Int(HighPerformanceAllowance.Rule.perDay / 60)

    /// Whether today's is running out, with High Performance on screen.
    public private(set) var isRunningLow = false
    /// The minutes left today, begun ones included. Kept apart from the
    /// seconds, so that a menu that shows them is made anew once a minute
    /// and not at every look.
    public private(set) var minutesLeft: Int

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let pro: ProModel
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?
    @ObservationIgnored private var dayTask: Task<Void, Never>?
    @ObservationIgnored private var users: () -> [any HighPerformanceUser] = { [] }
    /// How long to wait between two looks. A stretch is counted when it is
    /// over, so this is also the most that goes uncounted when the app ends.
    @ObservationIgnored var interval = Duration.seconds(5)
    /// How long a purchase under way keeps what has run out. Time enough for
    /// a password that has to be looked up, and no way around the limit with
    /// the desktop on a display beside the App Store's sheet.
    @ObservationIgnored var patience = Duration.seconds(180)
    @ObservationIgnored var now: () -> Date = { .now }
    /// Whether nothing is drawn although the app runs, as behind the lock
    /// screen with Picture in Picture up. Nobody sees that, and it is not
    /// counted.
    @ObservationIgnored var isScreenLocked: () -> Bool = { VNCPresentationPolicy.isPresentationProhibited() }

    init(settings: AppSettings, pro: ProModel) {
        self.settings = settings
        self.pro = pro
        minutesLeft = Self.minutes(settings.highPerformanceAllowance.left())
    }

    isolated deinit {
        watchTask?.cancel()
        countTask?.cancel()
        dayTask?.cancel()
    }

    /// Whether there is only so much of it in a day.
    public var isLimited: Bool { pro.standing == .free }

    /// Whether there would be, had the person not bought Pro. A build that
    /// sells nothing knows no limit.
    var isLimitedWithoutPro: Bool { pro.isForSale }

    /// Whether a session may start in High Performance now.
    public var allowsHighPerformance: Bool {
        // Nothing says that it is another day but the minutes, which are
        // looked at again then. Whoever shows this has to follow them.
        _ = minutesLeft
        return !isLimited || settings.highPerformanceAllowance.mayStart(at: now())
    }

    /// The minutes left today as somebody is told who is not in a session:
    /// none, once there is too little for one to start in. A session that is
    /// up has that little too.
    var minutesToUse: Int {
        users().contains { $0.showsHighPerformance } || allowsHighPerformance ? minutesLeft : 0
    }

    // MARK: - Counting

    /// Has these watched from now on.
    func follow(_ users: @escaping () -> [any HighPerformanceUser]) {
        // In a build that sells nothing there is never anything to count.
        guard pro.isForSale else { return }
        self.users = users
        watchTask?.cancel()
        watchTask = Task { [weak self, pro] in
            await observeValues {
                Watched(
                    isLimited: pro.standing == .free,
                    isInUse: users().contains { $0.showsHighPerformance },
                    isMissed: users().contains { $0.goesOnWithoutHighPerformance })
            } handle: { watched in
                guard let self else { return false }
                self.follow(watched)
                return true
            }
        }
        // Another day begins with the app in front. What the menus say of it
        // changes then. A session that goes on without is not interrupted for
        // it, and has it again when it is chosen or the app is come back to.
        dayTask?.cancel()
        dayTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                guard !Task.isCancelled, let self else { return }
                updateMinutes()
            }
        }
    }

    private struct Watched: Equatable {
        var isLimited: Bool
        var isInUse: Bool
        /// Whether a session goes on without it.
        var isMissed: Bool
    }

    private func follow(_ watched: Watched) {
        if !watched.isLimited {
            isRunningLow = false
            // Pro was bought with a session open that does without.
            for user in users() { user.takeUpHighPerformanceAgain() }
        }
        // What Pro costs is known by the time it is offered: over a session
        // that runs out of it or goes on without, and after either.
        if watched.isLimited, watched.isInUse || watched.isMissed {
            Task { [pro] in await pro.prepareOffer() }
        }
        if watched.isLimited, watched.isInUse {
            guard countTask == nil else { return }
            updateRunningLow()
            countTask = Task { [weak self] in await self?.count() }
        } else {
            countTask?.cancel()
            countTask = nil
        }
    }

    /// Counts until it is cancelled or today's is used up.
    private func count() async {
        let clock = ContinuousClock()
        var last = clock.now
        while !Task.isCancelled {
            let left = settings.highPerformanceAllowance.left(at: now())
            guard left > 0 else {
                await runOut()
                // This ends once no session has it any more. One that was
                // just connecting again could not be told, and is told then.
                // Or another day has begun while Pro was being bought.
                if settings.highPerformanceAllowance.left(at: now()) <= 0 { try? await clock.sleep(for: interval) }
                last = clock.now
                continue
            }
            let wait = min(interval, .seconds(left))
            // Cut short when the counting ends. What there was of it counts.
            try? await clock.sleep(for: wait)
            let looked = clock.now
            // The app may have been put to sleep in between, with nothing on
            // screen. That does not count, however long it was.
            if !isScreenLocked() { spend(min(last.duration(to: looked), wait + .seconds(1))) }
            last = looked
        }
    }

    private func spend(_ duration: Duration) {
        guard isLimited else { return }
        var allowance = settings.highPerformanceAllowance
        allowance.use(duration / .seconds(1), at: now())
        settings.highPerformanceAllowance = allowance
        updateMinutes()
        updateRunningLow()
    }

    private func runOut() async {
        isRunningLow = false
        // Not while Pro is being bought: the App Store's own sheet is up, and
        // the session is behind it. What comes of that decides.
        let clock = ContinuousClock()
        let deadline = clock.now + patience
        while pro.isBusy, clock.now < deadline, !Task.isCancelled {
            try? await clock.sleep(for: .milliseconds(200))
        }
        // Better asked once more than to stop what has been paid for.
        await pro.refresh()
        // Another day may have begun meanwhile.
        guard !Task.isCancelled, isLimited, settings.highPerformanceAllowance.left(at: now()) == 0 else { return }
        for user in users() where user.showsHighPerformance { user.goOnWithoutHighPerformance() }
    }

    /// To be called when the app comes to the front. It may be another day by
    /// now, and a session that was left open without High Performance has it
    /// again.
    public func refresh() {
        updateMinutes()
        guard allowsHighPerformance else { return }
        for user in users() { user.takeUpHighPerformanceAgain() }
    }

    private func updateMinutes() {
        let minutes = Self.minutes(settings.highPerformanceAllowance.left(at: now()))
        if minutesLeft != minutes { minutesLeft = minutes }
    }

    private func updateRunningLow() {
        let isLow = settings.highPerformanceAllowance.isRunningLow(at: now())
        if isRunningLow != isLow { isRunningLow = isLow }
    }

    // MARK: - Saying that it runs out, or is used up

    /// Whether to say in a session that today's is running out: in each that
    /// shows High Performance, until it was put away there, and once more
    /// when the last minute begins. What was read five minutes ago is easily
    /// forgotten over what is on the screen. One that ends then has something
    /// else to say than one that goes on.
    func saysRunningLow(in session: any HighPerformanceUser) -> Bool {
        guard isRunningLow, session.showsHighPerformance else { return false }
        guard let told = session.toldItRunsLow,
              Calendar.current.isDate(told.date, inSameDayAs: now()) else { return true }
        return minutesLeft <= 1 && told.minutes > 1
    }

    /// The person has read it there, or it went away by itself.
    ///
    /// - Parameter wasPutAway: Whether they put it away themselves. Where it
    ///   offers Pro, that is an answer.
    func acknowledgeRunningLow(in session: any HighPerformanceUser, wasPutAway: Bool = false) {
        if wasPutAway, HighPerformanceNews.runningLow(minutes: minutesLeft).offersPro { pro.offerWasDeclined(at: now()) }
        session.toldItRunsLow = ToldItRunsLow(date: now(), minutes: minutesLeft)
    }

    // MARK: - The page that sells Pro

    /// Whether that page may open by itself, now that the person closes a
    /// session: one that shows High Performance or would if there were any
    /// left, on a day on which they saw enough of it. Whoever has said no
    /// over the session, or has been to the page from it, has answered: see
    /// ``ProPrompt``. Whoever was looking elsewhere until the notice went
    /// away by itself has not.
    func opensPage(after session: any HighPerformanceUser) -> Bool {
        (session.showsHighPerformance || session.goesOnWithoutHighPerformance)
            && settings.proPrompt.isReason(settings.highPerformanceAllowance, at: now())
            && pro.mayOpenByItself(at: now())
    }

    /// Whether to say that a session goes on without High Performance: each
    /// time one loses it, and otherwise once a day, to whoever opens a
    /// session after it was used up.
    func saysUsedUp(for session: any HighPerformanceUser) -> Bool {
        // Another day may have begun since, or Pro been bought.
        guard !allowsHighPerformance else { return false }
        return session.lostHighPerformance || settings.highPerformanceAllowance.isToSayUsedUp(at: now())
    }

    /// The person has read that a session goes on without it, or that went
    /// away by itself.
    ///
    /// - Parameter wasPutAway: Whether they put it away themselves.
    func acknowledgeUsedUp(for session: any HighPerformanceUser, wasPutAway: Bool = false) {
        if wasPutAway { pro.offerWasDeclined(at: now()) }
        settings.highPerformanceAllowance.usedUpWasSaid(at: now())
        session.acknowledgeLostHighPerformance()
    }

    /// A minute that has begun to run still counts as one that is left.
    private static func minutes(_ left: TimeInterval) -> Int {
        Int((left / 60).rounded(.up))
    }
}

/// What there is to say over a session about the day's High Performance.
enum HighPerformanceNews: Equatable {
    case runningLow(minutes: Int)
    case usedUp

    /// How long it stays when nobody puts it away. What has just happened to
    /// a session is looked for longer than what is to come.
    var stay: Duration {
        switch self {
        case .runningLow: .seconds(15)
        case .usedUp: .seconds(30)
        }
    }

    /// Whether it leads to OpenScreens Pro: when High Performance is about to
    /// go, and once it has gone. With minutes left there is only something to
    /// know, and nobody is offered something three times over a session.
    var offersPro: Bool {
        switch self {
        case .runningLow(let minutes): minutes <= 1
        case .usedUp: true
        }
    }

    /// What can be read at a glance.
    var title: String {
        switch self {
        case .runningLow(let minutes): String(localized: "\(minutes) min of High Performance left today")
        case .usedUp: String(localized: "Today's High Performance is used up")
        }
    }

    /// What it means for the session, said when it is about to happen and
    /// once it has. Standard is not only without sound. The desktop goes back
    /// to the size the Mac gives it, which on a phone is the first thing
    /// anybody sees, and looks broken to whoever was not told. And High
    /// Performance encrypts the picture, the clipboard and the files that are
    /// sent, and Standard does not: whoever is on a network of somebody
    /// else's is to know before it changes.
    ///
    /// - Parameters:
    ///   - hasOwnSession: See ``RemoteSession/hasOwnSession``. That one ends,
    ///     which is said as early as anything is.
    ///   - isTunnelled: Whether everything is encrypted on its way whatever
    ///     the mode, as through Tailscale.
    func detail(hasOwnSession: Bool, isTunnelled: Bool) -> String? {
        switch self {
        case .runningLow where hasOwnSession:
            String(localized: "Then this session ends, because Standard would show the screen of whoever is using this Mac.")
        case .runningLow where !offersPro:
            nil
        case .runningLow where isTunnelled:
            String(localized: "Then this session goes on in Standard: no sound, and the Mac's own desktop size.")
        case .runningLow:
            String(localized: "Then this session goes on in Standard: no sound, the Mac's own desktop size, and picture, clipboard and files not encrypted.")
        case .usedUp where isTunnelled:
            String(localized: "This session goes on in Standard: no sound, and the Mac's own desktop size. There is more tomorrow.")
        case .usedUp:
            String(localized: "This session goes on in Standard: no sound, the Mac's own desktop size, and picture, clipboard and files not encrypted. There is more tomorrow.")
        }
    }
}
