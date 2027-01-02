pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls.Basic as Controls

FocusScope {
    id: panel
    required property MeterFeed feed
    property bool canConfigure: false
    property bool canSwitch: false
    signal configureRequested()

    implicitWidth: 376
    implicitHeight: 414
    activeFocusOnTab: true
    Accessible.role: Accessible.Pane
    Accessible.name: qsTr("AgentMeter readings for %1").arg(feed.scope)

    component Reading: Text {
        color: panel.feed.foreground
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        Layout.fillWidth: true
    }
    component ControlSurface: Rectangle {
        required property bool focused
        required property bool active
        implicitHeight: 38
        radius: 7
        color: panel.feed.tint(panel.feed.foreground, active ? 0.16 : 0.075)
        border.color: panel.feed.foreground
        border.width: focused ? 2 : panel.feed.paletteIndex === 5 ? 1 : 0
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 10
        spacing: 9
        RowLayout {
            Layout.fillWidth: true
            Reading {
                id: hostLabel
                text: panel.feed.scope
                font.weight: Font.DemiBold
                maximumLineCount: 2
                elide: Text.ElideRight
            }
            Rectangle {
                implicitWidth: status.implicitWidth + 18
                implicitHeight: status.implicitHeight + 9
                readonly property color accent: {
                    if (panel.feed.paletteIndex === 5)
                        return panel.feed.foreground
                    if (panel.feed.state === "fresh")
                        return panel.feed.dark ? "#81edd4" : "#096451"
                    if (panel.feed.state === "partial" || panel.feed.state === "denied")
                        return panel.feed.dark ? "#ffd190" : "#824600"
                    return panel.feed.foreground
                }
                color: panel.feed.tint(accent, 0.12)
                radius: height / 2
                Text {
                    id: status
                    anchors.centerIn: parent
                    text: panel.feed.status
                    color: parent.accent
                    textFormat: Text.PlainText
                }
            }
        }
        Reading {
            text: panel.feed.caption
            opacity: panel.feed.paletteIndex === 5 ? 1 : 0.82
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: panel.feed.tint(panel.feed.foreground, 0.16)
        }
        Flickable {
            id: scroll
            Layout.fillWidth: true
            Layout.fillHeight: true
            contentWidth: width
            contentHeight: values.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            focus: true
            activeFocusOnTab: true
            Controls.ScrollBar.vertical: Controls.ScrollBar {}
            Keys.onDownPressed: step(44)
            Keys.onUpPressed: step(-44)
            Keys.onPressed: event => {
                switch (event.key) {
                case Qt.Key_PageDown: step(height * 0.85); break
                case Qt.Key_PageUp: step(-height * 0.85); break
                case Qt.Key_Home: step(-contentHeight); break
                case Qt.Key_End: step(contentHeight); break
                default: return
                }
                event.accepted = true
            }
            function step(delta: real) {
                contentY = Math.max(0, Math.min(contentY + delta, contentHeight - height))
            }
            ColumnLayout {
                id: values
                width: Math.max(0, scroll.width - 12)
                spacing: 9
                Reading {
                    visible: panel.feed.hasReading && text.length > 0
                    text: panel.feed.frame.title
                    font.pointSize: hostLabel.font.pointSize * 1.35
                    font.weight: Font.DemiBold
                }
                Reading {
                    visible: panel.feed.hasReading && text.length > 0
                    text: panel.feed.frame.detail
                }
                Reading {
                    visible: panel.feed.frame.waitPartial === true
                    text: qsTr("Waiting counts cover only reporting sources.")
                }
                ColumnLayout {
                    spacing: 7
                    Layout.fillWidth: true
                    visible: panel.feed.frame.metrics.length > 0
                    Repeater {
                        model: panel.feed.frame.metrics
                        delegate: RowLayout {
                            required property var modelData
                            id: metric
                            Layout.fillWidth: true
                            spacing: 10
                            Reading { text: metric.modelData.label }
                            Reading {
                                text: metric.modelData.text
                                horizontalAlignment: Text.AlignRight
                                font.weight: Font.DemiBold
                            }
                        }
                    }
                }
                Reading {
                    visible: panel.feed.frame.quotas.length > 0
                    text: qsTr("Plan limits")
                    font.weight: Font.DemiBold
                }
                Repeater {
                    model: panel.feed.frame.quotas
                    delegate: QuotaRow {
                        required property var modelData
                        Layout.fillWidth: true
                        feed: panel.feed
                        quota: modelData
                    }
                }
                Reading {
                    visible: panel.feed.hasReading && panel.feed.preset === "quota"
                        && panel.feed.frame.quotas.length === 0
                    text: qsTr("No current plan windows in this scope.")
                }
                Reading {
                    text: qsTr("Saved readings only. Open AgentMeter to inspect coverage and permissions.")
                    opacity: panel.feed.paletteIndex === 5 ? 1 : 0.82
                }
            }
        }
        RowLayout {
            visible: panel.canSwitch || panel.canConfigure
            Layout.fillWidth: true
            Controls.ComboBox {
                id: computer
                objectName: "computerSelector"
                visible: panel.canSwitch
                Accessible.name: qsTr("Switch computer")
                Layout.fillWidth: true
                Layout.minimumWidth: 72
                hoverEnabled: true
                palette.text: panel.feed.foreground
                palette.buttonText: panel.feed.foreground
                palette.dark: panel.feed.foreground
                palette.window: panel.feed.backgroundColor
                palette.highlight: panel.feed.foreground
                palette.highlightedText: panel.feed.backgroundColor
                background: ControlSurface {
                    focused: computer.visualFocus
                    active: computer.down || computer.hovered
                }
                model: panel.feed.choices.map(value => panel.feed.scopeLabel(value))
                currentIndex: panel.feed.choices.indexOf(panel.feed.selection)
                onActivated: index => panel.feed.chooseScope(panel.feed.choices[index])
            }
            Controls.Button {
                id: settings
                objectName: "openSettings"
                visible: panel.canConfigure
                text: qsTr("Settings…")
                Accessible.name: qsTr("Configure widget")
                hoverEnabled: true
                horizontalPadding: 12
                palette.buttonText: panel.feed.foreground
                background: ControlSurface {
                    focused: settings.visualFocus
                    active: settings.down || settings.hovered
                }
                onClicked: panel.configureRequested()
            }
        }
    }
}
