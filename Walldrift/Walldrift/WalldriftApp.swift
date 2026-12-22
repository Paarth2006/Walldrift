import SwiftUI

@main
struct WalldriftApp: App {
    @State private var model: AppModel

    init() {
        let model = AppModel.live()
        // Xcode previews launch the app too, and must never change the wallpaper.
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == nil {
            model.start()
        }
        _model = State(initialValue: model)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView().environment(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
                .accessibilityLabel("Walldrift")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(model)
        }
    }
}
