import QtQuick
import Quickshell
import "AgentMeter" as Meter

// A small, optional, standalone corner panel on the primary screen.
PanelWindow {
    anchors.top: true
    anchors.right: true
    implicitWidth: badge.muted ? 1 : Math.max(84, badge.implicitWidth + 16)
    implicitHeight: badge.muted ? 1 : 38
    color: badge.muted ? "transparent" : badge.backgroundColor

    Meter.AgentMeter {
        id: badge
        anchors.centerIn: parent
        target: "@local"
        preset: "quota"
    }
}
