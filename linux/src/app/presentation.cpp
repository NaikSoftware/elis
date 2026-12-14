#include "presentation.h"

#include "library.h"
#include "store.h"

#include <elis_bridge.h>

#include <QCoreApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLocalSocket>
#include <QPointer>
#include <QSet>
#include <QTimer>

#include <fcntl.h>
#include <unistd.h>

// The origin's presentation streams (Sources/ElisBridge/Presentation.swift): while one is open, a timer drains Swift's
// main queue, which carries the streams' reads, and every store change sends the sessions' state to diff and publish.

namespace {
QPointer<WindowLibrary> s_library;
QSet<Store *> s_watched;
QTimer *s_pump = nullptr;
bool s_updateDue = false;

QJsonObject call(char *(*fn)(const char *), const QJsonObject &args)
{
    char *raw = fn(QJsonDocument(args).toJson(QJsonDocument::Compact).constData());
    const QJsonObject out = QJsonDocument::fromJson(raw ? QByteArray(raw) : QByteArray()).object();
    elis_free(raw);
    return out;
}

void running(int streams)
{
    if (!s_pump) {
        s_pump = new QTimer(qApp);
        s_pump->setInterval(20);
        QObject::connect(s_pump, &QTimer::timeout, [] {
            const int streams = elis_main_pump();
            if (s_updateDue)
                Presentation::update();
            else if (streams == 0)
                s_pump->stop();
        });
    }
    if (streams > 0 && !s_pump->isActive())
        s_pump->start();
    else if (streams == 0)
        s_pump->stop();
}

// a viewer's clear follows the origin's own rules: by hand it ends any status, otherwise only an auto-reset one
void fromViewer(const char *json)
{
    const QJsonObject f = QJsonDocument::fromJson(QByteArray(json)).object();
    const QString id = f.value("session").toString();
    if (!s_library)
        return;
    for (const WindowLibrary::Entry &e : s_library->entries()) {
        const Session *s = e.store ? e.store->session(id) : nullptr;
        if (!s)
            continue;
        if (f.value("kind").toString() == QLatin1String("status.seen"))
            e.store->setUnseen(id, 0);
        else if (f.value("reason").toString() == QLatin1String("manual") || (s->autoReset && s->status == QLatin1String("completed")))
            e.store->setStatus(id, QStringLiteral("idle"));
        return;
    }
}

void watch()
{
    if (!s_library)
        return;
    for (const WindowLibrary::Entry &e : s_library->entries()) {
        if (!e.store || s_watched.contains(e.store))
            continue;
        s_watched.insert(e.store);
        QObject::connect(e.store, &QObject::destroyed, qApp, [store = e.store] { s_watched.remove(store); });
        QObject::connect(e.store, &Store::changed, qApp, [] { s_updateDue = true; });
        QObject::connect(e.store, &Store::swapRequested, qApp, [] { s_updateDue = true; }); // swapPanes emits no change
        QObject::connect(e.store, &Store::notified, qApp, [](const QString &id, const QString &title, const QString &body) {
            if (s_updateDue) // what changed before the notification reaches the viewer first
                Presentation::update();
            elis_presentation_notify(QJsonDocument(QJsonObject{{"session", id}, {"title", title}, {"body", body}}).toJson(QJsonDocument::Compact).constData());
        });
    }
}
} // namespace

namespace Presentation {

void update()
{
    s_updateDue = false;
    if (!s_library)
        return;
    watch();
    QJsonArray sessions;
    for (const WindowLibrary::Entry &e : s_library->entries()) {
        if (!e.open || !e.store)
            continue;
        for (const Session *s : e.store->allSessions()) {
            QJsonArray panes{s->paneId};
            if (s->hasSplit && !s->splitPaneId.isEmpty())
                panes << s->splitPaneId;
            sessions << QJsonObject{{"id", s->id},       {"status", s->status},    {"blink", s->blink},
                                    {"autoReset", s->autoReset}, {"context", s->context}, {"panes", panes},
                                    {"axis", s->splitAxis}, {"shown", s->splitVisible}};
        }
    }
    running(call(elis_presentation_update, {{"sessions", sessions}}).value("streams").toInt());
}

void adopt(WindowLibrary &library, QLocalSocket *socket, const QString &session)
{
    if (!s_library) {
        elis_presentation_on_viewer(fromViewer);
        QObject::connect(&library, &WindowLibrary::changed, qApp, [] { s_updateDue = true; }); // a window closed
    }
    s_library = &library;
    update(); // the session must be known before its stream reads the hello
    int fd = ::fcntl(int(socket->socketDescriptor()), F_DUPFD_CLOEXEC, 0);
    // the stream's reader threads block in read(); Qt left the shared description non-blocking
    if (fd >= 0 && ::fcntl(fd, F_SETFL, ::fcntl(fd, F_GETFL) & ~O_NONBLOCK) != 0) {
        ::close(fd);
        fd = -1;
    }
    socket->abort(); // closes Qt's descriptor only; the stream owns the duplicate
    socket->deleteLater();
    running(call(elis_presentation_adopt, {{"fd", fd}, {"session", session}}).value("streams").toInt());
}

} // namespace Presentation
