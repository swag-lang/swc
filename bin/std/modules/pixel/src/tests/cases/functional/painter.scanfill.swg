#global if #command == Swag.CompilerCommand.Test

using Core

// Stroke sample rows can overflow inline storage and then reuse it for the next band.
#test
{
    var scratch: ScanScratch
    let transform = Math.Transform2.Identity
    let rows      = scratch.startIntervalRows(1)
    for x in [9.0_f32, 1, 7, 3, 5]
    {
        let quad: [4] Math.Vector2 = [{x, 0}, {x + 1, 0}, {x + 1, 1}, {x, 1}]
        Swag.require(addStrokeIntervals(rows, quad, ref transform, {}, true, 0, 0, 12))
    }

    let first = scratch.resolveIntervals(rows, 0, 12)
    Swag.require(first.first == 1 and first.end == 10)
    for x in first.first until first.end
    {
        Swag.require(first.values[x] == (x & 1 ? VerticalSamples : 0))
    }

    let reused = scratch.startIntervalRows(1)
    let quad: [4] Math.Vector2 = [{4, 0}, {5, 0}, {5, 1}, {4, 1}]
    Swag.require(addStrokeIntervals(reused, quad, ref transform, {}, true, 0, 0, 12))
    let second = scratch.resolveIntervals(reused, 0, 12)
    Swag.require(second.first == 4 and second.end == 5 and second.values[4] == VerticalSamples)
}

// Short and long stroke edges match direct interpolation at the final pixel alpha.
#test
{
    const Width  = 16
    const Height = 4
    let transform = Math.Transform2.Identity
    let short: [4] Math.Vector2 = [{2.125, 0.125}, {4.125, 0.125},
                                   {4.875, 0.625}, {2.875, 0.625}]
    let long: [4] Math.Vector2 = [{2.125, 0.125}, {4.125, 0.125},
                                  {8.375, 3.125}, {6.375, 3.125}]
    var actual, reference: ScanScratch
    let rows         = actual.startIntervalRows(Height)
    let expectedRows = reference.startIntervalRows(Height)

    func compareQuad(quad: [4] const Math.Vector2, rows, expectedRows: [..] StrokeIntervalRow, transform: *const Math.Transform2, width: s32)
    {
        Swag.require(addStrokeIntervals(rows, quad, transform, {}, true, 0, 0, width))

        let leftY      = cast(f64, quad[0].y)
        let leftX      = cast(f64, quad[0].x)
        let leftDx     = cast(f64, quad[3].x) - leftX
        let leftInvDy  = 1.0 / (cast(f64, quad[3].y) - leftY)
        let rightY     = cast(f64, quad[1].y)
        let rightX     = cast(f64, quad[1].x)
        let rightDx    = cast(f64, quad[2].x) - rightX
        let rightInvDy = 1.0 / (cast(f64, quad[2].y) - rightY)
        let first      = cast(s32, Math.ceil(quad[0].y * VerticalSamples - 0.5))
        let end        = cast(s32, Math.ceil(quad[2].y * VerticalSamples - 0.5))
        for sample in first until end
        {
            let y        = (cast(f64, sample) + 0.5) / VerticalSamples
            let left     = cast(f32, leftX + leftDx * ((y - leftY) * leftInvDy))
            let right    = cast(f32, rightX + rightDx * ((y - rightY) * rightInvDy))
            let expected = ref expectedRows[sample]
            expected.local[expected.count] = {left, right}
            expected.count += 1
        }
    }

    func pixelAlpha(coverage: f32)->u8 => cast(u8, Math.clamp(Math.round(255.0_f32 * coverage), 0.0, 255.0))

    compareQuad(short, rows, expectedRows, ref transform, Width)
    compareQuad(long, rows, expectedRows, ref transform, Width)
    for row in Height
    {
        let actualCoverage   = actual.resolveIntervals(rows, row, Width)
        let expectedCoverage = reference.resolveIntervals(expectedRows, row, Width)
        Swag.require(actualCoverage.first == expectedCoverage.first and
                     actualCoverage.end == expectedCoverage.end)
        for x in actualCoverage.first until actualCoverage.end
        {
            let actualAlpha   = pixelAlpha(actualCoverage.values[x] / VerticalSamples)
            let expectedAlpha = pixelAlpha(expectedCoverage.values[x] / VerticalSamples)
            Swag.require(actualAlpha == expectedAlpha)
        }
    }
}

