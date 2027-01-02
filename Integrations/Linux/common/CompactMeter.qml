import QtQuick
import QtQuick.Layouts
import QtQuick.Controls.Basic as Controls
import "Glance.js" as Model

Controls.AbstractButton {
    id: button
    required property MeterFeed feed
    property bool vertical: false
    readonly property var plan: feed.summaryOnly ? null : feed.quota
    readonly property bool hasLogo: plan !== null && plan.provider >= 0
    readonly property string primary: {
        if (!feed.hasReading)
            return feed.status
        const selected = feed.provider >= 0 || feed.minutes !== 0
        if (!plan && selected && !feed.summaryOnly)
            return qsTr("No plan data")
        if (!plan || (!selected && feed.preset !== "quota"))
            return feed.frame.compact
        const percent = feed.showPercentage || !hasLogo ? Model.percentage(plan.left) : ""
        const reset = feed.showReset && plan.reset
            ? Qt.formatDateTime(new Date(plan.reset * 1000), "ddd hh:mm") : ""
        return [percent, reset].filter(text => text.length > 0).join(" · ")
    }
    readonly property string prefix: feed.state === "partial" ? "◐ " : ""
    Accessible.name: feed.description
    Accessible.description: qsTr("Show AgentMeter readings")
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true
    padding: 3
    visible: !feed.muted
    implicitWidth: feed.muted ? 1 : vertical ? 34 : contentItem.implicitWidth + leftPadding + rightPadding
    implicitHeight: feed.muted ? 1 : vertical ? contentItem.implicitHeight + topPadding + bottomPadding : 34
    Keys.onReturnPressed: clicked()
    Keys.onEnterPressed: clicked()
    background: Rectangle {
        radius: 6
        color: button.hovered || button.down ? button.feed.tint(button.feed.foreground, 0.12) : "transparent"
        border.width: button.visualFocus ? 2 : 0
        border.color: button.feed.foreground
    }
    contentItem: GridLayout {
        columns: button.vertical ? 1 : 3
        columnSpacing: 5
        rowSpacing: 2
        QuotaLogo {
            visible: button.hasLogo
            provider: button.plan ? button.plan.provider : -1
            remaining: button.plan ? button.plan.left : 0
            dark: button.feed.dark
            paletteIndex: button.feed.paletteIndex
            Layout.alignment: Qt.AlignCenter
            Layout.preferredHeight: button.vertical ? 26 : Math.min(36, button.availableHeight)
            Layout.preferredWidth: button.vertical ? Math.min(36, button.availableWidth)
                                                    : Math.min(36, button.availableHeight)
        }
        Text {
            visible: !button.vertical && button.feed.selection !== "@local"
            text: button.feed.scope
            textFormat: Text.PlainText
            color: button.feed.foreground
            opacity: 0.8
            elide: Text.ElideRight
            Layout.maximumWidth: 110
            Accessible.ignored: true
        }
        Text {
            visible: text.length > 0
            text: button.prefix + button.primary
            textFormat: Text.PlainText
            font.weight: Font.DemiBold
            color: button.feed.foreground
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            Layout.maximumWidth: button.vertical ? button.availableWidth : 210
            Layout.alignment: Qt.AlignCenter
            Accessible.ignored: true
        }
    }
}
