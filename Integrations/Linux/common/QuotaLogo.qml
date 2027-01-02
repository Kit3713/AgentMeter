import QtQuick
import "Glance.js" as Model

Item {
    id: logo
    required property int provider
    required property real remaining
    required property int paletteIndex
    required property bool dark
    readonly property url atlas: Qt.resolvedUrl(Model.atlas(paletteIndex, dark))
    implicitWidth: 36
    implicitHeight: 36
    Accessible.ignored: true
    onAtlasChanged: if (picture.available) picture.loadAtlas()
    onProviderChanged: picture.requestPaint()
    onRemainingChanged: picture.requestPaint()

    // Render the sectors in physical pixels. Scaling a low-resolution Canvas
    // up at a fractional display scale blurs the marks on a narrow panel.
    Canvas {
        id: picture
        width: Math.max(1, Math.round(logo.width * Screen.devicePixelRatio))
        height: Math.max(1, Math.round(logo.height * Screen.devicePixelRatio))
        transform: Scale {
            xScale: logo.width / picture.width
            yScale: logo.height / picture.height
        }
        property url loaded
        function loadAtlas() {
            if (loaded && loaded !== logo.atlas)
                unloadImage(loaded)
            loaded = logo.atlas
            if (!isImageLoaded(logo.atlas))
                loadImage(logo.atlas)
            requestPaint()
        }
        onAvailableChanged: if (available) loadAtlas()
        onImageLoaded: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            ctx.clearRect(0, 0, width, height)
            if (logo.provider < 0 || logo.provider > 4 || !isImageLoaded(logo.atlas))
                return
            const midX = width / 2
            const midY = height / 2
            const start = -Math.PI / 2
            const end = start + (1 - logo.remaining / 100) * 2 * Math.PI
            for (let level = 0; level <= 1; ++level) {
                if ((level === 0 && logo.remaining === 100) || (level === 1 && logo.remaining === 0))
                    continue
                ctx.save()
                if (logo.remaining > 0 && logo.remaining < 100) {
                    ctx.beginPath()
                    ctx.moveTo(midX, midY)
                    ctx.arc(midX, midY, Math.max(width, height),
                        level === 0 ? start : end, level === 0 ? end : start + 2 * Math.PI, false)
                    ctx.closePath()
                    ctx.clip()
                }
                ctx.drawImage(logo.atlas, logo.provider * 80, level * 80, 80, 80, 0, 0, width, height)
                ctx.restore()
            }
        }
    }
}
