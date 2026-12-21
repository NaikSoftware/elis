// Terminal link clicks routed by ElisCore's LinkPolicy: a web link into a session page when Open links in says so,
// a markdown, picture, text or HTML file into its page kind, any other local path revealed. Qt WebEngine only.
#include "mainwindow.h"
#include "elis_bridge.h"
#include "konsoleprivate.h"
#include "pagecontent.h"
#include "pageoverlay.h"
#include "store.h"

#include <KParts/ReadOnlyPart>
#include <kde_terminal_interface.h>

#include <QDesktopServices>
#include <QDir>
#include <QFrame>
#include <QImageReader>
#include <QJsonArray>
#include <QLabel>
#include <QPushButton>
#include <QMouseEvent>
#include <QRegularExpression>
#include <QTimer>
#include <QVBoxLayout>

#include <memory>

// a file route's page and the open check it takes: {source, navigation, log?}; empty for any other route
static QJsonObject fileCheck(const QJsonObject &route)
{
    const QString kind = route.value("route").toString();
    if (!QStringList{"image", "markdown", "text", "document"}.contains(kind))
        return {};
    QJsonObject page{{"kind", kind}, {"path", route.value("path")}};
    if (route.contains("line"))
        page.insert("line", route.value("line"));
    QJsonObject check{{"source", page}, {"navigation", kind == QLatin1String("markdown")}}; // a clicked markdown file asks for its links
    if (route.contains("log"))
        check.insert("log", route.value("log"));
    return check;
}

QString konsoleFileLink(QString text)
{
    // as Konsole's FileFilter and FileFilterHotSpot read it: quotes and a ctest "[" off, then path(123)] or
    // path:123[:45][:text] as path:line[:column], which LinkPolicy splits as libghostty's links
    if (text.size() > 1 && text.startsWith(QLatin1Char('\'')) && text.endsWith(QLatin1Char('\'')))
        text = text.mid(1, text.size() - 2);
    if (text.startsWith(QLatin1String("[/")))
        text.remove(0, 1);
    static const QRegularExpression suffix(QStringLiteral(R"([:\(](\d+)(?:\)\])?(?::(\d+):?|:[^\d]*)?$)"));
    if (const QRegularExpressionMatch m = suffix.match(text); m.hasMatch())
        return text.left(m.capturedStart(0)) + QLatin1Char(':') + m.captured(1) + (m.captured(2).isEmpty() ? QString() : QLatin1Char(':') + m.captured(2));
    if (text.endsWith(QLatin1Char(':')))
        text.chop(1);
    return text;
}

namespace {
QImage thumbnail(const QString &path)
{
    const QFileInfo file(path);
    if (!file.isFile() || file.size() > 32 * 1024 * 1024)
        return {};
    QImageReader reader(path, file.suffix().toLower().toLatin1());
    reader.setAutoDetectImageFormat(false);
    reader.setAutoTransform(true);
    const QSize size = reader.size();
    if (size.isEmpty() || qint64(size.width()) * size.height() > 64000000)
        return {};
    if (size.width() > 640 || size.height() > 640)
        reader.setScaledSize(size.scaled(640, 640, Qt::KeepAspectRatio));
    return reader.read();
}

// A chat can print a literal path that isn't a Konsole file link, e.g. inline code
// or a filename in quotes. Inspect the row without changing selection or scrollback.
QString displayedPath(QWidget *display, QObject *session, QPoint at)
{
    const QPoint cell = KonsolePrivate::cellAt(display, at);
    QStringList lines;
    if (!session || cell.y() < 0 || !QMetaObject::invokeMethod(session, "getAllDisplayedTextList", Q_RETURN_ARG(QStringList, lines), Q_ARG(bool, true)))
        return {};
    const QString line = lines.value(cell.y());
    static const QRegularExpression paths(
        QStringLiteral(R"re((["'\x60])([^"'\x60]+?\.(?:png|jpe?g|gif|webp))\1)re"
                       R"re(|(?:^|[\s(\[<])([^\s\x60<>"']+?\.(?:png|jpe?g|gif|webp))(?=$|[\s.,:;!?\])>]))re"),
        QRegularExpression::CaseInsensitiveOption);
    auto matches = paths.globalMatch(line);
    while (matches.hasNext()) {
        const auto match = matches.next();
        const int group = match.hasCaptured(2) ? 2 : 3;
        if (cell.x() < match.capturedStart(group) || cell.x() >= match.capturedEnd(group))
            continue;
        const QString path = match.captured(group);
        if (path.startsWith(QLatin1String("file:///")))
            return QUrl(path).toLocalFile();
        if (!path.contains(QLatin1String("://")))
            return path;
    }
    return {};
}

