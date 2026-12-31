#include "launcher.h"
#include "restore.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>
#include <QSqlDatabase>
#include <QSqlQuery>

#include <cmath>
#include <unistd.h>

const QList<Launcher> &launchers()
{
    static const QList<Launcher> all{{"terminal", "Terminal", {}},
                                     {"claude", "Claude Code", "claude"},
                                     {"codex", "Codex", "codex"},
                                     {"opencode", "OpenCode", "opencode"},
                                     {"antigravity", "Antigravity", "agy"}};
    return all;
}

const Launcher *launcher(const QString &id)
{
    for (const auto &l : launchers())
        if (l.id == id)
            return &l;
    return nullptr;
}

static QString named(const QString &arg)
{
    const QString base = arg.section(QLatin1Char('/'), -1);
    for (const auto &l : launchers())
        if (!l.command.isEmpty() && l.command == base)
            return l.id;
    return {};
}

QString agentForArgv(QStringList argv)
{
    if (argv.isEmpty())
        return {};
    if (argv[0].startsWith(QLatin1Char('-')))
        argv[0] = argv[0].mid(1); // login shells report -zsh
    if (const QString a = named(argv[0]); !a.isEmpty())
        return a;
    static const QStringList interpreters{"node", "bun", "deno"};
    if (!interpreters.contains(argv[0].section(QLatin1Char('/'), -1)))
        return {};
    for (int i = 1; i < argv.size(); ++i)
        if (!argv[i].startsWith(QLatin1Char('-')))
            return named(argv[i]);
    return {};
}

QString agentForGroup(const QList<QStringList> &group)
{
    for (const auto &argv : group)
        if (const QString a = agentForArgv(argv); !a.isEmpty())
            return a;
    return {};
}

QString commandTitle(QStringList argv)
{
    if (argv.isEmpty())
        return {};
    if (argv[0].startsWith(QLatin1Char('-')))
        argv[0] = argv[0].mid(1);
    const QString program = argv[0].section(QLatin1Char('/'), -1);
    static const QStringList interpreters{"python", "python3", "node", "bun", "deno", "ruby", "perl", "php", "bash", "sh", "zsh", "fish"};
    if (!interpreters.contains(program))
        return program;
    for (int i = 1; i < argv.size(); ++i) {
        if (argv[i] == QLatin1String("-c") || argv[i] == QLatin1String("-e"))
            break;
        if (!argv[i].startsWith(QLatin1Char('-')))
            return argv[i].section(QLatin1Char('/'), -1);
    }
    return program;
}

bool isInteractiveShell(QStringList argv)
{
    if (argv.isEmpty())
        return false;
    if (argv[0].startsWith(QLatin1Char('-')))
        argv[0] = argv[0].mid(1);
    const QString program = argv[0].section(QLatin1Char('/'), -1);
    static const QStringList shells{"sh", "bash", "zsh", "fish", "dash", "ash", "ksh", "mksh", "csh", "tcsh", "nu", "elvish", "xonsh"};
    const QString userShell = qEnvironmentVariable("SHELL").section(QLatin1Char('/'), -1);
    if (!shells.contains(program) && (userShell.isEmpty() || program != userShell))
        return false;
    for (int i = 1; i < argv.size(); ++i) {
        const QString &a = argv[i];
        if (a == QLatin1String("--"))
            break;
        if (a == QLatin1String("--command") || (a.startsWith(QLatin1Char('-')) && !a.startsWith(QLatin1String("--")) && a.contains(QLatin1Char('c'))))
            return false;
    }
    return true;
}

QString antigravityConversation(const QString &fdDir, const QString &dataDir)
{
    const QString presence = QDir(dataDir).absoluteFilePath(QStringLiteral("presence")) + QLatin1Char('/');
    for (const QString &fd : QDir(fdDir).entryList(QDir::AllEntries | QDir::System | QDir::NoDotAndDotDot)) {
        const QString target = QFile::symLinkTarget(fdDir + QLatin1Char('/') + fd);
        if (target.startsWith(presence) && target.endsWith(QLatin1String(".lock")))
            return QFileInfo(target).completeBaseName();
    }
    return {};
}

