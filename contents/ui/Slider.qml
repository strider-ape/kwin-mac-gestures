/*
    Mac-style full-screen slide between apps, driven by the C++ plugin's
    raw 3-finger swipes (plugin/host.qml).

    The apps sit side by side in a fixed row, in taskbar order (the host
    decides), and the row follows the fingers 1:1: fingers left bring in
    the app to the right, fingers right the one to the left. Past the first
    or last app the row gives way slowly and springs back. On release a
    spring carries it, from the fingers' speed, to the app most in view (a
    flick: the next one in the flick's direction), and that app is activated.

    Motion is worked out once per screen frame, not per touchpad event: the
    touchpad reports every ~10 ms, the screen may refresh every 8, and
    moving on events makes some frames step twice and others not at all.
    The plugin ticks tick() as KWin starts each frame, with the time it will
    reach the screen. The frame shows where the fingers were a little
    before that, interpolated between the touchpad events around it (they
    carry the touchpad's own timestamps, on the same clock): far enough
    back that the event after that moment has always arrived already, or
    the slide would stop for a frame and then catch up.

    Each app is a page the size of the screen that looks exactly like the
    screen will once that app is active: the desktop, the windows in their
    real stacking order with that app raised, and the panel on top, so the
    hand-over to the real screen at the end matches.

    Host API:
      prepare(apps, index)  build the pages hidden: apps left to right,
                          index = the active one
      show()              the swipe is sideways: show them
      discard()           prepared but not needed
      move(p, time)       p = finger travel in pages, + = fingers right;
                          time = the event's timestamp, ms (gestures.now())
      release(time)       fingers lifted, at this touchpad time
      tick(present, period)  KWin is drawing a frame shown at `present`
      abort()             hide at once
      active              a slide is on screen
*/

import QtQuick
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.kwin as KWinComponents

