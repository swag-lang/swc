#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const SmoothSteps: u32 = 16
private const SplineSteps: u32 = 20

// Returns the saved neighbour of a smoothed point, or `fallback` where the series ends or breaks.
func chartNeighbour(points: [..] Math.Vector2, index: u64, fallback: Math.Vector2)->Math.Vector2
{
    if index < points.count and Math.isFinite(points[index].y)
    {
        return points[index]
    }

    return fallback
}

// Draws the smooth segment from `start` to `finish` as Excel does: a cubic Bezier whose control points
// follow the chord between each end and the point beyond it.
func drawSmoothSegment(painter: *Painter, before, start, finish, after: Math.Vector2, color: Color, width: f32)
    where ends painter.commandBuffer
    where ends painter.vertexBuffer
{
    let startX = start.x + (finish.x - before.x) / 6
    let startY = start.y + (finish.y - before.y) / 6
    let endX   = finish.x - (after.x - start.x) / 6
    let endY   = finish.y - (after.y - start.y) / 6
    var last   = start
    for step in 1 until SmoothSteps + 1
    {
        let t = cast(f32, step) / cast(f32, SmoothSteps)
        let u = 1 - t
        let a = u * u * u
        let b = 3 * u * u * t
        let c = 3 * u * t * t
        let d = t * t * t
        let x = Math.mulAdd(d, finish.x, Math.mulAdd(c, endX, Math.mulAdd(b, startX, a * start.x)))
        let y = Math.mulAdd(d, finish.y, Math.mulAdd(c, endY, Math.mulAdd(b, startY, a * start.y)))
        painter.drawLine(last.x, last.y, x, y, color, width)
        last = {x, y}
    }
}

// The second derivatives of the natural cubic spline Calc fits through each run of finite points, with
// the horizontal position as its argument. A point without a value ends a run, and a run of fewer than
// three points stays straight.
func naturalSplineMoments(points: [..] const Math.Vector2)->Array!{f64}
{
    var result: #returntype
    result.resize(points.count)
    var first = 0_u64
    while first < points.count
    {
        if not Math.isFinite(points[first].y)
        {
            first += 1
            continue
        }

        var last = first
        while last + 1 < points.count and Math.isFinite(points[last + 1].y)
        {
            last += 1
        }

        let count = last - first + 1
        if count >= 3
        {
            // Forward elimination of the tridiagonal system of the interior moments, then back substitution.
            var spans:    Array!{f64}
            var diagonal: Array!{f64}
            var rhs:      Array!{f64}
            spans.resize(count - 1)
            diagonal.resize(count)
            rhs.resize(count)
            for local in 0 until count - 1
            {
                spans[local] = cast(f64, points[first + local + 1].x - points[first + local].x)
            }

            for local in 1 until count - 1
            {
                let slopeBefore = cast(f64, points[first + local].y - points[first + local - 1].y) / spans[local - 1]
                let slopeAfter  = cast(f64, points[first + local + 1].y - points[first + local].y) / spans[local]
                diagonal[local] = 2 * (spans[local - 1] + spans[local])
                rhs[local]      = 6 * (slopeAfter - slopeBefore)
                if local > 1
                {
                    let factor = spans[local - 1] / diagonal[local - 1]
                    diagonal[local] -= factor * spans[local - 1]
                    rhs[local]      -= factor * rhs[local - 1]
                }
            }

            var local = count - 2
            while local >= 1
            {
                let next = local + 1 < count - 1 ? result[first + local + 1] : 0.0
                result[first + local] = (rhs[local] - spans[local] * next) / diagonal[local]
                local -= 1
            }
        }

        first = last + 1
    }

    return result
}

// Draws one segment of that spline, which Calc samples twenty times between its two points.
func drawSplineSegment(painter: *Painter, start, finish: Math.Vector2, startMoment, finishMoment: f64, color: Color, width: f32)
    where ends painter.commandBuffer
    where ends painter.vertexBuffer
{
    let span = cast(f64, finish.x - start.x)
    var last = start
    for step in 1 until SplineSteps + 1
    {
        let x      = start.x + (finish.x - start.x) * cast(f32, step) / cast(f32, SplineSteps)
        let c      = cast(f64, step) / cast(f64, SplineSteps)
        let a      = 1 - c
        let linear = Math.mulAdd(c, cast(f64, finish.y), a * cast(f64, start.y))
        let curve  = Math.mulAdd(Math.mulAdd(c * c, c, -c), finishMoment, Math.mulAdd(a * a, a, -a) * startMoment)
        let y      = linear + curve * span * span / 6
        painter.drawLine(last.x, last.y, x, cast(f32, y), color, width)
        last = {x, cast(f32, y)}
    }
}

// Tells whether the finite points of a run all advance to the right, which a function of x needs.
func chartAscending(points: [..] const Math.Vector2)->bool
{
    var last = -Swag.F32.Inf
    for point in points where Math.isFinite(point.y)
    {
        if point.x <= last
        {
            return false
        }

        last = point.x
    }

    return true
}