// A child of the display stays in its pane and leaves keyboard focus with the agent.
class ImagePreview final : public QFrame
{
public:
    ImagePreview(QWidget *display, KParts::ReadOnlyPart *part, QObject *session) : QFrame(display), m_part(part), m_session(session)
    {
        hide();
        setObjectName(QStringLiteral("agentImagePreview"));
        setAutoFillBackground(true);
        setFrameShape(QFrame::StyledPanel);
        setCursor(Qt::ArrowCursor);
        auto *layout = new QVBoxLayout(this);
        layout->setContentsMargins(8, 8, 8, 8);
        m_image = new QLabel;
        m_image->setAlignment(Qt::AlignCenter);
        layout->addWidget(m_image);
        auto *open = new QPushButton(tr("Open"));
        open->setFocusPolicy(Qt::NoFocus);
        layout->addWidget(open);
        connect(open, &QPushButton::clicked, this, [this] {
            const QUrl url = QUrl::fromLocalFile(m_path);
            dismiss();
            if (PageOverlay::openExternally)
                PageOverlay::openExternally(url);
            else
                QDesktopServices::openUrl(url);
        });
        m_delay.setSingleShot(true);
        connect(&m_delay, &QTimer::timeout, this, [this] { load(); });
        connect(&m_check, &QTimer::timeout, this, [this] {
            // A streaming reply can scroll the path away under a stationary mouse.
            const QPoint cursor = parentWidget()->mapFromGlobal(QCursor::pos());
            if (!overPreview(cursor) || link(m_at) != m_link)
                dismiss();
        });
        display->setMouseTracking(true);
        display->installEventFilter(this);
    }

private:
    QString link(QPoint at) const
    {
        int type = 0;
        const QString raw = KonsolePrivate::linkAt(parentWidget(), at, false, &type);
        if (type == KonsolePrivate::Link && raw.startsWith(QLatin1String("file:///")))
            return QUrl(raw).toLocalFile();
        if (type == KonsolePrivate::Link || type == KonsolePrivate::EMailAddress)
            return {};
        const QString printed = displayedPath(parentWidget(), m_session, at);
        return printed.isEmpty() && type == KonsolePrivate::File ? raw : printed;
    }

    bool overPreview(QPoint at) const
    {
        // Keep the gap to the button traversable, even over the display's child widgets.
        return geometry().adjusted(0, -10, 0, 10).contains(at) || (parentWidget()->rect().contains(at) && link(at) == m_link);
    }

    void dismiss()
    {
        ++m_generation;
        m_delay.stop();
        m_check.stop();
        m_link.clear();
        hide();
    }

    bool eventFilter(QObject *, QEvent *event) override
    {
        switch (event->type()) {
        case QEvent::MouseMove: {
            auto *mouse = static_cast<QMouseEvent *>(event);
            const QPoint at = mouse->position().toPoint();
            if (!mouse->buttons()) {
                if (isVisible() && overPreview(at))
                    break;
                if (at == m_at && (m_delay.isActive() || !m_link.isEmpty()))
                    break;
            }
            dismiss();
            if (!mouse->buttons()) {
                m_at = at;
                m_delay.start(175); // before Konsole starts its own thumbnail job at 250 ms
            }
            break;
        }
        case QEvent::ToolTip:
            return isVisible() || !m_link.isEmpty();
        case QEvent::MouseButtonPress:
        case QEvent::KeyPress:
        case QEvent::Wheel:
        case QEvent::WindowDeactivate:
        case QEvent::Hide:
        case QEvent::Resize:
        case QEvent::Leave:
            dismiss();
            break;
        default:
            break;
        }
        return false;
    }

