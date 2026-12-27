#pragma once

#include <QtCore/QDir>
#include <QtCore/QStandardPaths>

// Set once by the real Qt entry points, before constructing a reader, window,
// settings object or IPC endpoint. Never infer test mode from HOME alone.
namespace TestProfile {
inline QString root;
inline bool dashboard = false;

bool initialize(bool interactive);
bool allowCommand(const QStringList &arguments);
inline bool active() { return !root.isEmpty(); }
inline bool interactive() { return dashboard; }
inline QString home() { return active() ? root : QDir::homePath(); }
inline QString data() {
    return active() ? root + "/data/qt"
                    : QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
}
}
