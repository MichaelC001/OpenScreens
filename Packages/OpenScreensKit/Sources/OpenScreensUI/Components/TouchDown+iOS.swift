#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Says when a finger or a pointer comes down on this view, and leaves
    /// the touch to whatever it is on. A menu keeps its touches from the
    /// gestures of SwiftUI, and is opened with no word of it.
    func onTouchDown(_ action: @escaping () -> Void) -> some View {
        gesture(TouchDown(action: action))
    }
}

private struct TouchDown: UIGestureRecognizerRepresentable {
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesEnded = false
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: Recognizer, context: Context) {
        recognizer.action = action
    }

    /// Never recognizes anything, so nothing else has to wait for it or give
    /// way to it.
    final class Recognizer: UIGestureRecognizer {
        var action: (() -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            action?()
            state = .failed
        }
    }
}
#endif
