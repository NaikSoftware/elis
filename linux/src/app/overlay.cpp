// Overlays (a program in a temporary terminal over a session or one pane) and the passive HUD.
#include "mainwindow.h"
#include "hooks.h"
#include "konsoleprivate.h"
#include "library.h"
#ifdef ELIS_HAS_WEBENGINE
#include "elis_bridge.h"
#include "pagecontent.h"
#include "pageoverlay.h"
#endif
#include "store.h"
#include "zmx.h"

#include <KParts/ReadOnlyPart>
#include <kde_terminal_interface.h>

#include <QApplication>
#include <QDir>
#include <QFile>
#include <QFrame>
#include <QHBoxLayout>
#include <QJsonArray>
#include <QJsonDocument>
#include <QLabel>
#include <QSplitter>
#include <QStackedLayout>
#include <QStackedWidget>
#include <QStatusBar>
#include <QUuid>
#include <QVBoxLayout>

static QString slotKey(const QString &id, const QString &pane)
{
    return id + QLatin1Char('|') + (pane.isEmpty() ? QStringLiteral("session") : pane);
}

// A message panel that takes no input: clicks fall through to the terminal and focus never moves.
class Hud : public QFrame
{
public:
    QJsonObject spec;
    QTimer hideTimer;

    explicit Hud(QWidget *parent)
        : QFrame(parent)
    {
        setObjectName(QStringLiteral("elisHud"));
        setAttribute(Qt::WA_TransparentForMouseEvents);
        setFocusPolicy(Qt::NoFocus);
        auto *row = new QHBoxLayout(this);
        row->setContentsMargins(14, 10, 14, 10);
        row->setSpacing(10);
        row->addWidget(m_spin);
        auto *col = new QVBoxLayout;
        col->setSpacing(2);
        col->addWidget(m_message);
        col->addWidget(m_detail);
        row->addLayout(col, 1);
        for (QLabel *l : {m_spin, m_message, m_detail}) {
            l->setFocusPolicy(Qt::NoFocus);
            l->setAttribute(Qt::WA_TransparentForMouseEvents);
        }
        m_message->setWordWrap(true);
        m_detail->setWordWrap(true);
        m_detail->setForegroundRole(QPalette::PlaceholderText);
        m_spinTimer.setInterval(100);
        connect(&m_spinTimer, &QTimer::timeout, this, [this] {
            m_frame = (m_frame + 1) % m_frames.size();
            m_spin->setText(m_frames.value(m_frame));
        });
        hideTimer.setSingleShot(true);
    }

    void apply(const QJsonObject &s)
    {
        spec = s;
        const bool markdown = s.value("markdown").toBool();
        m_message->setTextFormat(markdown ? Qt::MarkdownText : Qt::PlainText);
        m_message->setText(s.value("message").toString());
        m_detail->setText(s.value("detail").toString());
        m_detail->setVisible(!m_detail->text().isEmpty());
        static const QHash<QString, QStringList> frames{
            {"bar", {"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█", "▇", "▆", "▅", "▄", "▃", "▂"}},
            {"braille", {"⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"}},
            {"circle", {"◐", "◓", "◑", "◒"}},
            {"blocks", {"▖", "▘", "▝", "▗"}},
            {"dot", {"⣾", "⣽", "⣻", "⢿", "⡿", "⣟", "⣯", "⣷"}}};
        m_frames = frames.value(s.value("spinner").toString());
        m_spin->setVisible(!m_frames.isEmpty());
        m_frames.isEmpty() ? m_spinTimer.stop() : m_spinTimer.start();
        if (s.contains("fontSize")) {
            QFont f = m_message->font();
            f.setPointSizeF(s.value("fontSize").toDouble());
            m_message->setFont(f);
            m_spin->setFont(f);
        }
        const QString bg = s.value("color").toString(palette().color(QPalette::Window).name());
        const QString ink = s.value("textColor").toString();
        const bool framed = s.value("frame").toBool(true);
        setStyleSheet(QStringLiteral("QFrame#elisHud{background:%1;%2}%3")
                          .arg(bg, framed ? QStringLiteral("border:1px solid palette(mid);border-radius:8px;") : QString(),
                               ink.isEmpty() ? QString() : QStringLiteral("QLabel{color:%1}").arg(ink)));
        const int secs = s.value("hideAfter").toInt();
        secs > 0 ? hideTimer.start(secs * 1000) : hideTimer.stop(); // every open/update restarts the full interval
    }

    void place(const QRect &target)
    {
        const QString pos = spec.value("position").toString(QStringLiteral("center"));
        const bool sticky = spec.value("sticky").toBool() && pos != QLatin1String("center");
        const int margin = sticky ? 0 : 16;
        const int maxW = int(target.width() * (sticky ? 1.0 : 0.8));
        int w = 0;
        if (spec.contains("sizePercent")) {
            w = target.width() * spec.value("sizePercent").toInt() / 100;
        } else {
            // the longest line decides; markdown wraps at 60 columns while the width is auto
            const QFontMetrics fm(m_message->font());
            int natural = 0;
            for (const QString &line : m_message->text().split(QLatin1Char('\n')))
                natural = qMax(natural, fm.horizontalAdvance(line));
            if (spec.value("markdown").toBool())
                natural = qMin(natural, fm.averageCharWidth() * 60);
            natural = qMax(natural, QFontMetrics(m_detail->font()).horizontalAdvance(m_detail->text()));
            const QMargins m = layout()->contentsMargins();
            w = natural + m.left() + m.right() + (m_spin->isVisible() ? m_spin->sizeHint().width() + layout()->spacing() : 0) + 4;
            w = qBound(target.width() / 10, w, maxW);
        }
        const int h = qMin(layout()->totalHeightForWidth(w), int(target.height() * 0.8));
        const int x = pos.endsWith(QLatin1String("left"))    ? target.left() + margin
                      : pos.endsWith(QLatin1String("right")) ? target.right() - margin - w + 1
                                                             : target.center().x() - w / 2;
        const int y = pos.startsWith(QLatin1String("top"))      ? target.top() + margin
                      : pos.startsWith(QLatin1String("bottom")) ? target.bottom() - margin - h + 1
                                                                : target.center().y() - h / 2;
        setGeometry(x, y, w, h);
        raise();
    }

private:
    QLabel *m_spin = new QLabel, *m_message = new QLabel, *m_detail = new QLabel;
    QStringList m_frames;
    int m_frame = 0;
    QTimer m_spinTimer;
};

