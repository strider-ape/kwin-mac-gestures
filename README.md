# Mac-like Gestures

3-finger touchpad gestures for KDE Plasma 6 on Wayland. Two parts:

- **The KWin script** works on its own, with nothing to compile. Sideways swipes open a strip of window previews you scrub through (`contents/ui/Switcher.qml`).
- **The optional C++ plugin** (`plugin/`) reads raw touchpad movement instead, and turns sideways swipes into a full-screen slide between apps, like swiping between full-screen apps and Split View screens on a Mac (`contents/ui/Slider.qml`). KWin's own 3-finger desktop swipe stops firing, so several virtual desktops work. While it's loaded it handles every 3-finger swipe; without it, the script does.

**With the plugin:**

| Gesture | Does |
|---|---|
| 3 fingers left / right | The whole screen slides to the next / previous app, following your fingers. A short swipe is enough, and a quick second one carries on from the first. [More below](#the-full-screen-slide). |
| 3 fingers down | Minimize all windows |
| 3 fingers up | Restore the windows the last down-swipe minimized, most recent on top |

**Script only:**

| Gesture | Does |
|---|---|
| Quick 3-finger flick, left or right | Straight back to the previous app, no strip shown (like tapping Alt+Tab) |
| 3 fingers right | App switcher you scrub while swiping: a strip of window previews (most recent first, like Alt+Tab). The highlight moves one app per short slide, slide back to go back to the current app, and lifting your fingers opens the highlighted app. You can also click a preview. |
| 3 fingers left | The same switcher, starting from the last (least recent) app and walking backwards |
| 3 fingers down / up | Minimize all / restore, as above |

KWin's own gestures still work alongside: 4 fingers up = Overview, 4 fingers down = desktop grid.

## The full-screen slide

With the plugin, each app has a page in a fixed row, in taskbar order: pinned apps in their pinned order, then the others in the order you opened them. A page shows the screen as it will look once you land on it.

**What gets a page**

- **Windows tiled side by side share one page**, like Split View on a Mac, whether you or a tiling script put them there. They count as tiled when together they fill at least 85% of the screen and each keeps at least half of itself in view, so an app that won't shrink to its tile's size still belongs. Landing there brings them all up and activates the one you used last.
- **An app with several windows has one page**, showing the window you used last; use the taskbar or Alt+Tab for the others. If one of its windows is tiled with other apps, that screen has its own page as well.
- **Dialogs stay with their app.**

**When it moves on**

- Lift after about a fifth of a page (80 units with the default travel) to go one over, even if your fingers have stopped. With some speed, less is enough.
- Lift earlier, or while moving back, to stay. A touch that only slips a few units never counts.
- To pass several pages in one swipe, drag until the one you want is more than half in view. A hard flick still moves only one.
- Swipe again while the slide is still landing and it carries on from where it is, without jumping to the end first.

## Requirements

- KDE Plasma 6 / KWin 6, Wayland session (built and tested on Plasma 6.3)
- A touchpad
- **Script only: one virtual desktop.** KWin's built-in 3-finger left/right swipe switches desktops and a script can't turn it off; with more than one desktop both fire. The plugin removes this limit.
- **Plugin:** built for the KWin version you run (tested on 6.3). Needs cmake, a C++ compiler, extra-cmake-modules and KWin, Qt 6 Quick and KService development files (Debian: `cmake g++ extra-cmake-modules kwin-dev qt6-declarative-dev libkf6service-dev`), and sudo to install into the Qt plugin folder.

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
| Finger travel per app | 45 units | Strip: less = faster scrubbing. A short slide is about 200 units |
| Hold at the edge, step every | 300 ms | Strip: how fast the highlight keeps moving while your fingers stay pushed at the end |
| Quick flick window | 180 ms | Strip: lift within this time to jump to the previous app; 0 turns flicks off |
| Animation | 110 ms | Strip: highlight glide and fade-in; 0 = none |
| Full-screen slide, travel per app | 400 units | Plugin: how far the fingers move for the row to follow by one whole page; less = faster. A swipe needs about a fifth of it |

Changes apply from the next swipe. The plugin reads the same settings group.

## Limits

- Script: KWin only reports swipe progress up to its 200-unit trigger distance, a short finger movement, so one slide covers about 4 apps. To go further, keep your fingers pushed at the end: the highlight keeps stepping, one app every 300 ms. The plugin has no such limit.
- The highlight stops at both ends of the strip; it never wraps around mid-swipe. The slide doesn't wrap either: past the first or last app it moves slower and springs back.
- The slide covers the screen you're on; windows on other screens stay put. It hasn't been tested with several monitors.
- A small window floating over other apps still has a page of its own, with whatever is behind it showing around it.
- If tiled windows are set to *Keep Below Others* (some tiling scripts do this), a normal window on top of them stays there when you land on their page.
- Script: reversing direction mid-swipe cancels one gesture before the other takes over; the switcher waits 120 ms before committing so this feels continuous.

## Editing

KWin caches QML by file path. After changing `contents/ui/main.qml`, reloading the installed script keeps running the old code until you log out and back in. To test changes without logging out, load a copy from a new path:

```bash
cp -r . /tmp/mac-gestures-test-$RANDOM   # new path each time
qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadDeclarativeScript /tmp/mac-gestures-test-XXXX/contents/ui/main.qml mac-gestures-test
qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start
```

Disable the installed copy first so both don't react to the same swipe.

**Plugin.** KWin keeps a plugin's library loaded until you log out, so a rebuild can't replace the running one. Build under another plugin id instead, install that `.so` beside the real one, and load it by that id over D-Bus:

```bash
cmake -S plugin -B plugin/build-dev -DMACGESTURES_DEV_NAME=kwin4_effect_macgestures_dev2
cmake --build plugin/build-dev -j1
sudo install -m 644 plugin/build-dev/bin/kwin4_effect_macgestures_dev2.so /usr/lib/x86_64-linux-gnu/qt6/plugins/kwin/effects/plugins/
qdbus6 org.kde.KWin /Effects org.kde.kwin.Effects.unloadEffect kwin4_effect_macgestures
qdbus6 org.kde.KWin /Effects org.kde.kwin.Effects.loadEffect kwin4_effect_macgestures_dev2
```

Helpers, all in the `[Script-mac-gestures]` group of `~/.config/kwinrc`:

- `Debug=true` logs every swipe to the journal (`journalctl --user -f | grep macgestures`) and offers `org.kde.kwin.MacGestures.replay` on `/MacGestures`: it plays a made-up swipe, e.g. `qdbus6 org.kde.KWin /MacGestures org.kde.kwin.MacGestures.replay "500:-400,100:0"` (500 ms moving 400 units left, then 100 ms still).
- `CaptureDir=<folder>` writes a timing trace of each slide there (`slide-*.txt`: input events, frames and slide positions); `CaptureImages=true` adds a contact sheet of the frames.
- `DevQmlDir=<folder>` (dev builds only) loads `host.qml`, `Switcher.qml` and `Slider.qml` from that folder instead of the built-in copy. Copy them to a new folder each time, then unload and load the dev effect. No rebuild needed.

Remove these keys when you're done.

The release rule (`commitAt`, `lookAhead`, `minTravel`, `flickSpeed`) is at the top of `Slider.qml`; which windows share a page is decided in `shareScreen()` and `startSlide()` in `plugin/host.qml`.

## License

MIT