static bool isPlainSessionId(const QString &id)
{
    static const QRegularExpression token(QStringLiteral("^[A-Za-z0-9_-]+$"));
    return token.match(id).hasMatch();
}

static QString codexIdFromRolloutPath(const QString &path)
{
    const QString name = QFileInfo(path).fileName();
    if (!name.endsWith(QLatin1String(".jsonl")))
        return {};
    const QString stem = name.left(name.size() - 6);
    static const QRegularExpression trailingUuid(
        QStringLiteral("(?:^|-)([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})$"));
    if (const auto m = trailingUuid.match(stem); m.hasMatch())
        return m.captured(1);
    return isPlainSessionId(stem) ? stem : QString();
}

static QString codexIdFromFdDir(const QString &fdDir, const QString &dataDir)
{
    const QString sessions = QDir(dataDir).absoluteFilePath(QStringLiteral("sessions")) + QLatin1Char('/');
    const QString locks = QDir(dataDir).absoluteFilePath(QStringLiteral("thread-writer-locks")) + QLatin1Char('/');
    QString lockId;
    for (const QString &fd : QDir(fdDir).entryList(QDir::AllEntries | QDir::System | QDir::NoDotAndDotDot)) {
        const QString target = QFile::symLinkTarget(fdDir + QLatin1Char('/') + fd);
        if (target.startsWith(sessions) && target.endsWith(QLatin1String(".jsonl")))
            if (const QString id = codexIdFromRolloutPath(target); !id.isEmpty())
                return id;
        if (lockId.isEmpty() && target.startsWith(locks) && target.endsWith(QLatin1String(".lock"))) {
            const QString id = QFileInfo(target).completeBaseName();
            if (isPlainSessionId(id))
                lockId = id;
        }
    }
    return lockId;
}

static const QStringList &codexValueFlags()
{
    static const QStringList flags{
        QStringLiteral("-m"),          QStringLiteral("--model"),
        QStringLiteral("-c"),          QStringLiteral("--config"),
        QStringLiteral("-C"),          QStringLiteral("--cd"),
        QStringLiteral("-p"),          QStringLiteral("--profile"),
        QStringLiteral("-s"),          QStringLiteral("--sandbox"),
        QStringLiteral("-a"),          QStringLiteral("--ask-for-approval"),
        QStringLiteral("--enable"),    QStringLiteral("--disable"),
        QStringLiteral("--remote"),    QStringLiteral("--remote-auth-token-env"),
        QStringLiteral("--env"),       QStringLiteral("-i"),
        QStringLiteral("--image"),     QStringLiteral("--local-provider"),
        QStringLiteral("--add-dir"),
    };
    return flags;
}

static qsizetype codexResumeIndex(const QStringList &argv)
{
    const auto &valueFlags = codexValueFlags();
    for (qsizetype i = 1; i < argv.size(); ++i) {
        const QString &arg = argv[i];
        if (arg == QLatin1String("--"))
            return -1;
        if (valueFlags.contains(arg)) {
            ++i;
            continue;
        }
        if (arg.startsWith(QLatin1Char('-')))
            continue;
        return arg == QLatin1String("resume") ? i : -1;
    }
    return -1;
}

static bool isCodexResumeArgv(const QStringList &argv)
{
    return codexResumeIndex(argv) >= 0;
}

static QString codexIdFromArgv(const QStringList &argv)
{
    const qsizetype resumeAt = codexResumeIndex(argv);
    if (resumeAt < 0)
        return {};
    const auto &valueFlags = codexValueFlags();
    for (qsizetype i = resumeAt + 1; i < argv.size(); ++i) {
        const QString &arg = argv[i];
        if (arg == QLatin1String("--"))
            return i + 1 < argv.size() && isPlainSessionId(argv[i + 1]) ? argv[i + 1] : QString();
        if (valueFlags.contains(arg)) {
            ++i;
            continue;
        }
        if (arg.startsWith(QLatin1Char('-')))
            continue;
        return isPlainSessionId(arg) ? arg : QString();
    }
    return {};
}

