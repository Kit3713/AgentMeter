#pragma once
#include "meter.h"
#include "fleet.h"
#include "testprofile.h"
#include <QLocalServer>
#include <QLocalSocket>

// No network listener. The agent client can only request aggregate rows from
// the current user's live dashboard. Never take a path or a command over IPC.
inline QString meterSocket()
{
    auto key = TestProfile::home();
#ifdef Q_OS_WIN
    if (TestProfile::active()) key = key.toCaseFolded();
#endif
    const auto id = QCryptographicHash::hash(key.toUtf8(),QCryptographicHash::Sha256);
    return (TestProfile::active() ? "agentmeter-test-" : "agentmeter-") + QString::fromLatin1(id.toHex().left(20));
}
inline bool validGroup(const QString &name)
{
    return QStringList{"providers","models","sessions","agents","helpers"}.contains(name);
}
inline bool serve(QLocalServer &server, const Snapshot &data, const QString &name = meterSocket(), std::function<void()> reveal = {})
{
    server.setSocketOptions(QLocalServer::UserAccessOption);
    if (!server.listen(name)) {
        if (server.serverError()!=QAbstractSocket::AddressInUseError) return false;
        QLocalSocket existing;
        existing.connectToServer(name);
        if (existing.waitForConnected(150) || existing.error()!=QLocalSocket::ConnectionRefusedError) return false;
        if (!QLocalServer::removeServer(name) || !server.listen(name)) return false;
    }
    QObject::connect(&server,&QLocalServer::newConnection,&server,[&server,&data,reveal]{
        while (auto socket = server.nextPendingConnection()) {
            socket->setReadBufferSize(2048);
            QTimer::singleShot(2000,socket,&QObject::deleteLater);
            QObject::connect(socket,&QLocalSocket::disconnected,socket,&QObject::deleteLater);
            auto send = [socket,&data,reveal] {
                if (!socket->canReadLine()) return;
                const auto document = QJsonDocument::fromJson(socket->readLine());
                if (!document.isObject()) { socket->disconnectFromServer(); return; }
                const auto request = document.object();
                const auto group = request["group"].toString();
                const auto span = request["minutes"].toInt();
                if (group=="showDashboard" && reveal) {
                    reveal();
                    socket->write(TestProfile::active() ? R"({"shown":true,"testProfile":true})" : R"({"shown":true})");
                } else if (!Engine::accessCheck({"summary"},true)) {
                    // This socket is also callable independently of the CLI.
                    socket->disconnectFromServer();
                    return;
                } else if (!TestProfile::interactive() && (group=="fleet" || group=="fleetModels" || group=="fleetSnapshot" || group=="fleetSnapshotModels") && Fleet::valid(request["filter"].toString()) &&
                    data.sampleSeconds>0 && data.sampleSeconds<=95 && data.now>0) {
                    auto report=Fleet::report(data,request["filter"].toString(),data.sampleSeconds,group.endsWith("Models"),group.startsWith("fleetSnapshot"),true);
                    if (TestProfile::active()) report["testProfile"] = true;
                    socket->write(QJsonDocument(report).toJson(QJsonDocument::Compact));
                } else if ((validGroup(group) || group=="attention") && span >= 0 && span <= 1500 && data.now) {
                    auto rows = data.json(group,request["filter"].toString(),span);
                    rows["liveDashboard"] = true;
                    if (TestProfile::active()) rows["testProfile"] = true;
                    socket->write(QJsonDocument(rows).toJson(QJsonDocument::Compact));
                }
                socket->disconnectFromServer();
            };
            QObject::connect(socket,&QLocalSocket::readyRead,socket,send);
            send();
        }
    });
    return true;
}

