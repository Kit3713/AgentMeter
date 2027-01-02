pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.kirigami as Kirigami
import "Glance.js" as Model

PlasmoidItem {
    id: root
    readonly property bool onDesktop: Plasmoid.formFactor === PlasmaCore.Types.Planar
    readonly property bool vertical: Plasmoid.formFactor === PlasmaCore.Types.Vertical
    preferredRepresentation: onDesktop ? fullRepresentation : compactRepresentation
    toolTipMainText: "AgentMeter"
    toolTipSubText: readings.description

    MeterFeed {
        id: readings
        target: Plasmoid.configuration.target
        preset: Model.presets()[Plasmoid.configuration.preset] || ""
        provider: Plasmoid.configuration.provider - 1
        minutes: [0, 300, 10080][Plasmoid.configuration.windowIndex] || 0
        paletteIndex: Plasmoid.configuration.paletteIndex
        showPercentage: Plasmoid.configuration.showPercentage
        summaryOnly: Plasmoid.configuration.summaryOnly
        hideIdle: Plasmoid.configuration.hideIdle
        showReset: Plasmoid.configuration.showReset
        onMutedChanged: if (muted && !root.onDesktop) root.expanded = false
        foreground: root.Kirigami.Theme.textColor
        backgroundColor: root.Kirigami.Theme.backgroundColor
    }

    Plasma5Support.DataSource {
        engine: "executable"
        // One fixed command per target and view. The engine coalesces
        // identical sources and never overlaps a running command.
        interval: 30000
        connectedSources: readings.request && (root.visible || readings.muted) ? [readings.request] : []
        onNewData: (sourceName, data) => {
            if (sourceName !== readings.request || (!root.visible && !readings.muted))
                return
            if (data["exit code"] === 0 && data["exit status"] === 0 && typeof data.stdout === "string")
                readings.accept(data.stdout)
            else
                readings.fail()
        }
    }

    compactRepresentation: CompactMeter {
        feed: readings
        vertical: root.vertical
        Layout.minimumWidth: vertical ? 1 : implicitWidth
        Layout.minimumHeight: vertical ? implicitHeight : 1
        onClicked: root.expanded = !root.expanded
    }
    fullRepresentation: FullMeter {
        feed: readings
        canSwitch: true
        Layout.minimumWidth: Kirigami.Units.gridUnit * 13
        Layout.minimumHeight: Kirigami.Units.gridUnit * 11
        Layout.preferredWidth: Kirigami.Units.gridUnit * 21
        Layout.preferredHeight: Kirigami.Units.gridUnit * 25
        canConfigure: Plasmoid.internalAction("configure")?.enabled ?? false
        onConfigureRequested: Plasmoid.internalAction("configure")?.trigger()
    }
}