// Pending fills own their contours, and their stencil coverage cuts subsequent commands.
#test
{
    var cpu: RenderCpu
    cpu.begin(32, 24)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var painter = Painter.createScanline(ref cpu)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.White))
    painter.setColorMaskColor()
    painter.setClippingRect({4, 2, 22, 16})

    var contours: LinePathList
    contours.newPath().setRectRaw(6.25, 0, 18, 20)
    contours.newPath().setRect(10, 5, 5, 5)
    painter.startClippingRegion()
    painter.fillPath(ref contours, Color.fromArgb(Argb.White), .EvenOdd)
    painter.endClippingRegion()
    contours.clear()

    contours.newPath().setRect(0, 0, 32, 24)
    painter.fillPath(ref contours, Color.fromArgb(Argb.Black), .NonZero)
    contours.clear()
    painter.resetClippingRegion()
    painter.resetClippingRect()
    painter.fillRect({17, 5, 4, 4}, Color.fromArgb(Argb.Red))
    painter.end()
    expect renderer.draw(ref painter)
    let image = cpu.surfaceImage()

    Swag.require(image.pixelColor(3, 7).argb == 0xFFFF_FFFF)
    Swag.require(image.pixelColor(8, 1).argb == 0xFFFF_FFFF)
    Swag.require(image.pixelColor(6, 7).argb == 0xFF40_4040)
    Swag.require(image.pixelColor(8, 7).argb == 0xFF00_0000)
    Swag.require(image.pixelColor(12, 7).argb == 0xFFFF_FFFF)
    Swag.require(image.pixelColor(18, 7).argb == 0xFFFF_0000)
    Swag.require(image.pixelColor(8, 18).argb == 0xFFFF_FFFF)
}

// A flat-ended stroke covers its fractional endpoints without a tessellation.
#test
{
    var cpu: RenderCpu
    cpu.begin(16, 10)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var painter = Painter.createScanline(ref cpu)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.White))
    painter.setColorMaskColor()

    var path: LinePath
    path.start(3.25, 4.5)
    path.lineTo(12.75, 4.5)
    var pen = Pen.createSolid(Color.fromArgb(Argb.Black))
    pen.begCapStyle, pen.endCapStyle = .None
    painter.drawPath(ref path, pen)
    painter.end()
    expect renderer.draw(ref painter)
    let image = cpu.surfaceImage()

    Swag.require(image.pixelColor(2, 4).argb == 0xFFFF_FFFF)
    Swag.require(image.pixelColor(3, 4).argb == 0xFF40_4040)
    Swag.require(image.pixelColor(5, 4).argb == 0xFF00_0000)
    Swag.require(image.pixelColor(12, 4).argb == 0xFF40_4040)
    Swag.require(image.pixelColor(13, 4).argb == 0xFFFF_FFFF)
    Swag.require(image.pixelColor(5, 3).argb == 0xFFFF_FFFF)
}

