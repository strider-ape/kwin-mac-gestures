/*
    Mac-style full-screen slide between screens, driven by the C++ plugin's
    raw 3-finger swipes (plugin/host.qml).

    A screen is an app, or several tiled side by side. The screens sit in a
    fixed row, in taskbar order (the host decides), and the row follows the
    fingers 1:1: fingers left bring in the one to the right, fingers right
    the one to the left. Past the first or last one the row gives way slowly
    and springs back. On release a spring carries it, from the fingers'
    speed, to where the swipe was heading (see release()), and that screen's
    most recently used window is activated.

    A swipe that starts while the last one is still landing takes over the
    moving row: the spring keeps running under the fingers' movement, so
    there is no jump, and it counts from where the last one was heading.

    Motion is worked out once per screen frame, not per touchpad event: the
    touchpad reports every ~10 ms, the screen may refresh every 8, and
    moving on events makes some frames step twice and others not at all.
    The plugin ticks tick() as KWin starts each frame, with the time it will
    reach the screen. The frame shows where the fingers were a little
    before that, interpolated between the touchpad events around it (they
    carry the touchpad's own timestamps, on the same clock): far enough
    back that the event after that moment has always arrived already, or
    the slide would stop for a frame and then catch up.

    Each one is a page the size of the screen that looks exactly like the
    screen will once it is active: the desktop, the windows in their real
    stacking order with its own raised, and the panel on top, so the
    hand-over to the real screen at the end matches.

    Host API:
      prepare(screens, index)  build the pages hidden: screens left to
                          right, each {wins, win = the one to activate,
                          now = it is active already}, index = the current one
      show(time)          the swipe is sideways: show them
      grab(time)          or, if a slide is still landing: take it over
      discard()           prepared but not needed
      move(p, time)       p = finger travel in pages, + = fingers right;
                          time = the event's timestamp, ms (gestures.now())
      release(time)       fingers lifted, at this touchpad time
      tick(present, period)  KWin is drawing a frame shown at `present`
      abort()             hide at once
      active              a slide is on screen
      landing             ... and the fingers are off it
*/

import QtQuick
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.kwin as KWinComponents