QWidget *MainWindow::paneWidget(const QString &id, const QString &pane) const
{
    const Panes p = m_panes.value(id);
    KParts::ReadOnlyPart *part = pane == QLatin1String("right") ? p.right : p.main;
    return part ? part->widget() : nullptr;
}

QRect MainWindow::overlayTarget(const QString &id, const QString &pane) const
{
    const Panes p = m_panes.value(id);
    QWidget *w = pane.isEmpty() ? nullptr : paneWidget(id, pane);
    return w ? QRect(w->mapTo(p.view, QPoint(0, 0)), w->size()) : p.view->rect();
}

void MainWindow::layoutOverlays(const QString &id)
{
    for (const QString &pane : {QString(), QStringLiteral("left"), QStringLiteral("right")}) {
        const Overlay ov = m_overlays.value(slotKey(id, pane));
        if (!ov.frame)
            continue;
        const QRect t = overlayTarget(id, pane);
        if (ov.sizePercent <= 0) {
            ov.frame->setGeometry(t);
        } else {
            // a point axis overrides the percent and is capped at 80% of the session
            const int w = ov.width > 0 ? qMin(int(ov.width), int(t.width() * 0.8)) : t.width() * ov.sizePercent / 100;
            // a page's point height is its content's, under the strip and its rule
            const int chrome = ov.page && !ov.chromeless ? 29 : 0;
            const int h = ov.height > 0 ? qMin(int(ov.height) + chrome, int(t.height() * 0.8)) : t.height() * ov.sizePercent / 100;
            ov.frame->setGeometry(QRect(0, 0, w, h).translated(t.center() - QPoint(w / 2, h / 2)));
        }
        ov.frame->raise();
    }
    if (auto *hud = static_cast<Hud *>(m_huds.value(id).data()))
        hud->place(overlayTarget(id, hud->spec.value("pane").toString()));
}

QWidget *MainWindow::coverWidget(const QString &id) const
{
    // what owns the keyboard: a shown session-wide cover, else the main pane's own, else the main pane
    for (const QString &pane : {QString(), QStringLiteral("left")}) {
        const Overlay ov = m_overlays.value(slotKey(id, pane));
        if (ov.hidden)
            continue;
        if (ov.page)
            return ov.page;
        if (ov.part)
            return ov.part->widget();
    }
    KParts::ReadOnlyPart *main = m_panes.value(id).main;
    return main ? main->widget() : nullptr;
}

bool MainWindow::closeFrontCover(const QString &id)
{
    if (closeHud(id))
        return true;
    // the key that asked is still being delivered to the cover's widget, so the cover goes on the next pass
    const auto close = [this](const QString &key) {
        QTimer::singleShot(0, this, [this, key, frame = m_overlays.value(key).frame] {
            if (frame && m_overlays.value(key).frame == frame)
                closeOverlay(key);
        });
        return true;
    };
    const Session *s = m_store.session(id);
    if (const Overlay full = m_overlays.value(slotKey(id, {})); full.frame && !full.hidden && s && s->page.isEmpty()) // a page row's page is the row
        return close(slotKey(id, {}));
    // a pane's overlay only while the keys are in that pane: the other pane's is not in front of the user
    const QWidget *focus = QApplication::focusWidget();
    for (const QString &pane : {QStringLiteral("left"), QStringLiteral("right")}) {
        const Overlay ov = m_overlays.value(slotKey(id, pane));
        const QWidget *under = paneWidget(id, pane);
        if (ov.frame && !ov.hidden && focus && (ov.frame->isAncestorOf(focus) || (under && (under == focus || under->isAncestorOf(focus)))))
            return close(slotKey(id, pane));
    }
    return false;
}

bool MainWindow::pageCovers(const QString &id, const QString &pane) const
{
    for (const QString &slot : {QString(), pane == QLatin1String("right") ? QStringLiteral("right") : QStringLiteral("left")})
        if (const Overlay ov = m_overlays.value(slotKey(id, slot)); ov.page && !ov.hidden)
            return true;
    return false;
}

