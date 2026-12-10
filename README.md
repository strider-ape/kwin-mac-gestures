# Mac-like Gestures

3-finger touchpad gestures for KDE Plasma 6 on Wayland. Two parts that share one switcher (`contents/ui/Switcher.qml`):

- **The KWin script** works on its own, with nothing to compile.
- **The optional C++ plugin** (`plugin/`) reads raw touchpad movement instead. You can slide as far as you like, and KWin's own 3-finger desktop swipe stops firing, so several virtual desktops work. While it's loaded it handles every 3-finger swipe; without it, the script does.

| Gesture | Does |
|---|---|
| Quick 3-finger flick, left or right | Straight back to the previous app, no strip shown (like tapping Alt+Tab) |
| 3 fingers right | App switcher you scrub while swiping: a strip of window previews (most recent first, like Alt+Tab). The highlight moves one app per short slide, slide back to go back to the current app, and lifting your fingers opens the highlighted app. You can also click a preview. |
| 3 fingers left | The same switcher, starting from the last (least recent) app and walking backwards |
| 3 fingers down | Minimize all windows |
| 3 fingers up | Restore the windows the last down-swipe minimized, most recent on top |

KWin's own gestures still work alongside: 4 fingers up = Overview, 4 fingers down = desktop grid.

## Requirements

- KDE Plasma 6 / KWin 6, Wayland session (built and tested on Plasma 6.3)
- A touchpad
- **Script only: one virtual desktop.** KWin's built-in 3-finger left/right swipe switches desktops and a script can't turn it off; with more than one desktop both fire. The plugin removes this limit.
- **Plugin:** built for the KWin version you run (tested on 6.3). Needs cmake, a C++ compiler, extra-cmake-modules and KWin + Qt 6 Quick development files (Debian: `cmake g++ extra-cmake-modules kwin-dev qt6-declarative-dev`), and sudo to install into the Qt plugin folder.

## Install

```bash
git clone https://github.com/strider-ape/kwin-mac-gestures.git
cd kwin-mac-gestures
./install.sh
```

This installs the script with `kpackagetool6`, enables it in `kwinrc` and reloads KWin. You can also toggle it in **System Settings → Window Management → KWin Scripts**.

Then, optionally, the plugin. It builds with one job, then asks for sudo:

```bash
./install.sh plugin
```

It is enabled at login and toggled in **System Settings → Desktop Effects → Mac-like Gestures (raw input)**. Remove it with `./install.sh plugin-uninstall`. After a KWin update, run `./install.sh plugin` again: a plugin built for another KWin version won't load (swipes then go to the script).

Optional touchpad settings (tap to click, natural scrolling, two-finger click = right-click), set over D-Bus so KWin saves them itself:

```bash
./install.sh touchpad
```

Remove with `./install.sh uninstall`.

## Settings

System Settings → Window Management → KWin Scripts → Mac-like Gestures → ⚙:

| Setting | Default | |
|---|---|---|
| Finger travel per app | 45 units | Less = faster scrubbing. A short slide is about 200 units |
| Hold at the edge, step every | 300 ms | Script only: how fast the highlight keeps moving while your fingers stay pushed at the end |
| Quick flick window | 180 ms | Lift within this time to jump to the previous app; 0 turns flicks off |
| Animation | 110 ms | Highlight glide and fade-in; 0 = none |

Changes apply from the next swipe. The plugin reads the same settings.

## Limits

- Script: KWin only reports swipe progress up to its 200-unit trigger distance, a short finger movement, so one slide covers about 4 apps. To go further, keep your fingers pushed at the end: the highlight keeps stepping, one app every 300 ms. The plugin has no such limit.
- The highlight stops at both ends of the strip; it never wraps around mid-swipe.
- Script: reversing direction mid-swipe cancels one gesture before the other takes over; the switcher waits 120 ms before committing so this feels continuous.

## Editing

KWin caches QML by file path. After changing `contents/ui/main.qml`, reloading the installed script keeps running the old code until you log out and back in. To test changes without logging out, load a copy from a new path:

```bash
cp -r . /tmp/mac-gestures-test-$RANDOM   # new path each time
qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadDeclarativeScript /tmp/mac-gestures-test-XXXX/contents/ui/main.qml mac-gestures-test
qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start
```

Disable the installed copy first so both don't react to the same swipe.

**Plugin.** KWin keeps a plugin's library loaded until you log out, so a rebuild can't replace the running one. Two helpers, both in the `[Script-mac-gestures]` group of `~/.config/kwinrc`:

- `Debug=true` logs every swipe to the journal (`journalctl --user -f | grep macgestures`).
- `DevQmlDir=<folder>` makes the plugin load `host.qml` and `Switcher.qml` from that folder instead of its built-in copy. Copy both there (a new folder each time), then unload and load the effect again over D-Bus (`org.kde.kwin.Effects.unloadEffect` / `loadEffect kwin4_effect_macgestures`). No rebuild needed.

For C++ changes, build under another plugin id with `cmake -DMACGESTURES_DEV_NAME=kwin4_effect_macgestures_dev2 …`, install that `.so` beside the real one, and load it by that id.

## License

MIT