inline QJsonObject liveQuery(QString group, QString filter, int minutes, const QString &name = meterSocket())
{
    QLocalSocket socket;
    socket.connectToServer(name);
    if (!socket.waitForConnected(200)) return {};
    const QJsonObject request{{"group",group},{"filter",filter},{"minutes",minutes}};
    socket.write(QJsonDocument(request).toJson(QJsonDocument::Compact)+"\n");
    QByteArray response;
    QElapsedTimer elapsed;
    elapsed.start();
    while (elapsed.elapsed()<1500 && response.size()<16*1024*1024) {
        response += socket.readAll();
        if (socket.state()!=QLocalSocket::ConnectedState || !socket.waitForReadyRead(500)) break;
    }
    response += socket.readAll();
    const auto document = QJsonDocument::fromJson(response);
    if (!document.isObject() || document.object().value("testProfile").toBool() != TestProfile::active()) return {};
    return document.object();
}

// A sandbox may block local sockets. Cache only grouped counters, never raw events.
// A bounded snapshot is replaced atomically and rates carry their real sample time.
inline QString snapshotPath()
{
    return TestProfile::data()+"/desktop-summary.json";
}
inline bool saveSummary(const Snapshot &s, const QString &path = snapshotPath())
{
    QJsonObject data;
    for (const QString &group : {"providers","models","agents","sessions"}) {
        auto row = s.json(group);
        if (data.isEmpty()) data = row;
        else data[group] = row[group];
    }
    // Shortly after midnight a quiet review can be older than two minutes
    // and have no row today. Preserve only those otherwise missing rows.
    auto reviews=s.json("attention").value("attention").toObject();
    const auto recent=data.value("agents").toObject(), sessions=data.value("sessions").toObject();
    for (const auto &key : reviews.keys())
        if (recent.contains(key) || sessions.contains(key)) reviews.remove(key);
    if (!reviews.isEmpty()) data["quietReviews"]=reviews;
    if (TestProfile::active()) data["testProfile"] = true;
    const auto raw = QJsonDocument(data).toJson(QJsonDocument::Compact);
    if (raw.size()>4194304 || !QDir().mkpath(QFileInfo(path).absolutePath())) return false;
    QSaveFile file(path);
    if (!file.open(QIODevice::WriteOnly)) return false;
#ifndef Q_OS_WIN
    if (!file.setPermissions(QFileDevice::ReadOwner|QFileDevice::WriteOwner)) return false;
#endif
    return file.write(raw)==raw.size() && file.commit();
}

inline QJsonObject readSummary(QString group, QString filter, const QString &path = snapshotPath())
{
    QFile file(path);
    if ((!validGroup(group) && group!="attention") || !file.open(QIODevice::ReadOnly) || file.size()>4194304) return {};
    const auto document = QJsonDocument::fromJson(file.readAll());
    if (!document.isObject() || document.object().value("testProfile").toBool() != TestProfile::active()) return {};
    auto data = document.object();
    if (group=="attention" && data.contains("sessions") && data.contains("agents")) {
        auto rows=data["quietReviews"].toObject();
        const auto sessions=data["sessions"].toObject();
        for (auto i=sessions.begin();i!=sessions.end();++i) rows[i.key()]=i.value();
        auto recent=data["agents"].toObject();
        for (auto i=recent.begin();i!=recent.end();++i) rows[i.key()]=i.value();
        data[group]=rows;
    }
    data.remove("quietReviews");
    if (!data.contains(group)) return {};
    for (const QString &key : {"providers","models","agents","sessions"})
        if (key!=group) data.remove(key);
    auto items = data[group].toObject();
    for (const auto &key : items.keys()) {
        if (group=="attention" || group=="agents") {
            const auto row=items.value(key).toObject();
            const auto scope=group=="agents" ? QString("recent") : group;
            if (!Snapshot::inScope(scope,data.value("asOf").toInteger(),row) ||
                !Snapshot::matchesAgent(key,row,filter)) items.remove(key);
        } else if (!key.contains(filter,Qt::CaseInsensitive)) items.remove(key);
    }
    data[group] = items;
    data["liveDashboard"] = false;
    data["snapshotFallback"] = true;
    return data;
}