bool MainWindow::openOverlay(const QString &id, const QString &pane, const QString &command, const QString &cwd, int sizePercent, double width,
                             double height, const QString &color, bool wait, std::function<void()> onClose, QString *error)
{
    const Panes p = m_panes.value(id);
    const Session *s = m_store.session(id);
    const QString key = slotKey(id, pane);
    if (!p.view || !s)
        return *error = QStringLiteral("session has no terminal"), false;
    if (m_overlays.contains(key))
        return *error = m_overlays.value(key).hidden ? QStringLiteral("overlay hidden") : pane.isEmpty() ? QStringLiteral("overlay already open") : QStringLiteral("pane overlay already open"), false;
    QWidget *under = pane.isEmpty() ? p.view : paneWidget(id, pane);
    if (!under || (pane == QLatin1String("right") && !s->splitVisible))
        return *error = QStringLiteral("pane not visible"), false;
    if (pane.isEmpty())
        closeHud(id); // a program replaces the HUD in the session-wide slot

    Overlay ov;
    ov.sizePercent = sizePercent;
    ov.width = width;
    ov.height = height;
    ov.command = command;
    ov.onClose = std::move(onClose);
    ov.codeFile = QDir::tempPath() + QStringLiteral("/elis-ovl-") + QUuid::createUuid().toString(QUuid::WithoutBraces);
    auto *frame = new QFrame(p.view);
    frame->setObjectName(QStringLiteral("elisOverlay"));
    auto *box = new QVBoxLayout(frame);
    box->setContentsMargins(sizePercent > 0 ? QMargins(1, 1, 1, 1) : QMargins());
    if (sizePercent > 0) { // floating: framed over the visible session
        frame->setFrameShape(QFrame::StyledPanel);
        frame->setAutoFillBackground(true);
        if (!color.isEmpty()) {
            QPalette pal = frame->palette();
            pal.setColor(QPalette::Window, QColor(color)); // the frame only: Konsole's colours come from the profile
            frame->setPalette(pal);
        }
    }
    // master's wrapper: the command and the code file travel in the environment, output is untouched
    QString wrapper = QStringLiteral("( eval \"$ELIS_OVL_CMD\" ); c=$?; echo $c > \"$ELIS_OVL_CODE\"");
    if (wait)
        wrapper += QStringLiteral("; printf '\\n[exited %s, press a key to close]' \"$c\"; stty -icanon -echo; head -c1 >/dev/null");
    wrapper.replace(QLatin1Char('\''), QStringLiteral("'\\''"));
    const QString dir = !cwd.isEmpty() ? cwd : liveCwd(id).isEmpty() ? s->cwd : liveCwd(id);
    ov.part = spawnPart(id, QStringLiteral("overlay"), dir, QStringLiteral("exec /bin/sh -c '%1'").arg(wrapper), frame,
                        {QStringLiteral("ELIS_OVL_CMD=") + command, QStringLiteral("ELIS_OVL_CODE=") + ov.codeFile});
    if (!ov.part) {
        delete frame;
        return *error = QStringLiteral("cannot start the overlay terminal"), false;
    }
    box->addWidget(ov.part->widget());
    ov.frame = frame;
    connect(ov.part, &QObject::destroyed, this, [this, key, part = ov.part] { overlayExited(key, part); });
    under->installEventFilter(this); // a divider drag or window resize re-lays the cover
    under->setProperty("elisOverlayHost", id);
    p.view->installEventFilter(this);
    p.view->setProperty("elisOverlayHost", id);
    m_overlays.insert(key, ov);
    frame->show();
    layoutOverlays(id);
    if (isVisible() && !p.view->isVisible()) { // a background overlay still needs a screen size for its program
        QWidget *current = m_stack->currentWidget();
        m_stack->setCurrentWidget(p.view);
        m_stack->setCurrentWidget(current);
    }
    if (id == m_store.selected && isActiveWindow())
        ov.part->widget()->setFocus();
    syncChrome();
    return true;
}

#ifdef ELIS_HAS_WEBENGINE
// the strip on a painted frame reads in the theme's text colour, or in black or white on a --background-color
static void paintPageFrame(QWidget *frame, const QColor &back, QColor text)
{
    if (!text.isValid())
        text = back.lightness() < 128 ? Qt::white : Qt::black;
    QPalette pal = frame->palette();
    pal.setColor(QPalette::Window, back);
    pal.setColor(QPalette::Button, back.lightness() < 128 ? back.lighter(140) : back.darker(110)); // under ButtonText
    for (QPalette::ColorRole role : {QPalette::WindowText, QPalette::ButtonText, QPalette::Text})
        pal.setColor(role, text);
    text.setAlphaF(0.6);
    pal.setColor(QPalette::PlaceholderText, text);
    frame->setPalette(pal);
}

bool MainWindow::openPage(const QString &id, const QString &pane, const QJsonObject &args, QJsonObject *result, QString *error)
{
    const Panes p = m_panes.value(id);
    const Session *s = m_store.session(id);
    const QString key = slotKey(id, pane);
    if (!p.view || !s)
        return *error = QStringLiteral("session has no terminal"), false;
    if (m_overlays.value(key).hidden)
        return *error = QStringLiteral("overlay hidden"), false;
    // a page row's page is the row: no source check, a failed load is the row's failed state
    const bool row = args.value("row").toBool();
    // the file a built page shows is judged before the slot, as the Mac's openSessionOverlay reads it first
    QJsonObject source = args.value("page").toObject();
    const QJsonObject checked = row                     ? QJsonObject{{"ok", true}, {"navigation", args.value("navigation")}}
                                : args.contains("checked") ? args.value("checked").toObject() // a click's, read off the GUI thread
                                                           : bridgeReply(elis_page_open_check(compactJson({{"source", source},
                                                                                    {"navigation", args.value("navigation").toBool()},
                                                                                    {"log", args.value("pageLog")}})
                                                                           .constData()));
    if (!checked.value("ok").toBool())
        return *error = checked.value("error").toString(), false;
    if (m_overlays.contains(key))
        return *error = pane.isEmpty() ? QStringLiteral("overlay already open") : QStringLiteral("pane overlay already open"), false;
    QWidget *under = pane.isEmpty() ? p.view : paneWidget(id, pane);
    if (!under || (pane == QLatin1String("right") && !s->splitVisible))
        return *error = QStringLiteral("pane not visible"), false;
    if (args.value("persistent").toBool() && !row)
        if (const QString failure = PageOverlay::persistentStoreFailure(); !failure.isEmpty())
            return *error = QStringLiteral("session.overlay.open: %1").arg(failure), false;
    if (pane.isEmpty())
        closeHud(id); // a page replaces the HUD in the session-wide slot, as a program does

    char *raw = elis_page_outcome_register();
    const QString pageID = QJsonDocument::fromJson(raw ? QByteArray(raw) : QByteArray()).object().value("pageID").toString();
    elis_free(raw);
    Overlay ov;
    ov.sizePercent = args.value("sizePercent").toInt();
    ov.width = args.value("width").toDouble();
    ov.height = args.value("height").toDouble();
    ov.pageID = pageID;
    ov.chromeless = args.value("chromeless").toBool();
    ov.clicked = args.value("clicked").toBool();
    auto *frame = new QFrame(p.view);
    frame->setObjectName(QStringLiteral("elisOverlay"));
    frame->setAutoFillBackground(true); // a page has no terminal to paint the whole cover, as a program's does
    auto *box = new QVBoxLayout(frame);
    box->setContentsMargins(ov.sizePercent > 0 ? QMargins(1, 1, 1, 1) : QMargins());
    if (ov.sizePercent > 0)
        frame->setFrameShape(QFrame::StyledPanel);
    // a file page draws no canvas: the frame paints --background-color or the terminal's behind it, as the Mac's panel
    const QJsonObject theme = terminalTheme();
    QString paint = ov.sizePercent > 0 || row ? args.value("color").toString() : QString();
    ov.themedFrame = paint.isEmpty() && source.value("kind").toString() != QLatin1String("url");
    if (ov.themedFrame)
        paint = theme.value("background").toString();
    if (!paint.isEmpty())
        paintPageFrame(frame, QColor(paint), ov.themedFrame ? QColor(theme.value("foreground").toString()) : QColor());
    PageOverlay::setZoom(m_store.settings.htmlOverlayZoom);
    if (const QJsonObject pixels = checked.value("pixels").toObject(); !pixels.isEmpty() && pane.isEmpty() && !ov.sizePercent && !ov.width && !ov.height) {
        // an unsized picture opens at its own size: one image pixel per display pixel, inside the session's area
        const QJsonObject points = bridgeReply(elis_image_points(compactJson({{"width", pixels.value("width")},
                                                                              {"height", pixels.value("height")},
                                                                              {"scale", p.view->devicePixelRatioF()},
                                                                              {"zoom", PageOverlay::zoom()},
                                                                              {"bounds", QJsonObject{{"width", p.view->width()}, {"height", p.view->height()}}}})
                                                                     .constData()));
        ov.sizePercent = points.value("percent").toInt();
        ov.width = points.value("width").toDouble();
        ov.height = points.value("height").toDouble();
        box->setContentsMargins(1, 1, 1, 1);
        frame->setFrameShape(QFrame::StyledPanel);
    }
    for (const char *found : {"links", "language", "diff"})
        if (checked.contains(QLatin1String(found)))
            source.insert(QLatin1String(found), checked.value(QLatin1String(found)));
    if (args.contains("pageLog"))
        source.insert("log", args.value("pageLog"));
    const QJsonObject flags{{"navigation", checked.value("navigation").toBool()}, // a markdown page without a link grant has none
                            {"javascript", args.value("javascript").toBool()},
                            {"chromeless", ov.chromeless},
                            {"persistent", args.value("persistent").toBool()},
                            {"browse", args.value("browse").toBool()}};
    ov.source = source;
    ov.flags = flags;
    ov.pixels = checked.value("pixels").toObject();
    ov.color = args.value("color").toString();
    ov.frame = frame;
    ov.localOnly = row || source.contains("log") || source.value("diff").toBool()
        || (source.value("kind") == "markdown" && args.value("navigation").toBool());
    ov.phone = phonePage(key, ov, "place");
    if (!ov.phone)
        buildLocalPage(key, ov);
    under->installEventFilter(this);
    under->setProperty("elisOverlayHost", id);
    p.view->installEventFilter(this);
    p.view->setProperty("elisOverlayHost", id);
    m_overlays.insert(key, ov);
    frame->setVisible(!ov.phone);
    layoutOverlays(id);
    if (ov.page && id == m_store.selected && isActiveWindow())
        ov.page->setFocus();
    result->insert("pageID", pageID);
    syncChrome();
    return true;
}

