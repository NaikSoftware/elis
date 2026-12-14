#include "mainwindow.h"

#include "library.h"
#include "palette.h"
#include "paneleadcover.h"
#include "remotemirror.h"
#include "store.h"

#include <elis_bridge.h>
#include <KParts/ReadOnlyPart>
#include <QApplication>
#include <QDeadlineTimer>
#include <QFile>
#include <QFileSystemWatcher>
#include <QJsonArray>
#include <QMenu>
#include <QProcess>
#include <QStatusBar>
#include <QThreadPool>

namespace {
QJsonObject failure(const QString &message)
{
    return {{"ok", false}, {"error", message}};
}

QJsonObject discover(QJsonObject args)
{
    const auto command = Store::bridge(elis_remote_command, args);
    QStringList argv = command.value("argv").toVariant().toStringList();
    if (argv.isEmpty())
        return command;
    QProcess process;
    process.setStandardInputFile(QProcess::nullDevice());
    const QString program = argv.takeFirst();
    QDeadlineTimer deadline(10000);
    process.start(program, argv);
    if (!process.waitForStarted(deadline.remainingTime()))
        return failure(process.errorString());
    if (!process.waitForFinished(deadline.remainingTime())) {
        process.kill();
        process.waitForFinished(1000);
        return failure(QStringLiteral("remote command timed out"));
    }
    const int status = process.exitStatus() == QProcess::NormalExit ? process.exitCode() : -1;
    if (args.value("probe").toBool())
        return {{"ok", status == 0}};
    args.insert("status", status);
    args.insert("stdout", QString::fromUtf8(process.readAllStandardOutput()));
    args.insert("stderr", QString::fromUtf8(process.readAllStandardError()));
    return Store::bridge(elis_remote_decode, args);
}

QJsonArray hosts(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return Store::bridgeText(elis_remote_hosts, QString::fromUtf8(file.readAll())).value("hosts").toArray();
}
} // namespace

QJsonObject WindowLibrary::viewerZmx(const QString &cmd, const QString &target, const QJsonObject &args)
{
    QJsonObject query{{"host", args.value("host").toString().trimmed()}};
    if (cmd == QLatin1String("zmx.tree"))
        return deferJob([query] { return discover(query); });
    query.insert("target", target.trimmed());
    const QString window = args.value("window").toString().trimmed();
    return deferJob([query] { return discover(query); }, [self = QPointer<WindowLibrary>(this), window](const QJsonObject &reply) {
        if (!reply.value("ok").toBool())
            return reply;
        if (!self)
            return failure(QStringLiteral("no window to attach into"));
        QString error;
        Entry *e = self->entry(self->resolve(window, &error));
        if (!error.isEmpty())
            return failure(error);
        if (!e || !e->open || !e->window)
            return failure(QStringLiteral("window not open — window.select it first"));
        return e->window->attachRemote(reply.value("binding").toObject());
    });
}

QJsonObject MainWindow::attachRemote(const QJsonObject &binding)
{
    const QString id = m_store.addRemoteSession(currentWorkspace(), binding);
    const auto panes = m_panes.value(id);
    if (!panes.main || (m_store.session(id)->hasSplit && !panes.right)) {
        if (!id.isEmpty())
            m_store.removeSession(id);
        return failure(QStringLiteral("could not create the session"));
    }
    new RemoteMirror(m_store, id, this);
    m_store.select(id);
    return {{"ok", true}, {"result", QJsonObject{{"id", id}}}};
}

QString MainWindow::remoteCommand(const Session &s, const QString &pane, bool claim)
{
    const QJsonObject args{{"host", s.remoteHost}, {"endpoint", s.remoteEndpoint}, {"name", s.name},
                           {"pane", pane}, {"role", pane == s.remoteLeft ? "left" : "right"},
                           {"daemon", s.remoteDaemons.value(pane)}, {"claim", claim}};
    return Store::bridge(elis_remote_attach, args).value("command").toString();
}

