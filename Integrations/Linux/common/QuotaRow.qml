import QtQuick
import QtQuick.Layouts
import "Glance.js" as Model

Rectangle {
    id: row
    required property MeterFeed feed
    required property var quota
    readonly property string remaining: qsTr("%1 left").arg(Model.percentage(quota.left))
    readonly property string resetLabel: quota.reset
        ? qsTr("Resets %1").arg(Qt.formatDateTime(new Date(quota.reset * 1000), "ddd hh:mm"))
        : qsTr("Reset unknown")
    readonly property var colors: feed.paletteIndex === 5
        ? [feed.foreground, feed.foreground] : Model.colors(quota.provider, feed.paletteIndex)

    implicitHeight: content.implicitHeight + 24
    color: row.feed.tint(feed.foreground, 0.055)
    radius: 10
    Accessible.role: Accessible.StaticText
    Accessible.name: [quota.label, feed.duration(quota), remaining, quota.forecast, resetLabel].filter(Boolean).join(" · ")

    RowLayout {
        id: content
        anchors.fill: parent
        anchors.margins: 12
        spacing: 10
        QuotaLogo {
            visible: row.quota.provider >= 0
            provider: row.quota.provider
            remaining: row.quota.left
            dark: row.feed.dark
            paletteIndex: row.feed.paletteIndex
            Layout.preferredHeight: 38
            Layout.preferredWidth: 38
        }
        ColumnLayout {
            spacing: 5
            Layout.fillWidth: true
            RowLayout {
                Layout.fillWidth: true
                Text {
                    Layout.fillWidth: true
                    text: row.quota.label
                    textFormat: Text.PlainText
                    color: row.feed.foreground
                    font.weight: Font.DemiBold
                    wrapMode: Text.Wrap
                    Accessible.ignored: true
                }
                Text {
                    text: row.remaining
                    textFormat: Text.PlainText
                    color: row.feed.foreground
                    font.weight: Font.DemiBold
                    Accessible.ignored: true
                }
            }
            Rectangle {
                id: track
                Layout.fillWidth: true
                implicitHeight: 6
                radius: height / 2
                color: row.feed.tint(row.feed.foreground, 0.19)
                Rectangle {
                    height: parent.height
                    radius: parent.radius
                    width: track.width * row.quota.left / 100
                    // Keep all stops inside the remaining segment.
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0; color: row.colors[0] }
                        GradientStop {
                            position: row.colors.length === 4 ? 1 / 3 : 0.25
                            color: row.colors.length > 2 ? row.colors[1] : Qt.tint(row.colors[0], row.feed.tint(row.colors[1], 0.25))
                        }
                        GradientStop {
                            position: row.colors.length === 4 ? 2 / 3 : 0.5
                            color: row.colors.length > 2 ? row.colors[2] : Qt.tint(row.colors[0], row.feed.tint(row.colors[1], 0.5))
                        }
                        GradientStop {
                            position: row.colors.length === 4 ? 1 : 0.75
                            color: row.colors.length > 2 ? row.colors[3] : Qt.tint(row.colors[0], row.feed.tint(row.colors[1], 0.75))
                        }
                        GradientStop { position: 1; color: row.colors[row.colors.length - 1] }
                    }
                }
            }
            Text {
                Layout.fillWidth: true
                text: [row.feed.duration(row.quota), row.quota.forecast, row.resetLabel].filter(Boolean).join(" · ")
                textFormat: Text.PlainText
                color: row.feed.foreground
                opacity: row.feed.paletteIndex === 5 ? 1 : 0.8
                wrapMode: Text.Wrap
                Accessible.ignored: true
            }
        }
    }
}
