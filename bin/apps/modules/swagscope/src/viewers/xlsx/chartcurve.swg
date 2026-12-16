#global internal
#global namespace Viewers.Xlsx

using Core, Gui, Pixel

private const SmoothSteps: u32 = 16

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
        let x = a * start.x + b * startX + c * endX + d * finish.x
        let y = a * start.y + b * startY + c * endY + d * finish.y
        painter.drawLine(last.x, last.y, x, y, color, width)
        last = {x, y}
    }
}
