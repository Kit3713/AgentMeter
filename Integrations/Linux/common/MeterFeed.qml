import QtQuick
import "Glance.js" as Model

QtObject {
    id: feed
    property string target: "@local"
    property string preset: "attention"
    property int provider: -1
    property int minutes: 0
    property int paletteIndex: 0
    property bool showPercentage: true
    property bool summaryOnly: false
    property bool hideIdle: false
    property bool showReset: false
    property string overrideTarget: ""
    property color foreground: "#e9eff7"
    property color backgroundColor: "#161b22"

    readonly property bool dark: backgroundColor.hslLightness < 0.5
    readonly property string selection: overrideTarget || target
    readonly property var choices: Model.scopeChoices(target)
    readonly property string request: Model.snapshotCommand(selection, preset)
    readonly property string scope: scopeLabel(selection)
    readonly property bool muted: hideIdle && frame.idle === true
    readonly property string state: frame.state
    readonly property bool hasReading: state === "fresh" || state === "partial"
    readonly property var quota: Model.choose(frame, provider, minutes)
    readonly property string status: {
        switch (state) {
        case "fresh": return qsTr("Current")
        case "partial": return qsTr("Partial")
        case "denied": return qsTr("Access denied")
        case "stale": return qsTr("Out of date")
        case "invalid": return qsTr("Check machine")
        case "loading": return qsTr("Reading…")
        default: return qsTr("Unavailable")
        }
    }
    readonly property string caption: hasReading || (state === "stale" && frame.source)
        ? frame.source + " · " + (frame.observedAt === null ? qsTr("Age unknown")
                                                           : qsTr("%1 s old").arg(Math.max(0, now - frame.observedAt)))
        : state === "denied" ? qsTr("Review access on the reporting machine.")
        : state === "invalid" ? qsTr("Choose a Fleet nickname or a built-in scope.")
        : state === "stale" ? qsTr("Waiting for a fresh reading.")
        : state === "loading" ? qsTr("Reading saved data…")
        : qsTr("Check the AgentMeter CLI and the selected machine.")
    readonly property string description: [scope, status, frame.title, frame.detail,
        quota ? quota.label + " " + duration(quota) + " " + qsTr("%1 left").arg(Model.percentage(quota.left)) : "",
        caption].filter(value => value.length > 0).join(" · ")

    property var frame: Model.empty("loading")
    property double now: Math.floor(Date.now() / 1000)
    readonly property Timer clock: Timer {
        interval: 1000
        repeat: true
        running: feed.hasReading || feed.state === "loading" || feed.state === "stale"
        onTriggered: {
            feed.now = Math.floor(Date.now() / 1000)
            if (feed.state === "loading") {
                if (feed.now - feed.started >= 15)
                    feed.fail()
            } else if (feed.hasReading) {
                const next = Model.atTime(feed.frame, feed.now)
                if (next.state !== feed.state)
                    feed.frame = next
            }
        }
    }
    property double started: Math.floor(Date.now() / 1000)
    onTargetChanged: overrideTarget = ""
    onRequestChanged: reset()

    function scopeLabel(name: string): string {
        if (name === "@local")
            return qsTr("This computer")
        if (name === "@fleet")
            return qsTr("Fleet")
        return Model.alias(name) ? name : qsTr("Invalid selection")
    }

    function chooseScope(name: string) {
        if (choices.includes(name))
            overrideTarget = name === target ? "" : name
    }

    function reset() {
        started = Math.floor(Date.now() / 1000)
        frame = Model.empty(request ? "loading" : "invalid")
    }

    function fail() {
        frame = Model.empty(request ? "unavailable" : "invalid")
    }

    function accept(line: string) {
        now = Math.floor(Date.now() / 1000)
        frame = Model.parseReading(line, selection, preset, now)
    }

    function tint(base: color, opacity: real): color {
        return Qt.rgba(base.r, base.g, base.b, opacity)
    }

    function duration(row): string {
        return row.minutes === 300 ? qsTr("5 h") : qsTr("7 days")
    }
}
