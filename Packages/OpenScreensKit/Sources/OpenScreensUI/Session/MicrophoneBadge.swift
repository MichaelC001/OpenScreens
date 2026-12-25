import OpenScreensCore
import SwiftUI

/// Says that the other computer hears this device's microphone, for as long
/// as it does, and closes the microphone to it when it is pressed.
///
/// The system has a mark of its own for a microphone in use. This one says
/// who is listening, in the session that is.
struct MicrophoneBadge: View {
    let session: RemoteSession
    /// Where there is no room for the words, which are otherwise there until
    /// they have been read.
    var isAlwaysBrief = false

    @State private var showsWords = true

    private static let timeToRead = Duration.seconds(4)

    var body: some View {
        if session.microphoneUse != .off {
            let isMuted = session.microphoneUse == .muted
            Button {
                session.setMicrophoneMuted(!isMuted)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                    if showsWords, !isAlwaysBrief {
                        Text(isMuted ? "Microphone Muted" : "Microphone On")
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 20)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(isMuted ? Color(white: 0.35) : .red, in: .capsule)
                .overlay { Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                // Easy to hit, and no more of the picture covered than that.
                .padding(.horizontal, 3)
                .frame(minWidth: 44, minHeight: 30)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .modifier(MicrophoneDescription(isMuted: isMuted))
            .animation(.smooth(duration: 0.25), value: showsWords)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .task(id: isMuted) {
                showsWords = true
                try? await Task.sleep(for: Self.timeToRead)
                if !Task.isCancelled { showsWords = false }
            }
        }
    }
}

/// The same among other buttons.
struct MicrophoneButton: View {
    let session: RemoteSession

    var body: some View {
        let isMuted = session.microphoneUse == .muted
        Button {
            session.setMicrophoneMuted(!isMuted)
        } label: {
            Label(
                isMuted ? "Unmute Microphone" : "Mute Microphone",
                systemImage: isMuted ? "mic.slash.fill" : "mic.fill")
        }
        .foregroundStyle(isMuted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
        .modifier(MicrophoneDescription(isMuted: isMuted))
    }
}

/// What the microphone does, said to those who do not see it, and what
/// pressing does about it.
private struct MicrophoneDescription: ViewModifier {
    let isMuted: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(isMuted ? "Microphone Muted" : "Microphone On")
            .accessibilityHint(isMuted ? "Unmute Microphone" : "Mute Microphone")
            .help(isMuted ? "Unmute Microphone" : "Mute Microphone")
            .onChange(of: isMuted, initial: true) {
                AccessibilityNotification.Announcement(
                    isMuted ? String(localized: "Microphone Muted") : String(localized: "Microphone On")).post()
            }
    }
}
