# Production readiness

An audit of version 1.0 (`97d1472`) and what version 1.1 does about it. Line numbers refer to 1.0.

## Findings

| | Where | Problem | Now |
|---|---|---|---|
| P1 | `WallpaperStore.swift:193` | A deleted backup was replaced with already changed settings | Switching stops until you choose Replace Backup |
| P1 | `WallpaperStore.swift:188` | A damaged but readable backup was trusted | SHA-256 checksum |
| P1 | `WallpaperStore.swift:178` | Not flushed to disk, and a crash mid-switch was never repaired | Flush, read back, rename, and a journal |
| P1 | `WallpaperStore.swift:155-178` | A wallpaper picked at the same moment could be overwritten | Read again just before writing, and leave it alone if it changed |
| P1 | `AppModel.swift:114-157, 194` | Wake events each ran a check, and some requests were dropped | One queue and one timer |
| P1 | `AppModel.swift:207-211` | One failure turned automatic switching off for good | Waits of 15 and 60 minutes, then stops after three |
| P2 | `WallpaperStore.swift:101-106` | An unreadable Apple wallpaper list was ignored | Refuses to switch |
| P2 | `WallpaperStore.swift:111` | Unfinished downloads counted as downloaded | Checks that the video file is complete |
| P2 | `IndexEditor.swift:51` | Field types weren't checked before editing | Checked, or nothing is written |
| P2 | `AppModel.swift` | Scheduling couldn't be tested | Moved to `SwitchEngine`, with a replaceable clock |
| P2 | `AppModel.swift:278, 297` | Lost location access and unapproved login items were silent | Shown in Settings |
| P2 | `MenuView.swift:157, 201` | Pictures were kept forever or reloaded on every redraw | Small caches macOS can empty |
| P2 | Project | No logging, diagnostics or hardened runtime | Added |
| P3 | `MenuView.swift:86` | Polar night asked for a location | Explains fixed times |
| P3 | `WallpaperAgentRestarter.swift:30` | Ran `pgrep` four times a second and matched by name | Asks the system directly and matches Apple's full path |

## Gaps found in 1.1 and resolved

Found by attacking 1.1 with hostile tests. All three were resolved in commit `deb9a6c`, each with its own test.

- **P2** `WallpaperStore.swift`, `commit`: a wallpaper picked during a failing switch was overwritten by the rollback. **Resolved:** it is kept until the next scheduled switch.
- **P2** `IndexEditor.swift`, `visit`: if macOS renames "Linked" or "Desktop" in only some places, those places were skipped. **Resolved:** the whole file is refused.
- **P2** `BackupVault.swift`, `health`: deleting both the backup and its checksum looked like a first launch, so the next switch saved the current settings as the original. **Resolved:** a flag in the app's settings remembers the backup, and switching stops until you choose Replace Backup.

## Limits

- Walldrift can confirm that macOS kept the setting and that the wallpaper process is running. It can't see what is drawn on the desktop.
- The layout check covers every field Walldrift reads or replaces. Unknown extra fields are kept, not refused, because macOS stores several kinds of wallpaper and refusing them all would stop switching for people whose Mac is fine.
- A checksum catches damage and accidental edits. It isn't protection against someone who can already change files in your account.
- A backup made by version 1.0 has no checksum. It gets one at the next switch, after checking that it's readable.

## Still to check by hand

- [x] A real switch with 1.1, including the first one after updating from 1.0: Tahoe Night and Day on 23 December 2026, macOS 27.3.1. The 1.0 backup was kept and got its checksum.
- [ ] All three Sequoia wallpapers (their IDs match Apple's list on macOS 27.3.1)
- [ ] Current location under the hardened runtime (worked in 1.0, without it)
- [ ] Sleep, wake and restart with 1.1 (worked in 1.0)
- [ ] First launch of the unnotarized app on another Mac, through **Open Anyway**
