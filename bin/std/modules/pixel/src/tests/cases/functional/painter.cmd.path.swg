#global if #command == Swag.CompilerCommand.Test

using Swag, Core

#test
{
    let full = strokeDarkness(1)
    Swag.require(full > 0)

    // Half a pixel is half the ink of a whole one, and a quarter is a quarter of it.
    let half    = strokeDarkness(0.5)
    let quarter = strokeDarkness(0.25)
    Swag.require(half > 0 and quarter > 0)
    Swag.require(Math.abs(cast(f32, half) - cast(f32, quarter) * 2) < cast(f32, quarter) * 0.2)

    // The measure is device pixels, so a hairline on a display that scales up is a whole pixel
    // and keeps its full weight.
    let scaledUp = strokeDarkness(0.5, 2)
    Swag.require(cast(f32, scaledUp) > cast(f32, half) * 3)

    // A pen with no width at all still draws nothing.
    Swag.require(strokeDarkness(0) == 0)
}

// A solid stroke can draw the flattened contour before fill metrics are computed.
#test
{
    var curve: LinePath
    curve.start(4, 10)
    curve.bezierTo(27, 10, 10, 1, 21, 1)

    var short: LinePath
    short.start(8, 23)
    short.lineTo(8.25, 23)
    let pen = Pen.createSolid(Color.fromArgb(Argb.White), 4)
    var images: [2] Image
    for pass in 2
    {
        var path = curve
        if pass
        {
            path.flatten()
            short.flatten()
        }

        var painter: Painter
        painter.begin()
        painter.drawPath(ref path, pen)
        painter.drawPath(ref short, pen)
        painter.end()
        images[pass] = renderCpu(32, 28, ref painter)
        Swag.require(path.hasPolygonMetrics == (pass != 0))
        Swag.require(path.flattenedPolygon().perimeter > 0)
    }

    Swag.require(images[0].pixelColor(6, 8).r != 0)
    Swag.require(images[0].pixelColor(8, 23).r != 0)
    for byte, index in images[0].pixels
    {
        Swag.require(byte == images[1].pixels[index])
    }
}

// A short contour still has two distinct endpoints after scaling and measuring its perimeter.
#test
{
    var path: LinePath
    path.start(2, 3)
    path.lineTo(2.25, 3)
    let polygon = path.flattenedPolygon()
    Swag.require(polygon.perimeter == 0.5)
    Swag.require(polygon.maxBounds == Math.Vector2{2.25, 3})

    var painter: Painter
    painter.begin()
    painter.setTransform({m11: 16, m22: 16})
    var pen = Pen.createSolid(Color.fromArgb(Argb.White), 0.125)
    pen.begCapStyle, pen.endCapStyle = .Round
    painter.drawPath(ref path, pen)
    painter.end()

    let image = renderCpu(64, 64, ref painter)
    Swag.require(image.pixelColor(34, 47).r > 128)
}

// Whole-contour culling keeps ink that can reach the viewport from outside it.
#test
{
    const Clip = Math.Rectangle{0, 8, 64, 56}
    var source: LinePathList
    let authored = source.newPath()
    authored.start(10, -100)
    authored.lineTo(40, -100)
    for y in [7_f32, 130]
    {
        let path = source.newPath()
        path.startLinear({10, y})
        discard path.appendLinear({40, y})
    }

    let pen = Pen.createSolid(Color.fromArgb(Argb.White), 4)
    var cpu:      RenderCpu
    let renderer: IRenderer = ref cpu
    cpu.begin(64, 64)
    defer renderer.end()

    var images:   [2] Image
    var contours: [2] u64
    for pass in images.count
    {
        var paths   = source
        var painter = Painter.createScanline(ref cpu)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(Argb.Black))
        painter.setColorMaskColor()
        if pass
        {
            painter.setClippingRect(Clip)
        }

        painter.drawPath(ref paths, pen)
        painter.end()
        Swag.require(paths.paths[0].isFlatten == (pass == 0))
        contours[pass] = painter.scanContourEnds.count
        expect renderer.draw(ref painter)
        images[pass] = cpu.surfaceImage()
    }

    Swag.require(contours[1] > 0 and contours[1] < contours[0])
    Swag.require(images[1].pixelColor(20, 8).r > 0)
    for y in 8 until 64
    {
        for x in 64
        {
            Swag.require(images[1].pixelColor(x, y) == images[0].pixelColor(x, y))
        }
    }
}
