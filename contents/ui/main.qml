/*
    3-finger touchpad gestures for KWin 6 (Wayland), Windows/Mac style.
    The switcher itself is Switcher.qml; this script feeds it from KWin's
    SwipeGestureHandlers. With the C++ plugin loaded (plugin/), 3-finger
    swipes never reach these handlers: the plugin drives the same Switcher
    from raw touchpad movement instead.

    3 fingers left/right, quick flick -> the previous app, no strip shown
    3 fingers left/right, slower     -> scrub through the app strip
    3 fingers down -> minimize all      3 fingers up -> restore them

    KWin limits for scripts: progress is only reported up to its 200-unit
    trigger distance, so apps past that are reached by holding the fingers
    at the edge; and KWin's built-in 3-finger left/right swipe switches
    virtual desktops too, so keep ONE virtual desktop. The plugin removes
    both limits.

    Settings: System Settings -> Window Management -> KWin Scripts ->
    Mac-like Gestures (contents/config/main.xml).

    Note for editing: KWin caches QML by file path. After changing this file,
    reloading the installed script keeps running the old code until you log
    out and back in. To test changes, load a copy from a new path with
    org.kde.kwin.Scripting.loadDeclarativeScript.
*/

import QtQuick
import org.kde.kwin as KWinComponents

Item {
    id: host

    readonly property real triggerUnits: 200   // KWin's progress range
    readonly property real edgeUnits: 190      // past this, holding keeps stepping

    Switcher {
        id: switcher
    }

    // KWin (unaliased) is the script engine's global with readConfig; the
    // QML types are imported as KWinComponents so they don't hide it.
    function readSettings() {
        const num = (key, def, min, max) => {
            const v = Number(KWin.readConfig(key, def));
            return isNaN(v) ? def : Math.max(min, Math.min(max, v));
        };
        switcher.unitsPerApp = num("UnitsPerApp", 45, 15, 90);
        switcher.edgeStepMs = num("EdgeStepMs", 300, 100, 1000);
        switcher.flickMs = num("FlickMs", 180, 0, 500);
        switcher.animMs = num("AnimMs", 110, 0, 400);
    }

    // KWin reports progress as the distance from where the fingers went down:
    // it shrinks again as they come back, and only past the starting point
    // does the other direction's handler take over (from ~0).
    function scrub(dir, progress) {
        if (!switcher.active) {
            readSettings();
        }
        const units = progress * triggerUnits;
        switcher.scrub(dir, units);
        switcher.setEdge(units >= edgeUnits ? dir : 0);
    }

    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Right
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onProgressChanged: host.scrub(+1, progress)
        onActivated: switcher.released()
        onCancelled: switcher.released()
    }

    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Left
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onProgressChanged: host.scrub(-1, progress)
        onActivated: switcher.released()
        onCancelled: switcher.released()
    }

    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Down
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onActivated: switcher.minimizeAll()
    }

    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Up
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onActivated: switcher.restoreAll()
    }
}
