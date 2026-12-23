#include "prices.h"
#include "live.h"
#include "fleet.h"
#include "limits.h"

int runQuery(int argc, char **argv)
{
    QCoreApplication app(argc,argv);
    QCommandLineParser parser;
    parser.setApplicationDescription("AgentMeter local usage today. Queries the open dashboard. No provider calls.");
    parser.addOption({"models","Include the top 24 model identifiers in a Fleet report."});
    parser.addOption({"report","Write a detailed aggregate report for Fleet.","host"});
    parser.addOption({"folder","Existing private reports directory.","path"});
    parser.addOption({"every","Keep reporting at intervals of 15-60 seconds.","seconds"});
    parser.addOption({"machines","Read Fleet reports from --folder as JSON."});
    parser.addOption({"prices","Print the effective offline token rate catalog in USD."});
    const auto help = parser.addHelpOption();
    parser.addOption({"json","Print today's local counters as JSON."});
    parser.addOption({"by","Group rows by providers, models, sessions or agents.","group","providers"});
    parser.addOption({"filter","Match part of a group label, case insensitive.","text"});
    parser.addOption({"minutes","Limit grouped values to N clock minutes today including the current minute.","N"});
    parser.addOption({"scan","Read eligible logs once if no running dashboard is available."});
    parser.addOption({"statusline","Read Claude Code status line JSON on stdin. Store quota fields only."});
    parser.addOption({"from","Scan local logs starting on this date (YYYY-MM-DD). Requires --scan.","date"});
    parser.addOption({"through","Last calendar day to include (YYYY-MM-DD). Requires --from.","date"});
    // Keep help/errors on the standard streams even on a headless Windows runner.
    const auto printHelp = [&](int status) {
        QTextStream(status ? stderr : stdout) << parser.helpText() << Qt::endl;
        return status;
    };
    if (!parser.parse(app.arguments())) {
        QTextStream(stderr) << parser.errorText() << Qt::endl;
        return printHelp(1);
    }
    if (parser.isSet(help)) return printHelp(0);
    if (parser.isSet("prices")) {
        const auto custom=Prices::read();
        QJsonObject d{{"fields",QJsonArray::fromStringList(Prices::fields)},{"rates",Prices::catalog(custom)},
          {"overrides",QJsonArray::fromStringList(custom.keys())},{"currency","USD"},{"perTokens",1000000}};
        QTextStream(stdout)<<QJsonDocument(d).toJson(QJsonDocument::Compact)<<Qt::endl;
        return 0;
    }
    if (parser.isSet("machines")) {
        const auto r=Fleet::read(parser.value("folder"));
        if (r.isEmpty()) return printHelp(1);
        QTextStream(stdout)<<QJsonDocument(r).toJson(QJsonDocument::Compact)<<Qt::endl;
        return 0;
    }
    if (parser.isSet("report")) {
        const auto name=parser.value("report"), path=parser.value("folder");
        const auto interval=parser.value("every").toInt();
        if (!Fleet::valid(name) || path.isEmpty() || !QDir(path).exists() ||
            (parser.isSet("every") && (interval<15 || interval>60))) return printHelp(1);
        Reader reader;
        auto scan=[&]{return reader.scan(QDir::homePath(),QSettings().value("local").toString(),!interval);};
        scan();
        QElapsedTimer timer; timer.start();
        QThread::sleep(1);
        do {
            auto s=scan();
            auto elapsed=timer.restart()/1000.;
            if (elapsed>0 && elapsed<=95 && !Fleet::write(path,Fleet::report(s,name,elapsed,parser.isSet("models")))) {
                QTextStream(stderr)<<"Unable to save Fleet report."<<Qt::endl;
                return 2;
            }
            if (interval) QThread::sleep(interval);
        } while (interval);
        return 0;
    }
    if (parser.isSet("statusline")) return Limits::statusLine();
    const auto from = QDate::fromString(parser.value("from"),Qt::ISODate);
    auto through = QDate::fromString(parser.value("through"),Qt::ISODate);
    if (!parser.isSet("through")) through = QDate::currentDate();
    if ((parser.isSet("from") || parser.isSet("through")) &&
        (!parser.isSet("scan") || parser.isSet("minutes") || !from.isValid() ||
          !through.isValid() || through<from || through>QDate::currentDate())) return printHelp(1);
    const auto group = parser.value("by");
    const auto span = parser.value("minutes").toInt();
    if (!parser.isSet("json") || !validGroup(group)
        || (parser.isSet("minutes") && (span<1 || span>1500))) return printHelp(1);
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
