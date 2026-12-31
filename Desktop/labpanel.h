#pragma once

#include "accessibility.h"
#include "engine.h"
#include <QtConcurrent/QtConcurrentRun>
#include <QtWidgets>
#include <algorithm>
#include <cmath>

namespace LabDisplay {
inline QString number(const QJsonValue &value, const QString &unit = {}, int precision = 2)
{
    if (!value.isDouble()) return QStringLiteral("—");
    const double n = value.toDouble();
    const QLocale locale;
    if (n == std::floor(n)) return locale.toString(n, 'f', 0) + unit;
    const double step = std::pow(10., -precision);
    if (n > 0 && n < step) return "<" + locale.toString(step, 'f', precision) + unit;
    auto text = locale.toString(n, 'f', precision);
    const auto zero = locale.zeroDigit();
    while (!zero.isEmpty() && text.endsWith(zero)) text.chop(zero.size());
    if (text.endsWith(locale.decimalPoint())) text.chop(locale.decimalPoint().size());
    return text + unit;
}
inline QString time(const QJsonValue &value)
{
    if (!value.isDouble()) return QStringLiteral("—");
    return QLocale().toString(QDateTime::fromSecsSinceEpoch(value.toInteger()), QLocale::ShortFormat);
}
inline QString bytes(const QJsonValue &value)
{
    return value.isDouble() ? QLocale().formattedDataSize(value.toInteger(), 1, QLocale::DataSizeSIFormat)
                            : QStringLiteral("—");
}
inline QString title(const QJsonObject &definition)
{
    const auto unit = definition.value("unit").toString();
    return definition.value("label").toString() + (unit.isEmpty() ? QString{} : " · " + unit);
}

// Missing bins are short horizontal marks. Measured zeros retain a visible
// baseline bar. The same caption updates on keyboard and pointer selection.
class Timeline final : public QWidget {
    Q_DISABLE_COPY_MOVE(Timeline)
    Q_DECLARE_TR_FUNCTIONS(LabDisplay::Timeline)
    QPointer<QLabel> caption;
    QList<QJsonObject> bins;
    QString key, unit;
    double maximum = 1;
    int selected = 0;
    QRectF plot() const { return QRectF(rect()).adjusted(3, 4, -3, -fontMetrics().height() - 9); }
    void inspect(int index)
    {
        if (bins.isEmpty() || !caption) return;
        selected = std::clamp(index, 0, int(bins.size()) - 1);
        const auto point = bins.value(selected);
        QStringList parts = {time(point.value("from"))};
        if (point.value(key).isDouble()) {
            parts << number(point.value(key),unit);
            if (key != "completed") parts << tr("%1 reporting").arg(number(point.value(key + "Known")));
        } else {
            parts << tr("No measurement");
        }
        if (point.value("failures").toInt() > 0)
            parts << tr("%1 failed").arg(number(point.value("failures")));
        if (point.value("restarts").toInt() > 0)
            parts << (point.value("restarts").toInt() == 1 ? tr("1 restart") :
                      tr("%1 restarts").arg(number(point.value("restarts"))));
        caption->setText(parts.join("   ·   "));
        setAccessibleDescription(caption->text());
        update();
    }
    void inspectPointer(const QMouseEvent *event)
    {
        const auto area = plot();
        if (area.width() > 0) inspect(int((event->position().x() - area.left()) * bins.size() / area.width()));
    }
protected:
    void mousePressEvent(QMouseEvent *event) override { inspectPointer(event); }
    void mouseMoveEvent(QMouseEvent *event) override {
        if (!Dashboard::accessibility.quietLiveUpdates) inspectPointer(event);
    }
    void keyPressEvent(QKeyEvent *event) override
    {
        switch (event->key()) {
        case Qt::Key_Left: inspect(selected - 1); break;
        case Qt::Key_Right: inspect(selected + 1); break;
        case Qt::Key_Home: inspect(0); break;
        case Qt::Key_End: inspect(int(bins.size()) - 1); break;
        default: QWidget::keyPressEvent(event); break;
        }
    }
    void paintEvent(QPaintEvent *) override
    {
        if (bins.isEmpty()) return;
        const auto area = plot();
        const qreal step = area.width() / bins.size();
        if (step <= 0 || area.height() <= 0) return;
        QPainter p(this);
        const QColor accent = caption ? caption->palette().color(QPalette::WindowText) : palette().color(QPalette::Highlight);
        const QColor gap("#ffb570");
        p.setPen(QColor("#40434d"));
        for (int i = 0; i <= 4; ++i) {
            const qreal y = area.top() + area.height() * i / 4.;
            p.drawLine(QPointF(area.left(), y), QPointF(area.right(), y));
        }
        for (int i = 0; i < bins.size(); ++i) {
            const qreal x = area.left() + step * i;
            const auto value = bins.at(i).value(key);
            const qreal bar = value.isDouble() ? (std::max)(2., value.toDouble() * area.height() / maximum) : 2.;
            const qreal y = area.bottom() - bar;
            if (i == selected) p.fillRect(QRectF(x, area.top(), step, area.height()), QColor(245, 245, 255, 32));
            const auto color = value.isDouble() ? (selected == i ? accent.lighter(135) : accent) : gap;
            if (value.isDouble())
                p.fillRect(QRectF(x + .1 * step, y, .8 * step, bar), color);
            else
                p.fillRect(QRectF(x + .25 * step, y, .5 * step, 1), color);
        }
        p.setPen(QColor("#c7d6e5"));
        const auto labels = QRectF(area.left(), area.bottom() + 4, area.width(), fontMetrics().height());
        const auto first=time(bins.first().value("from")), last=time(bins.last().value("from"));
        p.drawText(labels, Qt::AlignLeft, fontMetrics().elidedText(first,Qt::ElideRight,int(labels.width())));
        if (first!=last && fontMetrics().horizontalAdvance(first+last)+8<labels.width())
            p.drawText(labels, Qt::AlignRight, last);
        if (hasFocus()) {
            p.setPen(Qt::white);
            p.drawRect(rect().adjusted(0, 0, -1, -1));
        }
    }
public:
    Timeline(QLabel *readout, QWidget *parent) : QWidget(parent), caption(readout)
    {
        setFocusPolicy(Qt::StrongFocus);
        setMouseTracking(true);
        setAccessibleName(tr("Request timeline. Use arrow keys to inspect intervals."));
        setToolTip(tr("Select an interval with the mouse or arrow keys. Short dashes indicate missing evidence."));
        setMinimumHeight(104);
        setMaximumHeight(132);
        setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Expanding);
    }
    void display(const QJsonObject &reply, const QJsonObject &row, const QString &field)
    {
        bins.clear();
        maximum = 0;
        key = field;
        unit = key=="completed" ? tr(" completed") : QString();
        for (const QJsonValue item:reply.value("guide").toArray()) {
            const auto text=item["unit"].toString();
            if (item["key"]==key && !text.isEmpty()) { unit=" "+text; break; }
        }
        const auto from = reply.value("from").toInteger();
        const auto until = reply.value("until").toInteger();
        const auto width = reply.value("binSeconds").toInteger();
        if (width <= 0 || from < 0 || until <= from || (until-from-1)/width>=48) {
            const auto empty=tr("No measured intervals");
            if (caption) caption->setText(empty);
            setAccessibleDescription(empty);
            update();
            return;
        }
        for (qint64 i=0;i<=(until-from-1)/width;++i)
            bins.append(QJsonObject{{"from",from+i*width}});
        int latest = 0;
        const auto entries = row.value("timeline").toArray();
        for (const auto &value : entries) {
            const auto entry = value.toObject();
            const auto stamp = entry.value("from").toInteger();
            if (stamp < from || stamp >= until || (stamp-from)%width) continue;
            const auto index = (stamp - from) / width;
            if (index >= bins.size()) continue;
            bins[index] = entry;
            if (entry.value(key).isDouble()) {
                maximum = (std::max)(maximum, entry.value(key).toDouble());
                latest = qMax(latest,int(index));
            }
        }
        if (maximum<=0) maximum=1;
        inspect(latest);
    }
};
} // namespace LabDisplay

