import QtQuick
import QtTest
import "Meter" as Meter
import "Fixture.js" as Fixture

Item {
    id: root
    width: 320
    height: 80

    Component {
        id: widget
        Meter.CompactMeter {
            width: 290
            height: 44
            feed: Meter.MeterFeed { preset: "quota" }
        }
    }
    SignalSpy { id: clickSpy; signalName: "clicked" }
    TestCase {
        name: "CompactMeter"
        when: windowShown

        function test_keyboardAndScope() {
            const button = createTemporaryObject(widget, root)
            verify(!!button)
            button.feed.accept(Fixture.reading("fresh", "@local", "quota"))
            compare(button.primary, "32%")
            button.feed.showReset = true
            verify(button.primary.startsWith("32% · "))
            button.feed.showReset = false
            button.feed.showPercentage = false
            compare(button.primary, "")
            verify(button.hasLogo)
            verify(button.Accessible.name.includes("32%"))
            button.feed.provider = 1
            verify(!button.hasLogo)
            verify(!button.primary.includes("32%"))
            button.feed.target = "@fleet"
            button.feed.accept(Fixture.reading("stale", "@fleet", "quota"))
            verify(!button.hasLogo)
            verify(button.Accessible.name.includes("Fleet"))
            clickSpy.target = button
            clickSpy.clear()
            button.forceActiveFocus()
            keyClick(Qt.Key_Space)
            compare(clickSpy.count, 1)
            keyClick(Qt.Key_Return)
            compare(clickSpy.count, 2)
            mouseClick(button, 12, 12)
            compare(clickSpy.count, 3)
        }

        function test_idleRequiresCompleteCoverage() {
            const button = createTemporaryObject(widget, root)
            verify(!!button)
            const row = JSON.parse(Fixture.reading("fresh", "@local", "quota"))
            row.waitingComplete = true
            row.waiting = row.busy = row.expired = 0
            button.feed.accept(JSON.stringify(row))
            verify(button.visible)
            button.feed.hideIdle = true
            verify(!button.visible)
            row.waitingComplete = false
            button.feed.accept(JSON.stringify(row))
            verify(button.visible)
        }
    }
}
