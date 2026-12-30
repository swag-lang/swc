#global #[Swag.StrictSafety]

using Swag, Core

// Builds a square with a square hole, winding each contour as asked.
//
// A vector document states a fill rule over the winding count and is free to wind its
// contours either way, which is exactly what makes the direction they run in the wrong thing
// to read a hole from.
private func ringPathList(outerClockwise, innerClockwise: bool)->LinePathList
{
    var result: #returntype

    let outer = result.newPath()
    outer.start(4, 4)
    if outerClockwise
    {
        outer.lineTo(36, 4)
        outer.lineTo(36, 36)
        outer.lineTo(4, 36)
    }
    else
    {
        outer.lineTo(4, 36)
        outer.lineTo(36, 36)
        outer.lineTo(36, 4)
    }

    outer.close()

    let inner = result.newPath()
    inner.start(14, 14)
    if innerClockwise
    {
        inner.lineTo(26, 14)
        inner.lineTo(26, 26)
        inner.lineTo(14, 26)
    }
    else
    {
        inner.lineTo(14, 26)
        inner.lineTo(26, 26)
        inner.lineTo(26, 14)
    }

    inner.close()
    return result
}

private func renderRing(outerClockwise, innerClockwise: bool, rule: PathFillRule)->Image
{
    var paths = ringPathList(outerClockwise, innerClockwise)

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillPath(ref paths, Color.fromArgb(Argb.Red), rule)
    painter.end()

    return renderCpu(40, 40, ref painter)
}

private func renderConvexPolygon(clockwise: bool, usePolygonApi: bool)->Image
{
    var path: LinePath
    path.start(5.25, 6.75)
    if clockwise
    {
        path.lineTo(30.5, 8.25)
        path.lineTo(19.75, 31.5)
    }
    else
    {
        path.lineTo(19.75, 31.5)
        path.lineTo(30.5, 8.25)
    }

    path.close()

    var painter: Painter
    painter.begin()
    painter.setAntialiased(true)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    if usePolygonApi
    {
        painter.fillPolygon(ref path, Argb.Red)
    }
    else
    {
        painter.fillPath(ref path, Argb.Red)
    }

    painter.end()
    return renderCpu(36, 38, ref painter)
}

private func renderTranslucentConvexQuad()->Image
{
    var path: LinePath
    path.start(4, 4)
    path.lineTo(28, 4)
    path.lineTo(28, 28)
    path.lineTo(4, 28)
    path.close()

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillPath(ref path, Color.fromArgb(128, Argb.Red))
    painter.end()

    return renderCpu(32, 32, ref painter)
}

private func renderConcavePolygon(clockwise: bool, usePolygonApi: bool)->Image
{
    var path: LinePath
    path.start(5, 5)
    if clockwise
    {
        path.lineTo(31, 5)
        path.lineTo(31, 13)
        path.lineTo(15, 13)
        path.lineTo(15, 31)
        path.lineTo(5, 31)
    }
    else
    {
        path.lineTo(5, 31)
        path.lineTo(15, 31)
        path.lineTo(15, 13)
        path.lineTo(31, 13)
        path.lineTo(31, 5)
    }

    path.close()

    var painter: Painter
    painter.begin()
    painter.setAntialiased(true)
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    if usePolygonApi
    {
        painter.fillPolygon(ref path, Argb.Red)
    }
    else
    {
        painter.fillPath(ref path, Argb.Red)
    }

    painter.end()
    return renderCpu(36, 36, ref painter)
}

// Convex path fills produce the same antialiased silhouette regardless of contour winding.
#test
{
    for usePolygonApi in [false, true]
    {
        let clockwise     = renderConvexPolygon(true, usePolygonApi)
        let anticlockwise = renderConvexPolygon(false, usePolygonApi)
        Testing.assertImagesNear(ref clockwise, ref anticlockwise, "fill.convex.winding", {maxChannelDelta: 1})

        let concaveClockwise     = renderConcavePolygon(true, usePolygonApi)
        let concaveAnticlockwise = renderConcavePolygon(false, usePolygonApi)
        Testing.assertImagesNear(ref concaveClockwise, ref concaveAnticlockwise, "fill.concave.winding", {maxChannelDelta: 1})
    }
}

// A convex quadrilateral composites every interior pixel once across its triangle split.
#test
{
    let image      = renderTranslucentConvexQuad()
    let firstHalf  = image.pixelColor(20, 8)
    let secondHalf = image.pixelColor(8, 20)
    Swag.require(firstHalf == secondHalf)
    Swag.require(firstHalf.a == 128)
}

// Cleaning a counterclockwise concave contour for fill does not rewrite its cached winding.
#test
{
    var path: LinePath
    path.start(4, 4)
    path.lineTo(4, 28)
    path.lineTo(12, 28)
    path.lineTo(12, 12)
    path.lineTo(28, 12)
    path.lineTo(28, 4)
    path.close()
    Swag.require(not path.polygon.isClockwise and not path.polygon.isConvex)

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Argb.Zero)
    painter.fillPolygon(ref path, Argb.Red)
    painter.end()

    Swag.require(not path.polygon.isClockwise)
    let image = renderCpu(40, 40, ref painter)
    assertPixel(image, 8, 20, Argb.Red)
    assertPixel(image, 20, 20, Argb.Zero)
}

