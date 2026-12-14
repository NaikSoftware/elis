#include "remotemirror.h"

#include "store.h"

#include <elis_bridge.h>

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QTimer>

RemoteMirror::RemoteMirror(Store &store, const QString &id, QObject *parent)
    : QObject(parent)
    , m_store(store)
    , m_id(id)
{
    connect(&store, &Store::sessionRemoved, this, [this](const QString &gone) {
        if (gone == m_id)
            deleteLater();
    });
    connectStream();
}

void RemoteMirror::connectStream()
{
    const Session *s = m_store.session(m_id);
    if (!s) { // parked in an undo grace: look again later
        QTimer::singleShot(1000, this, &RemoteMirror::connectStream);
        return;
    }
    QStringList argv = Store::bridge(elis_remote_present_command, {{"host", s->remoteHost}, {"session", s->remoteSession}})
                           .value("argv").toVariant().toStringList();
    if (argv.isEmpty())
        return;
    m_gen = 0;
    m_heard = false;
    auto *process = new QProcess(this);
    m_process = process;
    process->setProcessChannelMode(QProcess::SeparateChannels);
    connect(process, &QProcess::readyReadStandardOutput, this, [this, process] {
        while (process->canReadLine())
            line(process->readLine());
    });
    connect(process, &QProcess::finished, this, [this, process] {
        process->deleteLater();
        ended();
    });
    connect(process, &QProcess::errorOccurred, this, [this, process](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart) {
            process->deleteLater();
            ended();
        }
    });
    const QString program = argv.takeFirst();
    process->start(program, argv);
    const QJsonObject hello{{"kind", "hello"}, {"gen", 0}, {"rev", 0},
                            {"hello", QJsonObject{{"version", 1}, {"kinds", QJsonArray{"status", "context", "notify"}}, {"mode", "mirror"}}}};
    process->write(QJsonDocument(hello).toJson(QJsonDocument::Compact) + '\n');
}

void RemoteMirror::ended()
{
    m_failures = m_heard ? 1 : qMin(32, m_failures + 1);
    QTimer::singleShot(elis_remote_delay(m_failures) * 1000, this, &RemoteMirror::connectStream);
}

void RemoteMirror::line(const QByteArray &bytes)
{
    const QJsonObject f = QJsonDocument::fromJson(bytes).object();
    const QString kind = f.value("kind").toString();
    Session *s = m_store.session(m_id);
    if (kind == QLatin1String("ping") && m_process) {
        m_process->write(QJsonDocument(QJsonObject{{"kind", "ack"}, {"gen", m_gen}, {"rev", 0}}).toJson(QJsonDocument::Compact) + '\n');
        return;
    }
    if (kind == QLatin1String("hello")) {
        m_gen = f.value("gen").toInt();
        m_heard = true;
        m_failures = 0;
    }
    if (!s)
        return;
    auto status = [this](const QJsonObject &st) { // an absent status is idle
        m_store.setStatus(m_id, st.value("status").toString(QStringLiteral("idle")), st.value("autoReset").toBool(), st.value("blink").toBool());
    };
    auto context = [this, s](const QString &text) {
        if (s->context != text) {
            s->context = text;
            Q_EMIT m_store.changed();
        }
    };
    if (kind == QLatin1String("snapshot")) {
        const QJsonObject snap = f.value("snapshot").toObject();
        status(snap.value("status").toObject());
        context(snap.value("context").toString());
    } else if (kind == QLatin1String("status")) {
        status(f.value("status").toObject());
    } else if (kind == QLatin1String("context")) {
        context(f.value("context").toString());
    } else if (kind == QLatin1String("notify")) {
        const QJsonObject n = f.value("notify").toObject();
        m_store.notify(m_id, n.value("title").toString(), n.value("body").toString());
    }
}
