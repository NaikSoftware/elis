#include "library.h"

#include "control.h"
#include "mainwindow.h"
#include "paths.h"
#include "store.h"
#include "zmx.h"

#include <elis_bridge.h>

#include <QFile>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>

// Remote sessions, the origin's half: zmx.list and the bare zmx.tree over every window, which ElisCore joins as the Mac
// does (Sources/ElisBridge/Remote.swift), so a viewer on another machine attaches this app's Live panes over ssh.

namespace {
QJsonObject bridged(char *(*call)(const char *), const QJsonObject &args)
{
    char *raw = call(QJsonDocument(args).toJson(QJsonDocument::Compact).constData());
    const QJsonObject out = QJsonDocument::fromJson(raw ? QByteArray(raw) : QByteArray()).object();
    elis_free(raw);
    return out;
}

// every main and split pane of a saved window's sessions, a close inside its grace too
void addClaims(QJsonArray &out, const QJsonObject &window, const QString &id, const QString &name, const QString &state,
               bool pendingClose = false)
{
    for (const auto &wv : window.value("workspaces").toArray()) {
        const QJsonObject w = wv.toObject();
        for (const auto &sv : w.value("sessions").toArray()) {
            const QJsonObject s = sv.toObject();
            const QJsonObject claim{{"sessionID", s.value("id")}, {"sessionName", s.value("name")}, {"workspaceID", w.value("id")},
                                    {"workspaceName", w.value("name")}, {"windowID", id}, {"windowName", name},
                                    {"windowState", state}, {"pendingClose", pendingClose}};
            for (const auto &[key, role] : {std::pair{"paneId", "left"}, std::pair{"splitPaneId", "right"}}) {
                const QString pane = s.value(QLatin1String(key)).toString();
                if (pane.isEmpty() || (QLatin1String(role) == QLatin1String("right") && !s.value("hasSplit").toBool()))
                    continue;
                QJsonObject c = claim;
                c.insert("pane", pane);
                c.insert("role", QLatin1String(role));
                out << c;
            }
        }
    }
}
} // namespace

QJsonObject WindowLibrary::originZmx(const QString &cmd)
{
    QJsonArray claims, windows;
    bool complete = true;
    const Store *first = nullptr;
    for (const Entry &e : std::as_const(m_entries)) {
        if (e.store) {
            first = first ? first : e.store;
            addClaims(claims, e.store->toJson(), e.id, e.name, e.open ? QStringLiteral("open") : QStringLiteral("closed"));
            for (const Store::PendingClose &close : e.store->pending) {
                auto row = [](const Session &s) {
                    return QJsonObject{{"id", s.id}, {"name", s.name}, {"paneId", s.paneId}, {"splitPaneId", s.splitPaneId}, {"hasSplit", s.hasSplit}};
                };
                QHash<QString, QJsonArray> byWorkspace; // a parked row keeps the workspace it left
                for (const Store::Parked &parked : close.sessions)
                    byWorkspace[parked.workspaceId] << row(parked.session);
                for (const Session &s : close.workspace.sessions)
                    byWorkspace[close.workspace.id] << row(s);
                QJsonArray workspaces;
                for (auto it = byWorkspace.cbegin(); it != byWorkspace.cend(); ++it) {
                    const Workspace *w = e.store->workspace(it.key());
                    const QString name = it.key() == close.workspace.id ? close.workspace.name : (w ? w->name : QString());
                    workspaces << QJsonObject{{"id", it.key()}, {"name", name}, {"sessions", it.value()}};
                }
                addClaims(claims, QJsonObject{{"workspaces", workspaces}}, e.id, e.name, QStringLiteral("open"), true);
            }
            if (e.open && e.window) {
                const QJsonObject reply = ::dispatch(*e.store, *e.window, QJsonObject{{"cmd", "tree"}});
                windows << QJsonObject{{"id", e.id}, {"name", e.name}, {"tree", reply.value("result").toObject().value("tree")}};
            }
            continue;
        }
        QFile f(path(e.id));
        if (!f.exists())
            continue;
        const QJsonDocument doc = f.open(QIODevice::ReadOnly) ? QJsonDocument::fromJson(f.readAll()) : QJsonDocument();
        if (!doc.isObject()) {
            complete = false; // a pane it names would read as unclaimed
            continue;
        }
        addClaims(claims, doc.object(), e.id, e.name, QStringLiteral("closed"));
    }
    const std::optional<QByteArray> list = Zmx::listOutput(m_dir);
    QJsonObject restore;
    if (first)
        restore = {{"configured", first->settings.restoreMode},
                   {"requestedAtLaunch", first->restoreModeAtLaunch},
                   {"active", first->restoreModeAtLaunch}};
    QJsonObject args{{"list", list ? QJsonValue(QString::fromUtf8(*list)) : QJsonValue()},
                     {"zmx", Zmx::executable()},
                     {"stateDir", m_dir},
                     {"runtimeDir", qEnvironmentVariable("XDG_RUNTIME_DIR")},
                     {"restore", restore},
                     {"complete", complete},
                     {"claims", claims}};
    if (cmd == QLatin1String("zmx.list"))
        return bridged(elis_zmx_inventory, args);
    args.insert("windows", windows);
    args.insert("presentation", true);
    return bridged(elis_zmx_tree, args);
}

// zmx.present's check before the stream: the session is open here and every pane of it runs on zmx
QJsonObject WindowLibrary::originPresent(const QString &target)
{
    for (const Entry &e : std::as_const(m_entries)) {
        if (!e.open || !e.window)
            continue;
        QString ignored;
        const QString id = e.store->resolveSession(target, &ignored);
        if (id.isEmpty() || id != target)
            continue;
        const QJsonObject tree = ::dispatch(*e.store, *e.window, QJsonObject{{"cmd", "tree"}}).value("result").toObject().value("tree").toObject();
        for (const auto &w : tree.value("workspaces").toArray())
            for (const auto &s : w.toObject().value("sessions").toArray())
                if (s.toObject().value("id").toString() == id) {
                    if (!s.toObject().value("backedByZmx").toBool())
                        return {{"ok", false}, {"error", QStringLiteral("session is not live-backed, so nothing can be attached to it")}};
                    return {{"ok", true}, {"result", QJsonObject{{"id", id}}}};
                }
    }
    return {{"ok", false}, {"error", QStringLiteral("session not found: %1").arg(target)}};
}
