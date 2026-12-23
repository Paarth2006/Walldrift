# Contributing to Walldrift

Thanks for wanting to help. Bug reports, ideas, documentation fixes and code are all welcome. By taking part, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Report a bug or suggest an idea

[Open an issue](https://github.com/Paarth2006/Walldrift/issues/new/choose) and pick a form. For bugs, click **Copy Debug Info** in **Settings > General** and paste the result. It leaves out your location and your name.

Found a security problem? Follow the [security policy](SECURITY.md) instead of opening an issue.

A useful way to help without writing code is to try something from [Still to check by hand](docs/production-readiness.md#still-to-check-by-hand) and tell me how it went.

## Set up

You need an Apple silicon Mac with macOS 27.3 or later, and Xcode 27.3 or later.

```bash
git clone https://github.com/Paarth2006/Walldrift.git
cd Walldrift/WalldriftCore && swift test
```

To run the app, open `Walldrift/Walldrift.xcodeproj` from the top of the repository and press **Command-R**.

**Running the app can change your real wallpaper settings.** It opens paused the first time, and changes nothing until you pick a wallpaper or turn on **Automatic Switching**. The tests never touch your settings. If you're changing how switching works, try it in a macOS virtual machine first.

## The one rule

Walldrift must not hurt anyone's Mac. Please keep these true:

- **When unsure, don't write.** If the settings file looks unfamiliar, stop before changing anything.
- **Back up first, check afterwards.** Every change can be undone.
- **Respect the person's choice.** A wallpaper picked by hand stays until the next switch.
- **Keep tests away from the real desktop.** Use temporary folders and the fakes in `Fakes.swift`. Code that restarts `WallpaperAgent` belongs in the app, never in `WalldriftCore`.
- **Keep location private.** Never put a place, coordinates or switch times in logs meant for sharing or in debug info.

## Send a pull request

1. For anything bigger than a small fix, open an issue first so we can agree on the approach.
2. Make a branch from `main`, and keep it to one change.
3. Put logic in `WalldriftCore` with a test. For a bug, add a test that fails without your fix.
4. Run `swift test`, and build the app in Xcode without new warnings.
5. Say what you changed, why, and how you checked it. Add screenshots if the interface changed.

Please match the style of the code around you, and don't add dependencies without asking first. Walldrift has none.

Your contribution will be released under the [MIT License](LICENSE).