// Clip coverage is the intersection of the actual sample spans at a shared pixel.
#test
{
    var cpu: RenderCpu
    cpu.begin(8, 8)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var painter = Painter.createScanline(ref cpu)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.White))
    painter.setColorMaskColor()

    var a, b: LinePathList
    a.newPath().setRectRaw(1, 0, 0.75, 8)
    a.newPath().setRectRaw(3, 0, 0.25, 8)
    a.newPath().setRectRaw(4, 0, 3, 8)
    a.newPath().setRectRaw(5, 1, 1, 6)
    b.newPath().setRectRaw(1.5, 0, 0.5, 8)
    b.newPath().setRectRaw(3.5, 0, 0.25, 8)
    b.newPath().setRectRaw(4, 0, 3, 8)
    let recorded = painter.trySetClippingPathIntersection([ClippingPath{ref a, .EvenOdd}, ClippingPath{ref b, .NonZero}])
    Swag.require(recorded)
    a.clear()
    b.clear()
    a.newPath().setRectRaw(0, 0, 8, 8)
    painter.fillPath(ref a, Color.fromArgb(Argb.Black), .NonZero)
    painter.end()
    expect renderer.draw(ref painter)
    let image = cpu.surfaceImage()
    Swag.require(image.pixelColor(1, 4).argb == 0xFFBF_BFBF)
    Swag.require(image.pixelColor(3, 4).argb == 0xFFFF_FFFF)
    Swag.require(image.pixelColor(4, 4).argb == 0xFF00_0000)
    Swag.require(image.pixelColor(5, 4).argb == 0xFFFF_FFFF)
}

// Self-crossing strokes composite once and preserve the gaps in a rounded dash pattern.
#test
{
    var cpu: RenderCpu
    cpu.begin(30, 28)
    let renderer: IRenderer = ref cpu
    defer renderer.end()
    var painter = Painter.createScanline(ref cpu)
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.White))
    painter.setColorMaskColor()

    var crossed: LinePath
    crossed.start(3, 6)
    crossed.lineTo(16, 6)
    crossed.lineTo(16, 15)
    crossed.lineTo(8, 15)
    crossed.lineTo(8, 3)
    var pen = Pen.createSolid(Color.fromArgb(0x8000_0000_u32), 4)
    pen.begCapStyle, pen.endCapStyle = .None
    painter.drawPath(ref crossed, pen)

    var dashed: LinePath
    dashed.start(3, 21)
    dashed.lineTo(24, 21)
    pen = Pen.createSolid(Color.fromArgb(Argb.Black), 2)
    pen.begCapStyle, pen.endCapStyle = .None
    pen.dashStyle       = .Pattern
    pen.dashBegCapStyle = .Round
    pen.dashEndCapStyle = .Round
    pen.pattern.add(2)
    pen.pattern.add(2)
    painter.drawPath(ref dashed, pen)

    painter.end()
    expect renderer.draw(ref painter)
    let image = cpu.surfaceImage()
    Swag.require(image.pixelColor(5, 6).argb == 0xFF7F_7F7F)
    Swag.require(image.pixelColor(8, 6).argb == 0xFF7F_7F7F)
    Swag.require(image.pixelColor(16, 6).argb == 0xFF7F_7F7F)
    Swag.require(image.pixelColor(4, 21).argb == 0xFF00_0000)
    Swag.require(image.pixelColor(8, 21).argb == 0xFFFF_FFFF)
    Swag.require(image.pixelColor(12, 21).argb == 0xFF00_0000)
}

// A compound fill keeps fractional coverage for short contours and one contour crossing every band.
#test
{
    const Width  = 80
    const Height = 420
    let ink = Color.fromArgb(0x8020_6090_u32)
    var images: [2] Image
    for draw in 2
    {
        var cpu: RenderCpu
        cpu.begin(Width, Height)
        let renderer: IRenderer = ref cpu
        defer renderer.end()
        var painter = Painter.createScanline(ref cpu)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(Argb.White))
        painter.setColorMaskColor()
        painter.setClippingRect({10, 5, 44, 406})
        painter.setTransform(Math.Transform2.createTranslation(0.25, 0.25))

        var contours: LinePathList
        contours.newPath().setRectRaw(22, 0, 1.5, Height)
        if draw
        {
            painter.fillPath(ref contours, ink, .EvenOdd)
            contours.clear()
        }

        for row in 104
        {
            for column in 12
            {
                contours.newPath().setRectRaw(cast(f32, 4 + column * 5), cast(f32, 2 + row * 4), 2.5, 2.5)
                if draw
                {
                    painter.fillPath(ref contours, ink, .EvenOdd)
                    contours.clear()
                }
            }
        }

        if not draw
        {
            painter.fillPath(ref contours, ink, .EvenOdd)
        }

        painter.end()
        expect renderer.draw(ref painter)
        images[draw] = cpu.surfaceImage()
    }

    Swag.require(images[0].pixelColor(10, 8).argb != 0xFFFF_FFFF)
    Swag.require(images[0].pixelColor(2, 8).argb == 0xFFFF_FFFF)
    Swag.require(images[0].pixelColor(22, 209).argb != 0xFFFF_FFFF)
    for byte, index in images[0].pixels
    {
        Swag.require(byte == images[1].pixels[index])
    }
}

