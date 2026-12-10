// SPDX-License-Identifier: MIT
#include "macgestures.h"

#include <KConfigGroup>
#include <KSharedConfig>

#include <QLoggingCategory>
#include <algorithm>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QTimer>

Q_LOGGING_CATEGORY(MACGESTURES, "kwin_macgestures", QtInfoMsg)

namespace KWin
{

// Same keys and limits as the KWin script's settings page
// (contents/config/main.xml), so one page tunes both.
void GestureBridge::readSettings()
{
    auto config = KSharedConfig::openConfig(QStringLiteral("kwinrc"));
    config->reparseConfiguration();
    const KConfigGroup group = config->group(QStringLiteral("Script-mac-gestures"));
    unitsPerApp = std::clamp(group.readEntry("UnitsPerApp", 45), 15, 90);
    flickMs = std::clamp(group.readEntry("FlickMs", 180), 0, 500);
    animMs = std::clamp(group.readEntry("AnimMs", 110), 0, 400);
    // For development, not on the settings page.
    debug = group.readEntry("Debug", false);
    devQmlDir = group.readEntry("DevQmlDir", QString());
    Q_EMIT settingsChanged();
}

GestureFilter::GestureFilter(MacGesturesEffect *effect)
    : InputEventFilter(InputFilterOrder::TabBox)
    , m_effect(effect)
{
}

bool GestureFilter::swipeGestureBegin(int fingerCount, std::chrono::microseconds)
{
    m_ours = fingerCount == 3 && m_effect->ensureHost();
    if (m_effect->bridge()->debug) {
        qCInfo(MACGESTURES) << "swipe begin, fingers:" << fingerCount << "taken:" << m_ours;
    }
    if (m_ours) {
        m_effect->bridge()->readSettings();
        Q_EMIT m_effect->bridge()->began();
    }
    return m_ours;
}

bool GestureFilter::swipeGestureUpdate(const QPointF &delta, std::chrono::microseconds)
{
    if (m_ours) {
        Q_EMIT m_effect->bridge()->updated(delta.x(), delta.y());
    }
    return m_ours;
}

bool GestureFilter::swipeGestureEnd(std::chrono::microseconds)
{
    if (!m_ours) {
        return false;
    }
    m_ours = false;
    Q_EMIT m_effect->bridge()->ended();
    return true;
}

bool GestureFilter::swipeGestureCancelled(std::chrono::microseconds)
{
    if (!m_ours) {
        return false;
    }
    m_ours = false;
    Q_EMIT m_effect->bridge()->cancelled();
    return true;
}

MacGesturesEffect::MacGesturesEffect()
    : m_bridge(std::make_unique<GestureBridge>())
    , m_filter(std::make_unique<GestureFilter>(this))
{
    input()->installInputEventFilter(m_filter.get());
    // Build the QML once KWin has finished starting (its QML types are
    // registered by then); a swipe before that just passes through.
    QTimer::singleShot(0, this, [this]() {
        ensureHost();
    });
}

MacGesturesEffect::~MacGesturesEffect()
{
    m_filter.reset();      // out of the input chain first
    delete m_host.data();  // the switcher window, before its engine
    m_engine.reset();
}

bool MacGesturesEffect::ensureHost()
{
    if (m_host) {
        return true;
    }
    if (m_hostFailed) {
        return false;
    }
    m_bridge->readSettings();
    m_engine = std::make_unique<QQmlEngine>();
    m_engine->rootContext()->setContextProperty(QStringLiteral("gestures"), m_bridge.get());
    const QUrl url = m_bridge->devQmlDir.isEmpty()
        ? QUrl(QStringLiteral("qrc:/macgestures/host.qml"))
        : QUrl::fromLocalFile(m_bridge->devQmlDir + QStringLiteral("/host.qml"));
    qCInfo(MACGESTURES) << "loading" << url;
    QQmlComponent component(m_engine.get(), url);
    QObject *host = component.create();
    if (!host) {
        // Never swallow swipes we can't handle: KWin and the script keep them.
        qCWarning(MACGESTURES) << "host.qml failed to load, swipes pass through:" << component.errors();
        m_engine.reset();
        m_hostFailed = true;
        return false;
    }
    m_host = host;
    qCInfo(MACGESTURES) << "raw 3-finger swipes are handled by Mac-like Gestures";
    return true;
}

} // namespace KWin