void MainWindow::remoteLost(const QString &id, KParts::ReadOnlyPart *part, const QString &title)
{
    const auto panes = m_panes.value(id);
    if ((part != panes.main && part != panes.right) || !part->property("elisRemote").toBool())
        return;
    const QString pane = part->property("elisPaneId").toString();
    if (!Store::bridge(elis_remote_lost, {{"pane", pane}, {"title", title}}).value("lost").toBool())
        return;
    part->setProperty("remoteLost", true);
    auto *timer = new QTimer(part);
    timer->setSingleShot(true);
    auto *cover = part->widget()->findChild<PaneLeadCover *>();
    cover->lost([part, timer = QPointer<QTimer>(timer)] {
        if (!timer)
            return;
        part->setProperty("remoteFailures", 0);
        if (timer->isActive())
            timer->start(0);
    });
    connect(timer, &QTimer::timeout, this, [this, timer, id, part] {
        const auto *s = m_store.session(id);
        if (!m_panes.contains(id))
            return;
        if (!s) {
            timer->start(1000); // parked during undo grace
            return;
        }
        const QString host = s->remoteHost;
        QThreadPool::globalInstance()->start([host, id, part, self = QPointer<MainWindow>(this), guard = QPointer<QTimer>(timer)] {
            const bool ok = discover({{"host", host}, {"probe", true}}).value("ok").toBool();
            QMetaObject::invokeMethod(qApp, [self, guard, id, part, ok] {
                if (!self || !guard)
                    return;
                const auto panes = self->m_panes.value(id);
                if (part != panes.main && part != panes.right)
                    return;
                const int failures = qMin(32, part->property("remoteFailures").toInt() + 1);
                part->setProperty("remoteFailures", failures);
                if (ok && self->m_store.session(id))
                    self->takeOver(id, part, false);
                const auto current = self->m_panes.value(id);
                if (guard && (part == current.main || part == current.right))
                    guard->start(elis_remote_delay(failures) * 1000);
            });
        });
    });
    const int failures = part->property("remoteFailures").toInt();
    timer->start(failures ? elis_remote_delay(failures) * 1000 : 0);
}

void MainWindow::remoteMenu(QMenu *file)
{
    auto *attach = action(QStringLiteral("attach_remote"), tr("Attach Remote…"), QStringLiteral("network-server"),
                          QKeySequence(QStringLiteral("Ctrl+Shift+R")), [this] {
        const auto entries = hosts(configDir() + QStringLiteral("/remotes.conf"));
        if (entries.size() == 1)
            return pickRemote(entries.first().toObject().value("host").toString());
        QList<Palette::Item> rows;
        for (const auto &entry : entries) {
            const auto obj = entry.toObject();
            const QString host = obj.value("host").toString(), label = obj.value("label").toString();
            rows.append({label, label == host ? QString() : host, [this, host] { pickRemote(host); }});
        }
        if (!rows.isEmpty())
            m_palette->open(tr("Choose a remote host"), rows);
    });
    file->addAction(attach);
    connect(file, &QMenu::aboutToShow, this, &MainWindow::refreshRemotes);
    refreshRemotes();
}

void MainWindow::refreshRemotes()
{
    const QString dir = configDir(), path = dir + QStringLiteral("/remotes.conf");
    if (!m_remoteWatch || !m_remoteWatch->directories().contains(dir)) {
        if (m_remoteWatch)
            m_remoteWatch->deleteLater();
        m_remoteWatch = new QFileSystemWatcher(this);
        if (QFile::exists(dir))
            m_remoteWatch->addPath(dir);
        connect(m_remoteWatch, &QFileSystemWatcher::directoryChanged, this, &MainWindow::refreshRemotes);
        connect(m_remoteWatch, &QFileSystemWatcher::fileChanged, this, &MainWindow::refreshRemotes);
    }
    if (QFile::exists(path) && !m_remoteWatch->files().contains(path))
        m_remoteWatch->addPath(path);
    namedAction(QStringLiteral("attach_remote"))->setEnabled(!hosts(path).isEmpty());
}

void MainWindow::pickRemote(const QString &host, const QString &target)
{
    if (!library)
        return;
    statusBar()->showMessage(tr("Connecting to %1…").arg(host));
    const QJsonObject request{{"cmd", target.isEmpty() ? "zmx.tree" : "zmx.attach"}, {"target", target},
                              {"args", QJsonObject{{"host", host}, {"window", windowId}}}};
    answer(this, library->dispatch(request), [this, host, target](const QJsonObject &reply) {
        statusBar()->clearMessage();
        if (!reply.value("ok").toBool())
            return notifyFailure(tr("Attach Remote"), reply.value("error").toString());
        if (!target.isEmpty())
            return;
        const auto tree = reply.value("result").toObject().value("remote").toObject();
        QList<Palette::Item> rows;
        for (const auto &value : tree.value("sessions").toArray()) {
            const auto row = value.toObject();
            if (row.value("content").toString() == QLatin1String("page"))
                continue;
            const QString id = row.value("id").toString();
            if (id.trimmed().isEmpty())
                continue;
            const QString status = row.value("status").toString(QStringLiteral("idle"));
            const auto subtitle = QStringLiteral("%1 / %2 · %3 · %4").arg(row.value("windowName").toString(),
                row.value("workspaceName").toString(), row.value("cwd").toString(), status);
            rows.append({row.value("name").toString(), subtitle, [this, host, id] { pickRemote(host, id); }});
            rows.last().status = status;
        }
        if (rows.isEmpty())
            return notifyFailure(tr("Attach Remote"), tr("No attachable sessions on %1").arg(host));
        m_palette->open(tr("Attach a session on %1").arg(host), rows);
    });
}
