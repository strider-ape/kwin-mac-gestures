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
    property bool prepared: false          // the pages were built for this swipe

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

    // The app window a dialog belongs to, or the window itself. On Wayland a
    // dialog is a normal window like any other, except for this.
    function home(w) {
        let main = w;
        for (let up = w ? w.transientFor : null, n = 0; up && n < 10; up = up.transientFor, n++) {
            if (switcher.isApp(up)) {
                main = up;
            }
        }
        return main;
    }

    // Groups of windows that share the screen: tiled side by side, by a
    // tiling script or by hand, they fill it together. Each of them alone
    // would be a page with the same picture, or with another app showing
    // through beside it. Everything else is a group of its own.
    // Tiles may overlap: an app that won't get as small as its tile covers
    // part of the next one. They belong together as long as each keeps at
    // least half of itself in view; a window floating over them doesn't.
    // Of several windows in one place the top one is taken: `stack` is the
    // stacking order, bottom to top. Returns [{wins, full = fills the screen}].
    function shareScreen(windows, stack) {
        const rects = windows.map(w => {
            const g = w.frameGeometry;
            return { w: w, x: g.x, y: g.y, r: g.x + g.width, b: g.y + g.height,
                     size: g.width * g.height, output: w.output, level: stack.indexOf(w) };
        }).sort((a, b) => b.level - a.level);
        const overlap = (a, b) => Math.max(0, Math.min(a.r, b.r) - Math.max(a.x, b.x))
                                * Math.max(0, Math.min(a.b, b.b) - Math.max(a.y, b.y));
        const covered = (a, group) => group.reduce((sum, b) => b === a ? sum : sum + overlap(a, b), 0);
        const inView = group => group.every(a => covered(a, group) <= 0.5 * a.size);
        const fills = (group, area) =>
            group.reduce((sum, a) => sum + a.size - covered(a, group) / 2, 0) >= 0.85 * area.width * area.height;
        // Try the top windows first, and go without one if that leads nowhere.
        const search = (group, rest, area) => {
            if (group.length && fills(group, area)) {
                return rest.reduce((g, a) => inView(g.concat([a])) ? g.concat([a]) : g, group);
            }
            if (group.concat(rest).reduce((sum, a) => sum + a.size, 0) < 0.85 * area.width * area.height) {
                return null;   // not even all of them would do
            }
            for (let i = 0; i < rest.length; i++) {
                const more = group.concat([rest[i]]);
                const found = inView(more) ? search(more, rest.slice(i + 1), area) : null;
                if (found) {
                    return found;
                }
            }
            return null;
        };
        const groups = [];
        let tiles = [];
        const areas = new Map();
        for (const a of rects) {
            if (!areas.has(a.output)) {
                areas.set(a.output, KWinComponents.Workspace.clientArea(KWinComponents.Workspace.MaximizeArea, a.w));
            }
            const full = a.w.fullScreen || fills([a], areas.get(a.output));
            if (a.w.minimized || full) {
                groups.push({ wins: [a.w], full: full && !a.w.minimized });
            } else {
                tiles.push(a);
            }
        }
        for (const [output, area] of areas) {
            let left = tiles.filter(a => a.output === output);
            // (the search only looks at the top dozen, to stay quick)
            for (let g; (g = search([], left.slice(0, 12), area)); left = left.filter(a => g.indexOf(a) < 0)) {
                groups.push({ wins: g.map(a => a.w), full: true });
            }
            left.forEach(a => groups.push({ wins: [a.w], full: false }));
        }
        return groups;
    }

    // The screens in a fixed row in taskbar order, so each slide moves one
    // neighbour over: pinned apps in their pinned order, then the others in
    // the order they were opened (Workspace.windows is in that order). Like
    // the taskbar, an app is there once: with several windows, the one used
    // last. Only when it is on a screen shared with other apps can it be
    // there again, with a window that fills the screen; which ones are there
    // doesn't depend on the page you are on.
    function startSlide() {
        const order = gestures.taskbarOrder;
        const windows = KWinComponents.Workspace.windows.filter(w => switcher.isApp(w) && home(w) === w);
        const appOf = w => String(w.desktopFileName || w.resourceClass || w.internalId);
        const recent = switcher.mru.map(w => home(w)).filter((w, i, all) => windows.indexOf(w) >= 0 && all.indexOf(w) === i);
        const place = {};    // app -> place in the row
        windows.forEach((w, i) => {
            const pinned = order.indexOf(w.desktopFileName);
            if (!(appOf(w) in place)) {
                place[appOf(w)] = pinned < 0 ? order.length + i : pinned;
            }
        });
        const groups = shareScreen(windows, KWinComponents.Workspace.stackingOrder.slice());
        const shared = groups.filter(g => g.wins.some(w => appOf(w) !== appOf(g.wins[0])));
        const isShared = app => shared.some(g => g.wins.some(w => appOf(w) === app));
        const groupOf = w => groups.find(g => g.wins.indexOf(w) >= 0);
        const latest = {};   // app -> its window used last, a visible one if it has any
        for (const w of recent.filter(w => !w.minimized).concat(recent, windows)) {
            const app = appOf(w), g = groupOf(w);
            if (!(app in latest) && shared.indexOf(g) < 0 && (g.full || !isShared(app))) {
                latest[app] = w;
            }
        }
        const active = home(KWinComponents.Workspace.activeWindow);
        // With no app active (the desktop is), the slide starts from the one
        // used last.
        const here = windows.indexOf(active) >= 0 ? active : recent.find(w => !w.minimized) || recent[0];
        const screens = groups
            .filter(g => shared.indexOf(g) >= 0 || g.wins.some(w => latest[appOf(w)] === w || w === here))
            .map(g => g.wins)
            .map(g => ({
                wins: g,
                win: recent.find(w => g.indexOf(w) >= 0) || g[0],
                now: g.indexOf(active) >= 0,
                place: Math.min(...g.map(w => place[appOf(w)])),
                age: Math.min(...g.map(w => windows.indexOf(w))),
            }))
            .sort((a, b) => a.place - b.place || a.age - b.age);
        if (screens.length < 2) {
            return;
        }
        slider.prepare(screens, Math.max(0, screens.findIndex(s => s.wins.indexOf(here) >= 0)));
    }

    Connections {
        target: gestures

        function onBegan() {
            host.accX = 0;
            host.accY = 0;
            host.axis = 0;
            host.updates = 0;
            host.mode = "";
            // Build it now, show it if the swipe is sideways. If the last
            // slide is still landing, leave it running until we know.
            // One that never got its lift (the screen was locked mid-swipe)
            // is just cleared away.
            if (slider.active && !slider.landing) {
                slider.abort();
            }
            host.prepared = !slider.active;
            if (host.prepared) {
                host.startSlide();
            }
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
                    if (slider.active) {
                        slider.grab(time);
                    } else {
                        if (!host.prepared) {   // it has landed since
                            host.startSlide();
                        }
                        slider.show(time);
                    }
                    host.mode = slider.active ? "slide" : "";
                } else {
                    slider.finish();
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