void MainWindow::buildLocalPage(const QString &key, Overlay &ov)
{
    const QString id = key.section('|', 0, 0);
    const Session *s = m_store.session(id); // null while a soft close parks the session
    const bool row = s && !s->page.isEmpty();
    auto *page = new PageOverlay(ov.source, ov.flags, ov.pageID, terminalTheme(), ov.frame);
    ov.frame->layout()->addWidget(page);
    ov.page = page;
    connect(page, &PageOverlay::closeRequested, this, [this, key, page, row, id] {
        if (m_overlays.value(key).page != page)
            return;
        // the strip's X and window.close() close a page row like any session: its confirmation and undo
        row ? closeSessions({id}) : closeOverlay(key);
    });
    connect(page, &PageOverlay::changed, this, [this, row, id, page] {
        if (Session *s = m_store.session(id); row && s && s->pageIdentity != page->identity()) {
            s->pageIdentity = page->identity(); // a browse page's row follows the origin it shows
            Q_EMIT m_store.titleChanged(id);
        }
        m_events->scheduleTreeChanged();
    });
    connect(page, &PageOverlay::bridgeRequest, this, [this, page](const QJsonObject &body, const PageMessages::Reply &reply) {
        // later: the request may close the page, which must not go while its channel is mid-call
        QTimer::singleShot(0, this, [this, page = QPointer<QWidget>(page), body, reply] { pageRequest(page, body, reply); });
    });
    connect(page, &PageOverlay::zoomChanged, this, [this](double factor) {
        if (m_store.settings.htmlOverlayZoom == (factor == 1 ? 0 : factor))
            return;
        m_store.settings.htmlOverlayZoom = factor == 1 ? 0 : factor; // 0: actual size stays out of the file
        m_saveTimer.start();
        m_events->scheduleTreeChanged();
    });
}

bool MainWindow::phonePage(const QString &key, const Overlay &ov, const QString &action)
{
    const QString id = key.section('|', 0, 0), pane = key.section('|', 1);
    const Session *session = m_store.session(id);
    if (!session || ov.localOnly)
        return false;
    QJsonObject args{{"op", action}, {"session", id}, {"window", windowId}, {"id", ov.pageID}, {"pane", pane},
                     {"identity", pane == "right" ? session->splitPaneId : session->paneId}, {"hidden", ov.hidden},
                     {"source", ov.source}, {"flags", ov.flags}, {"pixels", ov.pixels}, {"sizePercent", ov.sizePercent},
                     {"width", qRound(ov.width)}, {"height", qRound(ov.height)}};
    if (!ov.color.isEmpty())
        args.insert("color", ov.color);
    const QJsonObject reply = Store::bridge(elis_phone_page, args);
    return reply.value(action == "place" ? "phone" : "sent").toBool();
}

