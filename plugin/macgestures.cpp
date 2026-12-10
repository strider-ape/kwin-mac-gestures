// SPDX-License-Identifier: MIT
#include "macgestures.h"

#include <core/rendertarget.h>
#include <core/output.h>
#include <effect/effecthandler.h>
#include <opengl/glframebuffer.h>
#include <opengl/glutils.h>

#include <KApplicationTrader>
#include <KConfig>
#include <KConfigGroup>
#include <KSharedConfig>

#include <QLoggingCategory>
#include <algorithm>
#include <chrono>
#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QTimer>
#include <QDBusConnection>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QStandardPaths>
#include <QUrl>
#include <QPainter>
#include <QWindow>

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
    slideUnits = std::clamp(group.readEntry("SlideUnits", 400), 100, 1500);
    // For development, not on the settings page.
    debug = group.readEntry("Debug", false);
#ifdef MACGESTURES_DEV_BUILD
    devQmlDir = group.readEntry("DevQmlDir", QString());
#endif
    captureDir = group.readEntry("CaptureDir", QString());
    captureImages = group.readEntry("CaptureImages", false);
    readTaskbarOrder();
    Q_EMIT settingsChanged();
}

// The pinned apps of the panel's task manager, as desktop file names
// ("org.kde.dolphin"), so the slide puts apps in the same order. Read again
// only when the file changes.
void GestureBridge::readTaskbarOrder()
{
    const QString path = QStandardPaths::locate(QStandardPaths::GenericConfigLocation,
                                                QStringLiteral("plasma-org.kde.plasma.desktop-appletsrc"));
    const QDateTime stamp = QFileInfo(path).lastModified();
    if (path.isEmpty() || stamp == m_taskbarStamp) {
        return;
    }
    m_taskbarStamp = stamp;
    taskbarOrder.clear();
    const KConfig config(path, KConfig::SimpleConfig);
    const KConfigGroup containments(&config, QStringLiteral("Containments"));
    for (const QString &c : containments.groupList()) {
        const KConfigGroup applets = containments.group(c).group(QStringLiteral("Applets"));
        for (const QString &a : applets.groupList()) {
            const KConfigGroup applet = applets.group(a);
            const QString plugin = applet.readEntry("plugin", QString());
            if (plugin != QLatin1String("org.kde.plasma.icontasks") && plugin != QLatin1String("org.kde.plasma.taskmanager")) {
                continue;
            }
            const QStringList launchers = applet.group(QStringLiteral("Configuration"))
                                              .group(QStringLiteral("General"))
                                              .readEntry("launchers", QStringList());
            for (QString l : launchers) {
                if (l.startsWith(QLatin1String("preferred://"))) {
                    static const QHash<QString, QString> mimes = {
                        {QStringLiteral("filemanager"), QStringLiteral("inode/directory")},
                        {QStringLiteral("browser"), QStringLiteral("x-scheme-handler/https")},
                        {QStringLiteral("mailer"), QStringLiteral("x-scheme-handler/mailto")},
                    };
                    const auto service = KApplicationTrader::preferredService(mimes.value(l.mid(12)));
                    l = service ? service->desktopEntryName() : QString();
                } else if (l.startsWith(QLatin1String("applications:"))) {
                    l = l.mid(13);
                } else {
                    l = QUrl(l).fileName();
                }
                if (l.endsWith(QLatin1String(".desktop"))) {
                    l.chop(8);
                }
                if (!l.isEmpty()) {
                    taskbarOrder << l;
                }
            }
            return;   // the first task manager found
        }
    }
}

