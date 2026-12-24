#pragma once
#include "fleet.h"

namespace Hub {
struct Setup {
    QString host,os="linux",hub,peer;
    bool install=false,phone=false,share=false,link=false,windows=false,start=false;
    QString command() const {
        char text[8192]={};
        for (const auto &field:{host,os,hub,peer}) if (field.contains(QChar::Null)) return {};
        if (!valid(host) || !am_setup(text,sizeof(text),os.toUtf8(),host.toUtf8(),hub.toUtf8(),peer.toUtf8(),
                                      install,phone,share,link,windows,start)) return {};
        if (os!="windows") return QString::fromUtf8(text);
        QByteArray utf16;
        for (char c:QByteArray(text)) { utf16.append(c); utf16.append(char(0)); }
        return "powershell.exe -NoProfile -NonInteractive -EncodedCommand "+QString::fromLatin1(utf16.toBase64());
    }
    QString preview() const {
        QStringList lines{"SSH to "+host+" ("+os+")"};
        if (install) lines<<"Install AgentMeter " AM_VERSION " from GitHub for this user. Existing installations are preserved.";
        if (!peer.isEmpty()) lines<<"Register "+peer+" as "+(link?"an aggregator":"a reporter")+" on "+host+" using its own SSH access.";
        if (!hub.isEmpty()) {
            lines<<"Set aggregator name to "+hub+". Replace sharing settings.";
            if (phone) lines<<"Enable loopback phone feed and rotate its private path.";
            if (share) lines<<"Enable SSH export of local and direct reports.";
        }
        if (start) lines<<"Start fleet watch as a user service or login task.";
        lines<<"Verify the remote CLI. No SSH keys are copied.";
        return lines.join("\n");
    }
    QString apply(QString *phonePath=nullptr) const {
        const auto cmd=command();
        if (cmd.isEmpty()) return "Check aliases, system and sharing options.";
        auto args=arguments(QJsonObject{{"host",host},{"windows",os=="windows"}},phonePath!=nullptr);
        if (args.isEmpty()) return "Invalid host";
        if (!phonePath) args.last()=cmd;
        QProcess ssh;
        ssh.setStandardInputFile(QProcess::nullDevice());
        ssh.setStandardErrorFile(QProcess::nullDevice());
#ifdef Q_OS_WIN
        const auto exe=QDir::fromNativeSeparators(qEnvironmentVariable("SystemRoot"))+"/System32/OpenSSH/ssh.exe";
#else
        const QString exe="/usr/bin/ssh";
#endif
        ssh.start(exe,args);
        if (!ssh.waitForStarted(3000)) return "OpenSSH unavailable";
        QByteArray result;
        QElapsedTimer clock; clock.start();
        while (ssh.state()!=QProcess::NotRunning && clock.elapsed()<210000 && result.size()<=8192) {
            ssh.waitForReadyRead(250); result+=ssh.read(8193-result.size());
        }
        if (ssh.state()!=QProcess::NotRunning) { ssh.kill(); ssh.waitForFinished(1000); return "Timeout or oversized response"; }
        result+=ssh.read(8193-result.size());
        if (ssh.exitStatus()!=QProcess::NormalExit) return "SSH interrupted";
        switch (ssh.exitCode()) {
        case 0:
            if (phonePath) {
                auto path=QJsonDocument::fromJson(result).object().value("path").toString();
                static const QRegularExpression validPath("\\A/[a-f0-9]{32}/feed\\.json\\z");
                if (!validPath.match(path).hasMatch()) return "Invalid phone path";
                *phonePath=path; return {};
            }
            return result.trimmed()=="agentmeter-ok" ? QString() : QString("Unexpected response");
        case 41: return "AgentMeter CLI missing";
        case 42: return "Installation or service already exists. Nothing was overwritten.";
        case 43: return "Package checksum does not match.";
        case 44: return "Target OS or architecture does not match.";
        case 45: return "Check the installed version, names and remote fleet settings.";
        case 255: return "Check SSH access and trusted host key.";
        default: return "Setup failed. Check the published release, host compatibility and user permissions.";
        }
    }
    bool parse(QStringList args) {
        if (args.size()<4 || args[2]!="--os") return false;
        host=args[1]; os=args[3];
        QSet<QString> seen;
        for (int i=4;i<args.size();++i) {
            const auto flag=args[i];
            if (seen.contains(flag)) return false;
            seen.insert(flag);
            if (flag=="--install") install=true;
            else if (flag=="--phone") phone=true;
            else if (flag=="--share") share=true;
            else if (flag=="--windows") windows=true;
            else if (flag=="--start") start=true;
            else if (flag=="--hub") { hub=args.value(++i); if (hub.isEmpty()) return false; }
            else if (flag=="--link" || flag=="--add") {
                if (!peer.isEmpty()) return false;
                link=flag=="--link"; peer=args.value(++i); if (peer.isEmpty()) return false;
            } else if (flag!="--apply") return false;
        }
        return !command().isEmpty();
    }
};
}
