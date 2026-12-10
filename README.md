# Mac-like Gestures

3-finger touchpad gestures for KDE Plasma 6 on Wayland, as a plain KWin script. No daemon, no extra software.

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
- **One virtual desktop.** KWin's built-in 3-finger left/right swipe switches desktops and can't be turned off; with more than one desktop both fire.

## Install

```bash
git clone https://github.com/strider-ape/kwin-mac-gestures.git
cd kwin-mac-gestures
./install.sh
```

This installs the script with `kpackagetool6`, enables it in `kwinrc` and reloads KWin. You can also toggle it in **System Settings → Window Management → KWin Scripts**.

Optional touchpad settings (tap to click, natural scrolling, two-finger click = right-click), set over D-Bus so KWin saves them itself:

```bash
./install.sh touchpad
```

Remove with `./install.sh uninstall`.

## Settings

System Settings → Window Management → KWin Scripts → Mac-like Gestures → ⚙:

| Setting | Default | |
|---|---|---|
| Finger travel per app | 45 units | Less = faster scrubbing. KWin reports about 200 units per swipe |
| Hold at the edge, step every | 300 ms | How fast the highlight keeps moving while your fingers stay pushed at the end |
| Quick flick window | 180 ms | Lift within this time to jump to the previous app; 0 turns flicks off |
| Animation | 110 ms | Highlight glide and fade-in; 0 = none |

Changes apply from the next swipe.

## Limits

- KWin only reports swipe progress up to its 200-unit trigger distance, a short finger movement, so one slide covers about 4 apps. To go further, keep your fingers pushed at the end: the highlight keeps stepping, one app every 300 ms.
- The highlight stops at both ends of the strip; it never wraps around mid-swipe.
- Reversing direction mid-swipe cancels one gesture before the other takes over; the script waits 120 ms before committing so this feels continuous.

## Editing

KWin caches QML by file path. After changing `contents/ui/main.qml`, reloading the installed script keeps running the old code until you log out and back in. To test changes without logging out, load a copy from a new path:

```bash
cp -r . /tmp/mac-gestures-test-$RANDOM   # new path each time
qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadDeclarativeScript /tmp/mac-gestures-test-XXXX/contents/ui/main.qml mac-gestures-test
qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start
```

Disable the installed copy first so both don't react to the same swipe.

## License

MIT
