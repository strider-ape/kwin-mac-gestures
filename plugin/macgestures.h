// SPDX-License-Identifier: MIT
#pragma once

#include <effect/effect.h>
#include <input.h>

#include <QDateTime>
#include <QElapsedTimer>
#include <QImage>
#include <QList>
#include <QObject>
#include <QPointer>
#include <memory>

class QQmlEngine;

namespace KWin
{

class MacGesturesEffect;

/*
    What host.qml sees as `gestures`: one 3-finger touchpad swipe at a time,
    as raw movement, plus the settings from the KWin script's config group.
*/
class GestureBridge : public QObject
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.kde.kwin.MacGestures")
    Q_PROPERTY(int unitsPerApp MEMBER unitsPerApp NOTIFY settingsChanged)
    Q_PROPERTY(int flickMs MEMBER flickMs NOTIFY settingsChanged)
    Q_PROPERTY(int animMs MEMBER animMs NOTIFY settingsChanged)
    Q_PROPERTY(int slideUnits MEMBER slideUnits NOTIFY settingsChanged)
    Q_PROPERTY(bool debug MEMBER debug NOTIFY settingsChanged)
    // Desktop file names of the taskbar's pinned apps, left to right.
    Q_PROPERTY(QStringList taskbarOrder MEMBER taskbarOrder NOTIFY settingsChanged)

public:
    explicit GestureBridge(MacGesturesEffect *effect)
        : m_effect(effect)
    {
    }

    void readSettings();

    // While the slide is on screen, this plugin is KWin's active full-screen
    // effect (like Overview), so other effects (Scale...) don't animate the
    // slide's window as it appears and goes.
    Q_INVOKABLE void setCovering(bool on);

    int unitsPerApp = 45;
    int flickMs = 180;
    int animMs = 110;
    int slideUnits = 400;   // finger travel per app in the full-screen slide
    bool debug = false;     // Debug=true: log every swipe to the journal
    QString devQmlDir;      // DevQmlDir=<folder>: load host.qml from there
    QString captureDir;     // CaptureDir=<folder>: save each slide's timing there (debugging)
    bool captureImages = false; // CaptureImages=true: and a picture of every frame (slow)
    QStringList taskbarOrder;

    // Slider.qml, after each frame it rendered: the slide position in it.
    // Or, with time (ms, see now()): the position it worked out for the
    // frame shown then.
    Q_INVOKABLE void traceFrame(qreal p, qreal time = -1);
    // Milliseconds on the clock of updated() and frame() (monotonic).
    Q_INVOKABLE qreal now() const;

public Q_SLOTS:
    // Debug=true only, over D-Bus (org.kde.KWin /MacGestures): play a 3-finger
    // swipe as if from the touchpad. segments = "ms:dx[:dy],...", the fingers
    // moving dx (and dy) at an even speed over ms each. Events come at
    // touchpad-like uneven intervals of 7-11 ms, each carrying the movement
    // since the last one, by the clock (as a touchpad reports it).
    Q_SCRIPTABLE QString replay(const QString &segments);

Q_SIGNALS:
    void began();
    // time: when the touchpad reported it, in ms (see now()).
    void updated(qreal dx, qreal dy, qreal time);
    // While covering: KWin is about to draw a frame that reaches the screen
    // at presentTime (ms, see now()); one every period ms.
    void frame(qreal presentTime, qreal period);
    // time: when the fingers lifted, as the touchpad reported it (ms).
    void ended(qreal time);
    void cancelled(qreal time);
    void settingsChanged();

private:
    void readTaskbarOrder();
    void replayStep();

    MacGesturesEffect *m_effect;
    QDateTime m_taskbarStamp;
    QPointF replayPosition(qreal ms) const;

    QList<QPair<qreal, QPointF>> m_replay;   // segments: [ms, movement]
    qreal m_replayStart = 0;                 // now() when it began
    QPointF m_replayDone;                    // movement sent so far
    int m_replayTick = 0;
};

// Sits in KWin's input chain just before its global shortcuts, so it sees
// 3-finger swipes before KWin's own gestures (and the KWin script's
// SwipeGestureHandlers) do, and swallows them.
class GestureFilter : public InputEventFilter
{
public:
    explicit GestureFilter(MacGesturesEffect *effect);

    bool swipeGestureBegin(int fingerCount, std::chrono::microseconds time) override;
    bool swipeGestureUpdate(const QPointF &delta, std::chrono::microseconds time) override;
    bool swipeGestureEnd(std::chrono::microseconds time) override;
    bool swipeGestureCancelled(std::chrono::microseconds time) override;

private:
    MacGesturesEffect *m_effect;
    bool m_ours = false;   // the swipe in progress is a 3-finger one we took
};

class MacGesturesEffect : public Effect
{
    Q_OBJECT

public:
    MacGesturesEffect();
    ~MacGesturesEffect() override;

    // Draws nothing itself: in the paint loop only while the slide is up
    // (to time it by the screen's frames) or capturing.
    bool isActive() const override
    {
        return m_covering || m_capturing;
    }

    void setCovering(bool on);
    void prePaintScreen(ScreenPrePaintData &data, std::chrono::milliseconds presentTime) override;

    // CaptureDir set: keep a small copy of every frame from start(), then
    // after stop() write them all as one contact sheet.
    void startCapture();
    void stopCapture();
    void paintScreen(const RenderTarget &renderTarget, const RenderViewport &viewport, int mask,
                     const QRegion &region, Output *screen) override;
    void postPaintScreen() override;
    void traceFrame(qreal p, qreal time);
    void traceInput(qreal dx, qreal time);

    // True once host.qml is running; until then swipes pass through to KWin
    // (and the KWin script, if it is enabled).
    bool ensureHost();
    GestureBridge *bridge() const
    {
        return m_bridge.get();
    }

private:
    std::unique_ptr<GestureBridge> m_bridge;
    std::unique_ptr<QQmlEngine> m_engine;
    QPointer<QObject> m_host;
    std::unique_ptr<GestureFilter> m_filter;
    bool m_hostFailed = false;

    bool m_covering = false;
    bool m_capturing = false;
    QElapsedTimer m_captureClock;
    qreal m_captureStart = 0;   // GestureBridge::now() when it started
    QList<QPair<qint64, QImage>> m_frames;
    QStringList m_trace;   // "input|swap|paint <ms> [value]"
    double traceMs() const
    {
        return m_captureClock.nsecsElapsed() / 1e6;
    }
};

} // namespace KWin