static QString codexCwdFromArgv(const QStringList &argv)
{
    for (qsizetype i = 1; i < argv.size(); ++i) {
        const QString &arg = argv[i];
        if ((arg == QLatin1String("-C") || arg == QLatin1String("--cd")) && i + 1 < argv.size() && !argv[i + 1].isEmpty())
            return argv[i + 1];
        if (arg.startsWith(QLatin1String("--cd=")) && arg.size() > 5)
            return arg.mid(5);
    }
    return {};
}

static int codexDaemonPid(const QString &dataDir)
{
    QFile f(QDir(dataDir).absoluteFilePath(QStringLiteral("app-server-daemon/daemon.pid")));
    if (!f.open(QIODevice::ReadOnly))
        return 0;
    const QByteArray raw = f.readAll();
    const QJsonObject o = QJsonDocument::fromJson(raw).object();
    if (const int pid = o.value(QStringLiteral("pid")).toInt(); pid > 0)
        return pid;
    bool ok = false;
    const int pid = QString::fromUtf8(raw).trimmed().toInt(&ok);
    return ok && pid > 0 ? pid : 0;
}

static QString normalizedPath(QString p)
{
    while (p.size() > 1 && p.endsWith(QLatin1Char('/')))
        p.chop(1);
    return p;
}

static qint64 parseIsoTimestampMs(const QString &value)
{
    if (value.isEmpty())
        return -1;
    const QDateTime dt = QDateTime::fromString(value, Qt::ISODateWithMs);
    return dt.isValid() ? dt.toMSecsSinceEpoch() : -1;
}

static qint64 leadingIsoTimestampMs(const QByteArray &line)
{
    const qsizetype sp = line.indexOf(' ');
    if (sp <= 0)
        return -1;
    return parseIsoTimestampMs(QString::fromLatin1(line.left(sp)));
}

static qint64 uuidV7Ms(const QString &id)
{
    if (id.size() != 36)
        return -1;
    QString hex = id;
    hex.remove(QLatin1Char('-'));
    if (hex.size() != 32 || hex[12] != QLatin1Char('7'))
        return -1;
    bool ok = false;
    const qulonglong ms = hex.left(12).toULongLong(&ok, 16);
    if (!ok || ms < 1577836800000ULL || ms >= 4102444800000ULL)
        return -1;
    return static_cast<qint64>(ms);
}

static qint64 linuxBootTimeMs()
{
    static const qint64 cached = []() -> qint64 {
        QFile f(QStringLiteral("/proc/stat"));
        if (!f.open(QIODevice::ReadOnly))
            return -1;
        while (!f.atEnd()) {
            const QByteArray line = f.readLine();
            if (line.startsWith("btime ")) {
                bool ok = false;
                const qint64 secs = QByteArray(line.mid(6)).trimmed().toLongLong(&ok);
                if (ok && secs > 0)
                    return secs * 1000;
            }
        }
        return -1;
    }();
    return cached;
}

static qint64 processStartTimeMs(int pid)
{
    if (pid <= 0)
        return -1;
    const qint64 bootMs = linuxBootTimeMs();
    if (bootMs < 0)
        return -1;
    QFile f(QStringLiteral("/proc/%1/stat").arg(pid));
    if (!f.open(QIODevice::ReadOnly))
        return -1;
    const QByteArray stat = f.readAll();
    const qsizetype close = stat.lastIndexOf(')');
    if (close < 0)
        return -1;
    const QList<QByteArray> fields = stat.mid(close + 1).split(' ');
    // split keeps an empty element before the first space only if leading space exists
    int idx = 0;
    qint64 startTicks = -1;
    for (const QByteArray &part : fields) {
        if (part.isEmpty())
            continue;
        if (idx == 19) {
            bool ok = false;
            startTicks = part.toLongLong(&ok);
            if (!ok || startTicks < 0)
                return -1;
            break;
        }
        ++idx;
    }
    if (startTicks < 0)
        return -1;
    const long ticksPerSec = sysconf(_SC_CLK_TCK);
    if (ticksPerSec <= 0)
        return -1;
    return bootMs + (startTicks * 1000) / ticksPerSec;
}