void MainWindow::phonePageEvent(const QJsonObject &event)
{
    const QString id = event.value("session").toString(), kind = event.value("kind").toString();
    for (const QString &pane : {QString(), QStringLiteral("left"), QStringLiteral("right")}) {
        const QString key = slotKey(id, pane);
        if (m_overlays.value(key).pageID.isEmpty())
            continue;
        Overlay &ov = m_overlays[key];
        if (kind != "place" && (!ov.phone || ov.pageID != event.value("id").toString()))
            continue;
        if (kind == "dismiss")
            return closeOverlay(key);
        if (kind == "state") {
            ov.hidden = event.value("hidden").toBool(ov.hidden);
            ov.phoneState = event;
            m_events->scheduleTreeChanged();
            return;
        }
        if (kind == "local")
            Store::bridge(elis_phone_page, {{"op", "close"}, {"id", ov.pageID}});
        const bool phone = kind == "place" && phonePage(key, ov, "place");
        if (ov.phone == phone)
            continue;
        ov.phone = phone;
        ov.phoneState = {};
        if (phone) {
            ov.frame->hide();
            delete ov.page;
        } else {
            buildLocalPage(key, ov);
            ov.frame->setVisible(!ov.hidden);
            layoutOverlays(id);
        }
        syncChrome();
        m_events->scheduleTreeChanged();
    }
}

bool MainWindow::addPageRow(bool companion, const QString &anchorId, const QJsonObject &checked, QJsonObject *result, QString *error)
{
    const QJsonObject source = checked.value("page").toObject(), flags = checked.value("flags").toObject();
    // the open's own refusals come before the row exists
    const QJsonObject opened = bridgeReply(elis_page_open_check(compactJson({{"source", source}, {"navigation", flags.value("navigation")}}).constData()));
    if (!opened.value("ok").toBool())
        return *error = opened.value("error").toString(), false;
    if (flags.value("persistent").toBool())
        if (const QString failure = PageOverlay::persistentStoreFailure(); !failure.isEmpty())
            return *error = QStringLiteral("%1: %2").arg(companion ? QStringLiteral("session.companion.page") : QStringLiteral("session.page"), failure), false;
    QJsonObject page{{"source", source}, {"flags", flags}};
    if (checked.value("color").isString())
        page.insert("color", checked.value("color"));
    const QJsonObject saved = Store::bridge(elis_page_snapshot_write, page).value("saved").toObject();
    const Session *anchor = m_store.session(anchorId);
    if (saved.isEmpty() || !anchor)
        return *error = QStringLiteral("a page row holds a file or a URL page"), false;
    const QString live = liveCwd(anchorId);
    const QString id = m_store.addPageRow(anchorId, companion, saved, live.isEmpty() ? anchor->cwd : live); // shows it at once
    result->insert("id", id);
    result->insert("pageID", m_overlays.value(slotKey(id, {})).pageID);
    if (companion)
        result->insert("parent", m_store.session(id)->parentId);
    return true;
}
#endif

void MainWindow::showPageRow(const QString &id)
{
    Panes p;
    p.view = new QWidget;
    p.layers = new QStackedLayout(p.view);
    p.split = new QSplitter; // empty: no terminal ever goes in, but the layout code keeps one shape for every row
    p.layers->addWidget(p.split);
    m_panes.insert(id, p);
    m_stack->addWidget(p.view);
#ifdef ELIS_HAS_WEBENGINE
    const QJsonObject row = Store::bridge(elis_page_snapshot_read, {{"page", m_store.session(id)->page}}).value("row").toObject();
    QJsonObject args = row.value("flags").toObject();
    args.insert("page", row.value("source"));
    args.insert("row", true);
    if (row.contains("color"))
        args.insert("color", row.value("color"));
    QJsonObject result;
    QString error;
    openPage(id, {}, args, &result, &error);
#else
    auto *missing = new QLabel(tr("Page sessions need Qt WebEngine, which this build lacks."), p.split);
    missing->setAlignment(Qt::AlignCenter);
    p.split->addWidget(missing);
#endif
    applyLayout(id);
}

void MainWindow::refreshPageThemes()
{
#ifdef ELIS_HAS_WEBENGINE
    const QJsonObject theme = terminalTheme();
    for (const Overlay &ov : std::as_const(m_overlays)) {
        auto *page = static_cast<PageOverlay *>(ov.page.data());
        if (!page)
            continue;
        if (ov.themedFrame)
            paintPageFrame(ov.frame, QColor(theme.value("background").toString()), QColor(theme.value("foreground").toString()));
        page->applyTheme(theme);
    }
#endif
}

#ifdef ELIS_HAS_WEBENGINE
void MainWindow::pageRequest(QWidget *page, const QJsonObject &body, const std::function<void(const QJsonValue &, const QString &)> &reply)
{
    QString key;
    for (auto it = m_overlays.cbegin(); it != m_overlays.cend() && page; ++it)
        if (it->page == page)
            key = it.key();
    if (key.isEmpty())
        return reply({}, QStringLiteral("page closed"));
    QJsonObject place{{"session", key.section(QLatin1Char('|'), 0, 0)}};
    if (const QString pane = key.section(QLatin1Char('|'), 1); pane != QLatin1String("session"))
        place.insert("pane", pane);
    if (!windowId.isEmpty())
        place.insert("window", windowId);
    // an empty error would settle the page's promise as a success
    auto refuse = [reply](const QJsonObject &o) {
        const QString error = o.value("error").toString();
        reply({}, error.isEmpty() ? QStringLiteral("request failed") : error);
    };
    const QJsonObject built = bridgeReply(elis_html_bridge_request(compactJson(body).constData(), compactJson(place).constData()));
    if (!built.contains("request"))
        return refuse(built);
    const QJsonObject request = built.value("request").toObject();
    answer(this, library ? library->dispatch(request) : ::dispatch(m_store, *this, request), [reply, refuse](const QJsonObject &response) {
        if (!response.value("ok").toBool())
            return refuse(response);
        reply(response.value("result").toObject(), {});
    });
}
#endif

void MainWindow::overlayExited(const QString &key, KParts::ReadOnlyPart *part)
{
    if (m_quitting || m_overlays.value(key).part != part)
        return; // closed by hand, or torn down with its session
    Overlay ov = m_overlays.take(key);
    if (QFile f(ov.codeFile); f.open(QIODevice::ReadOnly)) {
        bool ok = false;
        const int code = f.readAll().trimmed().toInt(&ok);
        if (ok)
            m_overlayResults.insert(key, code);
        f.remove();
    }
    if (ov.frame)
        ov.frame->deleteLater();
    const QString id = key.section(QLatin1Char('|'), 0, 0);
    if (id == m_store.selected && isActiveWindow())
        if (QWidget *front = coverWidget(id))
            front->setFocus();
    syncChrome();
    if (ov.onClose)
        ov.onClose();
}