class LabPanel final : public QWidget {
    Q_DISABLE_COPY_MOVE(LabPanel)
    Q_DECLARE_TR_FUNCTIONS(LabPanel)
    QComboBox *mode = new QComboBox(this);
    QComboBox *period = new QComboBox(this);
    QComboBox *runtime = new QComboBox(this);
    QComboBox *state = new QComboBox(this);
    QComboBox *vary = new QComboBox(this);
    QComboBox *before = new QComboBox(this);
    QComboBox *after = new QComboBox(this);
    QComboBox *group = new QComboBox(this);
    QComboBox *metric = new QComboBox(this);
    QPushButton *refresh = new QPushButton(tr("Refresh"), this);
    QLabel *summary = new QLabel(this);
    QLabel *notice = new QLabel(this);
    QLabel *caption = new QLabel(this);
    QLabel *hint = new QLabel(this);
    QLabel *count = new QLabel(this);
    QScrollArea *results = new QScrollArea(this);
    QWidget *cards = new QWidget(this);
    QGridLayout *tiles = new QGridLayout(cards);
    QList<QLabel *> readings;
    int columns = 0;
    QFrame *chart = new QFrame(this);
    LabDisplay::Timeline *timeline = new LabDisplay::Timeline(caption, chart);
    QTableWidget *table = new QTableWidget(this);
    QJsonObject reply;
    QStringList runtimeVersions, modelRevisions;
    struct Comparison {
        QString earlier, later, selected;
    };
    Comparison runtimePair, modelPair;
    QString selectedBuild;
    QStringList comparisonArguments;
    QJsonObject comparisonReport;
    quint64 generation = 0;
    bool running = false, queued = false;

