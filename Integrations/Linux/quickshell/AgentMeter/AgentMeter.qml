pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import "Glance.js" as Model

// Drop into an existing bar. Each instance uses one read-only subscription.
Item {
    id: meter
    property alias target: readings.target
    property alias preset: readings.preset
    property alias provider: readings.provider
    property alias minutes: readings.minutes
    property alias paletteIndex: readings.paletteIndex
    property alias showPercentage: readings.showPercentage
    property alias summaryOnly: readings.summaryOnly
    property alias hideIdle: readings.hideIdle
    property alias showReset: readings.showReset
    property alias foreground: readings.foreground
    property alias backgroundColor: readings.backgroundColor
    property alias vertical: compact.vertical
    readonly property string tooltip: readings.description
    readonly property bool muted: readings.muted
    property bool ready: false
    property string subscription: ""
    property double deadline: 0
    implicitWidth: compact.implicitWidth
    implicitHeight: compact.implicitHeight

    function reconnect() {
        subscription = ""
        popup.visible = false
        readings.reset()
        if (process.running)
            process.running = false
        if (ready && visible && readings.request)
            launch.restart()
        else
            launch.stop()
    }

    onVisibleChanged: if (ready) reconnect()
    onMutedChanged: if (ready && muted) popup.visible = false
    Component.onCompleted: {
        ready = true
        reconnect()
    }
    Component.onDestruction: {
        ready = false
        process.running = false
    }
    MeterFeed {
        id: readings
        onRequestChanged: if (meter.ready) meter.reconnect()
    }
    Timer {
        id: launch
        interval: 200
        onTriggered: {
            if (!meter.ready || !meter.visible || !readings.request)
                return
            if (process.running)
                return
            meter.subscription = readings.request
            meter.deadline = Date.now() + 15000
            process.command = Model.command(readings.selection, readings.preset, true)
            process.running = true
        }
    }
    Timer {
        interval: 5000
        repeat: true
        running: meter.ready && meter.visible && !!readings.request
        onTriggered: {
            if (process.running) {
                if (Date.now() >= meter.deadline)
                    process.running = false
            } else if (Date.now() >= meter.deadline) {
                launch.restart()
            }
        }
    }
    Process {
        id: process
        stdout: SplitParser {
            onRead: data => {
                if (meter.subscription === readings.request && meter.subscription && meter.visible) {
                    meter.deadline = Date.now() + 65000
                    readings.accept(data)
                }
            }
        }
        onExited: {
            if (!meter.ready || !meter.visible || !readings.request)
                return
            if (meter.subscription !== readings.request) {
                launch.restart()
                return
            }
            meter.deadline = Date.now() + 30000
            if (readings.state !== "denied" && readings.state !== "stale")
                readings.fail()
        }
    }

    CompactMeter {
        id: compact
        anchors.fill: parent
        feed: readings
        onClicked: popup.visible = !popup.visible
    }

    PopupWindow {
        id: popup
        anchor.item: compact
        anchor.edges: Edges.Bottom | Edges.Right
        anchor.gravity: Edges.Bottom | Edges.Left
        implicitWidth: details.implicitWidth
        implicitHeight: details.implicitHeight
        color: meter.backgroundColor
        visible: false
        FullMeter {
            id: details
            anchors.fill: parent
            feed: readings
            canSwitch: true
            focus: true
            Keys.onEscapePressed: popup.visible = false
        }
    }
}
