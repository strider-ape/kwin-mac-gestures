/*
    The app switcher strip, plus minimize-all / restore. It knows nothing
    about where gestures come from: a host feeds it.

      main.qml          the KWin script: KWin's SwipeGestureHandlers
      plugin/host.qml   the C++ plugin: raw touchpad movement

    Host API:
      scrub(dir, units)  fingers are dir (+1 right / -1 left) and units away
                         from where they went down
      released()         fingers lifted, or the swipe was cancelled
      setEdge(dir)       held at the end of the reported range (script only)
      minimizeAll(), restoreAll()
      unitsPerApp, edgeStepMs, flickMs, animMs: settings, set before a swipe
      active: a swipe is driving the switcher

    Behaviour:
      - the strip appears flickMs after the swipe registers; lifting before
        that is a flick: straight to the previous app, nothing shown
      - window previews, most recently used first; the highlight glides one
        app per unitsPerApp of travel, back to the current app when the
        fingers return, stopping at both ends (no wrap-around)
      - a swipe that starts to the left begins at the last app
      - lift to open the highlighted app, or click a preview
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
    property bool holdMru: false        // don't count activations while minimizing / restoring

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

    readonly property real deadUnits: 20       // travel before the switcher opens
    // Tunable in System Settings (contents/config/main.xml). The host sets
    // these before each swipe so changes apply without a reload.
    property real unitsPerApp: 45              // travel per app after the dead zone
    property int edgeStepMs: 300               // hold-at-the-edge step interval
    readonly property real hysteresis: 0.25    // of an app, so boundaries don't flicker
    property int flickMs: 180                  // lifted sooner = flick; 0 = off
    property int animMs: 110                   // highlight glide and fade-in
    property bool debug: false                 // log to the journal (plugin's Debug=true)

    function log(msg) {
        if (debug) {
            console.info("macgestures switcher: " + msg);
        }
    }
    readonly property int cell: Kirigami.Units.gridUnit * 9

    title: "Mac-like Gestures strip"
    readonly property bool _q_showWithoutActivating: true
    // The hosts are plain Items with no window. Without this, Qt makes the
    // strip a transient child of that (non-existent) window and never shows it.
    transientParent: null
    flags: Qt.BypassWindowManagerHint | Qt.FramelessWindowHint
    color: "transparent"
    visible: false
    width: Math.min(apps.length * (cell + Kirigami.Units.largeSpacing) + Kirigami.Units.largeSpacing * 2,
                    Screen.width - Kirigami.Units.gridUnit * 4)
    height: cell + Kirigami.Units.gridUnit * 3
    x: Screen.virtualX + (Screen.width - width) / 2
    y: Screen.virtualY + (Screen.height - height) / 2

    function isApp(w) {
        // internal: KWin's own windows, such as the slide's overlay
        if (!w || !w.normalWindow || w.skipTaskbar || w.deleted || w.internal) {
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
        apps = mru.filter(isApp);
        log("open: " + apps.length + " apps of " + mru.length + " known windows");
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

    // dir: +1 = fingers right of where they went down, -1 = left; units:
    // how far (touchpad gesture units, ~200 per short slide). dir*units is one
    // continuous position, measured here in apps.
    function scrub(dir, units) {
        releaseTimer.stop();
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
        select();
    }

    // The script host can't see past KWin's 200-unit range: while the fingers
    // are held at its end (dir = +1 / -1; 0 = not), keep stepping on a timer.
    function setEdge(dir) {
        edgeDir = active ? dir : 0;
        if (edgeDir === 0) {
            edgeTimer.stop();
        } else if (!edgeTimer.running) {
            edgeTimer.start();
        }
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
        log("finish: " + (visible ? "pick selected " + selected : "flick to previous"));
        commit(visible ? selected : (base + 1) % apps.length);
    }

    Timer {
        id: showTimer
        interval: Math.max(1, root.flickMs)
        onTriggered: {
            if (root.active) {
                root.visible = true;
                root.log("strip shown, visible now " + root.visible);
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
        holdMru = true;   // each one minimized activates the next: not a use
        for (const w of shown) {
            w.minimized = true;
        }
        holdMru = false;
    }

    function restoreAll() {
        const list = minimizedByUs.filter(w => !w.deleted && w.minimized);
        minimizedByUs = [];
        holdMru = true;
        for (let i = list.length - 1; i >= 0; i--) {   // least recent first, so the
            list[i].minimized = false;                  // most recent ends up on top
        }
        holdMru = false;
        if (list.length > 0) {
            KWinComponents.Workspace.activeWindow = list[0];
        }
    }

    // A Connections block disconnects when the script unloads; handlers
    // attached with .connect() stayed connected and threw on a null root.
    Connections {
        target: KWinComponents.Workspace
        function onWindowActivated(w) {
            if (w && !root.holdMru) {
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
