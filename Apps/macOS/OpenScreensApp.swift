import OpenScreensUI
import SwiftUI

@main
struct OpenScreensApp: App {
    @NSApplicationDelegateAdaptor private var delegate: OpenScreensAppDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        OpenScreensScenes(model: model)
    }
}