void MainWindow::closeOverlay(const QString &key)
{
    Overlay ov = m_overlays.take(key);
#ifdef ELIS_HAS_WEBENGINE
    if (ov.phone)
        Store::bridge(elis_phone_page, {{"op", "close"}, {"id", ov.pageID}});
    if (!ov.pageID.isEmpty())
        elis_page_outcome_dismiss(ov.pageID.toUtf8().constData()); // a submitted page keeps its answer
#endif
    if (!ov.codeFile.isEmpty())
        QFile::remove(ov.codeFile);
    delete ov.part; // hangs up the program
    delete ov.frame;
    const QString id = key.section(QLatin1Char('|'), 0, 0);
    if (id == m_store.selected && isActiveWindow())
        if (QWidget *front = coverWidget(id))
            front->setFocus();
    syncChrome();
    if (ov.onClose)
        ov.onClose();
}

bool MainWindow::closeHud(const QString &id)
{
    QPointer<QWidget> hud = m_huds.take(id);
    const bool had = hud;
    delete hud.data();
    return had;
}

bool MainWindow::openHud(const QString &id, const QJsonObject &spec, QString *error)
{
    const Panes p = m_panes.value(id);
    const Session *s = m_store.session(id);
    if (!p.view || !s)
        return *error = QStringLiteral("session has no terminal"), false;
    const Overlay ov = m_overlays.value(slotKey(id, {}));
    if (ov.part || ov.page || ov.phone)
        return *error = ov.hidden ? QStringLiteral("overlay hidden") : QStringLiteral("overlay already open"), false;
    if (spec.value("pane").toString() == QLatin1String("right") && !s->splitVisible)
        return *error = QStringLiteral("pane not visible"), false;
    closeHud(id); // a second open replaces the first
    auto *hud = new Hud(p.view);
    connect(&hud->hideTimer, &QTimer::timeout, this, [this, id] { closeHud(id); });
    hud->apply(spec);
    m_huds.insert(id, hud);
    p.view->installEventFilter(this);
    p.view->setProperty("elisOverlayHost", id);
    hud->show();
    layoutOverlays(id);
    return true;
}

