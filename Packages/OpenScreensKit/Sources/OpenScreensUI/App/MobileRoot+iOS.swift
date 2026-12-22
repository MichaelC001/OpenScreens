#if os(iOS)
import OpenScreensCore
import SwiftUI
import UIKit

extension View {
    /// Runs `action` when the app has left the screen with every window it
    /// has. An iPad can show it in several, and one of them that is closed,
    /// or put behind another, says nothing about the rest.
    func onAppLeave(perform action: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didEnterBackgroundNotification)
        ) { _ in action() }
    }
}

/// The root of the iPhone and iPad app.
public struct OpenScreensMobileRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    private let model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        LibraryView()
            // Finds out whether this is a phone that folds, before anything
            // that is only for one is shown.
            .background {
                DeviceHingeListener()
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            .updateNotices()
            .environment(model)
            .appLock()
            .environment(model)
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active {
                    model.becomeActive()
                }
            }
            .onAppLeave {
                // Discovery has no business running out of sight, and the
                // library should be on disk before the app sleeps.
                model.resignActive()
            }
    }
}
#endif
