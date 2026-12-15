#pragma once

#include <QString>

class QLocalSocket;
class WindowLibrary;

// zmx.present: a remote viewer's stream of one session's status, context, layout and notifications.
namespace Presentation {
// takes over `socket` once its ok reply is written; the session id is the one zmx.present resolved
void adopt(WindowLibrary &library, QLocalSocket *socket, const QString &session);
void update(); // publishes what changed since the last call to the open streams
}
