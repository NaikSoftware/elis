#include "presentation.h"

#include "library.h"
#include "mainwindow.h"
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

void fromViewer(const char *json)
{
    const QJsonObject f = QJsonDocument::fromJson(QByteArray(json)).object();
    const QString id = f.value("session").toString();
    if (!s_library)
        return;
    const QString kind = f.value("kind").toString();
    if (kind == QLatin1String("bridge")) {
        MainWindow::answer(qApp, s_library->dispatch(f.value("request").toObject()), [key = f.value("key")](const QJsonObject &response) {
            call(elis_phone_page, {{"op", "answer"}, {"key", key}, {"response", response}});
        });
        return;
    }
    for (const WindowLibrary::Entry &e : s_library->entries()) {
        const Session *s = e.store ? e.store->session(id) : nullptr;
        if (!s)
            continue;
        if (kind == QLatin1String("status.seen"))
            e.store->setUnseen(id, 0);
        else if (kind == QLatin1String("status.clear")) {
            if (f.value("reason").toString() == QLatin1String("manual") || (s->autoReset && s->status == QLatin1String("completed")))
                e.store->setStatus(id, QStringLiteral("idle"));
        }
#ifdef ELIS_HAS_WEBENGINE
        else if (e.open && e.window)
            e.window->phonePageEvent(f);
#endif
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

bool serve(WindowLibrary &library, QLocalSocket *socket, const QJsonObject &request)
{
    const QString cmd = request.value("cmd").toString(), token = request.value("target").toString();
    QJsonObject response;
    if (cmd == QLatin1String("zmx.present"))
        response = library.dispatch(request);
#ifdef ELIS_HAS_WEBENGINE
    else if (cmd == QLatin1String("session.overlay.page.serve"))
        response = call(elis_phone_page, {{"op", "claim"}, {"token", token}});
#endif
    else
        return false;
    socket->write(QJsonDocument(response).toJson(QJsonDocument::Compact) + '\n');
    if (!response.value("ok").toBool()) {
        socket->disconnectFromServer();
        return true;
    }
    const QString id = response.value("result").toObject().value("id").toString();
    if (socket->bytesToWrite())
        socket->waitForBytesWritten(2000);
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
    if (cmd == QLatin1String("zmx.present"))
        running(call(elis_presentation_adopt, {{"fd", fd}, {"session", id}}).value("streams").toInt());
    else
        call(elis_phone_page, {{"op", "adopt"}, {"fd", fd}, {"id", id}, {"token", token}});
    return true;
}

} // namespace Presentation
