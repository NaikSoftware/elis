#pragma once

#include <QHash>
#include <QList>
#include <QString>
#include <QStringList>
#include <functional>

// What a workspace row's "+" starts: a plain shell, or a coding agent typed into one.
struct Launcher {
    QString id;      // terminal | claude | codex | opencode | antigravity; also the icon name
    QString title;
    QString command; // typed into the new shell; empty for a plain terminal
};

const QList<Launcher> &launchers();
const Launcher *launcher(const QString &id);

// The agent a foreground argv runs ("" for none); `node /path/claude` counts as claude.
QString agentForArgv(QStringList argv);
// The first agent among a foreground process group's argvs, leader first: a script shell does no job control,
// so an agent it starts shares the group without leading it.
QString agentForGroup(const QList<QStringList> &group);
// A short name for a foreground argv: the program, or the script/module an interpreter runs (`python3 -m http.server`
// is http.server); inline code (`sh -c ...`) names the interpreter.
// shortcut: wrappers name themselves (`sudo htop` is sudo, `npm run dev` is npm); unwrap them if that reads badly.
QString commandTitle(QStringList argv);
// Whether a process argv is an interactive shell (not a -c/--command invocation or another program).
bool isInteractiveShell(QStringList argv);
// The title agy (Antigravity) gave the conversation a process holds open: agy sets no terminal title, but locks
// <dataDir>/presence/<id>.lock and keeps each conversation's title in <dataDir>/conversation_summaries.db.
// `fdDir` is the process's /proc/<pid>/fd; "" when it is not agy or the model has not titled the conversation yet.
QString antigravityTitle(const QString &fdDir, const QString &dataDir);
// The id of that conversation (the lock's name), "" before agy's first prompt or for another process.
QString antigravityConversation(const QString &fdDir, const QString &dataDir);
// A running `codex` process sampled during one monitor tick.
struct CodexProcess {
    int pid = 0;
    QString fdDir;
    QStringList argv;
    QString cwd;
    qint64 startedAtMs = -1; // < 0 reads /proc/<pid>/stat when fdDir is /proc/<pid>/fd
};

// The conversation id a codex process holds: first its open rollout/lock under `fdDir`, else `codex resume <id>`,
// else the managed daemon's open rollout matched to the process. "" before the first prompt or for another process.
QString codexConversation(const QString &fdDir, const QStringList &argv, const QString &cwd, const QString &dataDir,
                          const QString &daemonFdDir = {}, qint64 startedAtMs = -1);
// Resolves conversation ids for all sampled `codex` processes together so sibling sessions sharing a cwd
// and managed daemon each keep their own rollout.
QHash<int, QString> codexConversations(const QList<CodexProcess> &processes, const QString &dataDir,
                                       const QString &daemonFdDir = {});
// The line that resumes the conversation a claude process runs, from the folder it began in: Claude Code keeps
// <sessionsDir>/<pid>.json with its sessionId (it changes on /clear and /resume) and cwd. "" when there is no such file or id.
QString claudeResumeLine(const QString &sessionsDir, int pid);
// Terminal plus every agent whose command is an executable in one of `path`'s directories.
QStringList availableLaunchers(const QString &path, const std::function<bool(const QString &)> &isExecutable);
