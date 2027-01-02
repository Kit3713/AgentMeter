import QtQuick
import QtTest
import "Meter" as Meter

Item {
    id: root
    width: 150
    height: 150

    Component {
        id: logo
        Meter.QuotaLogo {
            width: 80
            height: 80
            provider: 3
            remaining: 100
            paletteIndex: 0
            dark: true
        }
    }
    TestCase {
        name: "QuotaLogo"
        when: windowShown

        function colorCounts(image) {
            const colors = [0, 0]
            for (let y = 0; y < image.height; ++y) {
                for (let x = 0; x < image.width; ++x) {
                    if (image.alpha(x, y) > 128
                        && Math.abs(image.red(x, y) - image.blue(x, y)) > 26)
                        colors[x >= image.width / 2 ? 1 : 0]++
                }
            }
            return colors
        }

        function test_splitClockwiseDepletion() {
            const icon = createTemporaryObject(logo, root)
            verify(!!icon)
            tryVerify(() => colorCounts(grabImage(icon))[0] > 20)
            const full = colorCounts(grabImage(icon))
            verify(full[0] > 20 && full[1] > 20, "Both brands have color")
            icon.remaining = 50
            verify(waitForRendering(icon))
            const half = colorCounts(grabImage(icon))
            verify(half[0] > 20 && half[1] < full[1] * 0.1, "The right half empties first")
            icon.remaining = 0
            verify(waitForRendering(icon))
            compare(colorCounts(grabImage(icon)), [0, 0])
        }
    }
}