static int pidFromFdDir(const QString &fdDir)
{
    static const QRegularExpression re(QStringLiteral("^/proc/([0-9]+)/fd/?$"));
    const auto m = re.match(fdDir);
    if (!m.hasMatch())
        return 0;
    bool ok = false;
    const int pid = m.captured(1).toInt(&ok);
    return ok && pid > 0 ? pid : 0;
}

struct CodexTuiLogInfo {
    qint64 startedAtMs = -1;
    qint64 lastOutputAtMs = -1;
};

static CodexTuiLogInfo codexTuiLogInfo(const QString &fdDir, const QString &dataDir)
{
    CodexTuiLogInfo info;
    const QString tuiDir = QDir(dataDir).absoluteFilePath(QStringLiteral("log/tui")) + QLatin1Char('/');
    QString logPath;
    for (const QString &fd : QDir(fdDir).entryList(QDir::AllEntries | QDir::System | QDir::NoDotAndDotDot)) {
        const QString target = QFile::symLinkTarget(fdDir + QLatin1Char('/') + fd);
        if (target.startsWith(tuiDir) && target.endsWith(QLatin1String(".log"))) {
            logPath = target;
            break;
        }
    }
    if (logPath.isEmpty())
        return info;
    QFile f(logPath);
    if (!f.open(QIODevice::ReadOnly))
        return info;
    const QByteArray head = f.read(128);
    if (!head.isEmpty()) {
        const qsizetype nl = head.indexOf('\n');
        info.startedAtMs = leadingIsoTimestampMs(nl >= 0 ? head.left(nl) : head);
    }
    const qint64 size = f.size();
    if (size > 0) {
        const qint64 tailLen = qMin<qint64>(size, 16384);
        f.seek(size - tailLen);
        const QByteArray tail = f.read(tailLen);
        const QList<QByteArray> lines = tail.split('\n');
        for (qsizetype i = lines.size() - 1; i >= 0; --i) {
            const QByteArray &line = lines[i];
            if (line.contains(" DEBUG ConsolidateAgentMessage:") || line.contains(" TRACE push_delta:")) {
                const qint64 ts = leadingIsoTimestampMs(line);
                if (ts >= 0) {
                    info.lastOutputAtMs = ts;
                    break;
                }
            }
        }
    }
    return info;
}

struct CodexDaemonRollout {
    QString id;
    QString path;
    QString cwd;
    qint64 createdAtMs = -1;
    qint64 modifiedAtMs = 0;
};

struct CodexProcessAnchor {
    qint64 startedAtMs = -1;
    bool fromTuiLog = false;
    qint64 lastOutputAtMs = -1;
    bool isResume = false;
};