Window {
    id: slider

    property var apps: []               // left to right, in the order they were opened
    property int current: 0             // index of the app that was active
    // The page items of this slide, one per app, made with createObject()
    // and fixed for their whole life (app, windows, place). Not a Repeater:
    // replacing a Repeater's model while a slide was landing made Qt build
    // items inside ones it was tearing down, and crashed KWin.
    property var pageItems: []
    property int gen: 0                 // bumped each time pages are made or dropped
    property real p: 0                  // shown offset in pages, + = fingers right
    property var samples: []            // [ms, finger offset] of recent touchpad events
    property real velocity: 0           // pages per second while the spring runs
    property real goal: 0               // the spring's rest position
    property bool settling: false
    property bool activated: false      // the target app was activated already
    property bool active: false
    property bool debug: false
    property int target: 0              // index of the app the release springs to
    property int framesLeft: 0          // frames still to render before revealing

    readonly property real gap: Kirigami.Units.gridUnit * 2
    readonly property real stride: width + gap
    readonly property real rubber: 0.25 // past the first or last app, the slide moves this much slower
    readonly property real inputMargin: 20  // ms: longest gap between touchpad events (~16) + how late they reach KWin (~5)
    // How far ahead of time KWin starts frames: 13 ms in some sessions, 23
    // in others. The finger time shown is the frame time minus this minus
    // inputMargin.
    property real lead: -1
    readonly property real springRate: 24   // rad/s, critically damped: most of the way in ~0.15 s
    readonly property real flickSpeed: 0.6  // pages/s: faster than this on release is a flick
    property var output: null           // the screen, picked when a slide begins

    title: "Mac-like Gestures slide"
    readonly property bool _q_showWithoutActivating: true
    transientParent: null
    flags: Qt.BypassWindowManagerHint | Qt.FramelessWindowHint
    color: "transparent"   // the content below fades; the window can't
    visible: false
    x: output ? output.geometry.x : 0
    y: output ? output.geometry.y : 0
    width: output ? output.geometry.width : 1920
    height: output ? output.geometry.height : 1080

    function log(msg) {
        if (debug) {
            console.info("macgestures slider: " + msg);
        }
    }

    // With the plugin: tell KWin a full-screen effect is running, so its
    // other effects leave this window alone.
    function cover(on) {
        if (typeof gestures !== "undefined") {
            gestures.setCovering(on);
        }
    }

    function clock() {
        return typeof gestures !== "undefined" ? gestures.now() : Date.now();
    }

    // Build the pages, hidden. The host calls this as soon as three fingers
    // touch, so the work (~25 ms) is done while the fingers move the first
    // few units, before the slide is needed.
    function prepare(list, index) {
        const t0 = clock();
        finish();
        drop();
        output = KWinComponents.Workspace.activeScreen;
        // Worked out once: a page's windows must not change mid-slide, or
        // its thumbnails are rebuilt and flash empty for a frame.
        const stack = KWinComponents.Workspace.stackingOrder.slice();
        current = index;
        p = 0;
        apps = list;
        // The windows are set from JS, not in createObject()'s properties:
        // those go through a QVariantMap, which keeps them as raw pointers
        // that Qt doesn't clear when a window closes. A page built after one
        // of its windows had closed handed KWin the freed window and crashed
        // it. Set from JS they stay QML references, which turn empty instead.
        pageItems = list.map((w, i) => {
            const page = pageComponent.createObject(content, { index: i });
            page.layers = layersFor(w, stack);
            page.win = w;   // last: build() waits for it
            page.build();
            return page;
        });
        log("prepared at app " + index + " of: " + list.map(w => w.resourceClass).join(", ")
            + " in " + (clock() - t0).toFixed(1) + " ms");
    }

    // The swipe is sideways: show the prepared pages.
    function show() {
        if (!pageItems.length || active) {
            return;
        }
        fadeOut.stop();
        content.layer.enabled = false;
        // Nearly invisible until the window pictures have had a few frames
        // to render: before that the page would show only the background
        // and the windows would pop in a moment later. The real screen,
        // which looks the same, shows through meanwhile.
        content.opacity = 0.004;
        framesLeft = 4;
        revealTimer.restart();
        p = 0;
        samples = [[clock(), 0]];
        velocity = 0;
        lastFrame = 0;
        lead = -1;
        active = true;
        cover(true);   // before showing: no open animation on this window
        visible = true;
    }

    // Prepared but not needed (the swipe went up or down).
    function discard() {
        if (!active) {
            drop();
        }
    }

    // Hide this slide's pages now, delete them once Qt is done with them.
    function drop() {
        gen++;
        for (const item of pageItems) {
            if (item) {
                item.visible = false;
                item.destroy();
            }
        }
        pageItems = [];
        apps = [];
    }

    // A slide still landing (a new swipe came quickly): land it now.
    // Returns the app it landed on, or null.
    function finish() {
        if (!active) {
            return null;
        }
        const w = apps[target];
        settling = false;
        land(false);
        return w && !w.deleted ? w : null;
    }

    function move(pos, time) {
        if (!active || settling) {
            return;
        }
        // The offset runs from current - (n-1) (the last app in view) to
        // current (the first app in view); past those ends it gives way.
        const lo = current - (apps.length - 1), hi = current;
        const f = pos > hi ? hi + (pos - hi) * rubber
                : pos < lo ? lo + (pos - lo) * rubber
                : pos;
        samples = samples.filter(s => time - s[0] < 300).concat([[time, f]]);
    }

    // Where the fingers were at time t (ms), between the events around it.
    function fingerAt(t) {
        const s = samples;
        if (t >= s[s.length - 1][0]) {
            return s[s.length - 1][1];
        }
        for (let i = s.length - 1; i > 0; i--) {
            if (s[i - 1][0] <= t) {
                const a = s[i - 1], b = s[i];
                return a[1] + (b[1] - a[1]) * (t - a[0]) / Math.max(1, b[0] - a[0]);
            }
        }
        return s[0][1];
    }

    // Finger speed over the last ~60 ms, in pages per second.
    // `lifted`: the lift's touchpad time, not when KWin got to it (it may
    // have been busy).
    function fingerSpeed(lifted) {
        const s = samples, last = s[s.length - 1];
        if (lifted - last[0] > 60) {
            return 0;   // they had stopped before lifting
        }
        const first = s.find(x => last[0] - x[0] <= 60);
        const dt = (last[0] - first[0]) / 1000;
        return dt > 0 ? (last[1] - first[1]) / dt : 0;
    }

    function release(time) {
        if (!active || settling) {
            return;
        }
        const finger = samples[samples.length - 1][1];
        const speed = fingerSpeed(time > 0 ? time : clock());
        // App in view = current - offset. A flick goes to the next app in its
        // direction (fingers right = towards the left = lower index).
        const view = current - finger;
        target = speed > flickSpeed ? Math.floor(view + 0.05)
               : speed < -flickSpeed ? Math.ceil(view - 0.05)
               : Math.round(view);
        target = Math.max(0, Math.min(apps.length - 1, target));
        log("release at " + view.toFixed(2) + ", speed " + speed.toFixed(2) + " -> app " + target);
        // A minimized destination is restored now, under the slide, so its
        // restore animation is over before the slide uncovers it.
        const w = apps[target];
        if (w && !w.deleted && w.minimized) {
            w.minimized = false;
        }
        goal = current - target;
        velocity = speed;
        activated = false;
        settling = true;
    }

    // KWin is starting a frame that reaches the screen at `present` (ms):
    // what is drawn now shows one frame after that. Frame times are rounded
    // to whole ms by KWin; while frames come one period apart, count them
    // in exact periods instead.
    property real lastFrame: 0
    function tick(present, period) {
        if (!active || fadeOut.running) {
            return;
        }
        let t = present + period;
        if (lastFrame && Math.abs(t - (lastFrame + period)) < period / 2) {
            t = lastFrame + period;
        }
        const dt = lastFrame ? Math.min(0.05, (t - lastFrame) / 1000) : 0;
        lastFrame = t;
        // The largest lead lately, let down slowly: a changing delay would
        // show up as changing speed.
        const ahead = t - clock();
        lead = lead < 0 ? ahead : Math.max(ahead, lead - 0.02);
        step(dt, t);
        if (debug && typeof gestures !== "undefined") {
            gestures.traceFrame(p, t);
        }
    }

    // Once per screen frame: follow the fingers, or run the spring.
    function step(dt, t) {
        if (settling) {
            // Critically damped spring, in small steps so it stays stable
            // even when a frame comes late.
            const n = Math.max(1, Math.ceil(dt / 0.002));
            const h = dt / n;
            let x = p - goal, v = velocity;
            for (let i = 0; i < n; i++) {
                v += (-springRate * springRate * x - 2 * springRate * v) * h;
                x += v * h;
            }
            // Nearly there: activate the app now (under the slide, so it
            // doesn't show) so it has focus without waiting for the tail.
            if (!activated && Math.abs(x) < 0.03) {
                activate();
            }
            if (Math.abs(x) < 0.001 && Math.abs(v) < 0.03) {
                p = goal;
                settling = false;
                land(true);
                return;
            }
            p = goal + x;
            velocity = v;
        } else {
            p = fingerAt(t - lead - inputMargin);
        }
    }



    // Activate the app the slide settled on, then hand over to the real
    // screen, which now looks the same.
    function activate() {
        activated = true;
        const w = apps[target];
        if (w && !w.deleted && w !== KWinComponents.Workspace.activeWindow) {
            if (w.minimized) {
                w.minimized = false;
            }
            KWinComponents.Workspace.activeWindow = w;
        }
    }

    function land(fade) {
        const w = apps[target];
        log("landed on app " + target + ": " + (w ? w.caption : "none"));
        if (!activated) {
            activate();
        }
        if (fade) {
            // Fade the page as one flat picture. Without the layer every
            // window in it fades on its own and the ones below, and the
            // wallpaper, show through it halfway.
            content.layer.enabled = true;
            fadeOut.start();
        } else {
            abort();
        }
    }

    function abort() {
        settling = false;
        fadeOut.stop();
        revealTimer.stop();
        framesLeft = 0;
        active = false;
        visible = false;
        cover(false);
        content.layer.enabled = false;
        // Free the pages once things are quiet, unless a new swipe has
        // prepared new ones by then.
        const g = gen;
        Qt.callLater(() => {
            if (!active && gen === g) {
                drop();
            }
        });
    }

    // A window that can be drawn: not closing (or one of ours, the slide or
    // the strip, which may still be in the list as it closes).
    function usable(w) {
        return w && !w.deleted && !w.internal && w.frameGeometry !== undefined
            && w.caption.indexOf("Mac-like Gestures") !== 0;
    }

    function onThisScreen(w) {
        if (!usable(w) || !output) {
            return false;
        }
        const g = w.frameGeometry, s = output.geometry;
        return g.x < s.x + s.width && g.x + g.width > s.x
            && g.y < s.y + s.height && g.y + g.height > s.y;
    }

    function inside(a, b) {
        if (!a || !b) {
            return false;
        }
        return a.x >= b.x && a.y >= b.y && a.x + a.width <= b.x + b.width && a.y + a.height <= b.y + b.height;
    }

    // What the screen will look like with `win` active: the stack as it was,
    // without minimized windows or other desktops, `win` raised to just
    // below the panels. Windows it hides completely are left out: they
    // would only cost drawing time.
    function layersFor(win, stack) {
        // A full-screen app (a video, say) is above the panel once active
        // and covers the whole screen: its page is just the app. Drawing the
        // panel over it made the panel pop in as the slide appeared and
        // vanish as it landed.
        if (win.fullScreen) {
            return [win];
        }
        const desk = KWinComponents.Workspace.currentDesktop;
        const shown = stack.filter(w => w !== win && !w.minimized && onThisScreen(w) && usable(w)
            && (w.desktopWindow || w.dock || w.onAllDesktops || w.desktops.indexOf(desk) !== -1));
        let at = shown.findIndex(w => w.dock);
        if (at < 0) {
            at = shown.length;
        }
        // An active full-screen app sits above the panel, but drops back
        // among the normal windows, under this one, once this one is
        // activated.
        const above = shown.slice(at);
        const g = win.frameGeometry;
        const below = shown.slice(0, at).concat(above.filter(w => w.fullScreen))
            .filter(w => !inside(w.frameGeometry, g));
        return below.concat([win], above.filter(w => !w.fullScreen));
    }

    function reveal() {
        if (active && content.opacity < 1 && !fadeOut.running) {
            revealTimer.stop();
            content.opacity = 1;
        }
    }

    onFrameSwapped: {
        if (framesLeft > 0 && --framesLeft === 0) {
            reveal();
        }
        if (debug && typeof gestures !== "undefined") {
            gestures.traceFrame(p);
        }
    }

    // In case frames stop coming (nothing on screen changing).
    Timer {
        id: revealTimer
        interval: 120
        onTriggered: slider.reveal()
    }

    NumberAnimation {
        id: fadeOut
        target: content
        property: "opacity"
        to: 0   // from wherever it is (it may not be revealed yet)
        duration: 90   // only covers small differences, such as shadows
        easing.type: Easing.InOutQuad
        onFinished: slider.abort()
    }

    Item {
        id: content
        anchors.fill: parent

        Rectangle {
            anchors.fill: parent
            color: "black"   // the gap between pages
        }
    }

    Component {
        id: pageComponent

        Item {
            id: page
            property var win
            property var layers: []
            property int index: 0
            property bool built: false

            readonly property real offset: index - slider.current + slider.p
            // Its pictures are made a page ahead of the view, once.
            readonly property bool near: Math.abs(offset) < 2.5

            visible: Math.abs(offset) < 1.5
            x: offset * slider.stride
            y: 0
            width: slider.width
            height: slider.height
            clip: true

            // `near` already changes while the page is being made, before
            // prepare() has set its windows: build() waits for `win`, and
            // prepare() calls it once they are set.
            onNearChanged: build()

            // Every window where it really is, bottom to top, then the icon
            // of a minimized app (no picture until it is restored on release).
            // A page may be built well after prepare(): skip windows that
            // have closed since.
            function build() {
                if (built || !near || !win) {
                    return;
                }
                built = true;
                for (const w of layers) {
                    if (slider.usable(w)) {
                        thumbComponent.createObject(page, { client: w });
                    }
                }
                if (slider.usable(win) && win.minimized) {
                    iconComponent.createObject(page).win = win;   // from JS, as above
                }
            }
        }
    }

    Component {
        id: thumbComponent

        KWinComponents.WindowThumbnail {
            readonly property rect g: client ? client.frameGeometry : Qt.rect(0, 0, 0, 0)
            readonly property rect s: slider.output ? slider.output.geometry : Qt.rect(0, 0, slider.width, slider.height)
            x: g.x - s.x
            y: g.y - s.y
            width: g.width
            height: g.height
        }
    }

    Component {
        id: iconComponent

        Kirigami.Icon {
            property var win
            visible: !!win && win.minimized
            anchors.centerIn: parent
            width: Kirigami.Units.iconSizes.enormous * 2
            height: width
            source: win ? win.icon : ""
        }
    }
}
