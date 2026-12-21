#pragma once

#include <QJsonObject>
#include <QList>
#include <QMap>
#include <QString>
#include <QStringList>

#include <optional>

// Live restore mode: each main/right pane runs under a zmx daemon (the Mac's patched zmx, staged beside elis) that
// keeps its shell across app restarts. Naming, the attach line, listing, the launch reap and the lead roles are
// ElisCore's, through the bridge; this runs the processes.
namespace Zmx {
QString executable(); // zmx beside the running binary
struct Attach {
    QString daemon, error;
    QStringList argv, unset;     // zmx attach <daemon> [create-only payload]; the variables to drop first
    QMap<QString, QString> set;  // the namespace, the lead nonce and claim, SHELL
};
// `line` runs and returns to the shell, `command` ends the pane; both only when the attach creates the daemon
Attach attach(const QString &stateDir, const QString &paneId, const QString &shell, const QString &line, const QString &command,
              bool claim, bool reattaching = false);
struct Record {
    QString name;
    int clients = -1, pid = -1; // -1: zmx reported none
};
std::optional<QList<Record>> list(const QString &stateDir); // nullopt when the listing cannot be trusted
std::optional<QByteArray> listOutput(const QString &stateDir); // zmx list's stdout, as a remote viewer's listing reads it
QString daemonName(const QString &stateDir, const QString &paneId);
int shellPid(const QString &stateDir, const QString &paneId); // the daemon's shell; -1 until zmx lists it
int foregroundPid(int shellPid); // the shell's terminal foreground group (tpgid), the shell itself when idle
// ends each pane's daemon, then hangs up its foreground job; the launch reap ends its daemons the same way
void kill(const QString &stateDir, const QStringList &paneIds);
// the launch reap: zero-client daemons not in `known` (every pane id of every window), or all of them off live;
// `known` nullopt (an unreadable window file) skips a live reap
void reap(const QString &stateDir, const QString &requestedMode, const std::optional<QStringList> &known);

struct Lead {
    bool report = false, changed = false, covered = false, reattaching = false;
    QString role; // leader | follower | unowned; "" before the first report
};
// a pane whose zmx reported a role types and reads through its daemon (the Mac's coveredType and coveredText)
bool type(const QString &stateDir, const QString &paneId, const QString &text, QString *error);
// a pane without zmx under the same rule: *head goes now, then the ms to wait before a lone "\r" (0: none follows)
int pacedReturn(const QString &text, QString *head);
std::optional<QString> screen(const QString &stateDir, const QString &paneId, bool all, int lines); // nullopt: unread
Lead report(const QString &paneId, const QString &title); // report false: an ordinary title
// the role report titles in a pane's raw output; *carry holds a report split across reads until the next call
QStringList roleReports(QByteArray *carry, const QByteArray &output);
Lead lead(const QString &paneId);
void forget(const QString &paneId);
QJsonObject surface(const QJsonObject &fields); // a tree surfaces[] entry, encoded as the Mac's

// at launch: when this state dir first ran the zmx build beside elis (its zmx.BUILD stamp); an older daemon is outdated
void recordBuild(const QString &stateDir);
// a Live pane's phone attach: {"attach": ControlAttach} | {"outdated": true} | {"invalid": true}
QJsonObject phoneAttach(const QString &stateDir, const QString &session, const QString &paneId, bool claim);
}

