/*
    3-finger touchpad gestures for KWin 6 (Wayland), Windows/Mac style.

    3 fingers left/right, quick flick -> straight back to the previous app,
        no strip shown (lifted within 180 ms of the swipe registering)

    The numbers marked tunable below are set in System Settings -> Window
    Management -> KWin Scripts -> Mac-like Gestures (contents/config/main.xml).
    3 fingers left/right, slower -> app switcher, scrubbed while your fingers move:
        - a strip of window previews appears, most recently used first
          (current app on the left, like Alt+Tab)
        - slide right and the highlight moves one app per ~45 units of
          travel; slide back to go back, all the way to the current app.
          It stops at both ends, it never wraps around mid-swipe
        - starting the swipe to the left begins at the last app instead
          and walks backwards
        - keep your fingers pushed to the end of KWin's range and it keeps
          stepping, one app every 300 ms
        - lift your fingers: the highlighted app opens immediately
        - or click any preview
    3 fingers down -> minimize all      3 fingers up -> restore them

    KWin limits: progress is only reported up to its 200-unit trigger
    distance, a short finger movement (a normal swipe covers it in
    100-400 ms), so apps past that are reached by holding at the edge.
    KWin also fires every gesture registered for the same finger count and
    direction, and its built-in 3-finger left/right swipe switches virtual
    desktops, so keep ONE virtual desktop.

    Note for editing: KWin caches QML by file path. After changing this file,
    reloading the installed script keeps running the old code until you log
    out and back in. To test changes, load a copy from a new path with
    org.kde.kwin.Scripting.loadDeclarativeScript.
*/

import QtQuick
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.kwin as KWinComponents