    void load()
    {
        const QString raw = link(m_at);
        static const QRegularExpression image(QStringLiteral(R"(\.(png|jpe?g|gif|webp)(?::\d+(?::\d+)?)?$)"), QRegularExpression::CaseInsensitiveOption);
        QString path = konsoleFileLink(raw);
        const auto match = image.match(path);
        if (!match.hasMatch() || !m_part)
            return;
        path.truncate(match.capturedEnd(1));
        if (path.startsWith(QLatin1String("~/")))
            path = QDir::homePath() + path.mid(1);
        if (QDir::isRelativePath(path)) {
            QString cwd = m_part->property("elisAgentCwd").toString();
            if (cwd.isEmpty())
                cwd = qobject_cast<TerminalInterface *>(m_part.data())->currentWorkingDirectory();
            if (!QDir::isAbsolutePath(cwd))
                return;
            path = QDir(cwd).filePath(path);
        }
        KonsolePrivate::stopFileThumbnail(parentWidget());
        m_link = raw;
        auto result = std::make_shared<QImage>();
        offThread(this, [path, result] {
            *result = thumbnail(path);
            return QJsonObject();
        }, [this, path, result, generation = m_generation](const QJsonObject &) {
            if (generation != m_generation)
                return;
            if (result->isNull() || link(m_at) != m_link)
                return dismiss();
            const QSize room = parentWidget()->size();
            const bool below = m_at.y() < room.height() / 2;
            const QSize bounds(qMin(320, room.width() - 24), qMin(240, (below ? room.height() - m_at.y() : m_at.y()) - 80));
            if (bounds.width() < 100 || bounds.height() < 32)
                return dismiss();
            m_path = path;
            QPixmap pixmap = QPixmap::fromImage(*result);
            if (pixmap.width() > bounds.width() || pixmap.height() > bounds.height())
                pixmap = pixmap.scaled(bounds, Qt::KeepAspectRatio, Qt::SmoothTransformation);
            m_image->setPixmap(pixmap);
            adjustSize();
            move(qBound(0, m_at.x() - width() / 2, qMax(0, room.width() - width())), below ? m_at.y() + 8 : m_at.y() - height() - 8);
            show();
            raise();
            m_check.start(300);
        });
    }

    QPointer<KParts::ReadOnlyPart> m_part;
    QPointer<QObject> m_session;
    QLabel *m_image;
    QTimer m_delay, m_check;
    QPoint m_at;
    QString m_link, m_path;
    quint64 m_generation = 0;
};
}

void MainWindow::setAgentImagePreview(KParts::ReadOnlyPart *part, bool enabled)
{
    if (!part || part->property("elisImageHover").toBool() == enabled)
        return;
    if (QWidget *display = terminalDisplay(part)) {
        part->setProperty("elisImageHover", enabled);
        if (enabled)
            new ImagePreview(display, part, sessionOf(part));
        else
            delete display->findChild<QFrame *>(QStringLiteral("agentImagePreview"));
    }
}