qreal GestureBridge::now() const
{
    return std::chrono::duration<qreal, std::milli>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

void GestureBridge::traceFrame(qreal p, qreal time)
{
    m_effect->traceFrame(p, time);
}

QString GestureBridge::replay(const QString &segments)
{
    if (!m_replay.isEmpty()) {
        return QStringLiteral("busy");
    }
    qreal total = 0;
    for (const QString &segment : segments.split(QLatin1Char(','), Qt::SkipEmptyParts)) {
        const QStringList f = segment.split(QLatin1Char(':'));
        const qreal ms = std::max(1.0, f.value(0).toDouble());
        m_replay.append({ms, QPointF(f.value(1).toDouble(), f.value(2).toDouble())});
        total += ms;
    }
    if (m_replay.isEmpty()) {
        return QStringLiteral("nothing to play");
    }
    m_replayStart = now();
    m_replayDone = QPointF();
    m_replayTick = 0;
    readSettings();
    Q_EMIT began();
    QTimer::singleShot(8, Qt::PreciseTimer, this, &GestureBridge::replayStep);
    return QStringLiteral("playing %1 ms").arg(total);
}

// Where the fingers are `ms` into the replay.
QPointF GestureBridge::replayPosition(qreal ms) const
{
    QPointF at;
    for (const auto &[length, move] : m_replay) {
        if (ms < length) {
            return at + move * (ms / length);
        }
        at += move;
        ms -= length;
    }
    return at;
}

void GestureBridge::replayStep()
{
    static const int gaps[] = {8, 10, 9, 11, 7, 9, 10, 8};
    const qreal t = now();
    const QPointF at = replayPosition(t - m_replayStart);
    const QPointF delta = at - m_replayDone;
    m_replayDone = at;
    Q_EMIT updated(delta.x(), delta.y(), t);
    qreal total = 0;
    for (const auto &segment : std::as_const(m_replay)) {
        total += segment.first;
    }
    if (t - m_replayStart < total) {
        QTimer::singleShot(gaps[++m_replayTick % 8], Qt::PreciseTimer, this, &GestureBridge::replayStep);
    } else {
        m_replay.clear();
        Q_EMIT ended(t);
    }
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

bool GestureFilter::swipeGestureUpdate(const QPointF &delta, std::chrono::microseconds time)
{
    if (m_ours) {
        Q_EMIT m_effect->bridge()->updated(delta.x(), delta.y(), time.count() / 1000.0);
    }
    return m_ours;
}

bool GestureFilter::swipeGestureEnd(std::chrono::microseconds time)
{
    if (!m_ours) {
        return false;
    }
    m_ours = false;
    Q_EMIT m_effect->bridge()->ended(time.count() / 1000.0);
    return true;
}

bool GestureFilter::swipeGestureCancelled(std::chrono::microseconds time)
{
    if (!m_ours) {
        return false;
    }
    m_ours = false;
    Q_EMIT m_effect->bridge()->cancelled(time.count() / 1000.0);
    return true;
}

void GestureBridge::setCovering(bool on)
{
    m_effect->setCovering(on);
}

void MacGesturesEffect::setCovering(bool on)
{
    if (on == m_covering) {
        return;
    }
    m_covering = on;
    if (on && !effects->activeFullScreenEffect()) {
        effects->setActiveFullScreenEffect(this);
    } else if (!on && effects->activeFullScreenEffect() == this) {
        effects->setActiveFullScreenEffect(nullptr);
    }
    if (on) {
        effects->addRepaintFull();   // start the frame() ticks
    }
    if (!m_bridge->captureDir.isEmpty()) {
        if (on) {
            startCapture();
        } else {
            // A little longer, to see what the hand-over leaves on screen.
            QTimer::singleShot(250, this, &MacGesturesEffect::stopCapture);
        }
    }
}

void MacGesturesEffect::prePaintScreen(ScreenPrePaintData &data, std::chrono::milliseconds presentTime)
{
    effects->prePaintScreen(data, presentTime);
    if (m_covering) {
        const uint32_t mHz = data.screen ? data.screen->refreshRate() : 0;
        Q_EMIT m_bridge->frame(presentTime.count(), mHz ? 1e6 / mHz : 1000.0 / 60);
    }
}

void MacGesturesEffect::startCapture()
{
    m_frames.clear();
    m_trace.clear();
    m_captureClock.start();
    m_captureStart = m_bridge->now();
    m_capturing = true;
    effects->addRepaintFull();
}

void MacGesturesEffect::traceFrame(qreal p, qreal time)
{
    if (!m_capturing) {
        return;
    }
    if (time < 0) {
        m_trace << QStringLiteral("swap %1 %2").arg(traceMs(), 0, 'f', 2).arg(p, 0, 'f', 4);
    } else {
        m_trace << QStringLiteral("step %1 %2").arg(time - m_captureStart, 0, 'f', 2).arg(p, 0, 'f', 4);
    }
}

void MacGesturesEffect::traceInput(qreal dx, qreal time)
{
    if (m_capturing) {
        m_trace << QStringLiteral("input %1 %2 %3").arg(traceMs(), 0, 'f', 2).arg(dx, 0, 'f', 2).arg(time - m_captureStart, 0, 'f', 2);
    }
}

void MacGesturesEffect::stopCapture()
{
    if (!m_capturing) {
        return;
    }
    m_capturing = false;
    QDir().mkpath(m_bridge->captureDir);
    const QString base = m_bridge->captureDir + QStringLiteral("/slide-")
        + QDateTime::currentDateTime().toString(QStringLiteral("HHmmss-zzz"));
    QFile trace(base + QStringLiteral(".txt"));
    if (trace.open(QIODevice::WriteOnly | QIODevice::Text)) {
        trace.write(m_trace.join(QLatin1Char('\n')).toUtf8() + "\n");
    }
    qCInfo(MACGESTURES) << "traced" << m_trace.size() << "events to" << trace.fileName();
    m_trace.clear();
    if (m_frames.isEmpty()) {
        return;
    }
    const int cols = 6;
    const QSize cell = m_frames.first().second.size();
    const int rows = (m_frames.size() + cols - 1) / cols;
    QImage sheet(cols * cell.width(), rows * cell.height(), QImage::Format_RGB32);
    sheet.fill(Qt::darkGray);
    QPainter painter(&sheet);
    QFont font = painter.font();
    font.setPixelSize(18);
    font.setBold(true);
    painter.setFont(font);
    for (int i = 0; i < m_frames.size(); ++i) {
        const QPoint at((i % cols) * cell.width(), (i / cols) * cell.height());
        painter.drawImage(at, m_frames[i].second);
        painter.fillRect(QRect(at, QSize(90, 24)), Qt::black);
        painter.setPen(Qt::yellow);
        painter.drawText(QRect(at, QSize(90, 24)), Qt::AlignCenter, QString::number(m_frames[i].first) + QStringLiteral(" ms"));
    }
    painter.end();
    const QString file = base + QStringLiteral(".png");
    sheet.save(file);
    qCInfo(MACGESTURES) << "captured" << m_frames.size() << "frames to" << file;
    m_frames.clear();
}

void MacGesturesEffect::paintScreen(const RenderTarget &renderTarget, const RenderViewport &viewport, int mask,
                                    const QRegion &region, Output *screen)
{
    effects->paintScreen(renderTarget, viewport, mask, region, screen);
    if (!m_capturing) {
        return;
    }
    m_trace << QStringLiteral("paint %1").arg(traceMs(), 0, 'f', 2);
    if (!m_bridge->captureImages || m_frames.size() >= 120) {
        return;
    }
    GLFramebuffer *fb = renderTarget.framebuffer();
    if (!fb) {
        return;
    }
    const QSize size = fb->size();
    QImage image(size, QImage::Format_RGBA8888);
    glReadPixels(0, 0, size.width(), size.height(), GL_RGBA, GL_UNSIGNED_BYTE, image.bits());
    m_frames.append({m_captureClock.elapsed(), image.mirrored().scaledToWidth(384, Qt::SmoothTransformation)});
}

void MacGesturesEffect::postPaintScreen()
{
    effects->postPaintScreen();
    if (m_covering || (m_capturing && m_bridge->captureImages)) {
        effects->addRepaintFull();   // every frame, even if nothing changed
    }
}

MacGesturesEffect::MacGesturesEffect()
    : m_bridge(std::make_unique<GestureBridge>(this))
    , m_filter(std::make_unique<GestureFilter>(this))
{
    input()->installInputEventFilter(m_filter.get());
    connect(m_bridge.get(), &GestureBridge::updated, this, [this](qreal dx, qreal, qreal time) {
        traceInput(dx, time);
    });
    // Build the QML once KWin has finished starting (its QML types are
    // registered by then); a swipe before that just passes through.
    QTimer::singleShot(0, this, [this]() {
        ensureHost();
    });
}

MacGesturesEffect::~MacGesturesEffect()
{
    QDBusConnection::sessionBus().unregisterObject(QStringLiteral("/MacGestures"));
    m_filter.reset();      // out of the input chain first
    delete m_host.data();  // the switcher window, before its engine
    m_engine.reset();
    m_bridge->setCovering(false);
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
    if (m_bridge->debug) {
        QDBusConnection::sessionBus().registerObject(QStringLiteral("/MacGestures"), m_bridge.get(),
                                                     QDBusConnection::ExportScriptableSlots);
    }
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
    // The slide and the strip are windows that hide when a switch is done;
    // without this, KWin's close animation (Scale, Fade...) plays on them
    // and the last frame visibly shrinks away. QML can't declare this
    // upper-case property name, so set it here.
    const auto windows = host->findChildren<QWindow *>();
    for (QWindow *window : windows) {
        window->setProperty("KWIN_SKIP_CLOSE_ANIMATION", true);
    }
    qCInfo(MACGESTURES) << "no close animation for" << windows.size() << "windows";
    qCInfo(MACGESTURES) << "raw 3-finger swipes are handled by Mac-like Gestures";
    return true;
}

} // namespace KWin
