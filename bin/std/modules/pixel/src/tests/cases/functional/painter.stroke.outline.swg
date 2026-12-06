#global if #command == Swag.CompilerCommand.Test

using Swag, Core

const OutlineTestWidth  = 160
const OutlineTestHeight = 120

// Renders one stroke over a colour neither the stroke nor its contour uses.
//
// The background carries the reading, not the alpha channel: a stroke goes through the
// no-overlap pass, which clears the alpha of the whole target.
func outlineTestRender(pen: Pen)->Image
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Blue))
    painter.setAntialiased()
    painter.drawLine(20, 60, 120, 60, pen)
    painter.end()

    var renderer: RenderCpu
    renderer.begin(OutlineTestWidth, OutlineTestHeight)
    let render: IRenderer = ref renderer
    expect render.draw(ref painter)
    render.end()
    return renderer.surfaceImage()
}

// Rows of one column covered by the stroke itself, and by anything the stroke painted.
//
// The two are read from the same column so a contour shows up as the difference between them,
// which is what its width is.
func outlineTestSpan(img: Image, x: s32, whiteOnly: bool)->{ top, bottom: s32 }
{
    var result: #returntype = {top: -1, bottom: -1}
    for y in OutlineTestHeight
    {
        let c = img.pixelColor(x, cast(s32, y))
        if c.r <= 60 and c.b >= 150
        {
            continue
        }

        if whiteOnly and c.r < 200
        {
            continue
        }

        if result.top < 0
        {
            result.top = cast(s32, y)
        }

        result.bottom = cast(s32, y)
    }

    return result
}

// The x of every place the stroke starts or stops covering the row it runs along.
func outlineTestRuns(img: Image, y: s32)->Array!{s32}
{
    var result: #returntype
    var inside = false
    for x in OutlineTestWidth
    {
        let c  = img.pixelColor(cast(s32, x), y)
        let on = c.r >= 200
        if on != inside
        {
            result.add(cast(s32, x))
            inside = on
        }
    }

    return result
}

// The pen a contour test strokes with; `outline` zero asks for no contour.
func outlineTestPen(outline: f32, cap: LineCapStyle, dash: DashStyle)->Pen
{
    var result = Pen.createDash(dash, Color.fromArgb(Argb.White), 8)
    result.begCapStyle  = .None
    result.endCapStyle  = cap
    result.outlineSize  = outline
    result.outlineColor = Color.fromArgb(Argb.Black)
    return result
}

// A contour keeps the width it was asked for along the shaft, on both sides of it.
#test
{
    let img  = outlineTestRender(outlineTestPen(4, .None, .None))
    let all  = outlineTestSpan(img, 60, whiteOnly: false)
    let core = outlineTestSpan(img, 60, whiteOnly: true)

    Swag.require(core.bottom - core.top == 7)
    Swag.require(core.top - all.top == 4)
    Swag.require(all.bottom - core.bottom == 4)
}

// A contour is the stroke pushed outward, so it leaves the stroke it surrounds exactly as it was.
//
// Stroking a second, wider pen underneath instead scaled every cap with that pen: the arrow head
// drawn over it came out proportionally larger, and covered the one below it completely, so the
// head ended up with no contour at all along either of its sloped sides.
#test
{
    let plain    = outlineTestRender(outlineTestPen(0, .ArrowAnchor, .None))
    let bordered = outlineTestRender(outlineTestPen(4, .ArrowAnchor, .None))

    // The head tapers from its base at x=116 to its tip at x=120.
    const HeadX = 118

    let plainCore    = outlineTestSpan(plain, HeadX, whiteOnly: true)
    let borderedCore = outlineTestSpan(bordered, HeadX, whiteOnly: true)
    Swag.require(plainCore.top == borderedCore.top)
    Swag.require(plainCore.bottom == borderedCore.bottom)

    // And the head carries the contour the shaft carries.
    let borderedAll = outlineTestSpan(bordered, HeadX, whiteOnly: false)
    let upper       = borderedCore.top - borderedAll.top
    let lower       = borderedAll.bottom - borderedCore.bottom
    Swag.require(upper >= 4 and upper <= 5 and lower >= 4 and lower <= 5,
                 Format.toString("arrowhead contour extends % pixels above and % below", upper, lower))
}

// A contoured dashed stroke keeps the dash pattern of the stroke itself.
//
// The pattern is measured in stroke widths, so widening a second pen to draw the contour lengthened
// every dash with it and the two rows of dashes stopped lining up.
#test
{
    let plain    = outlineTestRender(outlineTestPen(0, .None, .Dash))
    let bordered = outlineTestRender(outlineTestPen(2, .None, .Dash))

    let plainRuns    = outlineTestRuns(plain, 60)
    let borderedRuns = outlineTestRuns(bordered, 60)
    Swag.require(plainRuns.count > 4)
    Swag.require(plainRuns.count == borderedRuns.count)
    for r, i in plainRuns
    {
        Swag.require(r == borderedRuns[i])
    }
}