static QList<CodexDaemonRollout> codexDaemonRollouts(const QString &dFdDir, const QString &dataDir)
{
    const QString sessions = QDir(dataDir).absoluteFilePath(QStringLiteral("sessions")) + QLatin1Char('/');
    QStringList paths;
    for (const QString &fd : QDir(dFdDir).entryList(QDir::AllEntries | QDir::System | QDir::NoDotAndDotDot)) {
        const QString target = QFile::symLinkTarget(dFdDir + QLatin1Char('/') + fd);
        if (target.startsWith(sessions) && target.endsWith(QLatin1String(".jsonl")) && !paths.contains(target))
            paths << target;
    }
    paths.sort();
    QList<CodexDaemonRollout> out;
    for (const QString &path : paths) {
        QFile f(path);
        if (!f.open(QIODevice::ReadOnly))
            continue;
        const QByteArray chunk = f.read(65536);
        const qsizetype nl = chunk.indexOf('\n');
        const QJsonObject obj = QJsonDocument::fromJson(nl >= 0 ? chunk.left(nl) : chunk).object();
        if (obj.value(QStringLiteral("type")).toString() != QLatin1String("session_meta"))
            continue;
        const QJsonObject payload = obj.value(QStringLiteral("payload")).toObject();
        if (!payload.value(QStringLiteral("parent_thread_id")).toString().isEmpty())
            continue;
        const QJsonValue src = payload.value(QStringLiteral("source"));
        if (src.isObject() || src.toString() == QLatin1String("exec"))
            continue;
        const QString cwd = normalizedPath(payload.value(QStringLiteral("cwd")).toString());
        if (cwd.isEmpty())
            continue;
        QString id = payload.value(QStringLiteral("id")).toString();
        if (!isPlainSessionId(id))
            id = codexIdFromRolloutPath(path);
        if (id.isEmpty())
            continue;
        qint64 created = parseIsoTimestampMs(payload.value(QStringLiteral("timestamp")).toString());
        if (created < 0)
            created = parseIsoTimestampMs(obj.value(QStringLiteral("timestamp")).toString());
        if (created < 0)
            created = uuidV7Ms(id);
        const qint64 mtime = QFileInfo(path).lastModified().toMSecsSinceEpoch();
        out.append(CodexDaemonRollout{id, path, cwd, created, mtime});
    }
    return out;
}

static const CodexDaemonRollout *mostRecentRollout(const QList<const CodexDaemonRollout *> &candidates)
{
    const CodexDaemonRollout *best = nullptr;
    for (const auto *c : candidates) {
        if (!best || c->modifiedAtMs > best->modifiedAtMs || (c->modifiedAtMs == best->modifiedAtMs && c->path > best->path))
            best = c;
    }
    return best;
}

static const CodexDaemonRollout *startupMatchRollout(const QList<const CodexDaemonRollout *> &candidates, qint64 startedAtMs, qint64 windowMs)
{
    const CodexDaemonRollout *best = nullptr;
    qint64 bestDelta = 0;
    for (const auto *c : candidates) {
        if (c->createdAtMs < 0)
            continue;
        const qint64 delta = c->createdAtMs - startedAtMs;
        if (delta < -2000 || delta > windowMs)
            continue;
        if (!best) {
            best = c;
            bestDelta = delta;
            continue;
        }
        const qint64 diff = qAbs(delta);
        const qint64 bestDiff = qAbs(bestDelta);
        if (diff < bestDiff
            || (diff == bestDiff && delta >= 0 && bestDelta < 0)
            || (diff == bestDiff && (delta >= 0) == (bestDelta >= 0) && c->modifiedAtMs > best->modifiedAtMs)
            || (diff == bestDiff && (delta >= 0) == (bestDelta >= 0) && c->modifiedAtMs == best->modifiedAtMs && c->path > best->path)) {
            best = c;
            bestDelta = delta;
        }
    }
    return best;
}

static const CodexDaemonRollout *activityMatchRollout(const QList<const CodexDaemonRollout *> &candidates, qint64 outputAtMs, qint64 startedAtMs)
{
    const CodexDaemonRollout *best = nullptr;
    qint64 bestDiff = 0;
    for (const auto *c : candidates) {
        if (startedAtMs >= 0 && c->modifiedAtMs - startedAtMs < -2000)
            continue;
        const qint64 diff = qAbs(c->modifiedAtMs - outputAtMs);
        if (diff > 5000)
            continue;
        if (!best || diff < bestDiff
            || (diff == bestDiff && c->modifiedAtMs > best->modifiedAtMs)
            || (diff == bestDiff && c->modifiedAtMs == best->modifiedAtMs && c->path > best->path)) {
            best = c;
            bestDiff = diff;
        }
    }
    return best;
}

