#if os(iOS)
import OpenScreensCore
import StoreKit
import SwiftUI

/// What ``ProPage`` is on screen for. The page is the same one each time, and
/// begins with what the person has on their mind.
enum ProOccasion: Hashable, Identifiable {
    /// The person went to see what Pro is.
    case visit
    /// It opened by itself after a session in High Performance, as seldom as
    /// ``ProPrompt`` has it.
    case afterSession
    /// Today's High Performance is used up, with a session open that would
    /// have it.
    ///
    /// - Parameter goesOn: Whether that session goes on in Standard. One of
    ///   the person's own on a Mac somebody else is using has ended.
    case usedUp(goesOn: Bool)

    var id: Self { self }

    /// What it is for when it is opened from a session.
    init(from session: RemoteSession) {
        if session.wouldGoOnWithPro {
            self = .usedUp(goesOn: false)
        } else if session.isWithoutHighPerformance {
            self = .usedUp(goesOn: true)
        } else {
            self = .visit
        }
    }
}

/// Where OpenScreens Pro is bought, and where whoever has it sees what they
/// have. What it is, what each plan costs and what is charged when are on one
/// screen. Whoever wants to know more finds it further down.
///
/// Reached from Settings, from the library and from a session. How often it
/// opens by itself, and when, is ``ProPrompt``'s to say.
struct ProPage: View {
    let occasion: ProOccasion
    /// Puts the page away. Nil where there is a way back above it.
    var onClose: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    /// The one most people are best off with, until they choose another.
    @State private var chosen = ProPlan.yearly
    /// How much of the page is in view above what it costs.
    @State private var room: CGFloat = 450

    private var pro: ProModel { model.pro }
    private var isOwned: Bool { pro.standing == .pro }

    /// Whether what it costs stays in view under the page. Not where that
    /// would leave little of the page: with large type, and on a phone held
    /// on its side.
    private var keepsOfferInView: Bool {
        !typeSize.isAccessibilitySize && heightClass != .compact
    }

    /// The minutes of High Performance a day without Pro.
    static let freeMinutes = HighPerformanceMeter.minutesPerDay

    /// The top of the page, to go back to.
    private enum Place { case top }

