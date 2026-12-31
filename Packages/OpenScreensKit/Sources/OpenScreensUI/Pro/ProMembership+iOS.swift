#if os(iOS)
import StoreKit
import SwiftUI

/// What a person has of OpenScreens Pro, what becomes of it, and where to
/// change that: cancelling is as easy to find as buying.
///
/// Also for somebody who has lost Pro because a payment did not go through.
struct ProMembership: View {
    @Environment(AppModel.self) private var model
    @Environment(\.purchase) private var purchase
    @State private var reminder = ProReminder()
    @State private var isManaging = false

    private var pro: ProModel { model.pro }
    private var isForGood: Bool { pro.holding?.plan == .lifetime }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 0) {
                standing
                    .padding(.vertical, 14)
                if ProReminder.date(for: pro.renewal) != nil {
                    Divider()
                    reminding
                        .padding(.vertical, 10)
                }
                // Whoever has bought Pro for good may have a subscription
                // that runs all the same, and nobody cancels it for them.
                if pro.holding?.plan.isSubscription == true || pro.renewal != nil {
                    Divider()
                    manage
                }
            }
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20, style: .continuous))
            if !isForGood, pro.standing == .pro { lifetime }
        }
        .manageSubscriptionsSheet(isPresented: $isManaging)
        .onChange(of: isManaging) { _, isManaging in
            guard !isManaging else { return }
            Task {
                await pro.refresh()
                await pro.loadRenewal()
            }
        }
        .task { await pro.loadRenewal() }
        .task(id: pro.renewal) { await reminder.look(pro.renewal) }
    }

    private var standing: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: isUnpaid ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .foregroundStyle(isUnpaid ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if let plan = pro.holding?.plan ?? pro.renewal?.plan {
                    Text(plan.name)
                        .font(.headline)
                }
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ProStanding")
    }

    private var isUnpaid: Bool { pro.renewal?.next == .isUnpaid && !isForGood }

    private var text: String {
        guard isForGood else {
            return pro.renewal?.text ?? String(localized: "It renews by itself until you cancel it.")
        }
        guard let renewal = pro.renewal, renewal.next != .ends else {
            return String(localized: "Paid once, and yours on all your iPhones and iPads.")
        }
        return String(
            localized: "Paid once, and yours on all your iPhones and iPads. Your subscription still renews by itself: you do not need it any more, and can cancel it here.")
    }

    private var reminding: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding {
                reminder.isOn
            } set: { wanted in
                Task { await reminder.turn(wanted, for: pro.renewal) }
            }) {
                Text("Remind me \(ProReminder.daysBefore) days before")
            }
            if reminder.isRefused, let settings = URL(string: UIApplication.openNotificationSettingsURLString) {
                Text("Notifications are off for OpenScreens. [Turn them on in Settings](\(settings.absoluteString))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }

    private var manage: some View {
        Button {
            isManaging = true
        } label: {
            HStack {
                Text(isUnpaid ? "See to the Payment" : "Manage or Cancel")
                Spacer()
                Image(systemName: "chevron.forward")
                    .imageScale(.small)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .font(.subheadline)
            .frame(minHeight: 46)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("ManageSubscription")
    }

    /// For somebody who subscribes, and would rather be done with it.
    @ViewBuilder
    private var lifetime: some View {
        if let price = pro.prices?[.lifetime] {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rather pay once?")
                        .font(.subheadline.weight(.semibold))
                    Text("Lifetime never renews. Cancel your subscription afterwards.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if pro.isWaitingForApproval {
                        Text(ProOffer.waiting)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let message = pro.message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    Task { await pro.buy(.lifetime, in: ProStoreWindow(purchase: purchase)) }
                } label: {
                    if pro.isBusy {
                        ProgressView()
                    } else {
                        Text(price.text)
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .fixedSize()
                .disabled(pro.isBusy)
                .accessibilityLabel(price.call)
                .accessibilityIdentifier("BuyLifetime")
            }
            .padding(16)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 20, style: .continuous))
        }
    }
}
#endif
