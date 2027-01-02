#pragma once
#include "dashboardtheme.h"
#include "developerchecks.h"
#include "limits.h"
#include "machineactivity.h"
#include "planallowance.h"
#include "savings.h"
#include <QtWidgets>
#include <QtConcurrent/QtConcurrentRun>

class ResourceTrend final : public QWidget {
    Q_DISABLE_COPY_MOVE(ResourceTrend)
    QList<QPair<qint64,double>> samples;
    QList<Dashboard::Performance::Point> plotSamples;
    Dashboard::Performance::Scope presentation=Dashboard::Performance::Scope::Standard;
    Dashboard::Performance::TimeBuckets buckets;
    int hovered=-1;
    QString unit, caption;
    QString hostTitle;
    double peak = -1;
    bool overview = false;
    qint64 inspectedAt = 0;

    int leftEdge() const { return unit == "%" && width() >= 285 ? Dashboard::typeSize(46) : 0; }
    // Keep a half-cell margin at both ends, but preserve elapsed time
    // between them. The same centers drive pointer and selection geometry.
    double center(int i) const
    {
        const auto duration=samples.last().first-samples.first().first;
        const auto span=double(width()-leftEdge());
        if (duration<=0) return leftEdge()+span*.5;
        const auto cell=span/samples.size();
        return leftEdge()+cell*.5+(span-cell)*double(samples[i].first-samples.first().first)/duration;
    }
    int hit(double x) const
    {
        if (presentation!=Dashboard::Performance::Scope::Standard)
            return Dashboard::Performance::nearest(plotSamples,x,width(),presentation,unit=="%",buckets);
        if (samples.isEmpty() || width() <= leftEdge() || x < leftEdge() || x>=width()) return -1;
        const auto span=center(int(samples.size())-1)-center(0);
        return buckets.nearest(int(samples.size()),span>0 ? (x-center(0))/span : .5,
                               [this](int i){return samples[i].first;},unit!="%");
    }
    QString timeAt(int i) const
    {
        return QLocale().toString(QDateTime::fromSecsSinceEpoch(samples.at(i).first), "HH:mm:ss");
    }
    QString amount(double value) const
    {
        if (value<0) return QString("—");
        if (value>0 && value<.01) return "<"+QLocale().toString(.01,'f',2)+unit;
        return QLocale().toString(value, 'f', 2) + unit;
    }
    QString reading() const {
        if (samples.isEmpty()) return tr("No measured samples yet");
        const qint64 stamp=inspect ? selected : inspectedAt;
        int i=int(samples.size())-1;
        if (stamp) for (int j=0;j<samples.size();++j) if (samples[j].first==stamp) { i=j; break; }
        const auto value=samples.at(i).second;
        return timeAt(i)+"   "+(value<0 ? tr("No reading") : amount(value));
    }
    void describe() {
        setAccessibleDescription(caption+" · "+reading()+tr(" · Peak %1").arg(amount(peak)));
        update();
    }

public:
    qint64 selected = 0;
    std::function<void(qint64)> inspect;
    ResourceTrend()
    {
        setMinimumHeight(120);
        setMouseTracking(true);
        setFocusPolicy(Qt::StrongFocus);
        setAccessibleName("Resource history");
    }
    void setOverview()
    {
        overview = true;
        setMinimumHeight(100);
    }
    void hostMetric(const QString &title) {
        hostTitle=title;
        setAccessibleName(title);
        setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        setMinimumHeight(Dashboard::typeSize(110));
    }
    void setPerformance(Dashboard::Performance::Scope role) {
        if (role!=presentation) hovered=-1;
        presentation=role;
        const int height=role==Dashboard::Performance::Scope::Standard ? (hostTitle.isEmpty() ? 120:110) :
                         hostTitle.isEmpty() ? 156:134;
        setMinimumHeight(Dashboard::typeSize(height));
    }
    void set(const QList<QPair<qint64,double>> &points, const QString &suffix,
             const QString &title = "Latest 60 samples",Dashboard::Performance::TimeBuckets cadence={})
    {
        if (samples!=points || suffix!=unit || title!=caption) hovered=-1;
        if (inspectedAt && std::none_of(points.cbegin(),points.cend(),
                [this](const auto &point){ return point.first==inspectedAt; })) inspectedAt=0;
        buckets=cadence;
        caption = title;
        samples = points;
        buckets.observe(int(samples.size()),[this](int i){return samples.at(i).first;});
        unit = suffix;
        peak = -1;
        plotSamples.clear();
        for (const auto &[time,value] : std::as_const(samples)) {
            peak = (std::max)(peak,value);
            if (presentation!=Dashboard::Performance::Scope::Standard)
                plotSamples.append({time,value,value<0 ? tr("No reading") : amount(value)});
        }
        describe();
    }

protected:
    void mousePressEvent(QMouseEvent *event) override
    {
        const auto i = hit(event->position().x());
        if (i >= 0 && event->button() == Qt::LeftButton) {
            hovered=-1;
            const auto time = samples.at(i).first;
            if (inspect) inspect(time == selected ? 0 : time);
            else { inspectedAt=time==inspectedAt ? 0 : time; describe(); }
        } else QWidget::mousePressEvent(event);
    }
    void keyPressEvent(QKeyEvent *event) override
    {
        if (samples.isEmpty()) { QWidget::keyPressEvent(event); return; }
        hovered=-1;
        const int last = int(samples.size())-1;
        int index = last;
        switch (event->key()) {
        case Qt::Key_Escape:
            if (inspect) inspect(0);
            else { inspectedAt=0; describe(); }
            return;
        case Qt::Key_Home: index = 0; break;
        case Qt::Key_End: break;
        case Qt::Key_Left:
        case Qt::Key_Right:
            for (int k = 0; k <= last; ++k) {
                if (samples.at(k).first != (inspect ? selected : inspectedAt)) continue;
                index = std::clamp(k + (event->key() == Qt::Key_Left ? -1 : 1), 0, last);
                break;
            }
            break;
        default: QWidget::keyPressEvent(event); return;
        }
        if (inspect) inspect(samples.at(index).first);
        else { inspectedAt=samples.at(index).first; describe(); }
    }
    void mouseMoveEvent(QMouseEvent *event) override
    {
        if (Dashboard::accessibility.quietLiveUpdates) return;
        const int i = hit(event->position().x());
        if (presentation!=Dashboard::Performance::Scope::Standard && hovered!=i) { hovered=i; update(); }
        if (i >= 0) QToolTip::showText(event->globalPosition().toPoint(),
                                      timeAt(i) + "   " + (samples.at(i).second<0 ? tr("No reading") :
                                      amount(samples.at(i).second)), this);
        else QToolTip::hideText();
    }
    void leaveEvent(QEvent *event) override {
        if (hovered>=0) { hovered=-1; update(); }
        QWidget::leaveEvent(event);
    }
    void paintEvent(QPaintEvent *) override
    {
        if (presentation!=Dashboard::Performance::Scope::Standard) {
            int index=Dashboard::accessibility.quietLiveUpdates ? -1:hovered;
            const auto pinned=inspect ? selected:inspectedAt;
            if (index<0 && pinned>0) {
                for (int i=0;i<plotSamples.size();++i) if (plotSamples[i].at==pinned) { index=i; break; }
            }
            Dashboard::Performance::drawPlot(this,plotSamples,hostTitle.isEmpty() ? caption:hostTitle,
                presentation,unit=="%",false,index,!hostTitle.isEmpty(),{},buckets);
            return;
        }
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        auto type = font();
        type.setPixelSize(Dashboard::typeSize(12));
        p.setFont(type);
        p.setPen(Dashboard::muted);
        const auto heading = !hostTitle.isEmpty() ? hostTitle + " · " + (peak>=0 ? "Peak "+amount(peak):"—")
                             : overview ? QString() : "Peak " + amount(peak) + "    ·    " + caption;
        if (!heading.isEmpty() && (peak>=0 || !hostTitle.isEmpty()))
            p.drawText(0, p.fontMetrics().ascent(), p.fontMetrics().elidedText(heading, Qt::ElideRight, width()));
        int top = overview ? 5 : p.fontMetrics().height() + 9;
        if (peak>=0 && (Dashboard::accessibility.showChartValues || inspectedAt || selected)) {
            p.setPen(Dashboard::text);
            const auto value=reading();
            p.drawText(0,top+p.fontMetrics().ascent(),p.fontMetrics().elidedText(value,Qt::ElideRight,width()));
            top+=p.fontMetrics().height()+3;
        }
        const int bottom = height() - p.fontMetrics().height() - 9;
        if (top>=bottom) return;
        const int edge = leftEdge(), plotWidth = width() - edge;
        const auto scale = unit == "%" ? qMax(100.,peak) : peak>0 ? peak : 1.;
        for (int j = 0; peak>=0 && j <= 4; ++j) {
            const int y = top+j*(bottom-top)/4;
            p.fillRect(edge,y,plotWidth,1,Dashboard::plotGrid());
            if (edge && j % 2 == 0) p.drawText(QRect(0,y-7,edge-7,16),Qt::AlignVCenter|Qt::AlignRight,
                                                QString::number(scale*(4-j)/4.,'f',0) + "%");
        }
        if (samples.isEmpty() || peak < 0) {
            p.drawText(rect(),Qt::AlignCenter, tr("No measured samples yet"));
        } else {
            const auto color = unit == "%" ? QColor("#54aeff") : Dashboard::activeColor();
            QPolygonF line;
            const auto flush = [&] {
                if (line.isEmpty()) return;
                if (line.size() > 1) {
                    auto area = line;
                    area << QPointF(line.constLast().x(), bottom) << QPointF(line.constFirst().x(), bottom);
                    auto fade = color;
                    fade.setAlpha(68);
                    QLinearGradient fill(0,top,0,bottom);
                    fill.setColorAt(0,fade);
                    fade.setAlpha(4);
                    fill.setColorAt(1,fade);
                    p.setBrush(fill);
                    p.setPen(Qt::NoPen);
                    p.drawPolygon(area);
                    p.setPen(QPen(color,2,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
                    p.drawPolyline(line);
                }
                p.setPen(Qt::NoPen);
                p.setBrush(color);
                p.drawEllipse(line.constLast(),3,3);
                line.clear();
            };
            for (int i = 0; i < samples.size(); ++i) {
                const auto &point = samples.at(i);
                const bool chosen = point.first == (inspect ? selected : inspectedAt);
                const double x=center(i);
                const double left=i ? (x+center(i-1))*.5 : edge;
                const double right=i+1<samples.size() ? (x+center(i+1))*.5 : width();
                if (chosen) p.fillRect(QRectF(left,top,right-left,bottom-top),QColor("#354557"));
                if (point.second < 0) { flush(); continue; }
                const double h = (bottom-top) * point.second / scale;
                if (unit == "%") {
                    if (i && !buckets.adjacent(samples[i-1].first,point.first)) flush();
                    line << QPointF(x,bottom-h);
                } else {
                    const double w = std::clamp(1.44*qMin(x-left,right-x),1.,36.);
                    p.fillRect(QRectF(x-w/2,bottom-(std::max)(2.,h),w,(std::max)(2.,h)),
                               chosen ? Dashboard::warning : color);
                }
            }
            flush();
            p.setPen(Dashboard::muted);
            if (samples.size() == 1) {
                p.drawText(rect().adjusted(0,0,0,-2), Qt::AlignHCenter | Qt::AlignBottom, timeAt(0));
            } else {
                p.drawText(rect().adjusted(edge,0,0,-2), Qt::AlignLeft | Qt::AlignBottom, timeAt(0));
                if (samples.size() >= 3 && plotWidth > 270) {
                    const int mid=hit(edge+plotWidth*.5);
                    if (mid>=0) {
                        const auto stamp=timeAt(mid);
                        const int w=p.fontMetrics().horizontalAdvance(stamp)+4;
                        const int start=qRound(center(mid))-w/2;
                        if (start>edge+w && start+2*w<width())
                            p.drawText(QRect(start,0,w,height()-2),Qt::AlignHCenter | Qt::AlignBottom,stamp);
                    }
                }
                p.drawText(rect().adjusted(0,0,0,-2), Qt::AlignRight | Qt::AlignBottom, timeAt(int(samples.size()-1)));
            }
        }
        if (hasFocus()) {
            p.setBrush(Qt::NoBrush);
            p.setPen(QPen(Dashboard::activeColor(),2));
            p.drawRoundedRect(rect().adjusted(1,1,-1,-1),3,3);
        }
    }
};

class RateCell final : public QTableWidgetItem {
public:
    explicit RateCell(const QJsonValue &n) : QTableWidgetItem(byteLabel(n,true)) {
        setData(Qt::UserRole,n.toDouble(-1));
        setToolTip(n.isDouble() ? QLocale().toString(n.toDouble(),'f',2)+" B/s" : "No paired sample");
    }
    bool operator<(const QTableWidgetItem &other) const override {
        return data(Qt::UserRole).toDouble()<other.data(Qt::UserRole).toDouble();
    }
};

class Insights final : public QWidget {
    Q_DISABLE_COPY_MOVE(Insights)
    QBoxLayout *header = new QBoxLayout(QBoxLayout::LeftToRight);
    QVBoxLayout *content = new QVBoxLayout(this);
    QLabel *comparisonLabel = new QLabel("Compare against");
    QFrame *chart = new QFrame;
    QComboBox *metric = new QComboBox;
    QComboBox *reference = new QComboBox;
    QPushButton *compare = new QPushButton("Explore all usage");
    QTableWidget *shares = new QTableWidget;
    QTableWidget *inference=new QTableWidget;
    void fillInference() {
        inference->setRowCount(0);
        // Clock-minute slices of today's model table drop part of the rolling
        // interval at every refresh and lose all prior-day data at midnight.
        for (auto it=last.localRates.constBegin(); it!=last.localRates.constEnd(); ++it) {
            const auto name=it.key();
            const auto m=it.value().toObject();
            const auto records=m.value("records").toInteger();
            if (records<=0) continue;
            const auto rate=[&m, records](const QString &key) {
                const auto v=m.value(key).toInteger(-1);
                const auto known=m.value(key+"Known").toInteger();
                if (v<0 || known<=0 || known>records) return QStringLiteral("—");
                const auto sample=key=="reported-tps" ? QStringLiteral("reported") : QStringLiteral("timed");
                return QString("%1 tok/s · %2 %3").arg(QLocale().toString(v),QLocale().toString(known),sample);
            };
            const int row=inference->rowCount();
            inference->insertRow(row);
            int j=0;
            const auto output=m.value("output");
            const auto model=name.startsWith("Local AI · ") ? name.section(" · ",1) : name;
            const QStringList cells{model,QLocale().toString(records),
                output.isDouble() ? QLocale().toString(output.toInteger()) : QStringLiteral("—"),
                rate("prefill-tps"),rate("decode-tps"),rate("reported-tps")};
            for (const auto &text : cells) {
                auto item=new QTableWidgetItem(text);
                item->setToolTip(j == 0 ? text + "\n" + inference->toolTip() : text);
                inference->setItem(row,j++,item);
            }
        }
        inference->setVisible(inference->rowCount()>0);
    }
    void comparison() {
        QStringList names = last.providers.keys();
        for (const auto &name : last.detected) if (!names.contains(name)) names << name;
        for (int i=0;i<Accounts::all().size();++i) {
            const auto name = Limits::providers()[i];
            if (!names.contains(name) && (last.quotas.contains(Limits::key(i,300)) ||
                                          last.quotas.contains(Limits::key(i,10080)))) names << name;
        }
        const auto prior = reference->currentText();
        QSignalBlocker block(reference);
        reference->clear();
        reference->addItems(names);
        if (names.contains(prior)) reference->setCurrentText(prior);
        reference->setToolTip(reference->currentText());
        const auto baseline = last.providers.value(reference->currentText()).total();
        shares->setRowCount(names.size());
        for (int i=0;i<names.size();++i) {
            const auto m = last.providers.value(names[i]);
            const auto share = last.all.total() ? 100.0*m.total()/last.all.total() : -1;
            const bool known=last.providers.contains(names[i]);
            const bool comparable=known && last.providers.contains(reference->currentText());
            const auto delta = m.total()-baseline;
            QStringList cells{names[i],QLocale().toString(m.total()),QString(),
                QLocale().toString(m.fresh+m.output),QLocale().toString(m.output),
                m.cacheLabel(),
                m.money(), names[i]==reference->currentText() ? "Reference" : (delta>0 ? "+" : "")+QLocale().toString(delta)};
            if (!known) { cells[1]="No logs"; cells[3]=cells[4]="—"; }
            if (!comparable) cells[7]="—";
            cells << (known ? QLocale().toString(m.fresh) : "—") << m.cacheReadsLabel()
                  << (m.writesKnown ? QLocale().toString(m.write) : "—") << (m.thinkingKnown ? QLocale().toString(m.thinking) : "—")
                  << (known ? QString("%1 / %2").arg(m.priced).arg(m.records) : "—");
            for (int k=0;k<cells.size();k++) {
                auto cell=new QTableWidgetItem(cells[k]);
                cell->setToolTip(cells[k]);
                if (k==5 || k==9) cell->setToolTip(m.cacheCoverage());
                if (k==10 || k==11) cell->setToolTip(QString("Reported in %1 / %2 records").arg(k==10 ? m.writesKnown : m.thinkingKnown).arg(m.records));
                shares->setItem(i,k,cell);
            }
            auto bar = qobject_cast<QProgressBar*>(shares->cellWidget(i,2));
            if (!bar) {
                bar = new QProgressBar;
                bar->setRange(0,1000);
                bar->setAttribute(Qt::WA_TransparentForMouseEvents);
                bar->setStyleSheet("QProgressBar {border:none;background:#22384a;text-align:center;color:white;} QProgressBar::chunk {background:#267f76;}");
                shares->setCellWidget(i,2,bar);
            }
            bar->setValue(qMax(0,qRound(10*share)));
            bar->setFormat(!known || share<0 ? "—" : QString::number(share,'f',1)+"%");
        }
    }
    QTableWidget *rows = new QTableWidget;
    QLabel *info = new QLabel;
    ResourceTrend *graph = new ResourceTrend;
    QFrame *systemCharts=new QFrame;
    QGridLayout *systemGrid=new QGridLayout(systemCharts);
    QList<ResourceTrend *> hostPlots;
    QWidget *services=nullptr;
    Dashboard::MachinePowerPanel *powerPanel=nullptr;
    QMap<qint64,QJsonObject> powerHistory;
    QWidget *powerControls=new QWidget;
    QComboBox *powerPeriod=new QComboBox;
    QPushButton *reloadPower=new QPushButton(tr("Refresh"));
    QLabel *powerStatus=new QLabel;
    Dashboard::MachinePowerPanel *powerArchive=nullptr;
    quint64 powerRevision=0;
    void resetPowerHistory() {
        ++powerRevision;
        powerPeriod->setEnabled(true);
        reloadPower->hide();
        powerStatus->clear();
        if (powerArchive) {
            content->removeWidget(powerArchive);
            powerArchive->hide();
            powerArchive->deleteLater();
            powerArchive=nullptr;
        }
    }
    void readPowerHistory() {
        resetPowerHistory();
        if (page!=1) return;
        const auto period=powerPeriod->currentData().toString();
        if (powerPanel) powerPanel->setVisible(period.isEmpty());
        if (period.isEmpty()) return;
        if (!QStringList{"1h","24h","7d"}.contains(period)) return;
        powerStatus->setText(tr("Reading saved power samples…"));
        powerPeriod->setEnabled(false);
        const auto ticket=powerRevision;
        auto *watcher=new QFutureWatcher<QJsonObject>(this);
        connect(watcher,&QFutureWatcher<QJsonObject>::finished,this,[this,watcher,period,ticket] {
            watcher->deleteLater();
            if (page!=1 || ticket!=powerRevision || period!=powerPeriod->currentData().toString()) return;
            powerPeriod->setEnabled(true);
            reloadPower->show();
            const auto reply=watcher->result();
            const auto panel=reply.value("powerPanel").toObject();
            if (reply.contains("error") || panel.isEmpty()) {
                powerStatus->setText(reply.contains("error") ? tr("Power history is unavailable."):
                                     tr("No saved power readings in this period."));
                return;
            }
            powerStatus->setText(tr("The process charts below still show recent readings."));
            powerArchive=new Dashboard::MachinePowerPanel(this,QJsonObject{{"power",panel},{"historical",true}});
            content->insertWidget(content->indexOf(powerControls)+1,powerArchive);
        });
        watcher->setFuture(QtConcurrent::run([reader=powerQuery,period] {
            return reader({"impact","--since",period,"--details","--json"});
        }));
    }
    QJsonObject currentPanel,panelImpact;
    qint64 panelStamp=0;
    int panelPage=0,hostColumns=0;
    void arrangeSystemCharts() {
        const int cols=page==1 ? (width()>=Dashboard::typeSize(1160) ? 4:width()<Dashboard::typeSize(370) ? 1:2)
                               : (width()>=Dashboard::typeSize(940) ? 4:2);
        if (cols==hostColumns) return;
        hostColumns=cols;
        for (int i=0;i<hostPlots.size();++i) {
            systemGrid->removeWidget(hostPlots[i]);
            systemGrid->addWidget(hostPlots[i],i/cols,i%cols);
        }
    }
    void showSystem(const QJsonObject &impact,qint64 at,const QList<QPair<qint64,QJsonObject>> &visibleTrend) {
        if (panelPage!=page || panelStamp!=at || panelImpact!=impact) {
#if defined(Q_OS_WIN)
            const QString platform="Windows";
#elif defined(Q_OS_MACOS)
            const QString platform="macOS";
#else
            const QString platform="Linux";
#endif
            panelStamp=at;
            panelPage=page;
            panelImpact=impact;
            QJsonArray powerSamples;
            if (page==1 && impact.value("power").isObject()) {
                for (const auto &entry:std::as_const(powerHistory)) {
                    const auto t=entry.value("timestamp").toInteger();
                    if (t>at-3600 && t<at) powerSamples.append(entry);
                }
            }
            // This projection uses only supplied counters. Leave saved
            // account and provider configuration out of the request.
            const QJsonObject profile{{"home",QDir::homePath()},{"accounts",QJsonArray{}}};
            currentPanel=at>0 && !impact.isEmpty() ? Engine::query({"manage"},{{"fleetAction","localPresentation"},
                {"impact",impact},{"timestamp",at},{"cores",sampledCores(impact)},
                {"disk",page==2},{"platform",platform},{"powerSamples",powerSamples}},profile) : QJsonObject{};
            if (powerPanel) {
                powerPanel->hide();
                content->removeWidget(powerPanel);
                powerPanel->deleteLater();
                powerPanel=nullptr;
            }
            if (!currentPanel.value("power").toObject().isEmpty()) {
                powerPanel=new Dashboard::MachinePowerPanel(this,currentPanel,page==3 ? openPerformance:std::function<void()>{});
                content->insertWidget(content->indexOf(systemCharts),powerPanel);
            }
            delete services;
            services=page==3 ? nullptr:Dashboard::machineServices(this,currentPanel);
            if (services) content->insertWidget(content->indexOf(systemCharts),services);
        }
        if (powerPanel) powerPanel->setVisible(page!=1 || powerPeriod->currentData().toString().isEmpty());
        if (page==3) return;
        if (services) services->show();
        if (resourceSelection) resourceSelection(currentPanel);
        static const QStringList keys{"systemCPUPercent","availableBytes","diskReadBps","diskWriteBps"};
        for (int i=0;i<hostPlots.size();++i) {
            QList<QPair<qint64,double>> series;
            double peak=0;
            for (const auto &point:visibleTrend) {
                const auto amount=point.second[keys.at(i)].toDouble(-1);
                peak=qMax(peak,amount);
                series.append({point.first,amount});
            }
            QString unit="%";
            if (i>0) {
                const double divisor=peak>=1e9 ? 1e9 : peak>=1e6 ? 1e6 : peak>=1e3 ? 1e3:1;
                unit=divisor==1e9 ? " GB":divisor==1e6 ? " MB":divisor==1e3 ? " kB":" B";
                if (i>1) unit+="/s";
                for (auto &point:series) if (point.second>=0) point.second/=divisor;
            }
            auto *plot=hostPlots.at(i);
            plot->setPerformance(page==1 ? Dashboard::Performance::Scope::System :
                                          Dashboard::Performance::Scope::Standard);
            plot->selected=graph->selected;
            plot->set(series,unit,plot->accessibleName());
            if (page==1 && hostTrend) hostTrend(i,series);
        }
    }
    QCheckBox *freeze = new QCheckBox("Freeze display");
    QList<QPair<qint64,QJsonObject>> trend;
    QCheckBox *tree=new QCheckBox("Tree");
    QLineEdit *findProcess=new QLineEdit;
    QPushButton *resume=new QPushButton("Clear selection");
    QList<QPair<qint64,QJsonObject>> pinned;
    Snapshot last;
    int page = 0;
    void columns(const QStringList &names) {
        rows->setSortingEnabled(false);
        rows->setRowCount(0);
        rows->setColumnCount(int(names.size()));
        rows->setHorizontalHeaderLabels(names);
        rows->horizontalHeader()->setSectionResizeMode(QHeaderView::Stretch);
    }
    void row(QVariantList cells) {
        int i = rows->rowCount(), j = 0;
        rows->insertRow(i);
        for (const auto &cell : cells) {
            auto item = new QTableWidgetItem;
            item->setData(Qt::DisplayRole,cell);
            item->setToolTip(Qt::convertFromPlainText(cell.toString()));
            if ((page <= 3 && j > 0 && j < 6) || (page == 4 && (j == 2 || j == 5)))
                item->setTextAlignment(Qt::AlignRight | Qt::AlignVCenter);
            rows->setItem(i,j++,item);
        }
    }
    CostComparison *savings=new CostComparison;
    QLabel *context=new QLabel;
    QComboBox *scope=new QComboBox;
    void render() {
        if (!page) return;
        if (page==4) {
            comparison();
            info->setText(tr("Current allowances   ·   Select a plan for its recent rate and usage history."));
            columns({tr("Provider"),tr("Window"),tr("Left"),tr("At current pace"),tr("Reset (local)"),
                     tr("Used"),tr("Source"),tr("Checked")});
            rows->horizontalHeader()->setMinimumSectionSize(60);
            rows->horizontalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
            const auto now = QDateTime::currentSecsSinceEpoch();
            const auto limits = Limits::fresh(last.quotas,now);
            const auto names = Limits::providers();
            for (int p=0;p<Accounts::all().size();++p) for (int m : {300,10080}) {
                if (!last.detected.contains(names.at(p)) && !last.providers.contains(names.at(p)) && !limits.contains(Limits::key(p,300))
                    && !limits.contains(Limits::key(p,10080))) continue;
                const auto q = limits.value(Limits::key(p,m)).toObject();
                const PlanAllowance::Reading plan(q,now);
                const auto field = [](const QString &s){ return s.isEmpty() ? QStringLiteral("—") : s; };
                row({names.at(p),m==300 ? tr("5 hours") : tr("Weekly"),field(plan.left),plan.title,field(plan.reset),
                    field(plan.used),field(plan.source),field(plan.checked)});
                if (plan.measured) {
                    auto *left=rows->item(rows->rowCount()-1,2);
                    left->setData(Dashboard::Glance::AllowanceDelegate::PercentRole,q["remainingPct"].toDouble());
                    left->setData(Dashboard::Glance::AllowanceDelegate::KindRole,Accounts::all().at(p).kind);
                }
                auto *pace = rows->item(rows->rowCount()-1,3);
                pace->setForeground(plan.tint());
                pace->setToolTip(Qt::convertFromPlainText(plan.summary()+"\n"+plan.detail));
                pace->setData(Qt::AccessibleDescriptionRole,plan.detail);
            }
            return;
        }
        if (page==5) {
            checks->setReadings(Dashboard::Diagnostics::Readings::local(last));
            return;
        }
        const auto &visibleTrend=pinned.isEmpty() ? trend : pinned;
        auto impact=visibleTrend.isEmpty() ? last.impact : visibleTrend.constLast().second;
        for (const auto &point : visibleTrend) if (point.first==graph->selected) impact=point.second;
        const QStringList keys{"cpuPct","memoryBytes","readBps","writeBps","gpuMsPerSecond","diskReadBps","diskWriteBps","directWriteBps","childWriteBps"};
        int field = metric->currentData().toInt();
        if (page>=1 && page<=3) {
            const auto latest=visibleTrend.isEmpty() ? last.now : visibleTrend.constLast().first;
            showSystem(impact,graph->selected ? graph->selected : latest,visibleTrend);
        }
        const auto filter=findProcess->text().trimmed();
        auto matches=[&](const QJsonValue &p) {
            if (page==3 && !p["local"].toBool()) return false;
            const bool child=p["child"].toBool();
            if ((scope->currentIndex()==1 && child) || (scope->currentIndex()==2 && !child)) return false;
            return filter.isEmpty() || p["name"].toString().contains(filter,Qt::CaseInsensitive)
                || p["provider"].toString().contains(filter,Qt::CaseInsensitive) || QString::number(p["pid"].toInteger())==filter;
        };
        bool local = page==3;
        if (local) {
            fillInference();
            savings->load(last.localComparison);
            context->setText(last.localUsage.isEmpty() ? "Connect a completed local usage log in Settings to compare Claude API costs." :
                (last.partial || last.unreadable ? QString("Partial coverage · ") : QString())+
                "Local usage since "+QDateTime::fromSecsSinceEpoch(last.firstLocal).date().toString(Qt::ISODate)+
                " · Select a cell and press F2 for USD components. Estimates exclude power, hardware and subscriptions.");
        }
        auto display = [](QJsonValue n,int f)->QVariant {
            if (!n.isDouble()) return QString("—");
            return qRound64(n.toDouble()*(f>0 && f<4 ? 0.0001 : 100.0))/100.0;
        };
        QList<QPair<qint64,double>> series;
        for (const auto &point : visibleTrend) {
            if (field>=5) {
                const bool confirmed=field>=7 && point.second["noAIDetected"].toBool() &&
                                     (field!=8 || point.second.value("includeChildren").toBool(true));
                series.append({point.first,point.second[keys[field]].toDouble(confirmed ? 0:-1)});
                continue;
            }
            if (field==4 && filter.isEmpty() && scope->currentIndex()==0) {
                const auto value = point.second[local ? "runtimeGPUMsPerSecond" : "aiGPUMsPerSecond"];
                series.append({point.first,value.toDouble(-1)});
                continue;
            }
            double total = 0;
            bool known = field!=4 && !local && filter.isEmpty() && scope->currentIndex()==0 &&
                         point.second["noAIDetected"].toBool() && point.second["linkedProcesses"].toInt(-1)==0 &&
                         point.second.value("services").toArray().isEmpty() &&
                         point.second.value("serviceMetrics").toArray().isEmpty();
            for (QJsonValue p : point.second["processes"].toArray()) {
                if (!matches(p)) continue;
                if (field==4 && local && p["gpuScope"].toString()!="worker") continue;
                const auto value=field==0 && p["cpuPctRaw"].isDouble() ? p["cpuPctRaw"] : p[keys[field]];
                if (!value.isDouble()) continue;
                known = true;
                total += value.toDouble();
            }
            series.append({point.first,known ? total/(field==1 ? 1e6 : 1.0) : -1});
        }
        const auto caption=graph->selected ? "Selected  "+QDateTime::fromSecsSinceEpoch(graph->selected).toString("HH:mm:ss")+
            "   ·   Process readings below" : "Select a sample to inspect processes";
        QString unit=field==0 ? "%" : field==1 ? " MB" : field==4 ? " ms/s" : " B/s";
        if (unit==" B/s") {
            double peak=0;
            for (auto item:series) peak=qMax(peak,item.second);
            const double divisor=peak>=1e9 ? 1e9 : peak>=1e6 ? 1e6 : peak>=1e3 ? 1e3 : 1;
            unit=divisor==1e9 ? " GB/s" : divisor==1e6 ? " MB/s" : divisor==1e3 ? " KB/s" : " B/s";
            for (auto &item:series) if (item.second>=0) item.second/=divisor;
        }
        graph->setPerformance(page==1 ? Dashboard::Performance::Scope::AI :
                                       Dashboard::Performance::Scope::Standard);
        graph->set(series,unit,page==1 ? metric->currentText()+"   ·   "+caption : caption);
        const int sort = rows->horizontalHeader()->sortIndicatorSection();
        const auto order = rows->horizontalHeader()->sortIndicatorOrder();
        QStringList headers{"Process","PID","CPU %","RAM MB","Read / s","Write / s"};
#ifdef Q_OS_MACOS
        headers << (local ? "Worker ms/s" : "GPU ms/s");
#endif
        headers << "Provider" << "Role" << "AI parent";
        columns(headers);
        rows->horizontalHeader()->setMinimumSectionSize(Dashboard::typeSize(90));
#ifdef Q_OS_MACOS
        rows->horizontalHeader()->setSectionResizeMode(6,QHeaderView::ResizeToContents);
#endif
        rows->horizontalHeader()->setSectionResizeMode(0,QHeaderView::Interactive);
        rows->setColumnWidth(0,175);
        auto processes=impact["processes"].toArray();
        const int rank=field==5 ? 2 : field>5 ? 3 : field;
        if (tree->isChecked()) processes=processTree(processes,keys[rank]);
        for (QJsonValue p : processes) {
            if (!matches(p)) continue;
            const auto name=p["name"].toString();
            const auto depth=p["depth"].toInt();
            const auto prefix=depth ? QString(qMin(6,depth)*2,' ')+"↳ " : QString();
            QVariantList cells{prefix+name,p["pid"].toInteger(),display(p["cpuPctRaw"].isDouble() ? p["cpuPctRaw"] : p["cpuPct"],0),
                display(p["memoryBytes"],1),display(p["readBps"],2),display(p["writeBps"],3)};
            const auto role = p["gpuScope"].toString("other");
#ifdef Q_OS_MACOS
            cells << (local && role!="worker" ? QVariant("—") : display(p["gpuMsPerSecond"],4));
#endif
            const auto parent=p["parentAI"].toInteger();
            cells << p["provider"].toString() << role << (parent ? p["launchedBy"].toString()+" #"+QString::number(parent) : "—");
            row(cells);
            rows->setItem(rows->rowCount()-1,4,new RateCell(p["readBps"]));
            rows->setItem(rows->rowCount()-1,5,new RateCell(p["writeBps"]));
        }
        rows->setSortingEnabled(!tree->isChecked());
        if (!tree->isChecked()) rows->sortByColumn(sort>=2 && sort<headers.size()-1 ? sort : rank+2,sort>=2 && sort<headers.size()-1 ? order : Qt::DescendingOrder);
        QString hint = local ? QString("Local logs today   ·   %1 tokens   ·   %2 responses")
            .arg(last.providers.value("Local AI").total()).arg(last.providers.value("Local AI").records)
            : page==2 ? "Per-process I/O counters. Windows includes non-disk transfers. These rates cannot measure SSD wear."
            : "CPU is a share of machine capacity. A dash means the counter is unavailable.";
        if (!local) {
            const auto sample=currentPanel.value("sample").toObject();
            hint=sample.value("label").toString();
            const auto evidence=currentPanel.value("attribution").toString();
            if (!evidence.isEmpty()) hint+=(hint.isEmpty() ? "" : "   ·   ")+evidence;
            if (hint.isEmpty()) hint=tr("Current resource readings are unavailable.");
            if (!rows->rowCount() && impact["linkedProcesses"].toInt()>0) hint+="   ·   No matching processes";
            const bool hasDetail=impact["linkedProcesses"].toInt()>0 || !filter.isEmpty();
            findProcess->setVisible(hasDetail);
            rows->setVisible(hasDetail);
            if (page==2) {
                const auto source=impact["ioSource"].toString(), disk=impact["diskSource"].toString();
                context->setText(source+(source.isEmpty() || disk.isEmpty() ? "" : "   ·   ")+disk);
            }
        } else if (!rows->rowCount()) hint += "   ·   No matching processes";
#ifdef Q_OS_MACOS
        if (local) {
            const int workers = impact["workerProcesses"].toInt();
            hint += workers ? QString("   ·   GPU measured for %1/%2 workers").arg(impact["runtimeGPUProcesses"].toInt()).arg(workers)
                            : "   ·   No recognized local worker";
            hint += ". Worker GPU time excludes app graphics and cannot confirm inference.";
        } else if (field==4) {
            hint += "   ·   Linked GPU time includes rendering. Queues can overlap.";
            const auto busy = impact["systemGPUPercent"];
            if (busy.isDouble()) hint += QString("   ·   Sampled GPU %1% busy").arg(busy.toDouble(),0,'f',1);
        }
#endif
        info->setText(hint);
    }
public:
    std::function<void(QString)> openProvider;
    Dashboard::DeveloperChecksPanel *checks=new Dashboard::DeveloperChecksPanel(this);
    std::function<void()> openPerformance;
    std::function<QJsonObject(const QStringList &)> powerQuery=[](const auto &args) { return Engine::query(args); };
    std::function<void(const QJsonObject &)> resourceSelection;
    std::function<void(int,const QList<QPair<qint64,double>> &)> hostTrend;
    void focusMetric(int field) { metric->setCurrentIndex(metric->findData(field)); }
    void focusSearch() {
        if (findProcess->isVisible()) {
            findProcess->setFocus(Qt::ShortcutFocusReason);
            findProcess->selectAll();
        }
    }
    std::function<void()> compareAll;
    Insights() {
        rows->setItemDelegateForColumn(2,new Dashboard::Glance::AllowanceDelegate(rows));
        auto *layout = content;
        layout->setContentsMargins(0,0,0,0);
        layout->setSpacing(10);
        auto *selection = new QHBoxLayout;
        auto *actions = new QHBoxLayout;
        header->addLayout(selection);
        header->addLayout(actions);
        scope->addItems({"All linked","Direct only","Children only"});
        scope->setAccessibleName("Process scope");
        connect(scope,&QComboBox::currentIndexChanged,this,[this]{render();});
        info->setTextFormat(Qt::PlainText);
        context->setTextFormat(Qt::PlainText);
        for (auto *label : {info,context,comparisonLabel}) {
            label->setObjectName("subtle");
            label->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
            label->setWordWrap(true);
        }
        layout->addWidget(info);
        layout->addWidget(context);
        auto *powerLine=new QHBoxLayout(powerControls);
        powerLine->setContentsMargins(0,0,0,0);
        auto *powerTitle=new QLabel(tr("Power and energy"));
        powerTitle->setObjectName("chartTitle");
        powerTitle->setBuddy(powerPeriod);
        powerLine->addWidget(powerTitle);
        powerPeriod->setObjectName("powerPeriod");
        powerPeriod->setAccessibleName(tr("Power reporting period"));
        powerPeriod->addItem(tr("Latest sample"),"");
        powerPeriod->addItem(tr("Last hour"),"1h");
        powerPeriod->addItem(tr("Last 24 hours"),"24h");
        powerPeriod->addItem(tr("Last 7 days"),"7d");
        powerLine->addWidget(powerPeriod);
        powerLine->addWidget(reloadPower);
        reloadPower->setAccessibleName(tr("Refresh saved power readings"));
        reloadPower->hide();
        powerStatus->setWordWrap(true);
        powerStatus->setObjectName("subtle");
        powerStatus->setTextFormat(Qt::PlainText);
        powerStatus->setSizePolicy(QSizePolicy::Ignored,QSizePolicy::Preferred);
        powerLine->addWidget(powerStatus,1);
        layout->addWidget(powerControls);
        powerControls->hide();
        connect(powerPeriod,&QComboBox::currentIndexChanged,this,[this] { readPowerHistory(); });
        connect(reloadPower,&QPushButton::clicked,this,[this] { readPowerHistory(); });
        systemCharts->setObjectName("chartBox");
        systemGrid->setSpacing(14);
#if defined(Q_OS_MACOS) || defined(Q_OS_LINUX)
        const auto memoryTitle=tr("Available memory (est.)");
#else
        const auto memoryTitle=tr("Available memory");
#endif
        for (const auto &title : {tr("System CPU"),memoryTitle,tr("Host disk reads"),tr("Host disk writes")}) {
            auto *plot=new ResourceTrend;
            plot->setObjectName("localHostPlot");
            plot->hostMetric(title);
            plot->inspect=[this](qint64 t) { if (graph->inspect) graph->inspect(t); };
            hostPlots.append(plot);
        }
        arrangeSystemCharts();
        layout->addWidget(systemCharts);
        systemCharts->hide();
        layout->addWidget(savings);
        selection->addWidget(scope);
        comparisonLabel->setSizePolicy(QSizePolicy::Preferred,QSizePolicy::Preferred);
        selection->addWidget(comparisonLabel);
        reference->setMinimumWidth(150);
        reference->setMaximumWidth(260);
        reference->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
        reference->setAccessibleName("Reference provider for token differences");
        selection->addWidget(reference);
        metric->setAccessibleName("Resource metric");
        selection->addWidget(metric);
        selection->addWidget(tree);
        selection->addStretch(1);
        actions->addWidget(compare);
        actions->addStretch(1);
        actions->addWidget(resume);
        resume->hide();
        findProcess->setPlaceholderText("Search process, provider or PID");
        findProcess->setClearButtonEnabled(true);
        findProcess->setAccessibleName("Search processes");
        findProcess->setToolTip("Search processes   " + QKeySequence(QKeySequence::Find).toString(QKeySequence::NativeText));
        tree->setToolTip("Nearest recognized AI ancestor. Intermediate shells may be omitted. Siblings ranked by the selected metric.");
        connect(tree,&QCheckBox::toggled,this,[this]{render();});
        connect(findProcess,&QLineEdit::textChanged,this,[this]{render();});
        graph->inspect=[this](qint64 t) {
            if (page<1 || page>3) return;
            graph->selected=t;
            if (t && pinned.isEmpty()) pinned=trend;
            if (!t && !freeze->isChecked()) pinned.clear();
            resume->setVisible(t!=0);
            render();
        };
        connect(resume,&QPushButton::clicked,this,[this]{graph->inspect(0);});
        actions->addWidget(freeze);
        layout->addLayout(header);
        shares->setColumnCount(13);
        shares->setHorizontalHeaderLabels({"Provider","Today","Share","Excl. reads","Output","Hit rate","API est.","Difference","Fresh input","Cache reads","Cache writes","Thinking","Priced / total"});
        shares->horizontalHeader()->setSectionResizeMode(QHeaderView::Interactive);
        shares->horizontalHeader()->setDefaultSectionSize(112);
        shares->setColumnWidth(0,155);
        shares->verticalHeader()->hide();
        shares->verticalHeader()->setDefaultSectionSize(Dashboard::typeSize(34));
        shares->setEditTriggers(QAbstractItemView::NoEditTriggers);
        shares->setSelectionBehavior(QAbstractItemView::SelectRows);
        shares->setAlternatingRowColors(true);
        shares->setToolTip("Click a provider to inspect its models, sessions, daily totals and live agents.");
        const auto selectProvider = [this](int i,int) {
            if (page==4 && openProvider && shares->item(i,0)) openProvider(shares->item(i,0)->text());
        };
        connect(shares,&QTableWidget::cellClicked,this,selectProvider);
        connect(shares,&QTableWidget::cellActivated,this,selectProvider);
        connect(reference,&QComboBox::currentTextChanged,this,[this]{comparison();});
        connect(compare,&QPushButton::clicked,this,[this]{if (compareAll) compareAll();});
        layout->addWidget(shares,1);
        chart->setObjectName("chartBox");
        auto *inset = new QVBoxLayout(chart);
        inset->setContentsMargins(12,10,12,8);
        inset->addWidget(graph);
        layout->addWidget(chart);
        inference->setColumnCount(6);
        inference->setObjectName("localInference");
        inference->setAccessibleName("Inference from the Local AI feed over the last 15 minutes");
        inference->setToolTip("The last 900 seconds can cross midnight. Prefill and decode use measured durations. "
                              "Reported speeds are averaged across requests. Marked remote requests are excluded. "
                              "Execution location depends on the exporter and can be unverified.");
        inference->setAccessibleDescription(inference->toolTip());
        inference->setHorizontalHeaderLabels({"Local AI feed · 15 min","Records","Output","Prefill","Decode","Mean reported"});
        inference->horizontalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
        inference->horizontalHeader()->setStretchLastSection(true);
        inference->verticalHeader()->hide();
        inference->setEditTriggers(QAbstractItemView::NoEditTriggers);
        inference->setMinimumHeight(90);
        inference->setMaximumHeight(160);
        inference->hide();
        layout->addWidget(inference);
        layout->addWidget(findProcess);
        layout->addWidget(rows,1);
        layout->addWidget(checks,1);
        checks->hide();
        for (auto *table : {rows, shares, inference}) {
            table->setTabKeyNavigation(false);
            table->setShowGrid(false);
            table->setHorizontalScrollMode(QAbstractItemView::ScrollPerPixel);
            table->setSelectionMode(QAbstractItemView::SingleSelection);
            table->setSelectionBehavior(QAbstractItemView::SelectRows);
            table->setMouseTracking(true);
        }
        shares->setAccessibleName("Provider usage");
        const auto inspectRow = [this](int i,int) {
            if (page==4 && openProvider && rows->item(i,0)) openProvider(rows->item(i,0)->text());
        };
        connect(rows,&QTableWidget::cellClicked,this,inspectRow);
        connect(rows,&QTableWidget::cellActivated,this,inspectRow);
        rows->verticalHeader()->hide();
        rows->verticalHeader()->setDefaultSectionSize(Dashboard::typeSize(34));
        rows->setShowGrid(false);
        rows->setAlternatingRowColors(true);
        rows->setEditTriggers(QAbstractItemView::NoEditTriggers);
        connect(freeze,&QCheckBox::toggled,this,[this](bool checked){
            if (checked && pinned.isEmpty()) pinned=trend;
            if (!checked) { pinned.clear(); graph->selected=0; resume->hide(); }
            render();
        });
        connect(metric,&QComboBox::currentIndexChanged,this,[this]{
            rows->horizontalHeader()->setSortIndicator(-1,Qt::DescendingOrder);
            render();
        });
    }
    bool checkSelection() {
        if (page!=1 || trend.isEmpty()) return false;
        auto prior=trend.constLast().first;
        tree->setChecked(true);
        graph->inspect(prior);
        if (graph->selected!=prior || pinned.isEmpty()) return false;
        auto next=last;
        next.now=prior+1;
        next.impact["processes"]=QJsonArray{};
        reading(next);
        if (pinned.constLast().first!=prior || graph->selected!=prior) return false;
        graph->inspect(0);
        tree->setChecked(false);
        return pinned.isEmpty() && rows->rowCount()==0;
    }
    void showPage(int id) {
        resetPowerHistory();
        const QSignalBlocker powerBlock(powerPeriod);
        powerPeriod->setCurrentIndex(0);
        powerControls->setVisible(id==1);
        if (page != id) {
            content->removeWidget(rows);
            if (id == 4) content->insertWidget(1,rows,1);
            else content->addWidget(rows,1);
        }
        page = id;
        rows->horizontalHeader()->setStretchLastSection(id==4);
        rows->setObjectName(id == 4 ? "quotaWindows" : "");
        rows->setAccessibleName(id == 4 ? "Quota windows" : "Measured processes");
        QSignalBlocker block(metric),scopeBlock(scope),filterBlock(findProcess),freezeBlock(freeze);
        metric->clear();
        metric->addItem("AI CPU",0); metric->addItem("AI memory",1);
        metric->addItem("AI reads",2); metric->addItem("AI writes",3);
#ifdef Q_OS_MACOS
        metric->addItem(id==3 ? "Worker GPU" : "Linked GPU",4);
#endif
        if (id==2) {
            metric->addItem("Host disk reads",5); metric->addItem("Host disk writes",6);
            metric->addItem("Direct writes",7); metric->addItem("Child writes",8);
        }
        scope->setCurrentIndex(0);
        for (auto *label:{info,context})
            label->setSizePolicy(QSizePolicy::Ignored,id==1 || id==2 ? QSizePolicy::Maximum:QSizePolicy::Preferred);
        systemCharts->setVisible(id==1 || id==2);
        systemCharts->setStyleSheet(id==1 ? "QFrame#chartBox { border:none; background:transparent; }" : "");
        systemGrid->setContentsMargins(id==1 ? QMargins() : QMargins(9,9,9,9));
        systemGrid->setSpacing(id==1 ? 8 : 14);
        arrangeSystemCharts();
        if (powerPanel) powerPanel->setVisible(id>=1 && id<=3);
        if (services) services->setVisible(id==1 || id==2);
        rows->setVisible(id!=5);
        info->setVisible(id!=5);
        checks->setVisible(id==5);
        scope->setVisible(id>=1 && id<=3);
        context->setVisible(id==2 || id==3);
        savings->hide();

        rows->horizontalHeader()->setSortIndicator(-1,Qt::DescendingOrder);
        graph->selected=0;
        resume->hide();
        pinned.clear();
        findProcess->clear();
        findProcess->setVisible(id>=1 && id<=3);
        tree->setVisible(id>=1 && id<=3);
        freeze->setChecked(false);
        shares->setVisible(id==4);
        inference->hide();
        reference->setVisible(id==4);
        compare->setVisible(id==4);
        comparisonLabel->setVisible(id == 4);
        chart->setVisible(id >= 1 && id <= 3);
        metric->setVisible(id<4);
        freeze->setVisible(id<4);

        metric->setCurrentIndex(id==2 ? 3 : 0);
        render();
    }
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        arrangeSystemCharts();
        header->setDirection(width() < Dashboard::typeSize(680) ? QBoxLayout::TopToBottom : QBoxLayout::LeftToRight);
    }
    void reading(const Snapshot &value,bool redraw=true) {
        last = value;
        if (value.now>0) {
            // Keep the covered seconds for energy. Swift reduces only the
            // chart to one point per minute. No process details are retained.
            const auto current=value.now;
            const auto sample=value.impact.value("power");
            if (sample.isObject()) {
                powerHistory[current]=QJsonObject{{"timestamp",value.now},{"power",sample},
                                                 {"sampleSeconds",value.impact.value("sampleSeconds")}};
            } else powerHistory.remove(current);
            while (!powerHistory.isEmpty() && powerHistory.firstKey()<=current-3600)
                powerHistory.erase(powerHistory.begin());
            while (!powerHistory.isEmpty() && powerHistory.lastKey()>current)
                powerHistory.remove(powerHistory.lastKey());
        }
        if (trend.isEmpty() || value.now>trend.last().first) trend.append({value.now,value.impact});
        if (trend.size()>60) trend.removeFirst();
        if (redraw && !freeze->isChecked() && !graph->selected) render();
    }
};
