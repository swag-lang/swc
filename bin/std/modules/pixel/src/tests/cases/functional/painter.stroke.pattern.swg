#global if #command == Swag.CompilerCommand.Test

using Core

func renderDashPattern(pattern: [..] const f32, blankScale: f32 = 1)->Image
{
    var pen = Pen.createDash(.Pattern, Color.fromArgb(Argb.White), 6)
    pen.begCapStyle    = .None
    pen.endCapStyle    = .None
    pen.dashBlankScale = blankScale
    pen.pattern.resize(pattern.count)
    for index in pattern.count
    {
        pen.pattern[index] = pattern[index]
    }

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.drawLine(8, 24, 152, 24, pen)
    painter.end()

    var renderer: RenderCpu
    renderer.begin(160, 48)
    let render: IRenderer = ref renderer
    expect render.draw(ref painter)
    render.end()
    return renderer.surfaceImage()
}

// Odd custom patterns repeat twice so each cycle keeps alternating visible and blank lengths.
#test
{
    let singleOdd  = renderDashPattern([1.0_f32])
    let singlePair = renderDashPattern([1.0_f32, 1.0_f32])
    Swag.require(Slice.equals(singleOdd.pixels.toSlice(), singlePair.pixels.toSlice()))

    let tripleOdd  = renderDashPattern([1.0_f32, 1.0_f32, 1.0_f32], blankScale: 2)
    let triplePair = renderDashPattern([1.0_f32, 1.0_f32, 1.0_f32,
                                        1.0_f32, 1.0_f32, 1.0_f32],
                                       blankScale: 2)
    Swag.require(Slice.equals(tripleOdd.pixels.toSlice(), triplePair.pixels.toSlice()))
}

// A short fixed dash can close around its joins as one contour. A long run keeps the same caps
// and joins when its collected prefix is flushed before the end of the run.
#test
{
    for dash in [6.75_f32, 60.0]
    {
        var cpu: RenderCpu
        cpu.begin(176, 100)
        let renderer: IRenderer = ref cpu
        defer renderer.end()
        var outputs:  [2] Image
        var contours: [2] u64
        for index in outputs.count
        {
            var painter = Painter.createScanline(ref cpu)
            painter.begin()
            painter.setColorMaskFull()
            painter.clear(Color.fromArgb(Argb.White))
            painter.setColorMaskColor()
            painter.setAntialiased()

            // This shear is below f32 position precision here, and selects the ordinary walk.
            let shear = index ? 1e-12_f32 : 0_f32
            painter.setTransform(Math.Transform2{1, shear, 0, 1, 0, 0})

            var path: LinePath
            path.start(12, 20)
            path.lineTo(23, 24)
            path.lineTo(36, 27)
            path.lineTo(49, 29)
            path.lineTo(60, 34)
            path.lineTo(74, 40)
            path.lineTo(85, 44)
            path.lineTo(96, 48)
            path.lineTo(109, 53)
            path.lineTo(120, 60)
            path.lineTo(146, 70)
            var pen = Pen.createDash(.Pattern, Color.fromArgb(197_u8, 41, 81, 146), 4)
            pen.begCapStyle      = .None
            pen.endCapStyle      = .None
            pen.dashBegCapStyle  = .Round
            pen.dashEndCapStyle  = .Round
            pen.joinStyle        = .Round
            pen.dashFitPerimeter = false
            pen.pattern.add([dash, 3.0_f32])
            painter.drawPath(ref path, pen)
            painter.end()

            contours[index] = painter.scanContourEnds.count
            expect renderer.draw(ref painter)
            outputs[index] = cpu.surfaceImage()
        }

        let before = outputs[1].pixels.toSlice()
        let after  = outputs[0].pixels.toSlice()
        if dash == 60
        {
            Swag.require(contours[0] == contours[1])
            Swag.require(Slice.equals(before, after))
        }
        else
        {
            Swag.require(contours[0] < contours[1])
            for i in after.count
            {
                Swag.require(Math.abs(cast(s32, after[i]) - cast(s32, before[i])) <= 1)
            }
        }
    }
}
