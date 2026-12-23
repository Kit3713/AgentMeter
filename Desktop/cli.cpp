#include "live.h"
#include "limits.h"

int runQuery(int argc, char **argv)
{
    QCoreApplication app(argc,argv);
    QCommandLineParser parser;
    parser.setApplicationDescription("AgentMeter local usage today. Queries the open dashboard. No provider calls.");
    parser.addHelpOption();
    parser.addOption({"json","Print today's local counters as JSON."});
    parser.addOption({"by","Group rows by providers, models, sessions or agents.","group","providers"});
    parser.addOption({"filter","Match part of a group label, case insensitive.","text"});
    parser.addOption({"minutes","Limit grouped values to N clock minutes today including the current minute.","N"});
    parser.addOption({"scan","Read eligible logs once if no running dashboard is available."});
    parser.addOption({"statusline","Read Claude Code status line JSON on stdin. Store quota fields only."});
    parser.addOption({"from","Scan local logs starting on this date (YYYY-MM-DD). Requires --scan.","date"});
    parser.addOption({"through","Last calendar day to include (YYYY-MM-DD). Requires --from.","date"});
    parser.process(app);
    if (parser.isSet("statusline")) return Limits::statusLine();
    const auto from = QDate::fromString(parser.value("from"),Qt::ISODate);
    auto through = QDate::fromString(parser.value("through"),Qt::ISODate);
    if (!parser.isSet("through")) through = QDate::currentDate();
    if ((parser.isSet("from") || parser.isSet("through")) &&
        (!parser.isSet("scan") || parser.isSet("minutes") || !from.isValid() ||
          !through.isValid() || through<from || through>QDate::currentDate())) parser.showHelp(1);
    const auto group = parser.value("by");
    const auto span = parser.value("minutes").toInt();
    if (!parser.isSet("json") || !validGroup(group)
        || (parser.isSet("minutes") && (span<1 || span>1500))) parser.showHelp(1);
    auto result = from.isValid() ? QJsonObject() : liveQuery(group,parser.value("filter"),span);
    if (result.isEmpty() && !span && !parser.isSet("scan")) result = readSummary(group,parser.value("filter"));
    if (result.isEmpty() && parser.isSet("scan")) {
        const auto s = Reader(from,through).scan(QDir::homePath(),QSettings().value("local").toString(),true);
        result = s.json(group,parser.value("filter"),span);
        result["liveDashboard"] = false;
        if (from.isValid()) {
            result["period"] = result.take("today");
            result["from"] = from.toString(Qt::ISODate);
            result["through"] = through.toString(Qt::ISODate);
        }
    }
    if (result.isEmpty()) {
        QTextStream(stderr) << "Open AgentMeter Desktop or use --scan. A time filter requires the live connection or --scan." << Qt::endl;
        return 2;
    }
    const auto age = QDateTime::currentSecsSinceEpoch()-result["asOf"].toInteger();
    result["stale"] = age < -5 || age > 90;
    result["quotas"] = result["stale"].toBool() ? QJsonObject() :
        Limits::fresh(result["quotas"].toObject(),QDateTime::currentSecsSinceEpoch());
    QTextStream(stdout) << QJsonDocument(result).toJson(QJsonDocument::Compact) << Qt::endl;
    return result["stale"].toBool() || result["partial"].toBool() ? 2 : 0;
}

#ifdef METER_CONSOLE
int main(int argc, char **argv)
{
    QCoreApplication::setOrganizationName("AgentMeter");
    QCoreApplication::setApplicationName("AgentMeterDesktop");
    return runQuery(argc,argv);
}
#endif
