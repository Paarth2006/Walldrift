<div align="center">

<img src="docs/icon.png" width="128" alt="Walldrift icon: a low sun, an arc of light and mountains over a lake">

# Walldrift

### Your Mac, living the same day you are.

Morning light when you open the lid. Stars when you should probably close it.

![macOS 27](https://img.shields.io/badge/macOS-27-000000?style=for-the-badge&logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=for-the-badge&logo=swift&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-Liquid%20Glass-0A84FF?style=for-the-badge&logo=swift&logoColor=white)
![Dependencies](https://img.shields.io/badge/dependencies-0-34C759?style=for-the-badge)

</div>

Walldrift is a small menu bar app that changes Apple's live wallpapers as your day changes: Tahoe Morning at sunrise, Tahoe Day, Tahoe Evening before sunset, Tahoe Night after dark. It follows the real sun where you live, or times you choose.

## 📸 Screenshots

| Evening, in light mode | Night, in dark mode |
|:---:|:---:|
| <img src="docs/menu-evening.png" width="320" alt="Menu showing Tahoe Evening with automatic switching on"> | <img src="docs/menu-night.png" width="320" alt="Menu showing Tahoe Night, the next switch at 6:40 AM, and sunrise and sunset times"> |

| In the menu bar: on | In the menu bar: paused |
|:---:|:---:|
| <img src="docs/menubar-on.png" width="200" alt="Menu bar icon when on: a solid arched window with a crescent moon over mountains"> | <img src="docs/menubar-paused.png" width="200" alt="Menu bar icon when paused: the same arched window as an outline"> |

| Choose your wallpapers | Follow the sun |
|:---:|:---:|
| <img src="docs/wallpapers.png" width="380" alt="Wallpaper settings with the Tahoe set"> | <img src="docs/schedule.png" width="300" alt="Schedule settings for New Delhi with sunrise, sunset and offset sliders"> |

<sub>The real menu and settings, shown with sample data.</sub>

## 💭 The origin story

It started with one small question:

> *Can't my Mac show me the Tahoe morning wallpaper in the morning, then day, then evening, then night?*

I love those four videos. It's the same lake in four different moods, and I wanted mine to move through them with me. I wanted to open my MacBook in the morning and have it feel like morning.

The answer was *almost*. macOS 27 can switch automatically, but only for the new Golden Gate wallpaper, and only between light and dark. Shuffle has no idea what time it is. The four Tahoe wallpapers were sitting right there on my Mac, and nothing connected them to the sky outside.

So I decided to make the thing that does.

Then I got scared. Apple has no official way to set a live wallpaper, so an app has to edit a settings file and restart the part of macOS that draws the desktop. And the Mac I'd be trying it on was my own MacBook. Before anything else, I had one rule: **it must not hurt my Mac.**

That fear shaped the app more than any feature did. It's why Walldrift opens paused. It's why it makes a backup before its first change, checks its own work, and puts things back if macOS says no. I wanted something gentle enough that I'd trust it on my own machine.

It's a tiny app for a tiny feeling. But I look at this screen all day, and I'd like it to know what time it is.

*Paarth*

## ✨ What it does

- **🌍 Follows your real sky.** Sunrise and sunset are calculated on your Mac for your city or current location. Shift each switch by up to three hours.
- **🕕 Or your own clock.** Set four fixed times instead.
- **🏞️ Three sets, or your own mix.** Tahoe, Golden Gate and Sequoia, with any wallpaper for any part of the day.
- **😴 Catches up after sleep.** If your Mac slept through sunset, it wakes up to the right wallpaper.
- **✋ Respects your choice.** Pick another wallpaper by hand and it stays until the next switch. Or pause everything.
- **🔕 Stays quiet.** No Dock icon, and notifications are off unless you want them.

## ⬇️ Download

**[Get Walldrift 1.0](https://github.com/Paarth2006/Walldrift/releases/tag/v1.0)**. It's free, and needs an Apple silicon Mac with macOS 27.3 or later.

It isn't notarized by Apple, so macOS blocks it the first time. Open it once, then go to **System Settings > Privacy & Security** and click **Open Anyway**. The release page has the full steps.

## 🚀 Build it yourself

You need macOS 27.3 or later and Xcode 27.3 or later.

```bash
git clone https://github.com/Paarth2006/Walldrift.git
open Walldrift/Walldrift/Walldrift.xcodeproj
```

Press **Command-R**, then look for the small arched window with a moon in your menu bar. It's an outline while paused, and solid when switching is on. There's no window, and nothing changes until you say so.

For everyday use, choose **Product > Show Build Folder in Finder**, copy `Walldrift.app` from `Products/Debug` to Applications, and open that copy before turning on **Launch at login**.

## 🧭 A two-minute walkthrough

1. Open **Settings > Wallpapers** and check that your four wallpapers say **Downloaded**. If not, click **Open Wallpaper Settings…** and download them there.
2. Open **Settings > General** and click **Test All 4 Switches**. This checks everything and changes nothing.
3. Click **Night** in the menu. Expect a short flicker, then stars.
4. In **Settings > Schedule**, choose **Sunrise & Sunset** and enter your city.
5. Turn on **Automatic Switching**, and let the day happen.

## 🛟 How it keeps your Mac safe

Each switch goes through the same steps:

1. **Check.** The video must be downloaded and the settings file must look familiar. If not, it stops before touching anything.
2. **Back up.** The first switch saves your original settings.
3. **Switch.** It edits your wallpaper settings and restarts your own `WallpaperAgent` process.
4. **Verify.** If macOS rejected the change, it puts the previous settings back.
5. **Back off.** It waits 15 minutes, then an hour, before trying again. After three failures in a row it stops until you click **Try Again**, so your desktop never flickers in a loop.

The backup has a SHA-256 checksum. If the backup is ever damaged, changed or missing, Walldrift stops switching and tells you. New settings are flushed to disk and read back before they replace the old file in one step, and a switch cut short by a crash is finished at the next launch.

It never asks for an administrator password. All Spaces and displays get the same wallpaper, and a separately chosen screen saver is left alone.

<details>
<summary>Files it touches</summary>

- Your wallpaper settings: `~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`
- Its backup and checksum: `Index.backup.plist` and `Index.backup.sha256` in `~/Library/Application Support/Walldrift`
- `Switch.journal.plist` in the same folder, only while a switch is running

City search and place names use Apple Maps. Everything else stays on your Mac.

</details>

## 🛠️ How it's built

```text
Walldrift/                    The app (SwiftUI)
├── WalldriftApp.swift        Menu bar and Settings scenes
├── AppModel.swift            Connects the engine to the interface
├── SystemServices.swift      Wake and clock events, login item, notifications
├── MenuView.swift            The menu
├── SettingsView.swift        Schedule, Wallpapers and General tabs
├── LocationService.swift     Current location and city search
└── WallpaperAgentRestarter.swift

WalldriftCore/                The logic (Swift package, no UI)
├── SolarCalculator.swift     NOAA sunrise and sunset equations, offline
├── Schedule.swift            Which wallpaper, and when
├── Catalog.swift             The wallpapers and sets
├── IndexEditor.swift         Careful edits to the settings file
├── AssetLibrary.swift        Finds the wallpapers and spots unfinished downloads
├── BackupVault.swift         The backup and its checksum
├── WallpaperStore.swift      Back up, switch, verify, roll back, recover
├── SwitchEngine.swift        One queue, one timer, one explicit state
├── CircuitBreaker.swift      Limits retries
├── Diagnostics.swift         Copy Debug Info
└── System.swift              Clock, files and process, behind protocols
```

The code that restarts a real system process lives only in the app. The core package can't reach it, so its tests can't touch your desktop.

```bash
cd Walldrift/WalldriftCore && swift test
```

## ✅ Tested

- **Unit tests:** 91 tests cover sun times, daylight saving, polar seasons, schedules, retries, bursts of wake events, interrupted switches, backups, damaged files and rollback. They use temporary folders, a fake wallpaper process and a fake clock.
- **Real switching:** an earlier version was tested on macOS 27.3.1 in a virtual machine, because of the one rule above. All four Tahoe wallpapers switched in about two seconds each and stayed put. After a forced failure, Walldrift went back to the previous wallpaper. Restoring the backup brought the original back.
- **The app itself:** in the same virtual machine, the menu, city search, notifications and Safe Test worked, and Evening became Night by itself at the scheduled time.
- **Everyday use:** with version 1.0 on my own Mac, I checked several displays and Spaces, waking from sleep, starting at login after a restart, using the current location, and switching the Golden Gate set for real. With version 1.1, I switched to Tahoe Night and back to Day, about two seconds each.
- **Not checked yet:** the Sequoia set, the first launch on another Mac, and current location and waking from sleep with version 1.1.

A future macOS update could change how wallpapers are stored. Walldrift checks the layout before every change and refuses to write if it doesn't recognise it.

What still needs checking by hand is listed in [Production readiness](docs/production-readiness.md).

## 🐞 Something wrong?

Click **Copy Debug Info** in **Settings > General** and paste it into a [new issue](https://github.com/Paarth2006/Walldrift/issues). It leaves out your location and your name. For more detail, run the command below. Its log has the times of each switch, which hint at where you live, so check it before sharing:

```bash
log show --last 1d --info --predicate 'subsystem == "com.Paarth.Walldrift"'
```

## 📦 Signing and notarization

The app is signed ad hoc, so macOS asks before opening it the first time. It already uses the hardened runtime, with location as its only entitlement. It can't be sandboxed, because it edits another app's settings file, so the Mac App Store isn't an option.

To notarize it, you'd need a paid Apple Developer account, then:

1. Set your team in Xcode, and archive with a **Developer ID Application** certificate.
2. Send the archive with `xcrun notarytool submit --wait`.
3. Run `xcrun stapler staple Walldrift.app`, then zip it.

## 👋 Saying goodbye

1. **Settings > Wallpapers > Restore Backup…**
2. **Settings > General**: turn off **Launch at login**.
3. Quit Walldrift and delete the app. You can also delete `~/Library/Application Support/Walldrift`.

If anything ever looks wrong, choose any wallpaper in **System Settings > Wallpaper**, and macOS writes its own settings again.

## 🙏 Thanks

- Apple, for wallpapers worth building an app around. The videos belong to Apple and aren't included here.
- NOAA, for publishing the solar equations.

## 📄 License

Walldrift is released under the [MIT License](LICENSE). Apple's wallpapers, including those shown in the screenshots, belong to Apple.

<div align="center">
<br>

**Made by [Paarth Singh](https://github.com/Paarth2006), for anyone who has ever looked up from a screen and wondered where the day went.** 🌙

</div>