bool MainWindow::overlayCommand(const QString &cmd, const QString &id, const QJsonObject &args, QJsonObject *result, QString *error)
{
    const QString pane = args.value("pane").toString();
    const QString key = slotKey(id, pane);
    auto *hud = static_cast<Hud *>(m_huds.value(id).data());
    if (cmd == QLatin1String("session.overlay.open")) {
#ifdef ELIS_HAS_WEBENGINE
        if (args.contains("page"))
            return openPage(id, pane, args, result, error);
#endif
        QString cwd = args.value("cwd").toString();
        if (cwd.startsWith(QLatin1Char('~')))
            cwd = QDir::homePath() + cwd.mid(1);
        if (!cwd.isEmpty() && !QFileInfo(cwd).isDir())
            return *error = QStringLiteral("not a directory: %1").arg(cwd), false;
        return openOverlay(id, pane, args.value("command").toString(), cwd, args.value("sizePercent").toInt(), args.value("width").toDouble(),
                           args.value("height").toDouble(), args.value("color").toString(), args.value("wait").toBool(), {}, error);
    }
    const Session *session = m_store.session(id);
    const bool pageRow = pane.isEmpty() && session && !session->page.isEmpty(); // the page and the row end together
    if (cmd == QLatin1String("session.overlay.close")) {
        if (pageRow)
            m_store.removeSession(id);
        else if (m_overlays.contains(key))
            closeOverlay(key);
        else if (!(pane.isEmpty() && closeHud(id)))
            return *error = QStringLiteral("no overlay"), false;
        return true;
    }
#ifdef ELIS_HAS_WEBENGINE
    static const QStringList textPage{"session.overlay.search", "session.overlay.follow", "session.overlay.wrap", "session.overlay.changes",
                                      "session.overlay.files"}; // the dispatcher shaped their action
    if (cmd == QLatin1String("session.overlay.reload") || cmd == QLatin1String("session.overlay.navigate") || cmd == QLatin1String("session.overlay.submit")
        || textPage.contains(cmd)) {
        const Overlay ov = m_overlays.value(key);
        if (!ov.frame)
            return *error = QStringLiteral("no overlay"), false;
        auto *page = static_cast<PageOverlay *>(ov.page.data());
        if (ov.phone && cmd != "session.overlay.submit") {
            const QString action = cmd == "session.overlay.reload" ? (args.value("current").toBool() ? "reloadCurrent" : "reloadOriginal")
                                                                  : args.value("to").toString();
            if (textPage.contains(cmd) || !QStringList{"reloadCurrent", "reloadOriginal", "back", "forward", "browser"}.contains(action))
                return *error = QStringLiteral("unsupported on the phone"), false;
            return phonePage(key, ov, action) || (*error = QStringLiteral("page channel lost"), false);
        }
        if (!page && !ov.phone)
            return *error = QStringLiteral("the overlay is not an html page"), false;
        if (textPage.contains(cmd))
            return page->textCommand(args.value("action").toObject(), id, result, error);
        if (cmd == QLatin1String("session.overlay.reload")) {
            page->reload(args.value("current").toBool());
            return true;
        }
        if (cmd == QLatin1String("session.overlay.navigate"))
            return page->navigate(args.value("to").toString(), error);
        // the answer is recorded before the page closes, so the close's dismissal finds it settled
        char *raw = elis_page_outcome_submit(ov.pageID.toUtf8().constData(), args.value("value").toString().toUtf8().constData());
        elis_free(raw);
        pageRow ? m_store.removeSession(id) : closeOverlay(key);
        return true;
    }
    if (const Overlay ov = m_overlays.value(key); ov.page || ov.phone) {
        if (cmd == QLatin1String("session.overlay.result"))
            return *error = QStringLiteral("no overlay result: the slot holds an html page"), false;
        if (cmd == QLatin1String("session.overlay.text") || cmd == QLatin1String("session.overlay.copy"))
            return *error = QStringLiteral("no overlay to read: the slot holds an html page"), false;
    }
#endif
    if (cmd == QLatin1String("session.overlay.result")) {
        if (m_overlays.contains(key))
            return *error = QStringLiteral("overlay still running"), false;
        if (!m_overlayResults.contains(key))
            return *error = pane.isEmpty() && hud ? QStringLiteral("no overlay result: the slot holds a hud") : QStringLiteral("no overlay result"), false;
        result->insert("exitCode", m_overlayResults.value(key));
        return true;
    }
    if (cmd == QLatin1String("session.overlay.text")) {
        const Overlay ov = m_overlays.value(key);
        if (!ov.part)
            return *error = pane.isEmpty() && hud ? QStringLiteral("no overlay to read: the slot holds a hud") : QStringLiteral("no overlay"), false;
        QString text;
        QObject *ks = sessionOf(ov.part);
        if (!ks || !QMetaObject::invokeMethod(ks, "getAllDisplayedText", Q_RETURN_ARG(QString, text), Q_ARG(bool, true)))
            return *error = QStringLiteral("overlay not realized"), false;
        if (const int lines = args.value("lines").toInt(); lines > 0) {
            QStringList all = text.split(QLatin1Char('\n'));
            while (!all.isEmpty() && all.last().isEmpty())
                all.removeLast();
            text = all.mid(qMax(0, int(all.size()) - lines)).join(QLatin1Char('\n'));
        }
        result->insert("text", text);
        return true;
    }
    if (cmd == QLatin1String("session.overlay.copy")) {
        const Overlay ov = m_overlays.value(key);
        if (!ov.part)
            return *error = pane.isEmpty() && hud ? QStringLiteral("no overlay to read: the slot holds a hud") : QStringLiteral("no overlay"), false;
        QObject *ks = sessionOf(ov.part);
        if (!ks)
            return *error = QStringLiteral("overlay not realized"), false;
        const QString text = KonsolePrivate::selectedText(ks);
        if (text.isEmpty())
            return *error = QStringLiteral("no selection"), false;
        result->insert("text", text);
        return true;
    }
    if (cmd == QLatin1String("session.overlay.hide") || cmd == QLatin1String("session.overlay.show") || cmd == QLatin1String("session.overlay.toggle")) {
        QStringList keys;
        for (const QString &p : pane.isEmpty() ? QStringList{QString(), QStringLiteral("left"), QStringLiteral("right")} : QStringList{pane})
            if (m_overlays.contains(slotKey(id, p)) && !(p.isEmpty() && pageRow)) // a page row's page is not a cover to hide
                keys << slotKey(id, p);
        if (keys.isEmpty() && pageRow && cmd == QLatin1String("session.overlay.show"))
            return result->insert("text", QStringLiteral("shown")), true;
        if (keys.isEmpty())
            return *error = QStringLiteral("no overlay"), false;
        bool anyShown = false;
        for (const QString &k : keys)
            anyShown |= !m_overlays.value(k).hidden;
        const bool hide = cmd == QLatin1String("session.overlay.hide") || (cmd == QLatin1String("session.overlay.toggle") && anyShown);
        for (const QString &k : keys) {
            Overlay &ov = m_overlays[k];
            ov.hidden = hide;
#ifdef ELIS_HAS_WEBENGINE
            if (ov.phone)
                phonePage(k, ov, hide ? "hide" : "show");
#endif
            ov.frame->setVisible(!hide && !ov.phone); // the program keeps running underneath
        }
        if (id == m_store.selected)
            if (QWidget *front = coverWidget(id))
                front->setFocus();
        result->insert("text", hide ? QStringLiteral("hidden") : QStringLiteral("shown"));
        syncChrome();
        return true;
    }
    if (cmd == QLatin1String("session.overlay.resize")) {
        Overlay *ov = m_overlays.contains(slotKey(id, {})) ? &m_overlays[slotKey(id, {})] : nullptr;
        if (!ov && hud) {
            if (args.value("full").toBool())
                return *error = QStringLiteral("a hud is always floating: pass --size-percent, not --full"), false;
            QJsonObject spec = hud->spec;
            if (args.contains("sizePercent"))
                spec.insert("sizePercent", args.value("sizePercent"));
            hud->spec = spec; // a resize keeps the hide-after clock running
        } else if (!ov) {
            return *error = QStringLiteral("no overlay"), false;
        } else if (args.value("full").toBool()) {
            ov->sizePercent = 0;
            ov->width = ov->height = 0;
        } else {
            // points alone on a full overlay float it at the full percent on the other axis
            ov->sizePercent = args.contains("sizePercent") ? args.value("sizePercent").toInt() : ov->sizePercent > 0 ? ov->sizePercent : 100;
            if (args.contains("width"))
                ov->width = args.value("width").toDouble();
            if (args.contains("height"))
                ov->height = args.value("height").toDouble();
        }
#ifdef ELIS_HAS_WEBENGINE
        if (ov && ov->phone)
            phonePage(slotKey(id, {}), *ov, "resize");
#endif
        layoutOverlays(id);
        return true;
    }
    if (cmd == QLatin1String("session.hud.open"))
        return openHud(id, args, error);
    if (cmd == QLatin1String("session.hud.update")) {
        if (!hud)
            return *error = QStringLiteral("no hud"), false;
        QJsonObject spec = args; // replaces the whole spec; font size and background are fixed at open
        for (const char *fixed : {"fontSize", "color"})
            if (hud->spec.contains(QLatin1String(fixed)))
                spec.insert(QLatin1String(fixed), hud->spec.value(QLatin1String(fixed)));
        hud->apply(spec);
        layoutOverlays(id);
        return true;
    }
    if (cmd == QLatin1String("session.hud.close")) {
        if (!closeHud(id))
            return *error = QStringLiteral("no hud"), false;
        return true;
    }
    return *error = QStringLiteral("unknown command '%1'").arg(cmd), false;
}

