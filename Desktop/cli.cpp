#include "hub.h"
#include "engine.h"
#include "claudeconnection.h"
#include "prices.h"
#include "live.h"
#include "resourcequery.h"
#include "fleet.h"
#include "limits.h"

static int accountsCommand(QStringList args)
{
    auto print=[](QJsonObject obj){
        QTextStream(stdout)<<QJsonDocument(obj).toJson(QJsonDocument::Compact)<<Qt::endl;
        return obj.contains("error") ? 1 : 0;
    };
    const bool scan=args.removeAll("--scan");
    const bool models=args.removeAll("--models");
    args.removeAll("--json");
    if (args.value(0)=="--help") {
        QTextStream(stdout)<<"agentmeter accounts [--provider claude|codex | --account KEY] [--models] [--scan] [--json]\n"
          <<"agentmeter accounts add claude|codex LABEL LOG_FOLDER\n"
          <<"agentmeter accounts remove KEY | link KEY [16-hex-code] | unlink KEY\n"
          <<"Use a separate projects or sessions directory for each login. Reopen after changes."<<Qt::endl;
        return 0;
    }
    const QStringList families{"codex","claude"};
    if (!args.isEmpty() && args[0]!="--provider" && args[0]!="--account") {
        if (scan || models) return 1;
        return print(Accounts::edit(args));
    }
    const bool byAccount=args.value(0)=="--account";
    const int target=byAccount ? Accounts::find(Accounts::all(),args.value(1)) : -1;
    if (!args.isEmpty() && (args.size()!=2 || (byAccount ?
        target<0 || Accounts::all().at(target).kind>1 : !families.contains(args[1])))) return 1;
    if (Accounts::load().isEmpty()) return print({{"error","Check your account settings."}});
    QJsonObject data,modelData;
    if (scan) {
        const auto snap=Reader().scan(QDir::homePath(),QSettings().value("local").toString(),true);
        data=snap.json("providers");
        if (models) modelData=snap.json("models");
    } else {
        data=liveQuery("providers",{},0);
        if (data.isEmpty()) data=readSummary("providers",{});
        if (models) {
            modelData=liveQuery("models",{},0);
            if (modelData.isEmpty()) modelData=readSummary("models",{});
        }
    }
    const auto now=QDateTime::currentSecsSinceEpoch();
    const auto age=now-data["asOf"].toInteger();
    if (!Accounts::matches(data) || age < -5 || age>90 || QDateTime::fromSecsSinceEpoch(now-age).date()!=QDate::currentDate()) data={};
    auto limits=data["quotas"].toObject();
    Limits::local(limits,QDir::homePath(),now);
    const auto buckets=modelData["models"].toObject();
    QJsonArray rows;
    for (int i=0;i<Accounts::all().size();++i) {
        const auto &p=Accounts::all().at(i);
        if (p.kind>1 || (byAccount ? i!=target : !args.isEmpty() && args[1]!=families[p.kind])) continue;
        const bool detected=QFileInfo(p.folder).isReadable() && QFileInfo(p.folder).isDir();
        QJsonObject row{{"account",p.key},{"label",p.label},{"provider",families[p.kind]},
            {"detected",detected},{"attribution","profile"},{"linked",!p.link.isEmpty()}};
        const auto counts=data["providers"][p.name()].toObject();
        if (detected && !data.isEmpty()) {
            for (const auto key : {"total","input","output","cached","records","estimatedUSD","pricedRecords"})
                if (counts.contains(key)) row[key]=counts.value(key);
            if (models && Accounts::matches(modelData) && modelData["asOf"]==data["asOf"]) {
                QJsonObject details;
                const auto prefix=p.name()+" · ";
                for (auto it=buckets.begin();it!=buckets.end();++it) if (it.key().startsWith(prefix)) {
                    QJsonObject countsByModel;
                    for (const auto key : {"total","input","cached","output"}) countsByModel[key]=it.value().toObject().value(key);
                    details[it.key().mid(prefix.size())]=countsByModel;
                }
                row["models"]=details;
            }
            if (counts.isEmpty() && !data["partial"].toBool()) row["total"]=0;
        }
        QJsonArray windows;
        for (int m : {300,10080}) {
            auto w=limits.value(Limits::key(i,m)).toObject();
            w["minutes"]=m;
            w["state"]=w["uncapped"].toBool()?"uncapped":w["usedPct"].isDouble()?"fresh":"unknown";
            windows.append(w);
        }
        row["windows"]=windows;
        rows.append(row);
    }
    return print({{"accounts",rows},{"asOf",data.value("asOf")},{"partial",data.isEmpty() || data["partial"].toBool()}});
}
static int waitForQuota(const QStringList &args)
{
    auto help=[](int status) {
        QTextStream(status ? stderr : stdout)
            <<"agentmeter wait claude|codex|gemini|AGC|KEY --window 5h|7d --below USED_PERCENT [--timeout SECONDS] [--json]\n"
            <<"Read local dashboard and Claude status data every 15s. Only fresh readings strictly below the threshold qualify.\n"
            <<"Timeout exits 3 (default 86400, 0 checks once, max 604800)."<<Qt::endl;
        return status;
    };
    if (args==QStringList{"--help"} || args==QStringList{"-h"}) return help(0);
    const int provider=Accounts::find(Accounts::all(),args.value(args.value(0)=="--account"?1:0));
    if (provider<0) return help(1);
    QMap<QString,QString> options;
    for (int i=args.value(0)=="--account"?2:1;i<args.size();++i) {
        const auto flag=args.at(i);
        if (options.contains(flag)) return help(1);
        if (flag=="--json") { options.insert(flag,"yes"); continue; }
        if (!QStringList{"--window","--below","--timeout"}.contains(flag) || ++i>=args.size()) return help(1);
        options.insert(flag,args.at(i));
    }
    const auto window=options.value("--window");
    auto threshold=options.value("--below").toDouble();
    bool ok=false;
    const int seconds=options.value("--timeout","86400").toInt(&ok);
    if (!(threshold>0 && threshold<=100) || (window!="5h" && window!="7d") || !ok || seconds<0 || seconds>604800)
        return help(1);
    const auto minutes=window=="5h" ? 300 : 10080;
    QElapsedTimer elapsed;
    elapsed.start();
    for (;;) {
        auto snapshot=liveQuery("providers",{},0);
        if (snapshot.isEmpty()) snapshot=readSummary("providers",{});
        auto now=QDateTime::currentSecsSinceEpoch();
        const auto age=now-snapshot["asOf"].toInteger();
        auto limits=age>=-5 && age<=90 ? snapshot["quotas"].toObject() : QJsonObject{};
        Limits::local(limits,QDir::homePath(),now);
        const auto row=limits.value(Limits::key(provider,minutes)).toObject();
        if (row["usedPct"].isDouble() && row["usedPct"].toDouble()<threshold) {
            const auto key=Accounts::all().at(provider).key;
            auto result=row;
            result["account"]=key;
            if (options.contains("--json")) QTextStream(stdout)<<QJsonDocument(result).toJson(QJsonDocument::Compact)<<Qt::endl;
            else QTextStream(stdout)<<key<<" "<<window<<" "<<row["usedPct"].toDouble()<<"% used · "
                                    <<row["remainingPct"].toDouble()<<"% left"<<Qt::endl;
            return 0;
        }
        auto left=seconds*1000LL-elapsed.elapsed();
        if (left<=0) {
            QTextStream(stderr)<<"Timeout waiting for a fresh reading below the threshold."<<Qt::endl;
            return 3;
        }
        QThread::msleep(static_cast<unsigned long>(qMin<qint64>(15000,left)));
    }
}