Qt::KeyboardModifiers MainWindow::linkClick(QWidget *display, QMouseEvent *mouse, Qt::KeyboardModifiers effective, bool tracking)
{
    const bool release = mouse->type() == QEvent::MouseButtonRelease;
    // Konsole starts a drag on an Alt press over a link, and Ctrl+Alt is its column selection: the reveal chord keeps neither
    const auto isLink = [](int type) { return type == KonsolePrivate::File || type == KonsolePrivate::Link || type == KonsolePrivate::EMailAddress; };
    if (!release && (effective & Qt::ControlModifier) && (effective & Qt::AltModifier)) {
        int type = 0;
        KonsolePrivate::linkAt(display, mouse->position().toPoint(), !tracking, &type);
        return isLink(type) ? effective & ~Qt::AltModifier : effective;
    }
    if (!release || !(effective & Qt::ControlModifier))
        return effective;
    int type = 0;
    const QString raw = KonsolePrivate::linkAt(display, mouse->position().toPoint(), !tracking, &type);
    if (raw.isEmpty()) // none here, or an escape-sequence link Konsole opens itself
        return effective;
    QString id;
    bool overlay = false;
    KParts::ReadOnlyPart *clicked = partOf(display, &id, &overlay);
    if (!clicked || !m_store.session(id))
        return effective;
    if (QObject *ks = sessionOf(clicked); ks && !KonsolePrivate::selectedText(ks).isEmpty())
        return effective; // Konsole opens nothing over a selection either
    // the folder Konsole matched a relative file name in
    const QString cwd = qobject_cast<TerminalInterface *>(clicked)->currentWorkingDirectory();
    QString link = raw;
    if (type == KonsolePrivate::Link && !link.contains(QLatin1String("://")))
        link.prepend(QLatin1String("https://")); // Konsole's own completion of www.example.com
    else if (type == KonsolePrivate::EMailAddress)
        link.prepend(QLatin1String("mailto:"));
    else if (type == KonsolePrivate::File) {
        link = konsoleFileLink(link);
        // Konsole underlines a relative name only when it is in the pane's folder, as libghostty resolves one
        if (!link.startsWith(QLatin1Char('/')) && !link.startsWith(QLatin1Char('~')))
            link = cwd + QLatin1Char('/') + link;
    }
    QJsonArray mods{QStringLiteral("command")}; // Ctrl plays the Mac's ⌘ for a link
    if (effective & Qt::ShiftModifier)
        mods << QStringLiteral("shift");
    if (effective & Qt::AltModifier)
        mods << QStringLiteral("option");
    const QByteArray request = compactJson({{"raw", link},
                                            {"mode", m_store.settings.linkOpenMode},
                                            {"origin", overlay ? "overlay" : "pane"},
                                            {"session", "00000000-0000-0000-0000-000000000000"}, // a route names no Linux id
                                            {"cwd", overlay ? QString() : cwd},
                                            {"modifiers", mods},
                                            {"captured", tracking}});
    if (type != KonsolePrivate::File) {
        // a web link names no file to stat: routed now, so a link Elis does not follow stays Konsole's
        const QJsonObject route = bridgeReply(elis_link_route(request.constData()));
        if (const QString kind = route.value("route").toString(); kind == QLatin1String("ignore") || kind == QLatin1String("session"))
            return effective;
        QTimer::singleShot(0, this, [this, id, route] { followLink(id, route); });
        return effective & ~Qt::ControlModifier;
    }
    // a file's route stats the files it may name, and its page reads it, so both run off the GUI thread
    offThread(this,
              [request] {
                  QJsonObject route = bridgeReply(elis_link_route(request.constData()));
                  if (const QJsonObject check = fileCheck(route); !check.isEmpty())
                      route.insert("checked", bridgeReply(elis_page_open_check(compactJson(check).constData())));
                  return route;
              },
              [this, id](const QJsonObject &route) { followLink(id, route); });
    return effective & ~Qt::ControlModifier; // Konsole's own open stays out of it
}

bool MainWindow::releaseHiddenClickedPage(const QString &id)
{
    const QString key = id + QStringLiteral("|session");
    const Overlay ov = m_overlays.value(key);
    if (ov.pageID.isEmpty() || !ov.hidden || !ov.clicked)
        return false;
    closeOverlay(key);
    return true;
}

void MainWindow::followLink(const QString &id, const QJsonObject &route)
{
    auto open = PageOverlay::openExternally ? PageOverlay::openExternally : [](const QUrl &u) { QDesktopServices::openUrl(u); };
    const QString kind = route.value("route").toString(), path = route.value("path").toString();
    const QUrl url(route.value("url").toString());
    auto reveal = [&] { PageOverlay::reveal(path); };
    if (kind == QLatin1String("browser"))
        return open(url);
    if (kind == QLatin1String("reveal"))
        return reveal();
    const bool web = kind == QLatin1String("overlay");
    if (!web && !QStringList{"image", "markdown", "text", "document"}.contains(kind))
        return; // a session link names a Mac's UUID, never a Linux row
    const auto fallback = [&] { web ? open(url) : reveal(); };
    // a HUD the open would close for good
    if (!m_store.session(id) || m_huds.value(id))
        return fallback();
    QJsonObject args{{"clicked", true}};
    if (route.contains("sizePercent"))
        args.insert("sizePercent", route.value("sizePercent"));
    if (web) {
        args.insert("page", QJsonObject{{"kind", "url"}, {"url", url.toString()}});
        for (const char *flag : {"browse", "javascript", "navigation", "persistent"})
            args.insert(QLatin1String(flag), true);
        if (!PageOverlay::persistentStoreFailure().isEmpty())
            return fallback(); // refused before it could replace a hidden page
    } else {
        const QJsonObject check = fileCheck(route);
        args.insert("page", check.value("source"));
        args.insert("navigation", check.value("navigation"));
        if (route.contains("log"))
            args.insert("pageLog", route.value("log"));
        if (!route.value("checked").toObject().value("ok").toBool())
            return fallback();
        args.insert("checked", route.value("checked")); // read on the worker, so openPage does not read the file again
    }
    releaseHiddenClickedPage(id); // after every check that could still refuse, so a refused click keeps the old page
    QJsonObject result;
    QString error;
    if (!openPage(id, {}, args, &result, &error))
        fallback();
}