    var body: some View {
        ScrollViewReader { page in
            ScrollView {
                content
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                    .id(Place.top)
            }
            // Told of at once, and when what is under the page grows.
            .onGeometryChange(for: CGFloat.self) { page in
                page.size.height.rounded()
            } action: { height in
                room = height
            }
            // It can be bought from anywhere on the page, and what came of it
            // is said at the top.
            .onChange(of: isOwned) { _, isOwned in
                guard isOwned else { return }
                withAnimation { page.scrollTo(Place.top, anchor: .top) }
            }
        }
        // On a ground of its own. What it costs is not to be read over what
        // the page happens to have behind it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isOwned, keepsOfferInView {
                offer
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
                    .frame(maxWidth: .infinity)
                    // An iPad's sheet has no safe area to keep them off its edge.
                    .padding(.bottom, Self.isOnPad ? 16 : 0)
                    .background(Color(.systemBackground), ignoresSafeAreaEdges: .bottom)
                    .overlay(alignment: .top) { fade }
            }
        }
        .animation(.smooth(duration: 0.3), value: isOwned)
        .sensoryFeedback(.success, trigger: isOwned) { _, isOwned in isOwned }
        .onAppear {
            pro.forgetMessage()
            pro.pageWasSeen()
        }
        .task { await pro.loadOffer() }
        .task {
            await pro.refresh()
            await pro.loadRenewal()
        }
        // What comes of a tap on a button is said above it, where whoever
        // has the page read aloud is not.
        .onChange(of: outcome) { _, outcome in
            guard let outcome else { return }
            AccessibilityNotification.Announcement(outcome).post()
        }
    }

    private var offer: some View {
        ProOffer(occasion: occasion, chosen: $chosen, onClose: onClose)
    }

    /// Whatever the page has just there goes out of sight little by little.
    /// A hard edge would cut through a line of text on one phone or another.
    private var fade: some View {
        LinearGradient(
            colors: [Color(.systemBackground).opacity(0), Color(.systemBackground)],
            startPoint: .top, endPoint: .bottom)
            .frame(height: 16)
            .offset(y: -16)
            .allowsHitTesting(false)
    }

    /// What came of the last thing asked of the App Store.
    private var outcome: String? {
        if isOwned { return Self.thanks }
        return pro.message ?? (pro.isWaitingForApproval ? ProOffer.waiting : nil)
    }

    // MARK: - From the top

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 18) {
            // Theirs, and lost for want of a payment. That is seen to before
            // anything is bought again.
            if !isOwned, pro.renewal?.next == .isUnpaid { ProMembership() }
            if isUsedUp {
                usedUp
            } else {
                picture
            }
            if isOwned {
                ProMembership()
            } else {
                if !keepsOfferInView { offer }
                ProTable(left: model.highPerformance.minutesToUse)
                if let freeDays { ProFreeDays(price: freeDays) }
            }
            purpose
            if isOwned { ProLinks() } else { questions }
        }
    }

    private var isUsedUp: Bool {
        if case .usedUp = occasion { return !isOwned }
        return false
    }

    private static let thanks = String(localized: "You have OpenScreens Pro. Thank you!")

    private var headline: LocalizedStringKey {
        // Broken where it reads best: left alone, it puts a word or two on
        // a line of their own. A phone on its side has the width for all of
        // it, and not the height.
        guard !isOwned, occasion == .afterSession else {
            return heightClass == .compact
                ? "High Performance, for as long as you like" : "High Performance,\nfor as long as you like"
        }
        return model.highPerformance.minutesToUse > 0
            ? "That was High Performance.\nKeep it on without a limit."
            : "High Performance is used up.\nKeep it on without a limit."
    }

    /// The year that is chosen, where it begins with free days.
    private var freeDays: ProPrice? {
        guard let price = pro.prices?.price(chosen: chosen), price.freeDays != nil else { return nil }
        return price
    }

    /// The picture says as much, where there is no room for both.
    private var showsFeatures: Bool {
        !isOwned && (room > 400 || typeSize.isAccessibilitySize || heightClass == .compact)
    }

    private var picture: some View {
        VStack(spacing: 16) {
            if heightClass != .compact, !typeSize.isAccessibilitySize {
                // With what it says in view under it.
                ProPicture(height: isOwned ? .infinity : room - (showsFeatures ? 196 : 140))
            }
            VStack(spacing: 10) {
                if isOwned {
                    Label(Self.thanks, systemImage: "checkmark.seal.fill")
                        .font(.subheadline.weight(.medium))
                }
                Text(headline)
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if showsFeatures { features }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 14)
        .padding(.top, heightClass == .compact ? 14 : 20)
        .padding(.bottom, heightClass == .compact ? 12 : 16)
        .background {
            // The colours of the app's icon.
            LinearGradient(
                colors: [
                    Color(red: 0.33, green: 0.64, blue: 1), Color(red: 0.22, green: 0.40, blue: 0.95),
                    Color(red: 0.17, green: 0.23, blue: 0.80),
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
    }

    /// What High Performance is, in a word each. Beside one another, and one
    /// under the other for whoever reads large type.
    private var features: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
        return layout {
            // What somebody misses at once when it is gone, first of all.
            // HDR is off until it is turned on, and that it is encrypted is
            // not what anybody is to think they pay for: that is there for
            // nothing, over Tailscale and through an SSH tunnel. Both are
            // said further down.
            feature("speaker.wave.2.fill", "Sound", isLarge)
            feature(Self.isOnPad ? "ipad.landscape" : "iphone", "Fits your screen", isLarge)
            feature("speedometer", "Up to 60 fps", isLarge)
        }
        .accessibilityElement(children: .combine)
    }

    private func feature(_ systemImage: String, _ title: LocalizedStringKey, _ isLarge: Bool) -> some View {
        let layout = isLarge ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 5))
        return layout {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                // One under the other they stand in a column of their own.
                .frame(width: isLarge ? 48 : nil, height: isLarge ? nil : 22)
                .accessibilityHidden(true)
            Text(title)
                .font(.caption.weight(.medium))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: isLarge ? nil : .infinity)
    }

    /// For somebody who was just doing something: what has happened, that
    /// nothing is lost, and what can be done about it.
    private var usedUp: some View {
        VStack(spacing: 8) {
            Text("Today's \(Self.freeMinutes) minutes are used up")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Group {
                if occasion == .usedUp(goesOn: true) {
                    Text("The Mac's sound and a desktop that fits this screen are back tomorrow, or now with Pro.")
                } else {
                    Text("You can open your session on that Mac again tomorrow, or now with Pro. Standard would show you the screen of whoever is using it.")
                }
            }
            .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Further down

    private var purpose: some View {
        Label {
            Text("No ads, no tracking, and open source. Pro is what pays for the work on it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "heart.fill")
                .foregroundStyle(.pink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
    }

    private static var isOnPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var questions: some View {
        VStack(spacing: 0) {
            // Nobody is to find out after paying that it does nothing for the
            // computers they have.
            Question("Which computers does it work with?", isOpen: true) {
                Text("Macs with Apple silicon and macOS 14 or later, and not through an SSH tunnel. For other computers Pro adds nothing: they have everything without it.")
            }
            Divider()
            Question("What happens after \(Self.freeMinutes) minutes?") {
                Text("The session connects again by itself and goes on in Standard, without a limit. The Mac's desktop then keeps its own size instead of fitting this screen. There is no sound and no HDR, and the picture, the clipboard and files you send are not encrypted, unless you reach the Mac through Tailscale. The next day you have \(Self.freeMinutes) minutes again.")
                Text("A session of your own on a Mac somebody else is using ends instead, because Standard would show their screen.")
                Text("Only High Performance on your screen counts, and in the Picture in Picture window.")
            }
            Divider()
            Question("What do I pay for?") {
                Text("OpenScreens Pro: this app's own live video of your Mac's screen without a daily limit, on every iPhone and iPad you use with the same Apple Account. It is the same with each plan. Later versions of the app are included.")
                Text("HDR is off until you turn it on, in the Mac's settings under Picture.")
                Text("What you buy is a licence to use it, under the [Apple Media Services Terms](https://www.apple.com/legal/internet-services/itunes/). The purchase is recorded with RevenueCat, which keeps count of sales for the developer. The privacy policy says what is in the record.")
            }
            Divider()
            Question("How do I cancel?") {
                Text("On this page, under Manage or Cancel, or in the Settings app under your name, Subscriptions. You keep Pro until the end of what you have paid for.")
                Text("Monthly and Yearly are charged to your Apple Account and renew by themselves, unless you cancel at least a day before the end. If you cancel during the free days, nothing is charged. Lifetime is paid once.")
            }
        }
        .padding(.horizontal, 16)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20, style: .continuous))
    }
}

/// A question, with its answer under it once it is tapped.
private struct Question<Answer: View>: View {
    let title: LocalizedStringKey
    @State var isOpen: Bool
    @ViewBuilder let answer: Answer

    init(_ title: LocalizedStringKey, isOpen: Bool = false, @ViewBuilder answer: () -> Answer) {
        self.title = title
        _isOpen = State(initialValue: isOpen)
        self.answer = answer()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 8) { answer }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 12)
        } label: {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading)
                .padding(.vertical, 12)
        }
        .tint(.secondary)
    }
}