// A simple concave contour is borrowed only while recording. Its cached tessellation survives
// repeated fills, and the recorded vertices remain valid after the source contour is dropped.
#test
{
    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    scope
    {
        var path: LinePath
        path.start(4, 4)
        path.lineTo(28, 4)
        path.lineTo(28, 12)
        path.lineTo(12, 12)
        path.lineTo(12, 28)
        path.lineTo(4, 28)
        path.close()
        painter.fillPath(ref path, Color.fromArgb(Argb.Red))
        Swag.require(path.polygon.isSimple and not path.polygon.isConvex)
        Swag.require(path.triangles.vertices.count != 0)
        let cached = path.triangles.vertices.buffer
        let count  = path.triangles.vertices.count
        painter.fillPath(ref path, Color.fromArgb(Argb.Red))
        Swag.require(path.triangles.vertices.buffer == cached)
        Swag.require(path.triangles.vertices.count == count)
    }

    painter.end()
    let image = renderCpu(40, 40, ref painter)
    assertPixel(image, 8, 20, Argb.Red)
    assertPixel(image, 20, 20, Argb.Zero)
}

// The painter and preparer reuse index storage across independent short-lived path lists.
// Each list owns its normalized geometry and cached triangles, not the reusable workspace.
#test
{
    var painter:  Painter
    var preparer: FillPreparer
    for _ in 2
    {
        var paths = ringPathList(true, true)
        preparer.prepare(ref paths, 1, .EvenOdd)
        let normalized = paths.normalizedFill(.EvenOdd, byDirection: false)
        var triangles  = 0_u64
        for ref owner in normalized.paths
        {
            let path = owner.get()
            triangles += path.triangles.vertices.count
        }

        Swag.require(triangles != 0)
        let last   = normalized.at(normalized.paths.count - 1)
        let cached = cast(u64, last.triangles.vertices.buffer)

        painter.begin()
        painter.setColorMaskFull()
        painter.clear(Color.fromArgb(Argb.Zero))
        painter.fillPath(ref paths, Color.fromArgb(Argb.Red), .EvenOdd)
        painter.end()
        let reused = paths.normalizedFill(.EvenOdd, byDirection: false)
        let reusedLast = reused.at(reused.paths.count - 1)
        Swag.require(cast(u64, reusedLast.triangles.vertices.buffer) == cached)
    }

    let image = renderCpu(40, 40, ref painter)
    assertPixel(image, 8, 20, Argb.Red)
    assertPixel(image, 20, 20, Argb.Zero)
}

// The winding rule counts turns, so opposing contours cancel and agreeing ones accumulate.
//
// Which of the two directions the outline itself runs in carries no meaning: a counter that
// opposes its outline is a hole whether the pair runs clockwise-then-anticlockwise or the
// other way round. A renderer that reads the hole from the absolute direction instead fills
// in the middle of every glyph drawn the unexpected way.
#test
{
    const Opposed: [2] struct { outer: bool, inner: bool } = [
        {outer: true,  inner: false},
        {outer: false, inner: true}]

    for winding in Opposed
    {
        let image = renderRing(winding.outer, winding.inner, .NonZero)
        assertPixel(image, 8, 20, Argb.Red)
        assertPixel(image, 20, 20, Argb.Zero)
    }

    const Agreeing: [2] struct { outer: bool, inner: bool } = [
        {outer: true,  inner: true},
        {outer: false, inner: false}]

    for winding in Agreeing
    {
        let image = renderRing(winding.outer, winding.inner, .NonZero)
        assertPixel(image, 8, 20, Argb.Red)
        assertPixel(image, 20, 20, Argb.Red)
    }
}

// Several holed shapes in one fill each keep their own hole.
//
// This is what a line of text converted to outlines is: one fill holding every letter of the
// word, each an outer contour with its counter inside it. A renderer that pairs a hole with
// whichever shape happens to precede it in the list fills in the counters of all but the
// first letter, which is the state a diagram label arrives in.
#test
{
    var paths = ringPathList(true, false)

    let outer = paths.newPath()
    outer.start(44, 4)
    outer.lineTo(76, 4)
    outer.lineTo(76, 36)
    outer.lineTo(44, 36)
    outer.close()

    let inner = paths.newPath()
    inner.start(54, 14)
    inner.lineTo(54, 26)
    inner.lineTo(66, 26)
    inner.lineTo(66, 14)
    inner.close()

    var painter: Painter
    painter.begin()
    painter.setColorMaskFull()
    painter.clear(Color.fromArgb(Argb.Zero))
    painter.fillPath(ref paths, Color.fromArgb(Argb.Red), .NonZero)
    painter.end()

    let image = renderCpu(80, 40, ref painter)
    assertPixel(image, 8, 20, Argb.Red)
    assertPixel(image, 20, 20, Argb.Zero)
    assertPixel(image, 48, 20, Argb.Red)
    assertPixel(image, 60, 20, Argb.Zero)
}

// The alternating rule makes every nested contour a hole, whichever way the two run.
#test
{
    const Windings: [4] struct { outer: bool, inner: bool } = [
        {outer: true,  inner: false},
        {outer: false, inner: true},
        {outer: true,  inner: true},
        {outer: false, inner: false}]

    for winding in Windings
    {
        let image = renderRing(winding.outer, winding.inner, .EvenOdd)
        assertPixel(image, 8, 20, Argb.Red)
        assertPixel(image, 20, 20, Argb.Zero)
    }
}