// An arc fan covers its own centre.
//
// Every triangle of the fan used to meet the next one exactly on that point, and the pixel
// sitting on it fell outside all of them: a round line end painted over a contrasting ground
// showed a single hole in its middle, which a contour under the stroke makes plain.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Black))
    painter.setAntialiased()

    var pen = Pen.createSolid(Color.fromArgb(Argb.White), 14)
    pen.begCapStyle  = .RoundAnchor
    pen.endCapStyle  = .None
    pen.capBegScaleX = 3
    pen.capBegScaleY = 3
    painter.drawLine(40, 60, 120, 60, pen)
    painter.end()

    var renderer: RenderCpu
    renderer.begin(OutlineTestWidth, OutlineTestHeight)
    let render: IRenderer = ref renderer
    expect render.draw(ref painter)
    render.end()

    let img = renderer.surfaceImage()
    for y in 58 to 62
    {
        for x in 38 to 42
        {
            Swag.require(img.pixelColor(cast(s32, x), cast(s32, y)).r == 255)
        }
    }
}

// The two adjusted endpoints of a straight line must stay on that line when both ends use
// anchors. A lost starting coordinate used to turn this horizontal stroke into a diagonal.
#test
{
    var painter: Painter
    painter.begin(layoutOnly: true)

    var path: LinePath
    path.start(300, 500)
    path.lineTo(900, 500)
    var pen = Pen.createSolid(Color.fromArgb(Argb.Goldenrod), 18)
    pen.begCapStyle  = .RoundAnchor
    pen.endCapStyle  = .SquareAnchor
    pen.capBegScaleX = 2.4
    pen.capBegScaleY = 2.3
    pen.capEndScaleX = 2.4
    pen.capEndScaleY = 2.3
    painter.drawPath(ref path, pen)
    painter.end()

    var vertices = 0_u64
    for cmd in painter.commandBuffer
    {
        if not (cmd.op is .DrawTriangles)
        {
            continue
        }

        for i in cmd.drawTriangles.count
        {
            let pos = painter.vertexBuffer[cmd.drawTriangles.start + i].pos
            Swag.require(pos.x >= 273 and pos.x <= 927)
            Swag.require(pos.y >= 475 and pos.y <= 525)
            vertices += 1
        }
    }

    Swag.require(vertices > 0)
}

// A cap stays inside the radius `capStyleRadius` promises, whatever direction its line runs in.
//
// It stands across the line as well as along it, so its far corner sits at the diagonal of the
// two and lands anywhere on the drawing as the line turns. A caller reserving room around a
// stroke has nothing else to go by: measured from the two axes of the line instead, the box it
// reserves cuts that corner off as soon as the line stops being axis aligned.
#test
{
    const Angles = [0.0, 23.0, 45.0, 67.0, 90.0, 143.0, 200.0, 300.0]
    const Stroke = 14.0
    const ScaleX = 3.0
    const ScaleY = 2.0
    const Centre = Math.Vector2{200, 200}

    for cap in LineCapStyle
    {
        let radius = Painter.capStyleRadius(cap, Stroke, ScaleX, ScaleY)
        for a in Angles.count
        {
            let angle = Math.toRadians(Angles[a])
            let end   = Centre + Math.Vector2{Math.cos(angle), Math.sin(angle)} * 120

            var painter: Painter
            painter.begin(layoutOnly: true)

            var pen = Pen.createSolid(Color.fromArgb(Argb.White), Stroke)
            pen.begCapStyle  = .None
            pen.endCapStyle  = cap
            pen.capEndScaleX = ScaleX
            pen.capEndScaleY = ScaleY
            painter.drawLine(Centre, end, pen)
            painter.end()

            // Everything the walk lays down is either the shaft, within half the stroke of the
            // segment, or the cap, within its radius of the point it is placed on. A fringe of
            // antialiasing reaches half a pixel past both.
            for cmd in painter.commandBuffer
            {
                if not (cmd.op is .DrawTriangles)
                {
                    continue
                }

                for i in cmd.drawTriangles.count
                {
                    let pos     = painter.vertexBuffer[cmd.drawTriangles.start + i].pos
                    let inShaft = Math.Geometry.distanceFromPointToSegment(pos, Centre, end) <= Stroke * 0.5 + 1
                    let inCap   = pos.distanceTo(end) <= radius + 1
                    Swag.require(inShaft or inCap)
                }
            }
        }
    }
}
