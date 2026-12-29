#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core

// A right triangle in the lower left of an 8x8 target covers the pixels whose center is strictly
// above the hypotenuse; centers on it belong to the next triangle.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    var state:    RasterState
    let vertices: [3] VertexOutput = [pixelVertex(0, 0, 8), pixelVertex(0, 8, 8), pixelVertex(8, 8, 8)]

    drawChecked(ref state, vertices, ref attachments, ref runner)
    Swag.require(countWritten(ref target) == 28)
    for y in 8
    {
        for x in 8
        {
            Swag.require((red(ref target, x, y) != 0) == (x < y))
        }
    }
}

// Pixels whose center lies on an edge belong to the triangle only along top and left edges.
#test
{
    // Triangle (1,1) (7,1) (1,7): top edge at y = 1, left edge at x = 1, hypotenuse x + y = 8.
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    var state:    RasterState
    let vertices: [3] VertexOutput = [pixelVertex(1, 1, 8), pixelVertex(7, 1, 8), pixelVertex(1, 7, 8)]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    Swag.require(countWritten(ref target) == 15)
    for y in 8
    {
        for x in 8
        {
            let inside = x >= 1 and y >= 1 and x + y < 7
            Swag.require((red(ref target, x, y) != 0) == inside)
        }
    }
}

// Centers exactly on a vertical left edge are covered, those on a vertical right edge are not.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    var state: RasterState

    // Left edge at x = 1.5 (center of column 1), right edge at x = 4.5 (center of column 4).
    let vertices: [6] VertexOutput = [
        pixelVertex(1.5, 0.5, 8), pixelVertex(4.5, 0.5, 8), pixelVertex(1.5, 6.5, 8),
        pixelVertex(4.5, 0.5, 8), pixelVertex(4.5, 6.5, 8), pixelVertex(1.5, 6.5, 8)]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    for y in 8
    {
        // Rows 0..5 have their center strictly between the top edge (0.5) and the bottom edge (6.5),
        // with the top edge included and the bottom edge excluded.
        let row = y <= 5
        Swag.require((red(ref target, 1, y) != 0) == row)
        Swag.require((red(ref target, 4, y) != 0) == false)
        Swag.require((red(ref target, 3, y) != 0) == row)
    }
}

// A fan of triangles around a point leaves no gap and no double hit, whatever the vertex positions.
#test
{
    var target      = MemoryAttachment.create(32, 32, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 0, 0, 1}}
    var state: RasterState
    state.blend[0] = countingBlend()

    // A rim of thirteen points at irregular positions around (15.3, 16.7).
    let rim: [13] Math.Vector2 = [
        {3.1, 2.9}, {10.7, 1.3}, {19.9, 2.2}, {27.3, 5.6}, {30.8, 13.1}, {29.2, 22.7}, {25.6, 29.4},
        {16.4, 30.9}, {7.7, 29.1}, {2.3, 22.5}, {1.2, 15.8}, {1.9, 9.3}, {3.1, 2.9}]
    var vertices: Array!{VertexOutput}
    let center = pixelVertex(15.3, 16.7, 32)
    for i in 12
    {
        vertices.add(center)
        vertices.add(pixelVertex(rim[i].x, rim[i].y, 32))
        vertices.add(pixelVertex(rim[i + 1].x, rim[i + 1].y, 32))
    }

    // Wind every triangle the same way: the rim goes clockwise on screen.
    drawChecked(ref state, vertices.toSlice(), ref attachments, ref runner)
    var covered = 0
    for y in 32
    {
        for x in 32
        {
            let hits = red(ref target, x, y)
            Swag.require(hits == 0 or hits == 1)
            if hits == 1
            {
                covered += 1
            }
        }
    }

    // Pixels well inside the polygon are all hit: the central 12x12 block.
    for y in 10 until 22
    {
        for x in 9 until 21
        {
            Swag.require(red(ref target, x, y) == 1)
        }
    }

    Swag.require(covered > 600 and covered < 900)
}

// Two triangles sharing a diagonal with fractional endpoints tile the rectangle exactly.
#test
{
    var target      = MemoryAttachment.create(16, 16, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 0, 0, 1}}
    var state: RasterState
    state.blend[0] = countingBlend()
    let a = pixelVertex(1.37, 2.11, 16)
    let b = pixelVertex(14.63, 2.11, 16)
    let c = pixelVertex(14.63, 13.89, 16)
    let d = pixelVertex(1.37, 13.89, 16)
    let vertices: [6] VertexOutput = [a, b, c, a, c, d]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    for y in 16
    {
        for x in 16
        {
            let inside = x >= 1 and x <= 14 and y >= 2 and y <= 13
            Swag.require(red(ref target, x, y) == (inside ? 1.0 : 0.0))
        }
    }
}

// The window position of vertices snaps to 1/256 pixel: a vertex 0.4/256 off a pixel center behaves as if on it.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    var state: RasterState

    // The right edge is 0.001 pixel short of the center of column 3; snapped it lands on the center,
    // and the pixel (a right edge) is excluded.
    let offset:   f32 = 3.5 - 0.0015
    let vertices: [6] VertexOutput = [
        pixelVertex(0.5, 0.5, 8), pixelVertex(offset, 0.5, 8), pixelVertex(0.5, 5.5, 8),
        pixelVertex(offset, 0.5, 8), pixelVertex(offset, 5.5, 8), pixelVertex(0.5, 5.5, 8)]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    Swag.require(red(ref target, 2, 2) != 0)
    Swag.require(red(ref target, 3, 2) == 0)
}
