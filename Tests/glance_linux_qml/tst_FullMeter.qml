import QtQuick
import QtTest
import "Meter" as Meter
import "Fixture.js" as Fixture

Item {
    id: root
    width: 420
    height: 540

    Component {
        id: widget
        Meter.FullMeter {
            width: 376
            height: 470
            canSwitch: true
            feed: Meter.MeterFeed { target: "builder" }
        }
    }
    SignalSpy { id: configureSpy; signalName: "configureRequested" }
    TestCase {
        name: "FullMeter"
        when: windowShown

        function test_actionsByKeyboard() {
            const panel = createTemporaryObject(widget, root, {canConfigure: true})
            verify(!!panel)
            panel.feed.accept(Fixture.reading("fresh", "builder"))
            const selector = findChild(panel, "computerSelector")
            compare(selector.currentIndex, 2)
            selector.forceActiveFocus()
            keyClick(Qt.Key_Up)
            compare(panel.feed.selection, "@fleet")
            verify(!panel.feed.hasReading)
            const settings = findChild(panel, "openSettings")
            configureSpy.target = panel
            configureSpy.clear()
            settings.forceActiveFocus()
            keyClick(Qt.Key_Space)
            compare(configureSpy.count, 1)
        }

        function test_renderAndRevoke() {
            const panel = createTemporaryObject(widget, root)
            verify(!!panel)
            panel.feed.accept(Fixture.reading("partial", "builder"))
            verify(panel.Accessible.name.includes("builder"))
            compare(panel.feed.frame.metrics.length, 2)
            compare(panel.feed.frame.quotas.length, 2)
            verify(waitForRendering(panel))
            panel.width = 254
            panel.height = 240
            panel.forceActiveFocus()
            keyClick(Qt.Key_End)
            keyClick(Qt.Key_Home)
            panel.feed.accept(Fixture.reading("denied", "builder"))
            compare(panel.feed.frame.metrics.length + panel.feed.frame.quotas.length, 0)
            verify(!panel.feed.hasReading)
        }
    }
}
