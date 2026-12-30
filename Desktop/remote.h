#pragma once
#include "fleet.h"

namespace Hub {
struct Setup {
    QString host,os="linux",hub,peer;
    bool install=false,phone=false,share=false,link=false,windows=false,start=false,history=false;

    QStringList arguments() const {
        QStringList args{"setup",host,"--os",os};
        if (install) args<<"--install";
        if (!hub.isEmpty()) args<<"--hub"<<hub;
        if (phone) args<<"--phone";
        if (share) args<<"--share";
        if (!peer.isEmpty()) args<<(link ? "--link" : "--add")<<peer;
        if (windows) args<<"--windows";
        if (start) args<<"--start";
        if (history) args<<"--history";
        return args;
    }
    QString preview() const { return command(arguments()).value("plan").toString(); }
    QString apply(QString *phonePath=nullptr) const {
        QStringList args;
        if (phonePath) {
            args<<"address"<<host;
            if (os=="windows") args<<"--windows";
        } else {
            args=arguments();
            args<<"--apply";
        }
        const auto result=command(args);
        if (result.contains("error")) return result.value("error").toString();
        if (phonePath) {
            *phonePath=result.value("path").toString();
            if (phonePath->isEmpty()) return "Phone address unavailable";
        } else if (!result.value("applied").toBool()) return "Remote setup failed";
        return {};
    }
};
}