// MARK: - With it and without it

/// What there is without Pro and with it, side by side. One line differs.
private struct ProTable: View {
    /// The minutes there are today without Pro. Whoever has some left is not
    /// to think that they have to buy.
    let left: Int

    @Environment(\.dynamicTypeSize) private var typeSize

    /// Nothing before any of them is used: that is what the table says.
    private var leftToday: String? {
        left < ProPage.freeMinutes ? String(localized: "\(left) min left today") : nil
    }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                inWords
            } else {
                table
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20, style: .continuous))
    }

    private var table: some View {
        Grid(alignment: .center, horizontalSpacing: 10, verticalSpacing: 11) {
            GridRow {
                Color.clear
                    .gridCellUnsizedAxes([.horizontal, .vertical])
                Text("Free")
                    .foregroundStyle(.secondary)
                Text("Pro")
                    .foregroundStyle(.tint)
            }
            .font(.footnote.weight(.semibold))
            .accessibilityHidden(true)
            GridRow {
                VStack(alignment: .leading, spacing: 1) {
                    Text("High Performance")
                        .fontWeight(.semibold)
                    // Nobody who has none of these is to pay for nothing.
                    Text("Macs with Apple silicon")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .gridColumnAlignment(.leading)
                VStack(spacing: 1) {
                    Text("\(ProPage.freeMinutes) min a day")
                    if let leftToday {
                        Text(leftToday)
                            .font(.caption)
                    }
                }
                .foregroundStyle(.secondary)
                Text("No limit")
                    .fontWeight(.semibold)
                    .foregroundStyle(.tint)
            }
            .font(.subheadline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("High Performance, on Macs with Apple silicon: \(ProPage.freeMinutes) minutes a day, and no limit with Pro")
            .accessibilityValue(leftToday ?? "")
            both("Standard, unlimited")
            both("Windows and Linux")
            both("Files, SSH, Tailscale")
        }
    }

    private func name(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .foregroundStyle(Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .gridColumnAlignment(.leading)
    }

    private func both(_ title: LocalizedStringKey) -> some View {
        GridRow {
            name(title)
            Image(systemName: "checkmark")
            Image(systemName: "checkmark")
        }
        // Quiet, so that the one line that differs is what is seen.
        .foregroundStyle(.secondary)
        .font(.subheadline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue("Free, and in Pro")
    }

    /// Large type leaves no room for columns.
    private var inWords: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Free: High Performance for \(ProPage.freeMinutes) minutes a day, on Macs with Apple silicon, and everything else without a limit.")
            if let leftToday { Text(leftToday) }
            Text("Pro: High Performance without a limit.")
                .fontWeight(.semibold)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - The free days

/// What happens on which day for whoever tries Pro: nobody has to remember
/// it, or to wonder when they are charged.
private struct ProFreeDays: View {
    let price: ProPrice

    private var days: Int { price.freeDays ?? 0 }

    private func day(_ days: Int) -> String {
        (Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now)
            .formatted(.dateTime.day().month(.wide))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("How the free days work")
                .font(.subheadline.weight(.semibold))
                .padding(.bottom, 12)
                .accessibilityAddTraits(.isHeader)
            step("bolt.fill", String(localized: "Today"), String(localized: "Pro is on, and nothing is charged."))
            if days > ProReminder.daysBefore {
                step(
                    "bell.fill", day(days - ProReminder.daysBefore),
                    String(localized: "We remind you, if you turn that on."))
            }
            step(
                "creditcard.fill", String(localized: "\(day(days)): \(price.text) for a year", comment: "A day, and what is charged on it"),
                String(localized: "Unless you have cancelled by then. It renews every year until you do."), isLast: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20, style: .continuous))
    }

    private func step(
        _ systemImage: String, _ day: String, _ text: String, isLast: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.proButton, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(day)
                    .font(.subheadline.weight(isLast ? .bold : .medium))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 3)
            .padding(.bottom, isLast ? 0 : 14)
        }
        .background(alignment: .topLeading) {
            if !isLast {
                Rectangle()
                    .fill(Color.proButton.opacity(0.35))
                    .frame(width: 2)
                    .padding(.leading, 12)
                    .padding(.top, 26)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The ways to it

/// The way to ``ProPage`` from Settings, in an app that sells Pro.
struct ProSection: View {
    @Environment(AppModel.self) private var model

    private var pro: ProModel { model.pro }

    /// What there is with Pro, or what the person has of it.
    private var detail: String {
        if let renewal = pro.renewal, renewal.next == .isUnpaid, pro.holding?.plan != .lifetime { return renewal.text }
        guard pro.standing == .pro else { return String(localized: "High Performance without a daily limit.") }
        guard pro.holding?.plan.isSubscription == true, let renewal = pro.renewal else {
            return String(localized: "You have it. Thank you!")
        }
        return renewal.text
    }

    var body: some View {
        Section {
            NavigationLink {
                ProPage(occasion: .visit)
                    .navigationTitle("OpenScreens Pro")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("OpenScreens Pro")
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "bolt.fill")
                }
            }
        }
        .task {
            await pro.prepareOffer()
            await pro.loadRenewal()
        }
    }
}

/// On an iPad, as wide as the page is and as high as the whole of it needs.
/// Any larger, and it is a small page on a large white board.
private struct ProSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        ProposedViewSize(width: 580, height: 1000)
    }
}

/// ``ProPage`` on its own, over a session or over the library.
struct ProSheet: View {
    let occasion: ProOccasion

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var isUsedUp: Bool {
        if case .usedUp = occasion { true } else { false }
    }

    var body: some View {
        NavigationStack {
            ProPage(occasion: occasion) { dismiss() }
                .navigationTitle("OpenScreens Pro")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
        }
        // Two thirds of a screen are enough for whoever was in the middle of
        // something, and leave them their session in view. Not through the
        // page, where it would be read over whatever is on that Mac's screen.
        .presentationDetents(isUsedUp ? [.fraction(0.66), .large] : [.large])
        .presentationBackground(Color(.systemBackground))
        .presentationSizing(ProSizing())
        .task(id: model.pro.standing) {
            // High Performance comes back behind it by itself. There is
            // nothing left to do here once that has been read.
            guard isUsedUp, model.pro.standing == .pro else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { dismiss() }
        }
    }
}
#endif
