#global if #command == Swag.CompilerCommand.Test

using Swag, Core

private func assertConvexFillInset(count: u64, clockwise, antialiased: bool)
{
    const Radius = 48_f32
    var path: LinePath
    path.start(64 + Radius, 64)
    for i in 1_u64 until count
    {
        var fraction = cast(f64, i) / cast(f64, count)
        if clockwise
        {
            fraction = 1.0 - fraction
        }

        // Vary the angular spacing while keeping every point on a circle, so the contour
        // remains convex but exercises different corner angles and both winding directions.
        let angle = cast(f32,
                         fraction * Math.ConstF64.Pi * 2.0 + Math.sin(fraction * Math.ConstF64.Pi * 2.0) * 0.12)
        path.lineTo(64 + Math.cos(angle) * Radius, 64 + Math.sin(angle) * Radius)
    }

    path.close()

    var painter: Painter
    painter.begin()
    painter.setAntialiased(antialiased)
    painter.fillPath(ref path, Color.fromArgb(Argb.Red))
    painter.end()

    let polygon = ref path.polygon
    let points  = polygon.points.count - 1
    let inset   = antialiased ? (polygon.isClockwise ? -0.5_f32 : 0.5_f32) : 0_f32
    var solid   = 3_u64
    if points == 4
    {
        solid = 6
    }
    else if points > 4
    {
        solid = points * 3
    }

    Swag.require(painter.vertexBuffer.count >= solid)
    if points == 3
    {
        for i in points
        {
            assertSameInsetVertex(painter.vertexBuffer[i].pos, polygon.offsetPointAt(i, inset))
        }
    }
    else if points == 4
    {
        const Indices = [0_u64, 1, 2, 0, 2, 3]
        for index in Indices.count
        {
            assertSameInsetVertex(painter.vertexBuffer[index].pos, polygon.offsetPointAt(Indices[index], inset))
        }
    }
    else
    {
        let center = Math.Vector2{
            polygon.minBounds.x + (polygon.maxBounds.x - polygon.minBounds.x) * 0.5,
            polygon.minBounds.y + (polygon.maxBounds.y - polygon.minBounds.y) * 0.5}
        for i in points
        {
            assertSameInsetVertex(painter.vertexBuffer[i * 3].pos, center)
            assertSameInsetVertex(painter.vertexBuffer[i * 3 + 1].pos, polygon.offsetPointAt(i, inset))
            assertSameInsetVertex(painter.vertexBuffer[i * 3 + 2].pos, polygon.offsetPointAt((i + 1) % points, inset))
        }
    }
}

private func assertSameInsetVertex(actual, expected: Math.Vector2)
{
    Swag.require(cast #bit (u32, actual.x) == cast #bit (u32, expected.x))
    Swag.require(cast #bit (u32, actual.y) == cast #bit (u32, expected.y))
}

#test
{
    for count in [3_u64, 4, 5, 16, 63, 256]
    {
        assertConvexFillInset(count, false, true)
        assertConvexFillInset(count, true, true)
        assertConvexFillInset(count, false, false)
        assertConvexFillInset(count, true, false)
    }
}
