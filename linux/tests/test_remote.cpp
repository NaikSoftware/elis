#include "control.h"
#include "store.h"
#include "zmx.h"
#include <elis_bridge.h>

#include <QJsonArray>
#include <QJsonDocument>
#include <QTest>
#include <QUuid>

namespace {
class TerminalsStub : public Terminals
{
    bool type(const QString &, const QString &, const QString &, QString *) override { return false; }
    QString text(const QString &, const QString &, bool, QString *) override { return {}; }
    QJsonObject info(const QString &) override { return {}; }
};

const QString daemonName = QStringLiteral("elis-11111111111111111111111111111111");
const QJsonObject endpoint{{"executable", "/bin/zmx"}, {"socketDirectory", "/tmp/zmx"}};
} // namespace

class TestRemote : public QObject
{
    Q_OBJECT
private Q_SLOTS:
    void discoveryChecksExitBeforeStamping()
    {
        const QJsonObject tree{{"host", "claimed"}, {"endpoint", endpoint}, {"sessions", QJsonArray{}}};
        const QJsonObject response{{"ok", true}, {"result", QJsonObject{{"remote", tree}}}};
        QJsonObject args{{"host", "lab"}, {"status", 0}, {"stdout", QString::fromUtf8(QJsonDocument(response).toJson())}};
        QCOMPARE(Store::bridge(elis_remote_decode, args).value("result")["remote"]["host"].toString(), QStringLiteral("lab"));
        args.insert("status", 255);
        QCOMPARE(Store::bridge(elis_remote_decode, args)["error"].toString(), QStringLiteral("the remote command failed on lab"));
        args.insert("stdout", R"({"ok":false,"error":"unavailable"})");
        QCOMPARE(Store::bridge(elis_remote_decode, args)["error"].toString(), QStringLiteral("unavailable"));
    }

    void remoteRowIsVisibleOnlyDuringThisRun()
    {
        Store store;
        TerminalsStub terminals;
        const QString workspace = store.addWorkspace("dev");
        const QJsonObject daemons{{"left", daemonName}, {"right", "elis-22222222222222222222222222222222"}};
        const QString id = store.addRemoteSession(workspace, {{"host", "lab"}, {"id", "origin"}, {"name", "work"},
            {"daemons", daemons}, {"endpoint", endpoint}, {"axis", "horizontal"}});
        QVERIFY(!id.isEmpty());
        store.select(id);
        const Session *s = store.session(id);
        QCOMPARE(s->remoteSession, QStringLiteral("origin"));
        QCOMPARE(s->remoteDaemons.value(s->splitPaneId), daemons["right"].toString());
        QCOMPARE(s->remoteEndpoint, endpoint);
        const auto tree = dispatch(store, terminals, {{"cmd", "tree"}}).value("result")["tree"].toObject();
        const auto row = tree["workspaces"][0]["sessions"][0].toObject();
        QCOMPARE(row["remoteHost"].toString(), QStringLiteral("lab"));
        QCOMPARE(row["splitAxis"].toString(), QStringLiteral("horizontal"));
        QVERIFY(row["hasSplit"].toBool());
        QVERIFY(!QJsonDocument(store.toJson()).toJson().contains(id.toUtf8()));
        store.removeSession(id);
        QVERIFY(store.closed.isEmpty());
    }

    void claimingCommandAndLinkNotice()
    {
        const auto pane = QUuid::createUuid().toString(QUuid::WithoutBraces);
        const auto reply = Store::bridge(elis_remote_attach, {{"pane", pane}, {"host", "lab"}, {"name", "work"}, {"role", "left"},
                                                     {"daemon", daemonName}, {"endpoint", endpoint}, {"claim", true}});
        const auto line = reply["command"].toString();
        for (const QString &word : QStringList{"ssh", "-tt", "BatchMode=yes", daemonName, "ZMX_MANAGED_CLAIM=1",
                                              "remote session is gone", "exit 1"})
            QVERIFY2(line.contains(word), qPrintable(word));
        const auto nonce = line.section("elis-remote;", 1, 1).section(":lost", 0, 0);
        QVERIFY(!nonce.isEmpty());
        QVERIFY(Zmx::report(pane, "zmx-role;" + nonce + ":follower:1").covered);
        QByteArray carry;
        QVERIFY(Zmx::roleReports(&carry, "\x1b]2;elis-rem").isEmpty());
        const auto titles = Zmx::roleReports(&carry, "ote;" + nonce.toUtf8() + ":lost\a");
        QCOMPARE(titles.size(), 1);
        QVERIFY(Store::bridge(elis_remote_lost, {{"pane", pane}, {"title", titles.first()}})["lost"].toBool());
        QVERIFY(!Zmx::lead(pane).covered);
    }

    void refusals()
    {
        for (const QString &cmd : QStringList{"zmx.list", "zmx.tree", "zmx.attach"})
            QVERIFY(unsupportedReason(cmd).isEmpty());
        QCOMPARE(unsupportedReason("zmx.attach.group"),
                 QStringLiteral("zmx.attach.group is not supported on this platform (attaching companion groups is not supported yet)"));
        QCOMPARE(Store::bridge(elis_remote_command, {{"host", "-bad"}})["error"].toString(), QStringLiteral("invalid host"));
    }
};

QTEST_GUILESS_MAIN(TestRemote)
#include "test_remote.moc"