// Clipping a scan band keeps the same fractional coverage as resolving a larger stencil.
#test
{
    const Width  = 194
    const Height = 430
    let white = Color.fromArgb(Argb.White)
    var images: [2] Image
    for draw in 2
    {
        var cpu: RenderCpu
        cpu.begin(Width, Height)
        let renderer: IRenderer = ref cpu
        defer renderer.end()
        var painter = Painter.createScanline(ref cpu)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(white)
        painter.setColorMaskColor()
        painter.setTransform(Math.Transform2.createTranslation(0.25, 0.25))

        var paths: LinePathList
        painter.startClippingRegion()
        if draw
        {
            // Two identical contours cancel without leaving coverage in the larger bounds.
            paths.newPath().setRectRaw(0, 0, Width, Height)
            paths.newPath().setRectRaw(0, 0, Width, Height)
            painter.fillPath(ref paths, white, .EvenOdd)
            paths.clear()
        }

        paths.newPath().setRectRaw(27.25, 278.375, 31.5, 22.25)
        painter.fillPath(ref paths, white, .NonZero)
        paths.clear()
        painter.setClippingRegionMode(.Clear)
        paths.newPath().setRectRaw(15.125, 287.25, 159.5, 5.5)
        painter.fillPath(ref paths, white, .NonZero)
        paths.clear()
        painter.endClippingRegion()

        let background = paths.newPath()
        background.start(0.125, 4.375)
        background.lineTo(187.625, 18.125)
        background.lineTo(192.875, 426.625)
        background.lineTo(18.375, 402.875)
        background.close()
        painter.fillPath(ref paths, Color.fromArgb(0xB028_4060_u32), .EvenOdd)
        paths.clear()
        paths.newPath().setRectRaw(49.125, 2.5, 105.75, 425.75)
        painter.fillPath(ref paths, Color.fromArgb(0x8050_8030_u32), .NonZero)
        painter.end()
        expect renderer.draw(ref painter)
        images[draw] = cpu.surfaceImage()
    }

    Swag.require(images[0].pixelColor(3, 280) == white)
    Swag.require(images[0].pixelColor(40, 280) != white)
    Swag.require(images[0].pixelColor(40, 289) == white)
    Swag.require(images[0].pixelColor(40, 370) == white)
    for byte, index in images[0].pixels
    {
        Swag.require(byte == images[1].pixels[index])
    }
}

// Skipping leading samples and clamping both clip boundaries preserves crossings and winding.
#test
{
    let contour: [6] Math.Vector2 = [{2.125, 1.375}, {3.625, 27.625}, {9.375, 45.125},
                                     {21.125, 41.625}, {26.375, 6.625}, {11.875, 4.625}]
    let transform = Math.Transform2.Identity
    const FirstRow = 19
    const Height   = 48
    var reference, clipped: ScanScratch
    let all     = reference.startRows(Height)
    let visible = clipped.startRows(Height)
    addScanContour(all, contour, ref transform, 1, {}, true, 32)
    addScanContour(visible, contour, ref transform, 1, {}, true, 14, 7, FirstRow)

    for ref line, row in visible
    {
        if row < FirstRow * VerticalSamples
        {
            Swag.require(line.crossings.isEmpty())
            continue
        }

        let expected = ref all[row].crossings
        Swag.require(line.crossings.count == expected.count)
        for crossing, index in line.crossings
        {
            Swag.require(crossing.x == Math.clamp(expected[index].x, 7, 14))
            Swag.require(crossing.winding == expected[index].winding)
        }
    }
}

