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
            Image(model.isAutomatic ? "walldrift" : "walldrift.paused")
                .accessibilityLabel(model.switchProblem != nil ? "Walldrift, needs attention" : model.isAutomatic ? "Walldrift" : "Walldrift, paused")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environment(model)
        }
        // Command-W instead of Command-Q, so closing Settings by habit can't stop switching.
        // The menu still has a Quit button.
        .commands {
            CommandGroup(replacing: .appTermination) {
                Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("w")
            }
        }
    }
}
