/*
    Feeds Switcher.qml from the C++ plugin's raw 3-finger touchpad swipes
    (`gestures`, a GestureBridge). Unlike the KWin script, there is no
    200-unit limit: the fingers can travel as far as the touchpad allows.

    The first lockUnits of movement decide the axis for the whole swipe:
      horizontal -> scrub the switcher with the running total of dx
      vertical   -> on lifting, down = minimize all, up = restore
*/
import QtQuick

Item {
    id: host

    readonly property real lockUnits: 12   // movement before the axis is decided
    readonly property real vertUnits: 60   // vertical travel needed for down / up

    property real accX: 0
    property real accY: 0
    property int axis: 0                   // 0 undecided, 1 horizontal, 2 vertical

    Switcher {
        id: switcher
        debug: gestures.debug
    }

    property int updates: 0
    function log(msg) {
        if (gestures.debug) {
            console.info("macgestures host: " + msg);
        }
    }

    Connections {
        target: gestures

        function onBegan() {
            host.accX = 0;
            host.accY = 0;
            host.axis = 0;
            host.updates = 0;
            host.log("began, switcher active: " + switcher.active);
            if (!switcher.active) {
                switcher.unitsPerApp = gestures.unitsPerApp;
                switcher.flickMs = gestures.flickMs;
                switcher.animMs = gestures.animMs;
            }
        }

        function onUpdated(dx, dy) {
            host.accX += dx;
            host.accY += dy;
            host.updates++;
            if (host.axis === 0 && Math.hypot(host.accX, host.accY) >= host.lockUnits) {
                host.axis = Math.abs(host.accX) >= Math.abs(host.accY) ? 1 : 2;
                host.log("axis " + (host.axis === 1 ? "horizontal" : "vertical"));
            }
            if (host.axis === 1) {
                switcher.scrub(host.accX >= 0 ? 1 : -1, Math.abs(host.accX));
            }
        }

        function onEnded() {
            host.log("ended after " + host.updates + " updates, x " + host.accX.toFixed(0)
                     + " y " + host.accY.toFixed(0) + ", strip shown: " + switcher.visible
                     + ", selected " + switcher.selected + " of " + switcher.apps.length);
            if (host.axis === 1) {
                switcher.released();
            } else if (host.axis === 2) {
                if (host.accY >= host.vertUnits) {
                    switcher.minimizeAll();
                } else if (host.accY <= -host.vertUnits) {
                    switcher.restoreAll();
                }
            }
            host.axis = 0;
        }

        function onCancelled() {
            host.log("cancelled after " + host.updates + " updates");
            if (host.axis === 1) {
                switcher.released();
            }
            host.axis = 0;
        }
    }
}