// Separating translucent fills with transform commands gives the same pixels as grouped fills.
#[Swag.TestTag("parallel")]
#test
{
    const Width  = 144
    const Height = 256
    let workers = Swag.workerCount()
    Swag.setWorkerCount(4)
    defer Swag.setWorkerCount(workers)
    var images: [2] Image
    for serial in 2
    {
        var cpu: RenderCpu
        cpu.begin(Width, Height)
        let renderer: IRenderer = ref cpu
        defer renderer.end()
        var painter = Painter.createScanline(ref cpu)
        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(Argb.White))
        painter.setColorMaskColor()

        var paths: LinePathList
        for pass in 2
        {
            let transform = Math.Transform2.createTranslation(0.25 + cast(f32, pass), 0.375)
            painter.setTransform(transform)
            painter.setClippingRect({5, 11 + cast(f32, pass) * 3, 133, 231})
            let count = pass == 0 ? 128 : 384
            for index in count
            {
                let x     = cast(f32, 4 + (index * 13) % 96) + 0.125
                let y     = cast(f32, 6 + (index * 17) % 220) + 0.25
                let size  = cast(f32, 24 + index % 14)
                let color = Color.fromArgb(0x9000_0000 | (cast(u32, index * 173_387 + pass * 3_521) & 0x00FF_FFFF))
                paths.newPath().setRectRaw(x, y, size, size + 11.5)
                if serial
                {
                    painter.setTransform(transform)
                }

                painter.fillPath(ref paths, color, .NonZero)
                paths.clear()
            }
        }

        painter.end()
        expect renderer.draw(ref painter)
        images[serial] = cpu.surfaceImage()
    }

    Swag.require(images[0].pixelColor(35, 128).argb != 0xFFFF_FFFF)
    Swag.require(images[0].pixelColor(1, 128).argb == 0xFFFF_FFFF)
    for byte, index in images[0].pixels
    {
        Swag.require(byte == images[1].pixels[index])
    }
}

// Equal crossings cancel, touching spans join, and stencil rows clear the full width.
#test
{
    const Width = 8
    var scratch: ScanScratch
    let solid = scratch.startRows(1)
    for ref line in solid
    {
        line.crossings.add(Crossing{0, 1})
        line.crossings.add(Crossing{Width, -1})
    }

    let full = scratch.resolveRow(solid, 0, Width, true, true)
    Swag.require(full.first == 0 and
                 full.end == Width and
                 full.values[0] == VerticalSamples and
                 full.values[Width - 1] == VerticalSamples)

    let rows = scratch.startRows(1)
    rows[0].crossings.add([Crossing{6, -1}, Crossing{4, 1}, Crossing{1, 1}, Crossing{4, -1}])
    rows[1].crossings.add([Crossing{2, -1}, Crossing{5.5, -1}, Crossing{1.5, 1}, Crossing{4.5, 1}])
    rows[2].crossings.add([Crossing{4, 1}, Crossing{4, -1}])
    rows[3].crossings.add([Crossing{2, 1}, Crossing{3, -1}])
    const Expected: [Width] f32 = [0, 1.5, 2, 1, 1.5, 1.5, 0, 0]

    let stencil = scratch.resolveRow(rows, 0, Width, true, true)
    Swag.require(stencil.first == 0 and stencil.end == Width)
    for value, x in Expected
    {
        Swag.require(stencil.values[x] == value)
    }

    let clipped = scratch.resolveRow(rows, 0, Width, true, false, sortedRows: true)
    Swag.require(clipped.first == 1 and clipped.end == 6)
    for x in clipped.first until clipped.end
    {
        Swag.require(clipped.values[x] == Expected[x])
    }
}

