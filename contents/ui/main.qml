/*
    3-finger touchpad gestures for KWin 6 (Wayland), Windows/Mac style.

    3 fingers left/right -> app switcher, scrubbed while your fingers move:
        - a strip of window previews appears, most recently used first
          (current app on the left, like Alt+Tab)
        - slide right/left and the highlight follows, about one app per
          40 units of travel; slide back to go back
        - lift your fingers: the highlighted app opens immediately
        - or click any preview
    3 fingers down -> minimize all      3 fingers up -> restore them

    KWin limits: progress is only reported up to its 200-unit trigger
    distance, so one swipe reaches about 5 apps (swipe again for more).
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
import org.kde.kwin as KWin

Window {
    id: root

    // Most recently used first.
    property var mru: []
    // Windows minimized by the last down-swipe, restored by an up-swipe.
    property var minimizedByUs: []

    // Switcher state
    property var apps: []
    property int selected: -1
    property int base: -1             // highlight when the swipe started

    readonly property real unitsPerApp: 40     // of KWin's 200-unit progress range
    readonly property real triggerUnits: 200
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
        const desk = KWin.Workspace.currentDesktop;
        return w.onAllDesktops || w.desktops.indexOf(desk) !== -1;
    }

    function wrap(i) {
        return (i % apps.length + apps.length) % apps.length;
    }

    // ── Switcher ────────────────────────────────────────────────────────
    function openSwitcher() {
        if (visible) {
            return true;
        }
        apps = mru.filter(isApp);
        if (apps.length < 2) {
            apps = [];
            return false;
        }
        const i = apps.indexOf(KWin.Workspace.activeWindow);
        selected = i < 0 ? 0 : i;
        base = selected;
        visible = true;
        return true;
    }

    // dir: +1 = fingers moving right, -1 = left
    function scrub(dir, progress) {
        releaseTimer.stop();
        if (progress < 0.1 || !openSwitcher()) {   // ignore tiny accidental brushes
            return;
        }
        const steps = Math.min(apps.length - 1,
                               Math.max(1, Math.floor(progress * triggerUnits / unitsPerApp + 0.5)));
        selected = wrap(base + dir * steps);
        list.positionViewAtIndex(selected, ListView.Contain);
    }

    // Fingers lifted (activated or cancelled). Reversing direction mid-swipe
    // also cancels the first gesture before the other one takes over, so
    // wait a moment before committing.
    function released() {
        if (visible) {
            releaseTimer.restart();
        }
    }

    function commit(index) {
        releaseTimer.stop();
        const w = apps[index];
        visible = false;
        apps = [];
        base = -1;
        if (w && !w.deleted && w !== KWin.Workspace.activeWindow) {
            if (w.minimized) {
                w.minimized = false;
            }
            KWin.Workspace.activeWindow = w;
        }
    }

    Timer {
        id: releaseTimer
        interval: 120
        onTriggered: root.commit(root.selected)
    }

    Rectangle {
        anchors.fill: parent
        radius: Kirigami.Units.cornerRadius * 2
        color: Qt.rgba(0.10, 0.10, 0.12, 0.97)
        border.color: Qt.rgba(1, 1, 1, 0.08)

        ListView {
            id: list
            anchors.fill: parent
            anchors.margins: Kirigami.Units.largeSpacing
            orientation: ListView.Horizontal
            spacing: Kirigami.Units.largeSpacing
            interactive: false
            model: root.apps

            delegate: Item {
                id: tile
                required property var modelData
                required property int index
                readonly property bool isSelected: index === root.selected
                width: root.cell
                height: list.height

                Rectangle {
                    anchors.fill: parent
                    radius: Kirigami.Units.cornerRadius
                    color: tile.isSelected ? Qt.rgba(Kirigami.Theme.highlightColor.r, Kirigami.Theme.highlightColor.g,
                                                     Kirigami.Theme.highlightColor.b, 0.35)
                                           : "transparent"
                    border.width: tile.isSelected ? 2 : 0
                    border.color: Kirigami.Theme.highlightColor
                }

                KWin.WindowThumbnail {
                    id: thumb
                    client: tile.modelData
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.margins: Kirigami.Units.smallSpacing
                    height: root.cell - Kirigami.Units.gridUnit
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
            KWin.Workspace.activeWindow = list[0];
        }
    }

    // ── Gestures ────────────────────────────────────────────────────────
    KWin.SwipeGestureHandler {
        direction: KWin.SwipeGestureHandler.Direction.Right
        fingerCount: 3
        deviceType: KWin.SwipeGestureHandler.Device.Touchpad
        onProgressChanged: root.scrub(+1, progress)
        onActivated: root.released()
        onCancelled: root.released()
    }

    KWin.SwipeGestureHandler {
        direction: KWin.SwipeGestureHandler.Direction.Left
        fingerCount: 3
        deviceType: KWin.SwipeGestureHandler.Device.Touchpad
        onProgressChanged: root.scrub(-1, progress)
        onActivated: root.released()
        onCancelled: root.released()
    }

    KWin.SwipeGestureHandler {
        direction: KWin.SwipeGestureHandler.Direction.Down
        fingerCount: 3
        deviceType: KWin.SwipeGestureHandler.Device.Touchpad
        onActivated: root.minimizeAll()
    }

    KWin.SwipeGestureHandler {
        direction: KWin.SwipeGestureHandler.Direction.Up
        fingerCount: 3
        deviceType: KWin.SwipeGestureHandler.Device.Touchpad
        onActivated: root.restoreAll()
    }

    Component.onCompleted: {
        // Handlers attached with .connect() must qualify everything with root.
        // Stacking order is bottom-to-top, so reversed it approximates MRU.
        root.mru = KWin.Workspace.stackingOrder.slice().reverse();
        const active = KWin.Workspace.activeWindow;
        if (active) {
            root.mru = [active].concat(root.mru.filter(x => x !== active));
        }
        KWin.Workspace.windowActivated.connect(w => {
            if (w) {
                root.mru = [w].concat(root.mru.filter(x => x !== w));
            }
        });
        KWin.Workspace.windowAdded.connect(w => {
            if (root.mru.indexOf(w) < 0) {
                root.mru = root.mru.concat([w]);
            }
        });
        KWin.Workspace.windowRemoved.connect(w => {
            root.mru = root.mru.filter(x => x !== w);
            root.minimizedByUs = root.minimizedByUs.filter(x => x !== w);
            if (root.visible && root.apps.indexOf(w) >= 0) {
                root.commit(-1);   // a window in the strip closed; just close the switcher
            }
        });
    }
}
