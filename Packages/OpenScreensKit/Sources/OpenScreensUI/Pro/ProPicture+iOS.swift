#if os(iOS)
import SwiftUI

/// The picture on ``ProPage``: the same Mac twice, as this app shows it. In
/// Standard its desktop keeps its own size, and in High Performance it is made
/// for the screen it is on, with the Mac's sound. That is what there is more
/// of with Pro, and what somebody misses who has used up their minutes.
///
/// Nothing in it is drawn to look like a Mac. The desktops are a real one's,
/// set up with photos that anybody may use, and are in the app's own catalog
/// of pictures, in each of its languages.
struct ProPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How high all of it may be, on a screen that is short.
    var height: CGFloat = .infinity
    var isOnPad = UIDevice.current.userInterfaceIdiom == .pad

    /// The size of the device's screen, in the picture.
    private var screen: CGSize {
        // The edge of the device, and its name beneath it.
        let room = height - bezel * 2 - 26
        return isOnPad
            ? CGSize(width: 208, height: 156)
            : CGSize(width: min(max(room, 90), 215) * 0.46, height: min(max(room, 90), 215))
    }

    private var bezel: CGFloat { isOnPad ? 6 : 4 }

    var body: some View {
        HStack(alignment: .bottom, spacing: isOnPad ? 22 : 28) {
            VStack(spacing: 10) {
                device {
                    // As the app has it: across the screen, and black above
                    // and below.
                    Image("ProDesktop", bundle: .main)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
                .opacity(0.9)
                Text("Standard")
                    .opacity(0.85)
            }
            VStack(spacing: 10) {
                device {
                    Image(isOnPad ? "ProPad" : "ProPhone", bundle: .main)
                        .resizable()
                }
                HStack(spacing: 5) {
                    Text("High Performance")
                    Image(systemName: "speaker.wave.3.fill")
                        .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                }
                .fixedSize()
            }
        }
        .font(.caption.weight(.semibold))
        .accessibilityHidden(true)
    }

    /// A plain black edge, and no maker's device in particular.
    private func device<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let radius: CGFloat = isOnPad ? 9 : screen.width * 0.16
        return content()
            .frame(width: screen.width, height: screen.height)
            .background(.black)
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .padding(bezel)
            .background(.black, in: .rect(cornerRadius: radius + bezel, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius + bezel, style: .continuous)
                    .strokeBorder(.white.opacity(0.28), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
    }
}
#endif
