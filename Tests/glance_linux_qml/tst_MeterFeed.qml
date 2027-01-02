import QtQuick
import QtTest
import "Meter" as Meter
import "Fixture.js" as Fixture

Item {
    id: root
    width: 320
    height: 80

    Component {
        id: feed
        Meter.MeterFeed {}
    }
    TestCase {
        name: "MeterFeed"
        when: windowShown

        function test_switchResetsValues() {
            const model = createTemporaryObject(feed, root)
            verify(!!model)
            model.accept(Fixture.reading("fresh", "@local"))
            compare(model.state, "fresh")
            compare(model.quota.provider, 3)
            model.provider = 0
            compare(model.quota.left, 86)
            model.target = "builder"
            verify(!model.hasReading)
            compare(model.quota, null)
            model.accept(Fixture.reading("fresh", "@local"))
            compare(model.state, "unavailable")
            model.accept(Fixture.reading("partial", "builder"))
            verify(model.hasReading)
            verify(model.description.includes("builder"))
            model.accept(Fixture.reading("denied", "builder"))
            compare(model.state, "denied")
            compare(model.frame.quotas.length, 0)
            model.target = "bad;hostname"
            compare(model.request, "")
            compare(model.state, "invalid")
        }

        function test_quickSwitchIsTemporary() {
            const model = createTemporaryObject(feed, root, {target: "builder"})
            verify(!!model)
            compare(model.choices.length, 3)
            model.accept(Fixture.reading("fresh", "builder"))
            model.chooseScope("@fleet")
            verify(!model.hasReading)
            compare(model.selection, "@fleet")
            compare(model.target, "builder")
            model.accept(Fixture.reading("partial", "@fleet"))
            verify(model.hasReading)
            model.chooseScope("other")
            compare(model.selection, "@fleet")
            model.chooseScope("@local")
            compare(model.quota, null)
            model.target = "other"
            compare(model.selection, "other")
        }

        function test_expirationWithoutNewInput() {
            const model = createTemporaryObject(feed, root)
            verify(!!model)
            const row = JSON.parse(Fixture.reading("fresh", "@local"))
            row.validUntil = Math.floor(Date.now() / 1000) + 2
            model.accept(JSON.stringify(row))
            verify(model.hasReading)
            tryCompare(model, "state", "stale", 4000)
            compare(model.quota, null)
            verify(!model.description.includes("waiting · 1 busy"))
        }
    }
}
