<p align="center"><img src="mac/icon-source.png" width="128" alt=""></p>

# FireGlider for Mac

A macOS app and command-line tool for the **Sharkoon FireGlider** gaming mouse (USB `09da:9090`, an A4Tech X7-family
mouse). Sharkoon only ships a Windows editor; this replaces it on the Mac. The protocol was worked out from that
editor; see [`mac/PROTOCOL.md`](mac/PROTOCOL.md).

Not affiliated with Sharkoon or A4Tech.

## Screenshots

| Buttons on this Mac | DPI & Report Rate | Mouse Memory |
|---|---|---|
| ![Buttons on this Mac](docs/mac.png) | ![DPI and report rate](docs/sensor.png) | ![Mouse memory](docs/memory.png) |

## What it does

| Tab | Stored where | What |
|---|---|---|
| Buttons on this Mac | this app, while it runs | Remap middle, back, forward and extra buttons to Back/Forward, Mission Control, middle click or any keyboard shortcut |
| DPI & Report Rate | the mouse, immediately | DPI level (1–6), report rate (125–1000 Hz) |
| Mouse Memory | the mouse's flash | What each button sends (mouse buttons, double/triple click, any key or shortcut, media keys, DPI cycle) and the DPI value of each level. Works without the app and on any computer. |

Flash writes are verified word by word, and the previous button program is saved to
`~/Library/Application Support/FireGlider/` first. The left button can't be remapped in flash, so a mistake can't
lock you out.

## Download

Get the DMG from [Releases](https://github.com/tellbow/fireglider-mac/releases) (Apple silicon, macOS 14 or newer) and
drag FireGlider to Applications. The app isn't notarized, so macOS blocks the first launch: open
System Settings → Privacy & Security and click **Open Anyway**, or run
`xattr -dr com.apple.quarantine /Applications/FireGlider.app`.

Settings stored in the mouse (DPI, report rate, Mouse Memory) keep working after you quit the app, on any computer.
Remapping under "Buttons on this Mac" only works while the app runs (closing the window is fine, quitting is not).

## Build

```sh
brew install libusb pkgconf
mac/build.sh        # builds mac/fireglider and mac/FireGlider.app, runs the flash encoder self-check
open mac/FireGlider.app
```

The app asks for Accessibility access (needed for remapping on the Mac and for recording shortcuts). `build.sh` signs
with your Apple Development certificate if you have one, so the permission survives rebuilds.

## Command line

```sh
mac/fireglider info                      # report rate, DPI level, raw status
mac/fireglider rate 1000                 # 125 | 250 | 500 | 1000
mac/fireglider dpi 3                     # DPI level 0-5
mac/fireglider buttons                   # dump the button program
mac/fireglider script-save file.bin      # back up the button program
mac/fireglider script-restore file.bin   # dry run; add --write to program it
```

## Other models

Other A4Tech-based mice with the same protocol (product IDs `9030`, `90b0`, `9033`, `9066`, `9062`, `9077`, `054f`,
`90a0`, `8090`) are recognised but untested. Flash writes are limited to the address range seen on the FireGlider.

## Ideas for future improvements

- **Menu bar mode and launch at login**, so Mac-side remapping is always on without a window in the Dock.
- **Remap only the FireGlider**: the event tap currently affects every mouse; filter by device via IOHIDManager.
- **Per-app mappings**: different button actions per frontmost app, switched automatically.
- **Hold-for-precision DPI**: drop to a low DPI level while a button is held, restore on release.
- **Click-chatter filter**: detect and suppress the double clicks worn switches produce (a known weak spot of
  this mouse family).
- **Profiles**: save, load and share button programs as files, and use the mouse's 5 mode tables as on-mouse
  profiles.
- **Macro editor**: key sequences with delays and short text snippets, stored in flash.
- **App-only buttons**: map a button to the mouse's vendor report, which the system ignores, and let the app run a
  Shortcut or script from it (push-to-talk, window tiling).
- **Separate X/Y DPI** per level (the flash table already stores both axes).
- **Universal, notarized releases**: Intel build and Developer ID signing, so Gatekeeper doesn't block the first
  launch.
- **More models**: verify the other A4Tech product IDs and their flash layout before enabling flash writes for them.

## Releases

Every push builds a DMG in GitHub Actions (artifact on the run). Pushing a tag such as `v0.2.0` also creates a
GitHub release with the DMG attached.

## License

MIT, see [LICENSE](LICENSE).