    bool comparing() const { return mode->currentIndex() == 1; }
    bool devices() const { return mode->currentIndex() == 2; }
    Comparison &pair() { return vary->currentIndex() ? modelPair : runtimePair; }
    QString &selection() { return comparing() ? pair().selected : selectedBuild; }
    bool ready() const {
        return !comparing() || (!before->currentText().isEmpty() && !after->currentText().isEmpty()
                                && before->currentText() != after->currentText());
    }
    QJsonObject current() const {
        const auto rows = reply.value("rows").toArray();
        const int index = group->currentIndex();
        return index >= 0 && index < rows.size() ? rows.at(index).toObject() : QJsonObject{};
    }

    void fit() {
        const auto across = width() < fontMetrics().horizontalAdvance("00000000000000000000") * 4 ? 2 : 4;
        if (across != columns) {
            columns = across;
            for (int i = 0; i < readings.size(); ++i) {
                auto *reading = readings.at(i);
                tiles->removeWidget(reading);
                tiles->addWidget(reading, i / across, i % across);
            }
        }
        if (table->columnCount() > 0) {
            const bool narrow = width() < fontMetrics().horizontalAdvance("0000000000") * 8;
            table->horizontalHeader()->setSectionResizeMode(0, narrow ? QHeaderView::ResizeToContents : QHeaderView::Stretch);
            const int scroll = table->horizontalScrollBar()->sizeHint().height();
            table->setFixedHeight(table->horizontalHeader()->sizeHint().height() +
                                  table->verticalHeader()->length() + 2 * table->frameWidth() + scroll);
        }
    }

    void card(int i, const QString &label, const QString &value, const QString &detail) {
        auto *tile = readings.at(i);
        tile->setText(QStringLiteral("%1<br><span style='font-size:large;color:#e8e9ed'><b>%2</b></span><br>%3")
                          .arg(label.toHtmlEscaped(), value.toHtmlEscaped(), detail.toHtmlEscaped()));
        tile->setAccessibleName(label + "  " + value + "  " + detail);
        tile->setToolTip(tile->accessibleName());
    }