// Projecting a contour during collection matches collecting its device-space points.
#test
{
    const Contour: [5] Math.Vector2 = [{1, 2.25}, {6.25, 1}, {9.25, 3.5}, {6.5, 6}, {1.5, 5}]
    const Density = 1.75_f32
    let identity = Math.Transform2.Identity
    let origin   = Math.Vector2{3, 5}
    for transform in [Math.Transform2{1.25, 0, 0, 0.75, 4, 3},
                      Math.Transform2{-1.25, 0, 0, 0.75, 16, 3},
                      Math.Transform2{1.25, 0.25, -0.5, 0.75, 4, 3}]
    {
        var mapped: [Contour.count] Math.Vector2
        for point, i in Contour
        {
            mapped[i] = transform.transformPoint(point) * Density
        }

        var direct, expected: ScanScratch
        let actualRows   = direct.startRows(16)
        let expectedRows = expected.startRows(16)
        addScanContour(actualRows, Contour, transform, Density, origin, false, 24)
        addScanContour(expectedRows, mapped, ref identity, 1, origin, true, 24)
        for ref row, i in actualRows
        {
            let other = ref expectedRows[i]
            Swag.require(row.crossings.count == other.crossings.count)
            for crossing, j in row.crossings
            {
                Swag.require(crossing.x == other.crossings[j].x and crossing.winding == other.crossings[j].winding)
            }
        }
    }
}

// Delaying horizontal projection preserves clipped rows and edges incident to invalid vertices.
#[Swag.Safety(.NaN, false)]
#test
{
    const Contour: [10] Math.Vector2 = [{1, 1}, {2, 1.04}, {3, 1.08}, {Swag.F32.NaN, 1.11},
                                        {5, 3.8}, {6, 3.85}, {6.5, 4}, {7, Swag.F32.Inf},
                                        {2, 5.18}, {1, 5.22}]
    const Density  = 1.75_f32
    const FirstRow = 5
    let transform = Math.Transform2{-1.25, 0, 0, 0.75, 12, 3}
    let origin    = Math.Vector2{3, 1.25}
    let identity  = Math.Transform2.Identity
    var projected: [Contour.count] Math.Vector2
    for point, i in Contour
    {
        let x = Math.mulAdd(point.x, transform.m11, transform.tx)
        let y = Math.mulAdd(point.y, transform.m22, transform.ty)
        projected[i] = {x * Density, y * Density}
    }

    var general, expected: ScanScratch
    let actualRows   = general.startRows(16)
    let expectedRows = expected.startRows(16)
    addScanContour(actualRows, Contour, ref transform, Density, origin, false, 16, 5, FirstRow)
    addScanContour(expectedRows, projected, ref identity, 1, origin, true, 16, 5, FirstRow)
    var count: u64
    for ref line, index in actualRows
    {
        let other = ref expectedRows[index]
        Swag.require(line.crossings.count == other.crossings.count)
        count += line.crossings.count
        for crossing, i in line.crossings
        {
            Swag.require(crossing.x == other.crossings[i].x and crossing.winding == other.crossings[i].winding)
        }
    }

    Swag.require(count > 0)
}

// Translation keeps the projected top on sample row 1 and both X crossings exact.
#test
{
    const Contour: [4] Math.Vector2 = [{1.01, 1.01}, {2, 1.01}, {2, 3}, {1.01, 3}]
    let transform = Math.Transform2{1.1, 0, 0, 1.2, -0.5, -0.837}
    var scratch: ScanScratch
    let rows      = scratch.startRows(4)
    addScanContour(rows, Contour, ref transform, 1, Math.Vector2.Zero, false, 4)

    Swag.require(rows[0].crossings.isEmpty())
    Swag.require(rows[1].crossings.count == 2)
    Swag.require(cast #bit(u32, rows[1].crossings[0].x) == 0x3F1C_6A80)
    Swag.require(rows[1].crossings[0].winding == -1 and rows[1].crossings[1].winding == 1)
}