QJsonObject MainWindow::sessionExtras(const QString &id) const
{
    QJsonObject out = controlExtras(id);
    const Overlay full = m_overlays.value(slotKey(id, {}));
    out.insert("overlay", bool(full.part || full.page || full.phone));
    if ((full.part || full.page || full.phone) && full.sizePercent > 0) {
        out.insert("overlaySizePercent", full.sizePercent);
        if (full.frame) {
            out.insert("overlayWidth", full.frame->width());
            out.insert("overlayHeight", full.frame->height());
        }
    }
    QJsonArray panes, hidden;
    if (full.hidden)
        hidden << QStringLiteral("session");
    for (const QString &pane : {QStringLiteral("left"), QStringLiteral("right")})
        if (const Overlay ov = m_overlays.value(slotKey(id, pane)); ov.part || ov.page || ov.phone) {
            panes << pane;
            if (ov.hidden)
                hidden << pane;
        }
    if (!panes.isEmpty())
        out.insert("paneOverlays", panes);
    if (!hidden.isEmpty())
        out.insert("hiddenOverlays", hidden);
    // the Mac's surfaces[]: an overlay over the session or the pane leaves it neither active nor visible
    const Session *s = const_cast<Store &>(m_store).session(id);
    const Panes p = m_panes.value(id);
    const bool covered = (full.part || full.page || full.phone) && !full.hidden;
    QJsonArray surfaces;
    bool zmx = true;
    for (const QString &kind : {QStringLiteral("left"), QStringLiteral("right")}) {
        const bool right = kind == QLatin1String("right");
        if (!s || !s->page.isEmpty() || (right && !s->hasSplit)) // a page row has no terminal
            continue;
        KParts::ReadOnlyPart *part = right ? p.right : p.main;
        const Overlay ov = m_overlays.value(slotKey(id, kind));
        const bool shown = !covered && !((ov.part || ov.page || ov.phone) && !ov.hidden) && (!right || s->splitVisible);
        const bool backed = part && !part->property("elisZmx").toString().isEmpty();
        zmx = zmx && backed;
        surfaces << Zmx::surface({{"id", QStringLiteral("surface:%1:%2").arg(id, kind)},
                                  {"kind", kind},
                                  {"active", shown && m_splitFocused.value(id) == right},
                                  {"visible", shown},
                                  {"backedByZmx", backed},
                                  {"paneID", part ? part->property("elisPaneId").toString() : QString()}});
    }
    out.insert("surfaces", surfaces);
#ifdef ELIS_HAS_WEBENGINE
    QJsonArray pages; // the Mac's htmlOverlays[]: the session-wide slot, then each pane's
    for (const QString &pane : {QString(), QStringLiteral("left"), QStringLiteral("right")})
        if (const Overlay ov = m_overlays.value(slotKey(id, pane)); ov.page || ov.phone) {
            QJsonObject node;
            if (ov.page) {
                node = static_cast<PageOverlay *>(ov.page.data())->readBack();
            } else {
                node = ov.flags;
                node.insert("phone", true);
                node.insert("id", ov.pageID);
                node.insert("zoom", PageOverlay::zoom());
                const QString kind = ov.source.value("kind").toString();
                if (kind == "text")
                    node.insert("text", QJsonObject{{"file", ov.source.value("path")}, {"line", ov.source.value("line")}, {"language", ov.source.value("language")}});
                else
                    node.insert(kind, ov.source.value(kind == "url" ? "url" : "path"));
                node.insert("cwd", ov.source.value("cwd"));
                node.insert("state", ov.phoneState.value("state").toString("loading"));
                for (const QString &field : QStringList{"title", "page", "error", "canGoBack", "canGoForward"})
                    node.insert(field, ov.phoneState.value(field));
            }
            if (!pane.isEmpty())
                node.insert("pane", pane);
            if (ov.hidden)
                node.insert("hidden", true);
            if (ov.clicked)
                node.insert("clicked", true);
            pages << node;
        }
    if (!pages.isEmpty())
        out.insert("htmlOverlays", pages);
#endif
    out.insert("backedByZmx", zmx && !surfaces.isEmpty());
    if (auto *hud = static_cast<Hud *>(m_huds.value(id).data())) {
        QJsonObject h = hud->spec;
        h.insert("spinner", h.value("spinner").toString(QStringLiteral("none")));
        h.insert("hideAfter", h.value("hideAfter").toDouble());
        h.insert("markdown", h.value("markdown").toBool());
        h.insert("sticky", h.value("sticky").toBool());
        h.insert("frame", h.value("frame").toBool(true));
        h.insert("backgroundColor", h.take("color"));
        if (h.value("backgroundColor").isNull())
            h.remove("backgroundColor");
        out.insert("hud", h);
    }
    return out;
}

void MainWindow::toggleOverlays()
{
    QJsonObject result;
    QString error;
    if (m_store.session(m_store.selected) && !overlayCommand(QStringLiteral("session.overlay.toggle"), m_store.selected, {}, &result, &error))
        statusBar()->showMessage(error, 2000);
}

bool MainWindow::hasHideableOverlay(const QString &id, bool *anyShown) const
{
    bool any = false;
    *anyShown = false;
    const Session *s = const_cast<Store &>(m_store).session(id);
    const bool row = s && !s->page.isEmpty(); // a page row's page is not a cover to hide
    for (const QString &pane : {QString(), QStringLiteral("left"), QStringLiteral("right")})
        if (const Overlay ov = m_overlays.value(slotKey(id, pane)); (ov.part || ov.page || ov.phone) && !(row && pane.isEmpty())) {
            any = true;
            *anyShown |= !ov.hidden;
        }
    return any;
}

void MainWindow::forgetOverlays(const QString &id)
{
    for (const QString &pane : {QString(), QStringLiteral("left"), QStringLiteral("right")}) {
        const Overlay ov = m_overlays.take(slotKey(id, pane));
        if (!ov.codeFile.isEmpty())
            QFile::remove(ov.codeFile);
#ifdef ELIS_HAS_WEBENGINE
        if (ov.phone)
            Store::bridge(elis_phone_page, {{"op", "close"}, {"id", ov.pageID}});
        if (!ov.pageID.isEmpty())
            elis_page_outcome_dismiss(ov.pageID.toUtf8().constData());
#endif
        m_overlayResults.remove(slotKey(id, pane));
    }
    m_huds.remove(id);
}
