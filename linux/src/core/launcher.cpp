#include "launcher.h"
#include "restore.h"

#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSqlDatabase>
#include <QSqlQuery>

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

static QString codexIdFromArgv(const QStringList &argv)
{
    const qsizetype resumeAt = argv.indexOf(QStringLiteral("resume"), 1);
    if (resumeAt < 0)
        return {};
    static const QStringList valueFlags{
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

QString codexConversation(const QString &fdDir, const QStringList &argv, const QString &cwd, const QString &dataDir,
                          const QString &daemonFdDir)
{
    if (const QString direct = codexIdFromFdDir(fdDir, dataDir); !direct.isEmpty())
        return direct;
    if (const QString resumed = codexIdFromArgv(argv); !resumed.isEmpty())
        return resumed;
    QString targetCwd = codexCwdFromArgv(argv);
    if (targetCwd.isEmpty())
        targetCwd = cwd;
    targetCwd = normalizedPath(targetCwd);
    if (targetCwd.isEmpty())
        return {};
    QString dFdDir = daemonFdDir;
    if (dFdDir.isEmpty()) {
        const int daemon = codexDaemonPid(dataDir);
        if (daemon <= 0)
            return {};
        dFdDir = QStringLiteral("/proc/%1/fd").arg(daemon);
    }
    if (dFdDir == fdDir)
        return {};
    const QString sessions = QDir(dataDir).absoluteFilePath(QStringLiteral("sessions")) + QLatin1Char('/');
    QStringList rollouts;
    for (const QString &fd : QDir(dFdDir).entryList(QDir::AllEntries | QDir::System | QDir::NoDotAndDotDot)) {
        const QString target = QFile::symLinkTarget(dFdDir + QLatin1Char('/') + fd);
        if (target.startsWith(sessions) && target.endsWith(QLatin1String(".jsonl")) && !rollouts.contains(target))
            rollouts << target;
    }
    QString bestId, bestPath;
    qint64 bestMtime = -1;
    for (const QString &path : rollouts) {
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
        if (normalizedPath(payload.value(QStringLiteral("cwd")).toString()) != targetCwd)
            continue;
        QString id = payload.value(QStringLiteral("id")).toString();
        if (!isPlainSessionId(id))
            id = codexIdFromRolloutPath(path);
        if (id.isEmpty())
            continue;
        const qint64 mtime = QFileInfo(path).lastModified().toMSecsSinceEpoch();
        if (bestId.isEmpty() || mtime > bestMtime || (mtime == bestMtime && path > bestPath)) {
            bestId = id;
            bestPath = path;
            bestMtime = mtime;
        }
    }
    return bestId;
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
