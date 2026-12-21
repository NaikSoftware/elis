#pragma once

#include <QString>

class QLocalSocket;
class QJsonObject;
class WindowLibrary;

// Upgrade a control connection to a presentation stream or a claimed page pipe.
namespace Presentation {
bool serve(WindowLibrary &library, QLocalSocket *socket, const QJsonObject &request);
void update(); // publishes what changed since the last call to the open streams
}