int runQuery(int argc, char **argv)
{
    QCoreApplication app(argc,argv);
    const auto requested = app.arguments().mid(1);
    if (Engine::handles(requested)) return Engine::command(requested);
    if (app.arguments().value(1)=="accounts") return accountsCommand(app.arguments().mid(2));
    if (app.arguments().value(1)=="helpers") {
        auto usage=[](int code) {
            QTextStream(code ? stderr : stdout)<<"agentmeter helpers --json [--account KEY] [--session ID] [--limit 1-1000] [--scan]"<<Qt::endl;
            return code;
        };
        const auto args=app.arguments().mid(2);
        if (args==QStringList{"--help"}) return usage(0);
        QString session, prefix;
        int limit=20;
        QSet<QString> seen;
        for (int i=0;i<args.size();++i) {
            const auto flag=args.at(i);
            if (seen.contains(flag)) return usage(1);
            seen.insert(flag);
            if (flag=="--json" || flag=="--scan") continue;
            if (++i>=args.size() || args[i].isEmpty() || args[i].startsWith("--")) return usage(1);
            if (flag=="--session") session=args[i];
            else if (flag=="--account") {
                const int p=Accounts::find(Accounts::all(),args[i]);
                if (p<0 || Accounts::all().at(p).kind!=1) return usage(1);
                prefix=Accounts::all().at(p).name()+" · ";
            }
            else if (flag=="--limit") {
                limit=args.at(i).toInt();
                if (limit<1 || limit>1000) return usage(1);
            } else return usage(1);
        }
        if (!seen.contains("--json")) return usage(1);
        auto data=liveQuery("helpers",session,0);
        if ((!data.contains("helpers") || !Accounts::matches(data)) && seen.contains("--scan"))
            data=Reader().scan(QDir::homePath(),QSettings().value("local").toString(),true).json("helpers",session);
        const auto age=QDateTime::currentSecsSinceEpoch()-data["asOf"].toInteger();
        if (!data.contains("helpers") || !Accounts::matches(data) || age < -5 || age>90) {
            QTextStream(stderr)<<"Open an updated dashboard or use --scan."<<Qt::endl;
            return 2;
        }
        const auto groups=data["helpers"].toObject();
        QStringList keys;
        qint64 total=0;
        for (auto i=groups.begin();i!=groups.end();++i) {
            if (!session.isEmpty() && i.value().toObject()["session"].toString()!=session) continue;
            if (!i.key().startsWith(prefix)) continue;
            keys<<i.key();
            total+=i.value().toObject()["total"].toInteger();
        }
        std::sort(keys.begin(),keys.end(),[&](const QString &a,const QString &b) {
            auto x=groups.value(a)["total"].toInteger(), y=groups.value(b)["total"].toInteger();
            return x==y ? a<b : x>y;
        });
        QJsonArray rows;
        for (const auto &key : keys.mid(0,limit)) {
            QJsonObject row{{"key",key}};
            for (const auto *field : {"models","total","uncached","cached","output","records","pricedRecords","estimatedUSD"})
                row[field]=groups.value(key)[field];
            rows.append(row);
        }
        const QJsonObject out{{"asOf",data.value("asOf")},{"matches",qint64(keys.size())},{"total",total},
                              {"partial",data.value("partial")},{"rows",rows}};
        QTextStream(stdout)<<QJsonDocument(out).toJson(QJsonDocument::Compact)<<Qt::endl;
        return data["partial"].toBool() ? 2 : 0;
    }
    if (app.arguments().value(1)=="wait") return waitForQuota(app.arguments().mid(2));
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
    if (app.arguments().value(1)=="savings") {
        auto options=app.arguments().mid(2);
        bool json=options.removeAll("--json")>0, fleet=options.removeAll("--fleet")>0;
        if (!options.isEmpty()) { QTextStream(stderr)<<"agentmeter savings [--fleet] [--json]"<<Qt::endl; return options==QStringList{"--help"} ? 0 : 1; }
        auto source=fleet ? Hub::inventory() : liveQuery("providers",{},0);
        if (!fleet && (!source.contains("localUsage") || source.value("partial").toBool() ||
            qAbs(QDateTime::currentSecsSinceEpoch()-source.value("asOf").toInteger())>90)) {
            auto local=QSettings().value("local").toString();
            source=Reader().scan(QDir::homePath(),local,true,false,true).json();
        }
        auto usage=source.value("localUsage").toArray();
        if (usage.isEmpty()) { QTextStream(stderr)<<"No completed local usage records. Check Local AI and reporting hosts."<<Qt::endl; return 2; }
        auto out=Savings::estimate(usage);
        if (fleet) { out["reporting"]=source.value("savingsHosts"); out["hosts"]=source.value("hosts"); }
        else { out["first"]=source.value("firstLocal"); out["partial"]=source.value("partial"); }
        QTextStream(stdout)<<(json ? QString::fromUtf8(QJsonDocument(out).toJson(QJsonDocument::Compact)) :
            (fleet ? QString("Local usage from %1 of %2 live remote hosts\n").arg(source["savingsHosts"].toInt()).arg(source["hosts"].toInt()) :
                source["partial"].toBool() ? QString("Partial local coverage\n") : QString())+
            Savings::text(usage)+"\nRates dated "+out.value("pricesChecked").toString()+". "+out.value("assumptions").toString())<<Qt::endl;
        return 0;
    }
    if (QStringList{"impact","disk","diagnose"}.contains(app.arguments().value(1))) return resourceQuery(app.arguments());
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
    if (parser.isSet("prices")) {
        const auto custom=Prices::read();
        QJsonObject d{{"fields",QJsonArray::fromStringList(Prices::fields)},{"rates",Prices::catalog(custom)},
          {"overrides",QJsonArray::fromStringList(custom.keys())},{"currency","USD"},{"perTokens",1000000}};
        QTextStream(stdout)<<QJsonDocument(d).toJson(QJsonDocument::Compact)<<Qt::endl;
        return 0;
    }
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
            const auto readings=result.value("readings"), truncated=result.value("truncated");
            const auto age=QDateTime::currentSecsSinceEpoch()-result.value("timestamp").toInteger();
            qint64 tokens=0,agents=0;
            if (result.value("id")==name && age>=-5 && age<90 && (!snapshot || readings.isObject()) && Fleet::decode(result,tokens,agents)) {
                if (snapshot) {
                    result["readings"]=readings;
                    if (truncated.toBool()) result["truncated"]=true;
                }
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
