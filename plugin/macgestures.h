// SPDX-License-Identifier: MIT
#pragma once

#include <effect/effect.h>
#include <input.h>

#include <QObject>
#include <QPointer>
#include <memory>

class QQmlEngine;

namespace KWin
{

/*
    What host.qml sees as `gestures`: one 3-finger touchpad swipe at a time,
    as raw movement, plus the settings from the KWin script's config group.
*/
class GestureBridge : public QObject
{
    Q_OBJECT
    Q_PROPERTY(int unitsPerApp MEMBER unitsPerApp NOTIFY settingsChanged)
    Q_PROPERTY(int flickMs MEMBER flickMs NOTIFY settingsChanged)
    Q_PROPERTY(int animMs MEMBER animMs NOTIFY settingsChanged)
    Q_PROPERTY(bool debug MEMBER debug NOTIFY settingsChanged)

public:
    void readSettings();

    int unitsPerApp = 45;
    int flickMs = 180;
    int animMs = 110;
    bool debug = false;     // Debug=true: log every swipe to the journal
    QString devQmlDir;      // DevQmlDir=<folder>: load host.qml from there

Q_SIGNALS:
    void began();
    void updated(qreal dx, qreal dy);
    void ended();
    void cancelled();
    void settingsChanged();
};

class MacGesturesEffect;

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

    // Draws nothing itself: keep it out of the paint loop.
    bool isActive() const override
    {
        return false;
    }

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
};

} // namespace KWin