    static QString band(const QJsonValue &n) {
        if (!n.isDouble()) return QStringLiteral("—");
        const auto start = n.toInteger();
        return start ? LabDisplay::number(n) + "–" + QLocale().toString(start * 2 - 1) : QStringLiteral("0");
    }
    void headings(const QStringList &labels) {
        table->clear();
        table->setRowCount(0);
        table->setColumnCount(labels.size());
        table->setHorizontalHeaderLabels(labels);
        table->horizontalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
        table->horizontalHeader()->setSectionResizeMode(0, QHeaderView::Stretch);
    }
    void append(const QStringList &values, const QString &help) {
        const int row = table->rowCount();
        table->insertRow(row);
        for (int i = 0; i < values.size(); ++i) {
            auto *item = new QTableWidgetItem(values.at(i));
            if (i) item->setTextAlignment(Qt::AlignRight | Qt::AlignVCenter);
            item->setToolTip(help);
            table->setItem(row, i, item);
        }
    }
    void details() {
        const auto *item = table->item(table->currentRow(), 0);
        hint->setText(item ? item->toolTip() : QString{});
    }
    void renderDevices() {
        using namespace LabDisplay;
        const auto sensors = reply.value("devices").toArray();
        const auto processes = reply.value("processes").toObject();
        cards->setVisible(!sensors.isEmpty());
        if (!sensors.isEmpty()) {
            const auto sensor = sensors.first().toObject();
            card(0, tr("Device busy"), number(sensor.value("busyPct"), "%"), sensor.value("id").toString());
            card(1, tr("VRAM used"), bytes(sensor.value("vramUsedBytes")), tr("Total %1").arg(bytes(sensor.value("vramTotalBytes"))));
            card(2, tr("Temperature"), number(sensor.value("temperatureC"), " °C"), tr("GPU sensor"));
            card(3, tr("Power"), number(sensor.value("powerW"), " W"), tr("Sensor reading"));
        }
        QStringList text = {tr("Device sensors  ·  %1").arg(time(reply.value("sampledAt")))};
        if (sensors.isEmpty()) text << tr("No supported device readings.");
        const auto adapters = reply.value("adapters").toObject();
        for (auto it = adapters.constBegin(); it != adapters.constEnd(); ++it)
            if (it.value() != "reported") text << it.key() + "  " + it.value().toString();
        if (reply.value("truncated").toBool()) text << tr("The device or process sample limit was reached.");
        text << tr("Runtime processes  ·  %1").arg(processes.value("state").toString());
        if (processes.value("state") == "fresh") {
            const auto cores = number(processes.value("runtimeCPUCores"));
            text << tr("%1 CPU  ·  %2  ·  %3 RAM  ·  %4 worker GPU")
                .arg(number(processes.value("runtimeCPUPct"), "%"), cores == number(1) ? tr("1 core") : tr("%1 cores").arg(cores),
                     bytes(processes.value("runtimeMemoryBytes")), number(processes.value("workerGPUMsPerSecond"), " ms/s"));
            text << tr("Process sample %1  ·  Workers measured %2/%3")
                .arg(time(processes.value("sampledAt")), number(processes.value("workersWithGPUCounters")),
                     number(processes.value("workers")));
        }
        summary->setText(text.join('\n'));
        QStringList labels = {tr("Device"), tr("Busy"), tr("VRAM used"), tr("Total"), tr("Temperature"), tr("Power")};
        const bool workers = std::any_of(sensors.cbegin(), sensors.cend(), [](const QJsonValue &value) {
            return value.toObject().value("workerMemory").isObject();
        });
        if (workers) labels << tr("Worker VRAM");
        headings(labels);
        for (const auto &item : sensors) {
            const auto data = item.toObject();
            QStringList info = {data.value("source").toString(), data.value("state").toString()};
            if (data.value("powerScope").isString()) info << data.value("powerScope").toString();
            const auto denied = data.value("denied").toArray();
            for (const auto &field : denied) info << tr("Access denied for %1").arg(field.toString());
            QStringList cells = {data.value("id").toString(), number(data.value("busyPct"), "%"), bytes(data.value("vramUsedBytes")),
                              bytes(data.value("vramTotalBytes")), number(data.value("temperatureC"), " °C"),
                              number(data.value("powerW"), " W")};
            const auto memory = data.value("workerMemory").toObject();
            if (workers) cells << bytes(memory.value("bytes"));
            if (!memory.isEmpty()) info << tr("Worker VRAM %1  ·  %2 / %3 measured")
                .arg(memory.value("state").toString(), number(memory.value("measured")), number(memory.value("eligible")));
            append(cells, info.join("  ·  "));
        }
        notice->setText(reply.value("note").toString());
    }
    void renderMetrics() {
        using namespace LabDisplay;
        const auto row = current();
        cards->show();
        const auto metrics = row.value("metrics").toObject();
        const auto guide = reply.value("guide").toArray();
        const QSignalBlocker guard(metric);
        const auto selected = metric->currentData();
        metric->clear();
        metric->addItem(tr("Completions"), "completed");
        QStringList text;
        if (row.value("hostID").isString())
            text << row.value("platform").toString() + "  ·  " + row.value("hostID").toString();
        if (row.value("contextTokens").isDouble()) text << tr("Context %1 tok").arg(number(row.value("contextTokens")));
        const auto efficiency = row.value("efficiency").toObject();
        if (!efficiency.isEmpty()) {
            text << tr("Output tokens/J  %1  ·  %2")
                    .arg(efficiency.value("value").toString(), efficiency.value("detail").toString());
        }
        if (comparing()) {
            const auto assessment = row.value("assessment").toString().replace('-', ' ');
            card(0, tr("Before"), number(row.value("beforeRequests")), tr("Matched requests"));
            card(1, tr("After"), number(row.value("afterRequests")), tr("Matched requests"));
            card(2, tr("Concurrent"), number(row.value("concurrency")), row.value("state").toString());
            card(3, tr("Slower metrics"), QString::number(row.value("slower").toArray().size()), assessment);
            text << tr("Input %1   Cached %2   Output %3").arg(band(row.value("inputBand")), band(row.value("cachedBand")),
                                                                  band(row.value("outputBand")));
            text << tr("Queue depth %1").arg(number(row.value("queueDepth")));
            text << tr("Confidence %1").arg(row.value("confidence").toString());
            headings({tr("Metric"), tr("P50 before"), tr("P50 after"), tr("Change"), tr("Assessment")});
        } else {
            card(0, tr("Requests"), number(row.value("requests")),
                 tr("%1 cold · %2 warm").arg(number(row.value("cold"))).arg(number(row.value("warm"))));
            card(1, tr("Decode · tok/s"), number(row.value("weightedDecodeTPS")), tr("Weighted output"));
            card(2, tr("Prefill · tok/s"), number(row.value("weightedPrefillTPS")), tr("Processed input"));
            const auto restartCount = row.value("restarts");
            const auto restarts = restartCount.toInt() == 1 ? tr("1 restart") : tr("%1 restarts").arg(number(restartCount));
            card(3, tr("Failures"), number(row.value("failures")),
                 tr("%1 OOM · %2").arg(number(row.value("outOfMemory"))).arg(restarts));
            if (row.value("energyWh").isDouble()) text << tr("%1 attributed  ·  Electricity est. USD %2")
                .arg(number(row.value("energyWh")," Wh",5), number(row.value("electricityUSD"),{},7));
            headings({tr("Measurement"), tr("Samples"), "P50", "P90", "P95", "P99"});
        }
        summary->setText(text.join("    ·    "));
        summary->setVisible(!text.isEmpty());
        const QStringList selectable = {"decode-tps","prefill-tps","reported-tps","ttft-ms","queue-ms","load-ms"};
        for (const auto &item : guide) {
            const auto def = item.toObject();
            const auto key = def.value("key").toString();
            if (!metrics.contains(key)) continue;
            const auto values = metrics.value(key).toObject();
            const auto label = title(def);
            QString help = def.value("reason").toString();
            if (comparing()) {
                const auto old = values.value("before").toObject();
                const auto newer = values.value("after").toObject();
                help += tr("\nSamples %1 → %2    P90 %3 → %4    P95 %5 → %6    P99 %7 → %8")
                    .arg(number(old.value("samples")), number(newer.value("samples")), number(old.value("p90")),
                         number(newer.value("p90")), number(old.value("p95")), number(newer.value("p95")),
                         number(old.value("p99")), number(newer.value("p99")));
                append({label, number(old.value("p50")), number(newer.value("p50")), number(values.value("medianChangePct"),"%"),
                        values.value("state").toString().replace('-', ' ')}, help);
            } else {
                append({label, number(values.value("samples")), number(values.value("p50")), number(values.value("p90")),
                        number(values.value("p95")), number(values.value("p99"))}, help);
                if (selectable.contains(key)) metric->addItem(label, key);
            }
        }
        metric->setCurrentIndex((std::max)(0, metric->findData(selected)));
        if (!comparing()) timeline->display(reply, row, metric->currentData().toString());
        QStringList notes;
        if (comparing() && row.value("action").isString()) notes << row.value("action").toString();
        if (reply.value("partial").toBool()) notes << tr("Incomplete history. Performance findings suppressed.");
        if (group->count() < reply.value("matches").toInt()) notes << tr("Narrow the period to see more groups.");
        if (table->rowCount() == 0) notes << tr("No request timings or energy were reported.");
        notes << reply.value("note").toString();
        notice->setText(notes.join("  "));
    }
    void render() {
        const QSignalBlocker silent(table);
        if (!devices()) {
            group->setToolTip(group->currentData(Qt::ToolTipRole).toString());
            // A filter or the 100-row limit can hide the pinned machine.
            // Keep its key for a later refresh, but never show another row's data.
            if (group->currentIndex() < 0) {
                for (auto *item : QList<QWidget*>{cards, summary, chart, table, hint}) item->hide();
                notice->setText(tr("The previous selection is outside these results. Choose a result or adjust the filters."));
                return;
            }
            selection() = group->currentData().toString();
        }
        chart->setVisible(!devices() && !comparing());
        summary->show();
        if (devices()) renderDevices();
        else renderMetrics();
        const bool hasRows = table->rowCount() > 0;
        table->setVisible(hasRows);
        hint->setVisible(hasRows);
        if (hasRows) table->setCurrentCell(0,0);
        details();
        fit();
    }
    void clear(const QString &message) {
        reply = {};
        count->clear();
        for (auto *item : QList<QWidget*>{group, cards, summary, chart, table, hint}) item->hide();
        notice->setText(message);
    }
    void display(const QJsonObject &result) {
        if (result.contains("error")) { clear(result.value("error").toString()); return; }
        reply = result;
        const auto rows = result.value("rows").toArray();
        const QSignalBlocker guard(group);
        group->clear();
        if (!devices() && !comparing()) {
            runtimeVersions.clear();
            modelRevisions.clear();
        }
        int i = 0;
        for (const auto &item : rows) {
            const auto row = item.toObject();
            const auto title = row.value("selectionTitle").toString();
            const auto key = row.value("selectionKey").toString();
            if (key.isEmpty() || title.isEmpty()) {
                clear(tr("The laboratory result has no build identity. Refresh the report."));
                return;
            }
            group->addItem(QString::number(++i) + "   ·   " + title, key);
            group->setItemData(i - 1, "<qt>" + title.toHtmlEscaped() + "</qt>", Qt::ToolTipRole);
            if (!comparing()) {
                if (row.value("runtimeVersion").isString()) runtimeVersions << row.value("runtimeVersion").toString();
                if (row.value("modelRevision").isString()) modelRevisions << row.value("modelRevision").toString();
            }
        }
        group->setVisible(!rows.isEmpty());
        if (!devices()) {
            const int matches = reply.value("matches").toInt();
            const QString unit = comparing() ? tr("%1 matched") : matches == 1 ? tr("%1 build") : tr("%1 builds");
            count->setText(unit.arg(QLocale().toString(matches)));
        }
        if (!devices() && !rows.isEmpty()) {
            group->setPlaceholderText(tr("Choose a result"));
            group->setCurrentIndex(selection().isEmpty() ? 0 : group->findData(selection()));
        }
        if (!devices() && rows.isEmpty()) {
            clear(comparing() || reply.value("state") == "no-source" ? reply.value("note").toString()
                  : tr("No local usage in this selection. Check the period, filters and source indexing."));
            return;
        }
        render();
    }
    void load() {
        const auto token = ++generation;
        queued = false;
        refresh->setEnabled(!running && ready());
        if (!isVisible()) return;
        if (!ready()) { clear(tr("Choose two distinct versions, then select Compare. Only matching workloads can be compared.")); return; }
        if (running) { clear(tr("Reading measurements…")); queued = true; return; }
        QStringList args = {"lab"};
        if (devices()) args << "devices";
        else {
            if (comparing()) args << "compare" << "--vary" << vary->currentData().toString()
                                  << "--before" << before->currentText() << "--after" << after->currentText();
            args << "--details" << "--limit" << "100" << "--since" << period->currentData().toString();
            if (runtime->currentIndex()) args << "--runtime" << runtime->currentText();
            if (state->currentIndex()) args << "--state" << state->currentData().toString();
        }
        running = true;
        refresh->setEnabled(false);
        if (comparing() && comparisonArguments == args && !comparisonReport.isEmpty()) display(comparisonReport);
        else clear(tr("Reading measurements…"));
        auto *watcher = new QFutureWatcher<QJsonObject>(this);
        const auto complete = [this, watcher, token, args] {
            watcher->deleteLater();
            running = false;
            refresh->setEnabled(ready());
            if (token == generation && isVisible()) {
                const auto result = watcher->result();
                if (comparing()) {
                    comparisonArguments = args;
                    comparisonReport = result.contains("error") ? QJsonObject{} : result;
                }
                display(result);
            }
            if (queued && isVisible()) load();
        };
        connect(watcher, &QFutureWatcher<QJsonObject>::finished, this, complete);
        const auto read = [args] { return Engine::query(args); };
        watcher->setFuture(QtConcurrent::run(read));
    }
    void versions() {
        auto choices = vary->currentIndex() ? modelRevisions : runtimeVersions;
        choices.removeDuplicates();
        choices.sort();
        for (auto *field : {before, after}) {
            const QSignalBlocker guard(field);
            field->clear();
            field->addItems(choices);
            field->setCurrentIndex(-1);
            field->setEditText(field == before ? pair().earlier : pair().later);
        }
    }
    void switchPage() {
        for (auto *item : {period, runtime, state}) item->setVisible(!devices());
        for (auto *item : {vary, before, after}) item->setVisible(comparing());
        if (comparing()) versions();
        refresh->setText(comparing() ? tr("Compare") : tr("Refresh"));
        load();
    }
protected:
    void resizeEvent(QResizeEvent *event) override {
        QWidget::resizeEvent(event);
        fit();
    }
    void showEvent(QShowEvent *event) override {
        QWidget::showEvent(event);
        switchPage();
    }
    void hideEvent(QHideEvent *event) override {
        ++generation;
        queued = false;
        QWidget::hideEvent(event);
    }
public:
    LabPanel() {
        auto *body = new QVBoxLayout(this);
        body->setContentsMargins(0,0,0,0);
        body->setSpacing(8);
        auto *top = new QHBoxLayout;
        auto *filters = new QHBoxLayout;
        auto *changes = new QHBoxLayout;
        auto *plot = new QVBoxLayout(chart);
        const auto add = [](QHBoxLayout *layout, QComboBox *combo, const QString &name) {
            combo->setAccessibleName(name);
            combo->setMinimumContentsLength(5);
            combo->setSizeAdjustPolicy(QComboBox::AdjustToMinimumContentsLengthWithIcon);
            combo->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Fixed);
            if (layout) layout->addWidget(combo,1);
        };
        mode->addItems({tr("Requests"),tr("Compare builds"),tr("Devices")});
        mode->setObjectName("labMode");
        vary->setObjectName("labVary");
        before->setObjectName("labBefore");
        after->setObjectName("labAfter");
        refresh->setObjectName("labRefresh");
        period->setObjectName("labPeriod");
        group->setObjectName("labGroup");
        metric->setObjectName("labMetric");
        summary->setAccessibleName(tr("Local AI summary"));
        add(top, mode, tr("Local AI lab view"));
        mode->setMaximumWidth(240);
        top->addStretch();
        top->addWidget(count);
        top->addWidget(refresh);
        period->addItem(tr("15 minutes"),"15m");
        period->addItem(tr("1 hour"),"1h");
        period->addItem(tr("24 hours"),"24h");
        period->addItem(tr("7 days"),"7d");
        period->addItem(tr("30 days"),"30d");
        period->setCurrentIndex(3);
        runtime->addItems({tr("All runtimes"),"ollama","lmstudio","llama.cpp","vllm","mlx"});
        state->addItem(tr("All starts"));
        state->addItem(tr("Cold"),"cold");
        state->addItem(tr("Warm"),"warm");
        add(filters, period, tr("Period"));
        add(filters, runtime, tr("Runtime"));
        add(filters, state, tr("Start state"));
        vary->addItem(tr("Runtime version"),"runtime");
        vary->addItem(tr("Model revision"),"model");
        add(changes, vary, tr("Version to compare"));
        add(changes, before, tr("Earlier version"));
        add(changes, after, tr("Later version"));
        for (auto *field : {before, after}) {
            field->setEditable(true);
            field->setInsertPolicy(QComboBox::NoInsert);
            field->lineEdit()->setPlaceholderText(field == before ? tr("Before") : tr("After"));
            field->lineEdit()->setMaxLength(96);
            const auto invalidate = [this, field](const QString &version) {
                auto &edit = pair();
                auto &currentVersion = field == before ? edit.earlier : edit.later;
                if (version == currentVersion) return;
                currentVersion = version;
                edit.selected.clear();
                ++generation;
                queued = false;
                refresh->setEnabled(!running && ready());
                clear(tr("Select Compare to match versions by host, model, settings and load."));
            };
            connect(field, &QComboBox::editTextChanged, this, invalidate);
            connect(field->lineEdit(), &QLineEdit::returnPressed, this, &LabPanel::load);
        }
        add(nullptr, group, tr("Recorded build or matched workload"));
        add(nullptr, metric, tr("Timeline measure"));
        for (auto *label : {summary, notice, caption, hint}) {
            label->setTextFormat(Qt::PlainText);
            label->setWordWrap(true);
            label->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            label->setTextInteractionFlags(Qt::TextSelectableByMouse);
        }
        tiles->setContentsMargins(0,0,0,0);
        for (int i = 0; i < 4; ++i) {
            auto *tile = new QLabel(cards);
            tile->setObjectName("tile");
            tile->setTextFormat(Qt::RichText);
            tile->setWordWrap(true);
            tile->setSizePolicy(QSizePolicy::Ignored, QSizePolicy::Preferred);
            readings.append(tile);
        }
        summary->setObjectName("status");
        caption->setObjectName("status");
        chart->setObjectName("chartBox");
        plot->addWidget(metric);
        plot->addWidget(timeline, 1);
        plot->addWidget(caption);
        table->setAccessibleName(tr("Local performance measurements"));
        table->setObjectName("labMeasurements");
        table->setSelectionBehavior(QAbstractItemView::SelectRows);
        table->setSelectionMode(QAbstractItemView::SingleSelection);
        table->setEditTriggers(QAbstractItemView::NoEditTriggers);
        table->setAlternatingRowColors(true);
        table->verticalHeader()->hide();
        table->setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        table->horizontalHeader()->setMinimumSectionSize(44);
        table->verticalHeader()->setSectionResizeMode(QHeaderView::ResizeToContents);
        table->setSizeAdjustPolicy(QAbstractScrollArea::AdjustIgnored);
        body->addLayout(top);
        body->addLayout(filters);
        body->addLayout(changes);
        body->addWidget(group);
        auto *content = new QWidget(results);
        auto *data = new QVBoxLayout(content);
        data->setContentsMargins(0,0,0,0);
        data->setSpacing(9);
        data->addWidget(cards);
        data->addWidget(summary);
        data->addWidget(chart);
        data->addWidget(table);
        data->addWidget(hint);
        data->addWidget(notice);
        data->addStretch();
        results->setFrameShape(QFrame::NoFrame);
        results->setWidgetResizable(true);
        results->setWidget(content);
        results->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
        body->addWidget(results, 1);
        connect(mode, &QComboBox::currentIndexChanged, this, &LabPanel::switchPage);
        for (auto *field : {period, runtime, state}) connect(field, &QComboBox::currentIndexChanged, this, &LabPanel::load);
        const auto changeDimension = [this] { versions(); load(); };
        connect(vary, &QComboBox::currentIndexChanged, this, changeDimension);
        connect(group, &QComboBox::currentIndexChanged, this, &LabPanel::render);
        const auto changeMetric = [this] { timeline->display(reply, current(), metric->currentData().toString()); };
        connect(metric, &QComboBox::currentIndexChanged, this, changeMetric);
        connect(table, &QTableWidget::currentCellChanged, this, &LabPanel::details);
        setTabOrder(mode, refresh);
        setTabOrder(refresh, period);
        setTabOrder(period, runtime);
        setTabOrder(runtime, state);
        setTabOrder(state, vary);
        setTabOrder(vary, before);
        setTabOrder(before, after);
        setTabOrder(after, group);
        setTabOrder(group, metric);
        setTabOrder(metric, timeline);
        setTabOrder(timeline, table);
        connect(refresh, &QPushButton::clicked, this, &LabPanel::load);
        clear({});
    }
};