Window {
    id: slider

    property var screens: []            // left to right: {wins, win}
    property int current: 0             // index of the screen the slide began on
    // The page items of this slide, one per screen, made with createObject()
    // and fixed for their whole life (windows, place). Not a Repeater:
    // replacing a Repeater's model while a slide was landing made Qt build
    // items inside ones it was tearing down, and crashed KWin.
    property var pageItems: []
    property int gen: 0                 // bumped each time pages are made or dropped
    property real p: 0                  // shown offset in pages, + = fingers right
    property var samples: []            // [ms, finger offset] of recent touchpad events
    property real velocity: 0           // pages per second while the spring runs
    property real goal: 0               // the spring's rest position
    property real anchor: 0             // where this swipe counts from: 0, or the goal of the one it took over
    property real drift: 0              // how far the row still was from there, and its speed:
    property real driftSpeed: 0         // the spring brings it to 0 under the fingers' movement
    property bool settling: false
    property bool activated: false      // the target was activated already
    property var restored: null         // a window release() unminimized, until it is activated
    property var lifted: []             // windows activated during this slide, the latest last
    readonly property bool landing: active && (settling || fadeOut.running)
    property bool active: false
    property bool debug: false
    property int target: 0              // index of the screen the release springs to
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
    // Release rule, see release().
    readonly property real flickSpeed: 0.6  // pages/s: faster than this backwards cancels
    readonly property real commitAt: 0.2    // pages travelled to go to the next one
    readonly property real minTravel: 0.03  // pages: less than this is a slip, however fast
    readonly property real lookAhead: 0.3   // s: the lift speed counts as this much more travel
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
        goal = 0;
        restored = null;
        lifted = [];
        screens = list;
        // The windows are set from JS, not in createObject()'s properties:
        // those go through a QVariantMap, which keeps them as raw pointers
        // that Qt doesn't clear when a window closes. A page built after one
        // of its windows had closed handed KWin the freed window and crashed
        // it. Set from JS they stay QML references, which turn empty instead.
        pageItems = list.map((screen, i) => {
            const page = pageComponent.createObject(content, { index: i });
            const [below, raised, above] = layersFor(screen, stack);
            page.layers = below.concat(raised, above);
            page.own = raised;
            page.group = screen.wins;
            page.win = screen.win;   // last: build() waits for it
            page.build();
            return page;
        });
        log("prepared at " + index + " of: " + list.map(s => s.wins.map(w => w.resourceClass).join(" + ")).join(", ")
            + " in " + (clock() - t0).toFixed(1) + " ms");
    }

    // The swipe is sideways: show the prepared pages.
    function show(time) {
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
        goal = 0;
        anchor = 0;
        drift = 0;
        driftSpeed = 0;
        samples = [[time, 0]];   // the event's time, like those that follow
        velocity = 0;
        lastFrame = 0;
        lead = -1;
        active = true;
        cover(true);   // before showing: no open animation on this window
        visible = true;
    }

    // The swipe is sideways and the last slide is still landing: carry on
    // from where the row is, at the speed it has.
    function grab(time) {
        if (!landing) {
            return;
        }
        if (fadeOut.running) {
            fadeOut.stop();
            content.layer.enabled = false;
            content.opacity = 1;
            lastFrame = 0;   // no ticks during the fade
        }
        anchor = goal;
        drift = p - goal;
        driftSpeed = settling ? velocity : 0;
        samples = [[time, anchor]];
        settling = false;
        for (const page of pageItems) {
            page.restack();
        }
        log("took over at " + (current - p).toFixed(2) + " on the way to " + target);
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
        screens = [];
    }

    // A slide still landing (an up or down swipe came quickly): land it now.
    function finish() {
        if (active) {
            settling = false;
            land(false);
        }
    }

    function move(pos, time) {
        if (!active || settling) {
            return;
        }
        // The offset runs from current - (n-1) (the last one in view) to
        // current (the first one in view); past those ends it gives way.
        const lo = current - (screens.length - 1), hi = current;
        const at = anchor + pos;
        const f = at > hi ? hi + (at - hi) * rubber
                : at < lo ? lo + (at - lo) * rubber
                : at;
        samples = samples.filter(s => time - s[0] < 300).concat([[time, f]]);
        lostTimer.restart();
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

    // How many pages a swipe goes, signed like its travel. Real swipes are
    // short (90-290 units of the 400 in a page) and often rest for a moment
    // before the lift, so the first page needs little: commitAt, or less
    // with speed. Further pages need to be more than half in view, so a hard
    // swipe doesn't skip one. Moving back at the lift cancels the page that
    // was coming in, and a touch that only slipped (minTravel) never counts.
    function pagesFor(travel, speed) {
        const dir = travel < 0 ? -1 : 1;
        const far = Math.abs(travel), onward = speed * dir;
        if (onward < -flickSpeed) {
            return dir * Math.floor(far + 0.05);
        }
        const first = far > minTravel && far + Math.max(0, onward) * lookAhead >= commitAt ? 1 : 0;
        return dir * Math.max(first, Math.round(far));
    }

    function release(time) {
        if (!active || settling) {
            return;
        }
        const travel = samples[samples.length - 1][1] - anchor;
        const speed = fingerSpeed(time > 0 ? time : clock());
        const pages = pagesFor(travel, speed);
        // Fingers right = towards the left = lower index.
        const from = Math.round(current - anchor);
        target = Math.max(0, Math.min(screens.length - 1, from - pages));
        log("release after " + travel.toFixed(2) + " from " + from + ", speed " + speed.toFixed(2) + " -> " + target);
        // A minimized destination is restored now, under the slide, so its
        // restore animation is over before the slide uncovers it.
        const w = targetWindow();
        if (restored !== w) {
            putBack();   // only passed over
        }
        if (w && w.minimized) {
            w.minimized = false;
            restored = w;
        }
        goal = current - target;
        velocity = speed + driftSpeed;
        activated = false;
        settling = true;
    }

    // Minimize a window release() restored again, if the slide never got to
    // activate it. Its dialogs came back with it.
    function putBack() {
        const w = restored;
        restored = null;
        if (usable(w) && !belongsTo(KWinComponents.Workspace.activeWindow, [w])) {
            for (const x of KWinComponents.Workspace.stackingOrder.filter(x => usable(x) && belongsTo(x, [w]))) {
                x.minimized = true;
            }
        }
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

    // Critically damped spring towards 0, in small steps so it stays stable
    // even when a frame comes late.
    function spring(x, v, dt) {
        const n = Math.max(1, Math.ceil(dt / 0.002));
        const h = dt / n;
        for (let i = 0; i < n; i++) {
            v += (-springRate * springRate * x - 2 * springRate * v) * h;
            x += v * h;
        }
        return [x, v];
    }

    // Once per screen frame: follow the fingers, or run the spring.
    function step(dt, t) {
        if (settling) {
            const [x, v] = spring(p - goal, velocity, dt);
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
            [drift, driftSpeed] = spring(drift, driftSpeed, dt);
            p = fingerAt(t - lead - inputMargin) + drift;
        }
    }

    // The window to activate: the one used last, or if that has closed since,
    // one beside it.
    function targetWindow() {
        const s = screens[target];
        return s ? (usable(s.win) ? s.win : s.wins.find(w => usable(w))) || null : null;
    }

    // Activate the screen the slide settled on, then hand over to the real
    // one, which now looks the same.
    function activate() {
        activated = true;
        restored = null;
        const w = targetWindow();
        if (w && !belongsTo(KWinComponents.Workspace.activeWindow, [w])) {
            if (w.minimized) {
                w.minimized = false;
            }
            const wins = screens[target].wins;
            const group = KWinComponents.Workspace.stackingOrder
                .filter(x => x !== w && wins.indexOf(x) >= 0 && usable(x)).concat([w]);
            lifted = lifted.filter(x => group.indexOf(x) < 0).concat(group);
            // The windows tiled beside it come up with it.
            for (const other of group.slice(0, -1)) {
                KWinComponents.Workspace.raiseWindow(other);
            }
            KWinComponents.Workspace.activeWindow = w;
        }
    }

    function land(fade) {
        const w = targetWindow();
        log("landed on " + target + ": " + (w ? w.caption : "none"));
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
        putBack();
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

    // One of `wins`, or a dialog of one.
    function belongsTo(w, wins) {
        for (let n = 0; w && n < 10; w = w.transientFor, n++) {
            if (wins.indexOf(w) >= 0) {
                return true;
            }
        }
        return false;
    }

    function inside(a, b) {
        if (!a || !b) {
            return false;
        }
        return a.x >= b.x && a.y >= b.y && a.x + a.width <= b.x + b.width && a.y + a.height <= b.y + b.height;
    }

    // What the screen will look like with `screen` active: the stack as it
    // was, without minimized windows or other desktops, its windows raised to
    // just below the panels, dialogs above their app. Windows one of them
    // hides completely are left out: they would only cost drawing time. If
    // it is active already (`now`) only its active window is on top, as on
    // the real screen. Returns [below, raised, above].
    function layersFor(screen, stack) {
        const win = screen.win;
        const ours = w => belongsTo(w, screen.now ? [win] : screen.wins);
        // A full-screen app (a video, say) is above the panel once active
        // and covers the whole screen: its page is just the app. Drawing the
        // panel over it made the panel pop in as the slide appeared and
        // vanish as it landed.
        const desk = KWinComponents.Workspace.currentDesktop;
        // Restoring a minimized app restores its dialogs too.
        const visible = stack.filter(w => w !== win && onThisScreen(w) && usable(w)
            && (!w.minimized || (win.minimized && belongsTo(w, [win])))
            && (w.desktopWindow || w.dock || w.onAllDesktops || w.desktops.indexOf(desk) !== -1));
        const dialogs = visible.filter(w => belongsTo(w, [win]));
        if (win.fullScreen) {
            return [[], [win].concat(dialogs), []];
        }
        const shown = visible.filter(w => !ours(w));
        let at = shown.findIndex(w => w.dock);
        if (at < 0) {
            at = shown.length;
        }
        // An active full-screen app sits above the panel, but drops back
        // among the normal windows, under this one, once this one is
        // activated.
        const above = shown.slice(at);
        const raised = visible.filter(w => ours(w) && dialogs.indexOf(w) < 0).concat([win], dialogs);
        // One kept above others stays there, whatever is raised.
        const kept = w => w.keepAbove && !win.keepAbove;
        const below = shown.slice(0, at).filter(w => !kept(w)).concat(above.filter(w => w.fullScreen))
            .filter(w => !raised.some(r => inside(w.frameGeometry, r.frameGeometry)));
        return [below, raised, shown.slice(0, at).filter(kept).concat(above.filter(w => !w.fullScreen))];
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

    // The lift never came: locking the screen mid-swipe keeps it from the
    // plugin. Don't leave the slide covering the desktop.
    Timer {
        id: lostTimer
        interval: 10000
        onTriggered: {
            if (slider.active && !slider.landing) {
                slider.log("no lift, given up");
                slider.abort();
            }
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
            property var own: []        // of those, the ones raised for this page
            property var group: []      // all the windows of this screen
            property var pictures: []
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
                let past = false;
                for (const w of layers) {
                    const ours = own.indexOf(w) >= 0;
                    past = past || ours;
                    if (slider.usable(w)) {
                        const picture = thumbComponent.createObject(page, { client: w });
                        picture.z = ours ? 2 : past ? 3 : 0;
                        pictures.push(picture);
                    }
                }
                restack();
                if (slider.usable(win) && win.minimized) {
                    iconComponent.createObject(page).win = win;   // from JS, as above
                }
            }

            // A second swipe took the slide over: windows activated earlier
            // in it are just below this page's own by now. On the page the
            // slide began on, only the active window counted as its own, but
            // coming back raises all of its group.
            function restack() {
                if (!built || !slider.lifted.length) {
                    return;
                }
                // One that was minimized when the slide began has no picture
                // here yet.
                if (slider.usable(win) && !win.fullScreen) {
                    for (const w of KWinComponents.Workspace.stackingOrder) {
                        if (slider.belongsTo(w, slider.lifted) && slider.onThisScreen(w) && !w.minimized
                            && !slider.inside(w.frameGeometry, win.frameGeometry)
                            && !pictures.some(p => p.client === w)) {
                            pictures.push(thumbComponent.createObject(page, { client: w }));
                        }
                    }
                }
                for (const picture of pictures) {
                    if (picture.z >= 2) {
                        continue;
                    }
                    // Its own place, or for a dialog its app's: of two equal
                    // ones the later made is on top, and that's the dialog.
                    let i = slider.lifted.length - 1;
                    while (i >= 0 && !slider.belongsTo(picture.client, [slider.lifted[i]])) {
                        i--;
                    }
                    if (slider.belongsTo(picture.client, group)) {
                        picture.z = 1.9;
                    } else if (i >= 0) {
                        picture.z = 1 + i / 1000;
                    }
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
            z: 4
            visible: !!win && win.minimized
            anchors.centerIn: parent
            width: Kirigami.Units.iconSizes.enormous * 2
            height: width
            source: win ? win.icon : ""
        }
    }
}
