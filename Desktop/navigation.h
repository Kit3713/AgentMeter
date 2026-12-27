#pragma once
#include "limits.h"
#include <QtWidgets>

// Keyboard-focusable provider controls. Only known quota windows get a ring.
class ProviderButton final : public QAbstractButton {
    QPixmap logo, secondary;
    QString total, shortWindow, week;
    QColor tint;
    double remaining=-1;
public:
    ProviderButton() {
        setCheckable(true);
        setFixedHeight(58);
        setSizePolicy(QSizePolicy::Expanding,QSizePolicy::Fixed);
        setCursor(Qt::PointingHandCursor);
    }
    void refresh(const QString &name,const QString &tokens,const QJsonObject &quotas,const QString &tip) {
        const int i=Limits::providers().indexOf(name);
        if (text()!=name) {
            setText(name);
            const QStringList files{"codex","claude","antigravity","antigravity","grok"};
            const QStringList colors{"#67b7ff","#ffa677","#54d8bc","#bf9bff","#a1bce8"};
            int j=name=="Grok" ? 4 : (i>=0 ? Accounts::all().at(i).kind : -1);
            tint=QColor(colors.value(j,"#96c9ed"));
            logo=j>=0 ? QPixmap(":/icons/"+files[j]+".png") : QPixmap();
            secondary=(i==2 || i==3) ? QPixmap(i==2 ? ":/icons/gemini.png" : ":/icons/claude.png") : QPixmap();
        }
        total=tokens;
        remaining=-1;
        auto label=[&](int span) -> QString {
            if (i<0) return {};
            const auto win=quotas.value(Limits::key(i,span)).toObject();
            QString value="—";
            if (win["uncapped"].toBool()) value=win["plan"].toString()+" ∞";
            else if (win["remainingPct"].isDouble()) {
                const double n=win["remainingPct"].toDouble();
                remaining=remaining<0 ? n : qMin(remaining,n);
                value=QString::number(n,'f',n>0 && n<1 ? 1 : 0)+"%";
            }
            return (span==300 ? "5h  " : "7d  ")+value;
        };
        shortWindow=label(300);
        week=label(10080);
        setAccessibleName(name+", "+tokens+" tokens today, "+shortWindow+" "+week);
        setToolTip(Qt::convertFromPlainText(tip));
        update();
    }
    void resizeEvent(QResizeEvent *e) override {
        QAbstractButton::resizeEvent(e);
        const int needed=width()<200 && !shortWindow.isEmpty() ? 82 : 58;
        if (height()!=needed) setFixedHeight(needed);
    }
    void paintEvent(QPaintEvent *) override {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        p.setRenderHint(QPainter::SmoothPixmapTransform);
        p.setPen(hasFocus()?QPen(tint):QPen(Qt::NoPen));
        p.setBrush(isChecked()?QColor("#213a3a"):underMouse()?QColor("#282c33"):Qt::transparent);
        p.drawRoundedRect(rect().adjusted(1,1,-1,-1),8,8);
        auto font=p.font();
        font.setPixelSize(13);
        font.setWeight(QFont::DemiBold);
        p.setFont(font);
        p.setPen(tint);
        if (logo.isNull()) p.drawText(QRect(5,12,28,34),Qt::AlignCenter,text().section('/',-1).trimmed().left(1));
        else p.drawPixmap(QRect(7,18,22,22),logo);
        if (!secondary.isNull()) p.drawPixmap(QRect(20,28,14,14),secondary);
        p.setPen(QColor("#edf1f5"));
        const auto display=Accounts::base(text())!=text() ? text().section(" / ",1) :
            width()<200 && text()=="Claude Code" ? QString("Claude") : QString(text()).remove("AG ").remove("API / ");
        p.drawText(38,23,p.fontMetrics().elidedText(display,Qt::ElideRight,shortWindow.isEmpty() ? width()-44 : width()<200 ? width()-73 : width()-156));
        p.setPen(tint);
        font.setPixelSize(12);
        p.setFont(font);
        p.drawText(38,43,total);

        const int x=width()-36;
        if (remaining>=0) {
            const QRectF circle(x,14,28,28);
            p.setPen(QPen(QColor("#363a43"),4));
            p.setBrush(Qt::NoBrush);
            p.drawEllipse(circle);
            if (remaining>0) {
                p.setPen(QPen(tint,4,Qt::SolidLine,Qt::RoundCap));
                p.drawArc(circle,90*16,-qRound(remaining*57.6));
            }
        }
        font.setPixelSize(11);
        p.setFont(font);
        if (!shortWindow.isEmpty()) {
            p.setPen(QColor("#c5cbd6"));
            if (width()<200) {
                p.drawText(QRect(7,47,width()-10,16),Qt::AlignLeft|Qt::AlignVCenter,shortWindow);
                p.drawText(QRect(7,63,width()-10,16),Qt::AlignLeft|Qt::AlignVCenter,week);
                return;
            }
            p.drawText(QRect(103,8,x-107,20),Qt::AlignRight|Qt::AlignVCenter,shortWindow);
            p.drawText(QRect(100,28,x-107,20),Qt::AlignRight|Qt::AlignVCenter,week);
        }
    }
};

inline QIcon sectionIcon(int i) {
    QPixmap map(48,48);
    map.fill(Qt::transparent);
    QPainter p(&map);
    p.scale(2,2);
    p.setRenderHint(QPainter::Antialiasing);
    p.setPen(QPen(QColor("#bac6d2"),1.6,Qt::SolidLine,Qt::RoundCap,Qt::RoundJoin));
    switch (i) {
    case 0:
        p.drawPolygon(QPolygon{{2,7},{12,2},{22,7},{12,12}});
        for (int y : {12,17}) p.drawPolyline(QPolygon{{2,y},{12,y+5},{22,y}});
        break;
    case 1:
        p.drawRoundedRect(5,5,14,14,2,2);
        p.drawRect(9,9,6,6);
        for (int t : {8,12,16}) {p.drawLine(t,2,t,5);p.drawLine(2,t,5,t);p.drawLine(t,19,t,22);p.drawLine(19,t,22,t);}
        break;
    case 2:
        p.drawRoundedRect(2,12,20,7,2,2);
        p.drawPolyline(QPolygon{{2,14},{6,5},{18,5},{22,14}});
        p.drawPoint(6,16); p.drawPoint(9,16);
        break;
    case 3:
        for (int y : {4,14}) {p.drawRoundedRect(3,y,18,6,2,2);p.drawPoint(6,y+3);p.drawLine(14,y+3,18,y+3);}
        break;
    case 4: p.drawPolyline(QPolygon{{2,12},{6,12},{9,4},{14,20},{17,12},{22,12}}); break;
    case 5: p.drawEllipse(3,3,18,18);p.drawPolyline(QPolygon{{12,6},{12,12},{16,14}});break;
    case 6: p.drawArc(3,3,18,18,-40*16,260*16);p.drawLine(12,13,16,8);p.drawLine(6,19,18,19);break;
    case 8:
        p.drawRoundedRect(2,3,20,18,2,2);
        p.drawLine(9,3,9,21);
        p.drawLine(9,11,22,11);
        break;
    case 7:
        p.drawRoundedRect(8,2,8,6,1,1);
        for (int x : {2,14}) {p.drawRoundedRect(x,15,8,6,1,1);p.drawLine(x+4,15,x+4,11);}
        p.drawLine(6,11,18,11);p.drawLine(12,8,12,11);
        break;
    }
    return QIcon(map);
}
