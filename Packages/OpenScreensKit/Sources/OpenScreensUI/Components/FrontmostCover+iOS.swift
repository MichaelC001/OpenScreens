#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Covers everything in this view's window, what has been presented from
    /// it included. An overlay is part of the view it is put on, and a sheet,
    /// an alert or the keyboard is in front of that.
    func frontmost<Cover: View>(
        isPresented: Bool, @ViewBuilder cover: @escaping () -> Cover
    ) -> some View {
        background {
            FrontmostCover(isPresented: isPresented, cover: cover)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }
}

/// Finds the window it is in and keeps one with the cover in front of it.
private struct FrontmostCover<Cover: View>: UIViewRepresentable {
    let isPresented: Bool
    let cover: () -> Cover

    func makeUIView(context: Context) -> CoverAnchor {
        CoverAnchor()
    }

    func updateUIView(_ anchor: CoverAnchor, context: Context) {
        anchor.makeCover = isPresented ? { UIHostingController(rootView: cover()) } : nil
    }

    static func dismantleUIView(_ anchor: CoverAnchor, coordinator: ()) {
        anchor.makeCover = nil
    }
}

private final class CoverAnchor: UIView {
    /// Makes what covers the window, while it is to be covered.
    var makeCover: (() -> UIViewController)? {
        didSet { follow() }
    }

    private var coverWindow: UIWindow?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        follow()
    }

    private func follow() {
        if let makeCover, let window, let scene = window.windowScene {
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
            coverWindow?.isHidden = true
            coverWindow = cover
        } else if makeCover == nil, let cover = coverWindow {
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
