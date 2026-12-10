/*
    Feeds the C++ plugin's raw 3-finger touchpad swipes (`gestures`, a
    GestureBridge) to Slider.qml and Switcher.qml. There is no 200-unit
    limit: the fingers can travel as far as the touchpad allows.

    The first lockUnits of movement decide the axis for the whole swipe:
      horizontal -> Mac-style full-screen slide between apps, following the
                    fingers (Slider)
      vertical   -> on lifting, down = minimize all, up = restore
*/
import QtQuick
import org.kde.kwin as KWinComponents

Item {
    id: host

    readonly property real lockUnits: 12   // movement before the axis is decided
    readonly property real vertUnits: 60   // vertical travel needed for down / up

    property real accX: 0
    property real accY: 0
    property int axis: 0                   // 0 undecided, 1 horizontal, 2 vertical
    property string mode: ""               // "slide" or "" (nothing shown)
    property real lockX: 0                 // accX when the swipe was found sideways
    property int updates: 0

    function log(msg) {
        if (gestures.debug) {
            console.info("macgestures host: " + msg);
        }
    }

    Switcher {
        id: switcher
        debug: gestures.debug
    }

    Slider {
        id: slider
        debug: gestures.debug
    }

    // Apps in a fixed row in taskbar order, so each slide moves one
    // neighbour over: pinned apps in their pinned order, then the others in
    // the order they were opened (Workspace.windows is in that order).
    function startSlide() {
        // A slide still landing from a quick previous swipe: land it first,
        // and count from the app it landed on (activating it may not have
        // gone through yet).
        const landed = slider.finish();
        const order = gestures.taskbarOrder;
        const rank = w => {
            const i = order.indexOf(w.desktopFileName);
            return i < 0 ? order.length : i;
        };
        const apps = KWinComponents.Workspace.windows.filter(w => switcher.isApp(w))
            .map((w, i) => ({ w: w, i: i }))
            .sort((a, b) => rank(a.w) - rank(b.w) || a.i - b.i)
            .map(x => x.w);
        if (apps.length < 2) {
            return;
        }
        let index = apps.indexOf(landed || KWinComponents.Workspace.activeWindow);
        if (index < 0) {   // no app active (the desktop is): the most recent one
            const recent = switcher.mru.find(w => apps.indexOf(w) >= 0);
            index = Math.max(0, apps.indexOf(recent));
        }
        slider.prepare(apps, index);
    }

    Connections {
        target: gestures

        function onBegan() {
            host.accX = 0;
            host.accY = 0;
            host.axis = 0;
            host.updates = 0;
            host.mode = "";
            host.startSlide();   // build it now, show it if the swipe is sideways
            if (host.mode === "") {
                switcher.unitsPerApp = gestures.unitsPerApp;
                switcher.flickMs = gestures.flickMs;
                switcher.animMs = gestures.animMs;
            }
            host.log("began");
        }

        function onFrame(present, period) {
            slider.tick(present, period);
        }

        function onUpdated(dx, dy, time) {
            host.accX += dx;
            host.accY += dy;
            host.updates++;
            if (host.axis === 0 && Math.hypot(host.accX, host.accY) >= host.lockUnits) {
                host.axis = Math.abs(host.accX) >= Math.abs(host.accY) ? 1 : 2;
                host.log("axis " + (host.axis === 1 ? "horizontal" : "vertical"));
                if (host.axis === 1) {
                    // Count from here, so the slide starts without a jump.
                    host.lockX = host.accX;
                    slider.show();
                    host.mode = slider.active ? "slide" : "";
                } else {
                    slider.discard();
                }
            }
            if (host.axis !== 1) {
                return;
            }
            if (host.mode === "slide") {
                slider.move((host.accX - host.lockX) / gestures.slideUnits, time);
            }
        }

        function onEnded(time) {
            host.log("ended after " + host.updates + " updates, x " + host.accX.toFixed(0)
                     + " y " + host.accY.toFixed(0) + ", mode " + host.mode);
            if (host.axis === 1) {
                if (host.mode === "slide") {
                    slider.release(time);
                }
            } else if (host.axis === 2) {
                if (host.accY >= host.vertUnits) {
                    switcher.minimizeAll();
                } else if (host.accY <= -host.vertUnits) {
                    switcher.restoreAll();
                }
            }
            if (host.mode !== "slide") {
                slider.discard();
            }
            host.axis = 0;
            host.mode = "";
        }

        function onCancelled(time) {
            host.log("cancelled after " + host.updates + " updates, mode " + host.mode);
            if (host.mode === "slide") {
                slider.release(time);
            }
            if (host.mode !== "slide") {
                slider.discard();
            }
            host.axis = 0;
            host.mode = "";
        }
    }
}
