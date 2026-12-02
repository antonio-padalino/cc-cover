# CCCover

Hide the **Control Center icon** in the macOS menu bar.

On macOS 27 there's no setting for it: the old `defaults write … BentoBox` trick is ignored, and menu bar managers (Ice, Bartender) can't hide Control Center anymore. CCCover takes a blunter approach. It finds the icon through the Accessibility API and draws a small patch over it that matches your wallpaper (or a solid colour), so the icon looks gone.

One Swift file, no dependencies, no Dock icon.

## What it does

- Covers the Control Center icon on every Space, and follows it if menu bar items shift.
- Fills the gap to the neighbouring icons too, so the highlight capsule macOS 27.2 draws on volume/brightness changes stays hidden.
- Blocks clicks on that spot by default, or lets them through to Control Center if you'd rather keep it reachable.
- Fades out for Mission Control and when the menu bar auto-hides.
- Draws a thin divider where the icon was (optional).

Tested on macOS 27.2 with the built-in display. Known gaps: external displays aren't covered, and in full-screen apps the revealed menu bar shows the icon.

## Install

Needs the Xcode command line tools (`xcode-select --install`).

```bash
git clone https://github.com/antonio-padalino/cc-cover.git
cd cc-cover
./build.sh            # builds ~/Applications/CCCover.app
./build.sh --login    # same, plus a LaunchAgent that starts it at login and restarts it if it quits
```

On first launch macOS asks for **Accessibility** permission (System Settings → Privacy & Security → Accessibility). CCCover needs it to find where the icon is; it reads positions only.

### Keeping the permission across rebuilds (optional)

With ad-hoc signing, macOS forgets the Accessibility grant every time you rebuild. To avoid that, create a self-signed code-signing certificate once and `build.sh` will use it automatically:

1. Open **Keychain Access → Certificate Assistant → Create a Certificate…**
2. Name: `CCCover Local Signing`, Identity Type: Self-Signed Root, Certificate Type: **Code Signing**.
3. Rebuild with `./build.sh`.

## Settings

Everything is a `defaults` key in the `local.cccover` domain. Restart the app after changing one (`./build.sh --login` reloads it, or quit it from Activity Monitor).

| Key | Default | What it does |
|---|---|---|
| `mode` | `wallpaper` | `wallpaper` copies the slice of wallpaper behind the icon; `color` paints a solid colour |
| `color` | `#000000` | Hex colour used when `mode` is `color` |
| `passClicks` | `false` | `true` lets clicks through to Control Center |
| `divider` | `true` | `false` removes the white separator line |
| `fillGap` | `true` | `false` covers only the icon, not the space to its neighbours |
| `padding` | `0` | Extra points on each side (used when `fillGap` is off) |
| `extendBelow` | `2` | Extra points covered below the icon |
| `fadeDuration` | `0.4` | Fade-in time in seconds (`0` = instant) |
| `debug` | `false` | `true` paints the patch red so you can see where it sits |

Examples:

```bash
defaults write local.cccover mode -string color
defaults write local.cccover color -string "#1E1E1E"
defaults write local.cccover passClicks -bool true
```

The wallpaper mode assumes the default "Fill Screen" scaling. If your menu bar is a solid colour (for example with [notchify](https://github.com/antonio-padalino/notchify)), `color` mode with that colour is the most reliable.

## Uninstall

```bash
launchctl bootout gui/$(id -u)/local.cccover
rm -f ~/Library/LaunchAgents/local.cccover.plist
rm -rf ~/Applications/CCCover.app
defaults delete local.cccover
```

## License

[MIT](LICENSE)
