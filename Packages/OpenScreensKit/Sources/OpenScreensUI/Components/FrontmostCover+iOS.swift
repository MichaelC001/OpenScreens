#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Covers everything in this view's window, what has been presented from
    /// it included. An overlay is part of the view it is put on, and a sheet,
    /// an alert or the keyboard is in front of that.
    ///
    /// - Parameters:
    ///   - isPresented: Whether it is covered now.
    ///   - onceLeft: Whether it is covered from when it leaves the screen
    ///     until it is back.
    func frontmost<Cover: View>(
        isPresented: Bool, onceLeft: Bool, @ViewBuilder cover: @escaping () -> Cover
    ) -> some View {
        background {
            FrontmostCover(isPresented: isPresented, onceLeft: onceLeft, cover: cover)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// Finds the window it is in and keeps one with the cover in front of it.
private struct FrontmostCover<Cover: View>: UIViewRepresentable {
    let isPresented: Bool
    let onceLeft: Bool
    let cover: () -> Cover

    func makeUIView(context: Context) -> CoverAnchor {
        CoverAnchor()
    }

    func updateUIView(_ anchor: CoverAnchor, context: Context) {
        anchor.makeCover = { UIHostingController(rootView: cover()) }
        anchor.isPresented = isPresented
        anchor.isPresentedOnceLeft = onceLeft
        anchor.follow()
    }

    static func dismantleUIView(_ anchor: CoverAnchor, coordinator: ()) {
        anchor.isPresented = false
        anchor.isPresentedOnceLeft = false
        anchor.follow()
    }
}

private final class CoverAnchor: UIView {
    /// Makes what covers the window.
    var makeCover: (() -> UIViewController)?
    var isPresented = false
    var isPresentedOnceLeft = false

    private var hasLeft = false
    private var coverWindow: UIWindow?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // The app switcher's picture of the window is taken as soon as these
        // have been told that it has left. A view that follows its scene's
        // phase is drawn again only after that.
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(sceneDidEnterBackground),
            name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(
            self, selector: #selector(sceneDidActivate),
            name: UIScene.didActivateNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func sceneDidEnterBackground(_ notification: Notification) {
        guard let scene = window?.windowScene, notification.object as? UIScene === scene else { return }
        hasLeft = true
        follow()
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard let scene = window?.windowScene, notification.object as? UIScene === scene else { return }
        hasLeft = false
        follow()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        follow()
    }

    func follow() {
        let isCovered = isPresented || (hasLeft && isPresentedOnceLeft)
        if isCovered, let makeCover, let window, let scene = window.windowScene {
            guard coverWindow?.windowScene !== scene else { return }
            let controller = makeCover()
            controller.view.backgroundColor = .clear
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            cover.rootViewController = controller
            // Nothing behind it is reached by touch, by keyboard or by
            // VoiceOver.
            cover.accessibilityViewIsModal = true
            window.endEditing(true)
            cover.makeKeyAndVisible()
            cover.layoutIfNeeded()
            coverWindow?.isHidden = true
            coverWindow = cover
        } else if !isCovered, let cover = coverWindow {
            coverWindow = nil
            window?.makeKey()
            UIView.animate(withDuration: 0.25) {
                cover.alpha = 0
            } completion: { _ in
                cover.isHidden = true
            }
        }
    }
}
#endif