static QString matchCodexDaemonRollout(const QList<CodexDaemonRollout> &rollouts, const QString &cwd,
                                       const CodexProcessAnchor &anchor, const QSet<QString> &claimed, bool allowFallback)
{
    const QString wantedCwd = normalizedPath(cwd);
    if (wantedCwd.isEmpty())
        return {};
    QList<const CodexDaemonRollout *> candidates;
    for (const auto &r : rollouts) {
        if (r.cwd == wantedCwd && !claimed.contains(r.id))
            candidates.append(&r);
    }
    if (candidates.isEmpty())
        return {};

    if (!anchor.isResume) {
        if (anchor.startedAtMs >= 0) {
            const qint64 windowMs = anchor.fromTuiLog ? 15000 : 30000;
            if (const auto *start = startupMatchRollout(candidates, anchor.startedAtMs, windowMs)) {
                if (anchor.lastOutputAtMs >= 0 && anchor.lastOutputAtMs - start->modifiedAtMs > 5000) {
                    if (const auto *active = activityMatchRollout(candidates, anchor.lastOutputAtMs, anchor.startedAtMs))
                        return active->id;
                }
                return start->id;
            }
        }
        if (anchor.lastOutputAtMs >= 0) {
            if (const auto *active = activityMatchRollout(candidates, anchor.lastOutputAtMs, anchor.startedAtMs))
                return active->id;
        }
        if (allowFallback && anchor.startedAtMs < 0)
            return mostRecentRollout(candidates)->id;
        return {};
    }

    if (anchor.lastOutputAtMs >= 0) {
        if (const auto *active = activityMatchRollout(candidates, anchor.lastOutputAtMs, anchor.startedAtMs))
            return active->id;
    }
    return allowFallback ? mostRecentRollout(candidates)->id : QString();
}

QHash<int, QString> codexConversations(const QList<CodexProcess> &processes, const QString &dataDir,
                                       const QString &daemonFdDir)
{
    QHash<int, QString> resolved;
    QSet<QString> claimed;
    QList<CodexProcess> pending;

    for (const auto &proc : processes) {
        if (const QString direct = codexIdFromFdDir(proc.fdDir, dataDir); !direct.isEmpty()) {
            resolved.insert(proc.pid, direct);
            claimed.insert(direct);
            continue;
        }
        if (const QString resumed = codexIdFromArgv(proc.argv); !resumed.isEmpty()) {
            resolved.insert(proc.pid, resumed);
            claimed.insert(resumed);
            continue;
        }
        pending.append(proc);
    }

    if (pending.isEmpty())
        return resolved;

    QString dFdDir = daemonFdDir;
    if (dFdDir.isEmpty()) {
        const int daemon = codexDaemonPid(dataDir);
        if (daemon <= 0)
            return resolved;
        dFdDir = QStringLiteral("/proc/%1/fd").arg(daemon);
    }

    const QList<CodexDaemonRollout> rollouts = codexDaemonRollouts(dFdDir, dataDir);
    if (rollouts.isEmpty())
        return resolved;

    struct Unresolved {
        int pid = 0;
        QString cwd;
        CodexProcessAnchor anchor;
    };
    QList<Unresolved> unresolved;
    for (const auto &proc : pending) {
        if (proc.fdDir == dFdDir)
            continue;
        QString targetCwd = codexCwdFromArgv(proc.argv);
        if (targetCwd.isEmpty())
            targetCwd = proc.cwd;
        targetCwd = normalizedPath(targetCwd);
        if (targetCwd.isEmpty())
            continue;
        const CodexTuiLogInfo tui = codexTuiLogInfo(proc.fdDir, dataDir);
        qint64 startedAtMs = tui.startedAtMs;
        if (startedAtMs < 0)
            startedAtMs = proc.startedAtMs >= 0 ? proc.startedAtMs : processStartTimeMs(proc.pid);
        const CodexProcessAnchor anchor{startedAtMs, tui.startedAtMs >= 0, tui.lastOutputAtMs, isCodexResumeArgv(proc.argv)};
        unresolved.append(Unresolved{proc.pid, targetCwd, anchor});
    }

    QList<Unresolved> stillUnmatched;
    for (const auto &item : unresolved) {
        if (const QString id = matchCodexDaemonRollout(rollouts, item.cwd, item.anchor, claimed, false); !id.isEmpty()) {
            resolved.insert(item.pid, id);
            claimed.insert(id);
        } else {
            stillUnmatched.append(item);
        }
    }
    for (const auto &item : stillUnmatched) {
        if (const QString id = matchCodexDaemonRollout(rollouts, item.cwd, item.anchor, claimed, true); !id.isEmpty()) {
            resolved.insert(item.pid, id);
            claimed.insert(id);
        }
    }
    return resolved;
}

