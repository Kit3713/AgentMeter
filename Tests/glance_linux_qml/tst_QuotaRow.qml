import QtQuick
import QtTest
import "Meter" as Meter

Item {
    id: root
    width: 420
    height: 160

    Component {
        id: row
        Meter.QuotaRow {
            width: 360
            height: 120
            feed: Meter.MeterFeed {}
            quota: ({provider: 0, label: "Codex", minutes: 300, left: 50, reset: null})
        }
    }
    TestCase {
        name: "QuotaRow"
        when: windowShown

        function test_accessiblePlanAndPalette() {
            const item = createTemporaryObject(row, root)
            verify(!!item)
            verify(item.Accessible.name.includes("50%"))
            compare(item.colors.length, 5)
            item.feed.paletteIndex = 5
            compare(item.colors[0], item.feed.foreground)
            item.quota = {provider: 3, label: "AG Claude/GPT", minutes: 10080, left: 0,
                reset: null, forecast: "Limit reached"}
            verify(item.Accessible.name.includes("AG Claude/GPT"))
            verify(item.Accessible.name.includes("0%"))
            verify(item.Accessible.name.includes("Limit reached"))
            verify(waitForRendering(item))
        }
    }
}