Window {
    id: root

    // Most recently used first.
    property var mru: []
    // Windows minimized by the last down-swipe, restored by an up-swipe.
    property var minimizedByUs: []

    // Switcher state. active = a swipe is driving the switcher; the strip
    // itself (visible) only appears after flickMs, so a quick flick never
    // flashes it.
    property bool active: false
    property var apps: []
    property int selected: -1
    property int base: -1             // the active app's index in the strip
    property int origin: 0            // index the swipe position counts from
    property int offset: 0            // apps moved from origin, from finger travel
    property int edgeDir: 0           // +1 / -1 while held at the end of the range

    readonly property real triggerUnits: 200   // KWin's progress range
    readonly property real deadUnits: 20       // travel before the switcher opens
    // Tunable in System Settings (contents/config/main.xml); read again at
    // the start of every swipe so changes apply without a reload.
    property real unitsPerApp: 45              // travel per app after the dead zone
    property int edgeStepMs: 300               // hold-at-the-edge step interval
    readonly property real hysteresis: 0.25    // of an app, so boundaries don't flicker
    readonly property real edgeUnits: 190      // past this, holding keeps stepping
    property int flickMs: 180                  // lifted sooner = flick; 0 = off
    property int animMs: 110                   // highlight glide and fade-in
    readonly property int cell: Kirigami.Units.gridUnit * 9

    readonly property bool _q_showWithoutActivating: true
    flags: Qt.BypassWindowManagerHint | Qt.FramelessWindowHint
    color: "transparent"
    visible: false
    width: Math.min(apps.length * (cell + Kirigami.Units.largeSpacing) + Kirigami.Units.largeSpacing * 2,
                    Screen.width - Kirigami.Units.gridUnit * 4)
    height: cell + Kirigami.Units.gridUnit * 3
    x: Screen.virtualX + (Screen.width - width) / 2
    y: Screen.virtualY + (Screen.height - height) / 2

    function isApp(w) {
        if (!w || !w.normalWindow || w.skipTaskbar || w.deleted) {
            return false;
        }
        const desk = KWinComponents.Workspace.currentDesktop;
        return w.onAllDesktops || w.desktops.indexOf(desk) !== -1;
    }

    function clampIndex(i) {
        return Math.max(0, Math.min(apps.length - 1, i));
    }

    // ── Switcher ────────────────────────────────────────────────────────
    function openSwitcher(dir) {
        if (active) {
            return true;
        }
        readSettings();
        apps = mru.filter(isApp);
        if (apps.length < 2) {
            apps = [];
            return false;
        }
        const i = apps.indexOf(KWinComponents.Workspace.activeWindow);
        selected = i < 0 ? 0 : i;
        base = selected;
        offset = 0;
        // Starting to the left begins just past the end, so the first step
        // lands on the last app.
        origin = dir < 0 && base === 0 ? apps.length : base;
        active = true;
        if (flickMs > 0) {
            showTimer.restart();
        } else {
            visible = true;
        }
        return true;
    }

    // KWin (unaliased) is the script engine's global with readConfig; the
    // QML types are imported as KWinComponents so they don't hide it.
    function readSettings() {
        const num = (key, def, min, max) => {
            const v = Number(KWin.readConfig(key, def));
            return isNaN(v) ? def : Math.max(min, Math.min(max, v));
        };
        unitsPerApp = num("UnitsPerApp", 45, 15, 90);
        edgeStepMs = num("EdgeStepMs", 300, 100, 1000);
        flickMs = num("FlickMs", 180, 0, 500);
        animMs = num("AnimMs", 110, 0, 400);
    }

    // dir: +1 = fingers moving right, -1 = left.
    // KWin reports progress as the distance from where the fingers went down:
    // it shrinks again as they come back, and only past the starting point
    // does the other direction's handler take over (from ~0). So dir*progress
    // is one continuous position, measured here in apps.
    function scrub(dir, progress) {
        releaseTimer.stop();
        const units = progress * triggerUnits;
        if (!active && units < deadUnits) {   // ignore tiny accidental brushes
            return;
        }
        if (!openSwitcher(dir)) {
            return;
        }
        // 0 at the start, 1 at the dead zone's edge, +1 per unitsPerApp after.
        const travel = units < deadUnits ? units / deadUnits
                                        : 1 + (units - deadUnits) / unitsPerApp;
        const pos = dir * travel;
        if (Math.abs(pos - offset) > 0.5 + hysteresis) {
            offset = Math.round(pos);
        }
        edgeDir = units >= edgeUnits ? dir : 0;
        if (edgeDir === 0) {
            edgeTimer.stop();
        } else if (!edgeTimer.running) {
            edgeTimer.start();
        }
        select();
    }

    function select() {
        // Keep origin within reach so coming back from a clamped end responds
        // straight away instead of after a stretch of dead travel.
        origin = Math.max(-offset, Math.min(apps.length - 1 - offset, origin));
        selected = clampIndex(origin + offset);
        list.currentIndex = selected;   // the highlight glides there
    }

    // Held at the end of the range: KWin stops reporting movement, so keep
    // stepping on a timer. Moving origin keeps the finger mapping continuous.
    Timer {
        id: edgeTimer
        interval: root.edgeStepMs
        repeat: true
        onTriggered: {
            if (!root.active || root.edgeDir === 0) {
                stop();
                return;
            }
            root.origin += root.edgeDir;
            root.select();
        }
    }

    // Fingers lifted (activated or cancelled). Reversing direction mid-swipe
    // also cancels the first gesture before the other one takes over, so
    // wait a moment before committing.
    function released() {
        edgeTimer.stop();
        edgeDir = 0;
        if (active) {
            releaseTimer.restart();
        }
    }

    // Lifted before the strip appeared: a flick, which goes to the previous
    // app (next in MRU order) whichever way it went and however far.
    function finish() {
        commit(visible ? selected : (base + 1) % apps.length);
    }

    Timer {
        id: showTimer
        interval: Math.max(1, root.flickMs)
        onTriggered: {
            if (root.active) {
                root.visible = true;
            }
        }
    }

    function commit(index) {
        releaseTimer.stop();
        edgeTimer.stop();
        showTimer.stop();
        edgeDir = 0;
        const w = apps[index];
        active = false;
        visible = false;
        apps = [];
        base = -1;
        if (w && !w.deleted && w !== KWinComponents.Workspace.activeWindow) {
            if (w.minimized) {
                w.minimized = false;
            }
            KWinComponents.Workspace.activeWindow = w;
        }
    }

    Timer {
        id: releaseTimer
        interval: 120
        onTriggered: root.finish()
    }

    Rectangle {
        anchors.fill: parent
        radius: Kirigami.Units.cornerRadius * 2
        color: Qt.rgba(0.10, 0.10, 0.12, 0.97)
        border.color: Qt.rgba(1, 1, 1, 0.08)
        // Fade in when the strip appears.
        opacity: root.visible ? 1 : 0
        Behavior on opacity {
            NumberAnimation { duration: root.animMs; easing.type: Easing.OutCubic }
        }

        ListView {
            id: list
            anchors.fill: parent
            anchors.margins: Kirigami.Units.largeSpacing
            orientation: ListView.Horizontal
            spacing: Kirigami.Units.largeSpacing
            interactive: false
            model: root.apps

            // One highlight that slides between tiles; the view scrolls along
            // with it when the strip is wider than the screen.
            highlight: Rectangle {
                radius: Kirigami.Units.cornerRadius
                color: Qt.rgba(Kirigami.Theme.highlightColor.r, Kirigami.Theme.highlightColor.g,
                               Kirigami.Theme.highlightColor.b, 0.35)
                border.width: 2
                border.color: Kirigami.Theme.highlightColor
            }
            highlightFollowsCurrentItem: true
            highlightMoveDuration: root.animMs
            highlightMoveVelocity: -1
            highlightRangeMode: ListView.ApplyRange
            preferredHighlightBegin: 0
            preferredHighlightEnd: width

            delegate: Item {
                id: tile
                required property var modelData
                required property int index
                readonly property bool isSelected: index === root.selected
                width: root.cell
                height: list.height

                KWinComponents.WindowThumbnail {
                    id: thumb
                    client: tile.modelData
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: Kirigami.Units.smallSpacing
                    height: root.cell - Kirigami.Units.gridUnit
                    // The selected preview grows a little.
                    scale: tile.isSelected ? 1.0 : 0.92
                    Behavior on scale {
                        NumberAnimation { duration: root.animMs; easing.type: Easing.OutCubic }
                    }
                }

                Row {
                    anchors.top: thumb.bottom
                    anchors.topMargin: Kirigami.Units.smallSpacing
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Kirigami.Units.smallSpacing
                    width: Math.min(implicitWidth, parent.width - Kirigami.Units.smallSpacing * 2)

                    Kirigami.Icon {
                        source: tile.modelData.icon
                        width: Kirigami.Units.iconSizes.small
                        height: width
                    }
                    Text {
                        text: tile.modelData.caption
                        color: "#eeeeee"
                        elide: Text.ElideRight
                        width: Math.min(implicitWidth, tile.width - Kirigami.Units.iconSizes.small - Kirigami.Units.smallSpacing * 3)
                    }
                }

                TapHandler {
                    onTapped: root.commit(tile.index)
                }
            }
        }
    }

    // ── Minimize all / restore ──────────────────────────────────────────
    function minimizeAll() {
        const shown = mru.filter(isApp).filter(w => !w.minimized);
        if (shown.length === 0) {
            return;
        }
        minimizedByUs = shown;
        for (const w of shown) {
            w.minimized = true;
        }
    }

    function restoreAll() {
        const list = minimizedByUs.filter(w => !w.deleted && w.minimized);
        minimizedByUs = [];
        for (let i = list.length - 1; i >= 0; i--) {   // least recent first, so the
            list[i].minimized = false;                  // most recent ends up on top
        }
        if (list.length > 0) {
            KWinComponents.Workspace.activeWindow = list[0];
        }
    }

    // ── Gestures ────────────────────────────────────────────────────────
    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Right
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onProgressChanged: root.scrub(+1, progress)
        onActivated: root.released()
        onCancelled: root.released()
    }

    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Left
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onProgressChanged: root.scrub(-1, progress)
        onActivated: root.released()
        onCancelled: root.released()
    }

    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Down
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onActivated: root.minimizeAll()
    }

    KWinComponents.SwipeGestureHandler {
        direction: KWinComponents.SwipeGestureHandler.Direction.Up
        fingerCount: 3
        deviceType: KWinComponents.SwipeGestureHandler.Device.Touchpad
        onActivated: root.restoreAll()
    }

    // A Connections block disconnects when the script unloads; handlers
    // attached with .connect() stayed connected and threw on a null root.
    Connections {
        target: KWinComponents.Workspace
        function onWindowActivated(w) {
            if (w) {
                root.mru = [w].concat(root.mru.filter(x => x !== w));
            }
        }
        function onWindowAdded(w) {
            if (root.mru.indexOf(w) < 0) {
                root.mru = root.mru.concat([w]);
            }
        }
        function onWindowRemoved(w) {
            root.mru = root.mru.filter(x => x !== w);
            root.minimizedByUs = root.minimizedByUs.filter(x => x !== w);
            if (root.active && root.apps.indexOf(w) >= 0) {
                root.commit(-1);   // a window in the strip closed; just close the switcher
            }
        }
    }

    Component.onCompleted: {
        // Stacking order is bottom-to-top, so reversed it approximates MRU.
        root.mru = KWinComponents.Workspace.stackingOrder.slice().reverse();
        const active = KWinComponents.Workspace.activeWindow;
        if (active) {
            root.mru = [active].concat(root.mru.filter(x => x !== active));
        }
    }
}