QString codexConversation(const QString &fdDir, const QStringList &argv, const QString &cwd, const QString &dataDir,
                          const QString &daemonFdDir, qint64 startedAtMs)
{
    const int pid = pidFromFdDir(fdDir);
    const qint64 start = startedAtMs >= 0 ? startedAtMs : (pid > 0 ? processStartTimeMs(pid) : -1);
    const int key = pid > 0 ? pid : 1;
    return codexConversations({CodexProcess{key, fdDir, argv, cwd, start}}, dataDir, daemonFdDir).value(key);
}

QString antigravityTitle(const QString &fdDir, const QString &dataDir)
{
    const QString id = antigravityConversation(fdDir, dataDir);
    if (id.isEmpty())
        return {};
    const QString connection = QStringLiteral("elis-antigravity");
    QString title;
    {
        QSqlDatabase db = QSqlDatabase::addDatabase(QStringLiteral("QSQLITE"), connection);
        db.setConnectOptions(QStringLiteral("QSQLITE_OPEN_READONLY;QSQLITE_BUSY_TIMEOUT=100")); // never block agy's writes
        db.setDatabaseName(QDir(dataDir).absoluteFilePath(QStringLiteral("conversation_summaries.db")));
        if (db.open()) {
            QSqlQuery q(db);
            q.prepare(QStringLiteral("SELECT title FROM conversation_summaries WHERE conversation_id = ?"));
            q.addBindValue(id);
            if (q.exec() && q.next())
                title = q.value(0).toString().trimmed();
        }
    }
    QSqlDatabase::removeDatabase(connection);
    return title;
}

QString claudeResumeLine(const QString &sessionsDir, int pid)
{
    QFile f(QStringLiteral("%1/%2.json").arg(sessionsDir).arg(pid));
    if (!f.open(QIODevice::ReadOnly))
        return {};
    const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
    const QString id = o.value(QStringLiteral("sessionId")).toString(), cwd = o.value(QStringLiteral("cwd")).toString();
    // the id is typed into a shell: only a plain token passes
    static const QRegularExpression token(QStringLiteral("^[A-Za-z0-9_-]+$"));
    if (!token.match(id).hasMatch())
        return {};
    // claude finds a conversation under the folder it began in, which the shell may have left since
    // shortcut: fish reads a backslash inside single quotes as an escape, so such a folder breaks there; quote per shell if that shows up
    return (cwd.isEmpty() ? QString() : QStringLiteral("cd ") + Restore::shellQuoted({cwd}) + QStringLiteral(" && ")) + QStringLiteral("claude --resume ") + id;
}

QStringList availableLaunchers(const QString &path, const std::function<bool(const QString &)> &isExecutable)
{
    const QStringList dirs = path.split(QLatin1Char(':'), Qt::SkipEmptyParts);
    QStringList out;
    for (const auto &l : launchers()) {
        bool found = l.command.isEmpty();
        for (int i = 0; !found && i < dirs.size(); ++i)
            found = isExecutable(dirs[i] + QLatin1Char('/') + l.command);
        if (found)
            out << l.id;
    }
    return out;
}
