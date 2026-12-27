#include "hub.h"
#include "engine.h"
#include "claudeconnection.h"
#include "live.h"
#include "resourcequery.h"
#include "fleet.h"
#include "limits.h"
#include "testprofile.h"

int runQuery(int argc, char **argv)
{
    if (!TestProfile::initialize(false)) {
        QTextStream(stderr) << "Invalid isolated test profile." << Qt::endl;
        return 2;
    }
    QCoreApplication app(argc,argv);
    const auto requested = app.arguments().mid(1);
    if (!TestProfile::allowCommand(requested)) {
        QTextStream(stderr) << "This action is disabled in an isolated test profile." << Qt::endl;
        return 2;
    }
    if (QStringList{"impact","disk","diagnose"}.contains(requested.value(0))) return resourceQuery(requested);
    if (requested.isEmpty()) return Engine::command({"summary"});
    if (requested.value(0)=="help" && (requested.size()==1 || requested.at(1).startsWith('-')))
        return Engine::command(requested);
    if (QStringList{"-h","--help"}.contains(requested.value(0)) && requested.contains("--json"))
        return Engine::command(requested);
    if (Engine::handles(requested)) return Engine::command(requested);
    if (app.arguments().value(1)=="local") {
        const auto args=app.arguments().mid(2);
        QSettings settings;
        if (args.size()==2 && args[0]=="--folder") {
            const auto dir=QFileInfo(args[1]);
            if (args[1].isEmpty() || !dir.isDir() || !dir.isReadable() || dir.canonicalFilePath().isEmpty() ||
                QDir(dir.canonicalFilePath()).isRoot() || dir.canonicalFilePath()==QFileInfo(QDir::homePath()).canonicalFilePath()) {
                QTextStream(stderr)<<"Choose a readable, dedicated local usage directory."<<Qt::endl;
                return 1;
            }
            settings.setValue("local",dir.canonicalFilePath());
        } else if (args==QStringList{"--disconnect"}) settings.remove("local");
        else if (args!=QStringList{"--status"}) {
            QTextStream(stderr)<<"agentmeter local --folder DIR | --status | --disconnect"<<Qt::endl;
            return args==QStringList{"--help"} ? 0 : 1;
        }
        settings.sync();
        if (settings.status()!=QSettings::NoError) return 2;
        const auto path=settings.value("local").toString();
        QTextStream(stdout)<<QJsonDocument(QJsonObject{{"configured",!path.isEmpty()},
            {"readable",!path.isEmpty() && QFileInfo(path).isDir() && QFileInfo(path).isReadable()}}).toJson(QJsonDocument::Compact)<<Qt::endl;
        return 0;
    }
    if (app.arguments().value(1)=="fleet") return Hub::cli(app.arguments().mid(2));
    QCommandLineParser parser;
    parser.setApplicationDescription("AgentMeter local usage today. Shared commands include index, query, models, tps, analytics, tree, incidents, lab, and finance. Try agentmeter query --help. Configure local models with local --folder DIR. Use savings [--fleet], disk, impact or diagnose with --json for live measurements. Try impact --by provider --sort write. Use accounts --help for multiple profiles. Use helpers --json for a short Claude breakdown. See wait --help for quiet quota notifications. Queries the open dashboard. Use fleet --help for cached machine queries and SSH setup.");
    parser.addOption({"snapshot","Include numeric agent, usage, process and quota details on stdout."});
    parser.addOption({"models","Include the top 24 model identifiers in a Fleet report."});
    parser.addOption({"report","Print one Fleet JSON report or write to --folder. Also accepts report --name HOST --details.","host"});
    parser.addOption({"folder","Existing private reports directory.","path"});
    parser.addOption({"every","Keep reporting at intervals of 15-60 seconds.","seconds"});
    parser.addOption({"history","Include up to 60 minute samples of resource use in --report."});
    parser.addOption({"machines","Read Fleet reports from --folder as JSON."});
    parser.addOption({"prices","Print the effective offline token rate catalog in USD."});
    parser.addOption({"version","Print AgentMeter version and exit."});
    parser.addOption({"tree","Return recognized AI process ancestry with --json."});
    parser.addOption({"pid","Restrict --tree to a recognized root PID.","PID"});
    parser.addOption({"compact","Return just the requested group, tree or fleet summary plus status."});
    const auto help = parser.addHelpOption();
    parser.addOption({"json","Print today's local counters as JSON."});
    parser.addOption({"by","Group rows by providers, models, sessions, agents or helpers (Claude parent split including unattributed).","group","providers"});
    parser.addOption({"left","Compare two exact group keys with --by models --right KEY --json.","key"});
    parser.addOption({"right","Baseline model group. Differences are left minus right.","key"});
    parser.addOption({"view","With --by agents, show recent, running, today or attention.","scope","recent"});
    parser.addOption({"filter","Match part of a group label, case insensitive.","text"});
    parser.addOption({"minutes","Limit grouped values to N clock minutes today including the current minute.","N"});
    parser.addOption({"scan","Read eligible logs once if no running dashboard is available."});
    parser.addOption({"claude-connection","Inspect or change your personal Claude Code status line. Preserves custom commands.","status|connect|disconnect"});
    parser.addOption({"account","Claude profile for --statusline or --claude-connection.","key"});
    parser.addOption({"statusline","Read Claude Code status line JSON on stdin. Store quota fields only."});
    parser.addOption({"from","Scan local logs starting on this date (YYYY-MM-DD). Requires --scan.","date"});
    parser.addOption({"through","Last calendar day to include (YYYY-MM-DD). Requires --from.","date"});
    // Keep help/errors on the standard streams even on a headless Windows runner.
    const auto printHelp = [&](int status) {
        QTextStream(status ? stderr : stdout) << parser.helpText() << Qt::endl;
        return status;
    };
    // Match the native Swift reporter over SSH and keep existing Qt flags working.
    auto arguments=app.arguments();
    if (arguments.value(1)=="statusline") arguments[1]="--statusline";
    if (arguments.value(1)=="report") {
        if (arguments.size()<4 || arguments[2]!="--name" || !Fleet::valid(arguments[3])) return printHelp(1);
        arguments.removeAt(1);
        arguments[1]="--report";
        arguments.removeAll("--details");
    }
    if (!parser.parse(arguments)) {
        QTextStream(stderr) << parser.errorText() << Qt::endl;
        return printHelp(1);
    }
    if (parser.isSet(help)) return printHelp(0);
    int profile=1;
    if (parser.isSet("account") && !parser.isSet("claude-connection") && !parser.isSet("statusline")) return printHelp(1);
    if (parser.isSet("claude-connection") || parser.isSet("statusline")) {
        const auto list=Accounts::load();
        if (list.isEmpty()) return 1;
        if (parser.isSet("account")) profile=Accounts::find(list,parser.value("account"));
        else if (qEnvironmentVariableIsSet("CLAUDE_CONFIG_DIR")) {
            profile=-1;
            const auto root=QDir::fromNativeSeparators(qEnvironmentVariable("CLAUDE_CONFIG_DIR"));
            if (!QDir::isAbsolutePath(root)) return 1;
            const QFileInfo path(QDir(root).filePath("projects"));
            const auto canonical=path.canonicalFilePath();
            for (int i=1;i<list.size();++i) {
                if (list[i].kind!=1) continue;
                const auto folder=QDir::cleanPath(list[i].folder);
                if (folder==QDir::cleanPath(path.filePath()) ||
                    (!canonical.isEmpty() && QFileInfo(folder).canonicalFilePath()==canonical)) profile=i;
            }
        }
        if (profile<0 || list[profile].kind!=1) return 1;
    }
    if (parser.isSet("claude-connection")) {
        const auto action=parser.value("claude-connection");
        if (!QStringList{"status","connect","disconnect"}.contains(action) ||
            parser.optionNames().size()!=(parser.isSet("account")?2:1) || !parser.positionalArguments().isEmpty()) return printHelp(1);
        auto result=ClaudeConnection::status(action,profile);
        QTextStream(stdout)<<QJsonDocument(result).toJson(QJsonDocument::Compact)<<Qt::endl;
        if (action=="status") return 0;
        return result["configuration"]==(action=="connect" ? "configured" : "off") ? 0 : 2;
    }
    const bool snapshot=parser.isSet("snapshot");
    if (snapshot && (!parser.isSet("report") || parser.isSet("folder"))) return printHelp(1);
    if (parser.isSet("history") && !parser.isSet("report")) return printHelp(1);
    const auto view=parser.value("view");
    if (parser.isSet("view")) {
        if (parser.value("by")!="agents" || !QStringList{"running","attention","recent","today"}.contains(view)) return printHelp(1);
        for (const auto &opt : {"from","through","machines","report","statusline","prices","tree","version"})
            if (parser.isSet(opt)) return printHelp(1);
    }
    const bool pair=parser.isSet("left") || parser.isSet("right");
    const auto left=parser.value("left"), right=parser.value("right");
    if (pair) {
        if (left.isEmpty() || right.isEmpty() || left==right || parser.value("by")!="models" ||
            !parser.isSet("json")) return printHelp(1);
        for (const auto &option : {"machines","report","statusline","prices","version","tree","filter"})
            if (parser.isSet(option)) return printHelp(1);
    }
    if (parser.isSet("version")) {
        if (parser.isSet("json")) {
            const QJsonObject v{{"version",AM_VERSION},{"schema",1},{"client","qt"}};
            QTextStream(stdout)<<QJsonDocument(v).toJson(QJsonDocument::Compact)<<Qt::endl;
        } else QTextStream(stdout)<<"AgentMeter "<<AM_VERSION<<Qt::endl;
        return 0;
    }
    if (parser.isSet("pid") && (!parser.isSet("tree") || parser.value("pid").toLongLong()<=0)) return printHelp(1);
    if (parser.isSet("tree") && (parser.isSet("by") || parser.isSet("minutes") || parser.isSet("from")
        || parser.isSet("filter") || !parser.isSet("json") || parser.isSet("machines"))) return printHelp(1);
    if (parser.isSet("prices")) return Engine::command({"prices","--json"});
    if (parser.isSet("machines")) {
        auto r=parser.isSet("folder") ? Fleet::read(parser.value("folder")) : Hub::inventory();
        if (parser.isSet("compact")) r.remove("machines");
        if (r.isEmpty()) return printHelp(1);
        QTextStream(stdout)<<QJsonDocument(r).toJson(QJsonDocument::Compact)<<Qt::endl;
        return 0;
    }
    if (parser.isSet("report")) {
        const auto name=parser.value("report"), path=parser.value("folder");
        const auto interval=parser.value("every").toInt();
        if (!Fleet::valid(name) || (parser.isSet("folder") && (path.isEmpty() || !QDir(path).exists())) ||
            (path.isEmpty() && parser.isSet("every")) ||
            (parser.isSet("every") && (interval<15 || interval>60))) return printHelp(1);
        auto deliver=[&](const QJsonObject &payload) {
            if (payload.isEmpty()) return false;
            if (!path.isEmpty()) return Fleet::write(path,payload);
            const auto bytes=QJsonDocument(payload).toJson(QJsonDocument::Compact);
            if (bytes.size()>(snapshot ? 524288 : 16384)) return false;
            QTextStream(stdout)<<QString::fromUtf8(bytes)<<Qt::endl;
            return true;
        };
        // Short-lived remote pollers should reuse an open dashboard without rescanning logs.
        if (!interval && !parser.isSet("history")) {
            auto group=QString(snapshot?"fleetSnapshot":"fleet")+(parser.isSet("models")?"Models":"");
            auto result=liveQuery(group,name,0);
            const auto readings=result.value("readings");
            const auto age=QDateTime::currentSecsSinceEpoch()-result.value("timestamp").toInteger();
            qint64 tokens=0,agents=0;
            if (result.value("id")==name && age>=-5 && age<90 && (!snapshot || readings.isObject()) && Fleet::decode(result,tokens,agents,snapshot)) {
                return deliver(result) ? 0 : 2;
            }
        }
        Reader reader;
        QJsonArray history;
        auto scan=[&]{return reader.scan(QDir::homePath(),QSettings().value("local").toString(),!interval);};
        reader.warmUp();
        QThread::sleep(1);
        do {
            auto s=scan();
            auto elapsed=s.sampleSeconds;
            auto report=Fleet::report(s,name,elapsed,parser.isSet("models"),snapshot);
            if (elapsed>0 && elapsed<=95 && parser.isSet("history")) Fleet::includeHistory(report,history);
            if (elapsed<=0 || elapsed>95 || !deliver(report)) {
                QTextStream(stderr)<<"Unable to save Fleet report."<<Qt::endl;
                return 2;
            }
            if (interval) QThread::sleep(interval);
        } while (interval);
        return 0;
    }
    if (parser.isSet("statusline")) return Limits::statusLine(profile);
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
    const QString request=view=="attention" ? "attention" : view=="today" ? "sessions" : group;
    const QString filter=group=="agents" ? QString() : parser.value("filter");
    auto result = from.isValid() ? QJsonObject() : liveQuery(request,filter,span);
    if (result.isEmpty() && !span && !parser.isSet("scan")) result = readSummary(request,filter);
    if (result.isEmpty() && parser.isSet("scan")) {
        Reader reader(from,through);
        if (parser.isSet("tree")) { reader.warmUp(); QThread::msleep(700); }
        const auto s = reader.scan(QDir::homePath(),QSettings().value("local").toString(),true);
        result = s.json(request,filter,span);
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
    if (group=="agents") {
        if (view=="attention" && !result.contains("agentReviewVersion")) {
            QTextStream(stderr)<<"Update the dashboard or use --scan for attention checks."<<Qt::endl;
            return 2;
        }
        auto rows=result.take(request).toObject();
        for (const auto &key : rows.keys()) {
            const auto row=rows.value(key).toObject();
            if ((view=="attention" && !row["review"]["flagged"].toBool()) ||
                (view=="running" && !row["busy"].toBool()) ||
                !Snapshot::matchesAgent(key,row,parser.value("filter"))) rows.remove(key);
        }
        result[group]=rows;
        result["view"]=view;
        result["matches"]=qint64(rows.size());
    }
    const auto age = QDateTime::currentSecsSinceEpoch()-result["asOf"].toInteger();
    result["stale"] = age < -5 || age > 90;
    result["quotas"] = result["stale"].toBool() ? QJsonObject() :
        Limits::fresh(result["quotas"].toObject(),QDateTime::currentSecsSinceEpoch());
    if (parser.isSet("tree")) {
        const auto rows=result.value("impact").toObject().value("processes");
        if (!rows.isArray()) {
            QTextStream(stderr)<<"No process sample available. Open the dashboard or add --scan."<<Qt::endl;
            return 2;
        }
        result["tree"]=processTree(rows.toArray(),"cpuPct",parser.value("pid").toLongLong());
        result["scope"]="recognized AI processes only";
    }
    if (pair || parser.isSet("compact") || parser.isSet("tree")) {
        QJsonObject concise;
        for (const QString k : {"asOf","partial","stale","readErrors","from","through","groupWindowMinutes",
                                "liveDashboard","snapshotFallback","scope","view","matches"})
            if (result.contains(k)) concise[k]=result.value(k);
        const QString field=parser.isSet("tree") ? QString("tree") : group;
        if (pair) {
            const auto models=result.value("models").toObject();
            auto totals=[&](const QString &key) {
                const auto row=models.value(key).toObject();
                auto n=[&](const QString &k){ return row.value(k).toInteger(); };
                // Older live dashboards omit timing sums. A rounded mean cannot replace them.
                return AMModelTotals{n("records"),n("input"),n("cached"),n("output"),n("pricedRecords"),
                    row.value("estimatedUSD").toDouble(),n("ttft-msSum"),row.contains("ttft-msSum")?n("ttft-msKnown"):0,
                    n("turn-msSum"),row.contains("turn-msSum")?n("turn-msKnown"):0,n("limited"),n("limitedKnown")};
            };
            const auto a=totals(left), b=totals(right);
            if (!a.records || !b.records) {
                QTextStream(stderr)<<"One or both model keys have no records in this selection."<<Qt::endl;
                return 2;
            }
            QJsonObject metrics;
            auto number=[](double x) { return x<0 ? QJsonValue(QJsonValue::Null) : QJsonValue(x); };
            for (int i=0;i<AM_COMPARISON_COUNT;++i) {
                auto l=am_reading(a,i), r=am_reading(b,i);
                metrics[QString::fromLatin1(l.key)]=QJsonObject{{"left",number(l.value)},{"right",number(r.value)},
                    {"leftSamples",qint64(l.samples)},{"rightSamples",qint64(r.samples)},
                    {"delta",l.value<0 || r.value<0 ? QJsonValue(QJsonValue::Null) : QJsonValue(l.value-r.value)}};
            }
            concise["left"]=left; concise["right"]=right; concise["metrics"]=metrics;
        } else concise[field]=result.value(field);
        result=concise;
    }
    QTextStream(stdout) << QJsonDocument(result).toJson(QJsonDocument::Compact) << Qt::endl;
    return result["stale"].toBool() || result["partial"].toBool() ? 2 : 0;
}
