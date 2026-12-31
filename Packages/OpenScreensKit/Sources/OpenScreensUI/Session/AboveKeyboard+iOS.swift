#if os(iOS)
import SwiftUI
import UIKit

/// Keeps a card with something to type in above the on-screen keyboard.
///
/// The screen of a session does not move for a keyboard. The desktop makes
/// room by itself for the one that types into it, and a screen that became
/// shorter would be taken for one that was folded. A card that is shown over
/// the desktop has to look after its own keyboard then. It goes to the
/// middle of the room that is left, and can be scrolled where that is less
/// than it is tall, as on a phone on its side.
struct AboveKeyboard<Field: Hashable, Content: View>: View {
    /// What is being typed in, which is kept in view. The field has it for
    /// its identity.
    let field: Field?
    @ViewBuilder let content: Content

    /// How far the keyboard comes up over the room there is for the card.
    @State private var covered: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            let room = max(geometry.size.height - (covered > 0 ? covered + 12 : 0), 0)
            ScrollViewReader { reader in
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, minHeight: room)
                }
                .scrollBounceBehavior(.basedOnSize)
                // Its shadow, and what is scrolled past the top of the card.
                .scrollClipDisabled()
                .frame(height: room)
                .onChange(of: room) { show(field, with: reader) }
                .onChange(of: field) { show(field, with: reader) }
            }
        }
        .background {
            KeyboardReader(covered: $covered)
        }
    }

    private func show(_ field: Field?, with reader: ScrollViewProxy) {
        guard let field, covered > 0 else { return }
        withAnimation(.smooth(duration: 0.25)) {
            reader.scrollTo(field, anchor: .center)
        }
    }
}

/// Says how much of the view it is behind the keyboard covers, from the
/// bottom of it.
private struct KeyboardReader: UIViewRepresentable {
    @Binding var covered: CGFloat

    func makeUIView(context: Context) -> KeyboardReaderView {
        KeyboardReaderView()
    }

    func updateUIView(_ view: KeyboardReaderView, context: Context) {
        view.onChange = { [$covered] covered, duration in
            withAnimation(.smooth(duration: duration)) {
                $covered.wrappedValue = covered
            }
        }
    }
}

private final class KeyboardReaderView: UIView {
    var onChange: (_ covered: CGFloat, _ duration: Double) -> Void = { _, _ in }
    private var keyboardFrame: CGRect?
    private var covered: CGFloat = 0

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardFrameWillChange(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(keyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func keyboardFrameWillChange(_ notification: Notification) {
        guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        keyboardMoved(to: frame, notification)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        keyboardMoved(to: nil, notification)
    }

    private func keyboardMoved(to frame: CGRect?, _ notification: Notification) {
        if let screen = notification.object as? UIScreen, screen !== window?.screen { return }
        keyboardFrame = frame
        measure(duration: notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A window that is moved or made larger under a keyboard that stays.
        // Not in the middle of the layout this is a part of.
        guard keyboardFrame != nil else { return }
        Task { [weak self] in self?.measure(duration: 0.25) }
    }

    private func measure(duration: Double) {
        let frame = window.flatMap { window in
            keyboardFrame.map { convert($0, from: window.screen.coordinateSpace) }
        }
        let covered = KeyboardObstruction(frame: frame, in: bounds).bottomInset
        guard covered != self.covered else { return }
        self.covered = covered
        onChange(covered, duration)
    }
}
#endif
