import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import "Glance.js" as Model

Kirigami.FormLayout {
    id: preferences
    property alias cfg_target: targetField.text
    property alias cfg_preset: preset.currentIndex
    property alias cfg_provider: provider.currentIndex
    property alias cfg_windowIndex: windowChoice.currentIndex
    property alias cfg_paletteIndex: paletteSelector.currentIndex
    property alias cfg_showPercentage: percent.checked
    property alias cfg_summaryOnly: summaryOnly.checked
    property alias cfg_showReset: resets.checked
    property alias cfg_hideIdle: idle.checked

    Controls.TextField {
        id: targetField
        Kirigami.FormData.label: i18n("Computer:")
        Accessible.name: i18n("Computer or Fleet nickname")
        placeholderText: i18n("@local, @fleet or a nickname")
        selectByMouse: true
        Layout.fillWidth: true
    }
    Controls.Label {
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        textFormat: Text.PlainText
        text: Model.validTarget(targetField.text)
            ? i18n("Use @local for this computer, @fleet for the Fleet, or a saved nickname like builder. Each widget has its own selection.")
            : i18n("Invalid nickname. Use 1–32 letters, digits, hyphens or underscores, starting with a letter or digit. No reading will run.")
    }
    Controls.ComboBox {
        id: preset
        Kirigami.FormData.label: i18n("View:")
        model: [i18n("Needs attention"), i18n("Plan limits"), i18n("Build activity"),
            i18n("Local AI"), i18n("Fleet summary")]
    }
    Controls.CheckBox {
        id: summaryOnly
        text: i18n("Show the summary instead of a panel logo")
    }
    Controls.ComboBox {
        id: provider
        Kirigami.FormData.label: i18n("Panel plan:")
        enabled: !summaryOnly.checked
        model: [i18n("First available"), "Codex", "Claude", "Antigravity", "Antigravity + Claude"]
    }
    Controls.ComboBox {
        id: windowChoice
        Kirigami.FormData.label: i18n("Window:")
        enabled: !summaryOnly.checked
        model: [i18n("First available"), i18n("5 hours"), i18n("7 days")]
    }
    Controls.CheckBox {
        id: percent
        enabled: !summaryOnly.checked
        text: i18n("Show remaining percentage next to the logo")
    }
    Controls.CheckBox {
        id: resets
        enabled: !summaryOnly.checked
        text: i18n("Show the plan reset time in the panel")
    }
    Controls.CheckBox {
        id: idle
        text: i18n("Hide the panel reading when fully idle")
    }
    Controls.ComboBox {
        id: paletteSelector
        Kirigami.FormData.label: i18n("Quota colors:")
        model: [i18n("Color to black and white"), i18n("Color to gray"), i18n("Mint"),
            i18n("Sky"), i18n("Amber"), i18n("High contrast")]
    }
    Controls.Label {
        text: i18n("Only saved readings are used. Unknown or expired values stay unavailable.")
        wrapMode: Text.Wrap
        Layout.fillWidth: true
    }
}
