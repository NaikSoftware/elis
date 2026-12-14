#pragma once

#include <QObject>
#include <QPointer>

class QProcess;
class Store;

// A remote row's presentation stream: `elisctl zmx present` on its origin over ssh, mirroring the origin session's
// status, context and notifications onto the row. It reconnects with the remote backoff until the row is gone.
class RemoteMirror : public QObject
{
public:
    RemoteMirror(Store &store, const QString &id, QObject *parent);

private:
    void connectStream();
    void line(const QByteArray &bytes);
    void ended();

    Store &m_store;
    QString m_id;
    QPointer<QProcess> m_process;
    int m_gen = 0, m_failures = 0;
    bool m_heard = false;
};
