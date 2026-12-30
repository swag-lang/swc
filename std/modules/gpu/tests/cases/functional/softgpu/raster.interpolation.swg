#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core

// Returns a vertex at window pixel (`px`, `py`) whose first varying is `value`.
func valueVertex(px, py, size: f32, value: Math.Vector4, w: f32 = 1)->VertexOutput
{
    var v = vertex((px / size * 2 - 1) * w, (py / size * 2 - 1) * w, 0, w, value)
    return v
}

// Screen space linear varyings are exact at pixel centers for power-of-two geometry.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{fromVarying: true}
    var state: RasterState
    state.varyingCount = 1
    let vertices: [3] VertexOutput = [
        valueVertex(0, 0, 8, {0, 0, 0, 1}),
        valueVertex(8, 0, 8, {8, 0, 0, 1}),
        valueVertex(0, 8, 8, {0, 8, 0, 1})]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    for y in 8
    {
        for x in 8
        {
            if x + y < 7
            {
                let color = target.colors[target.slot(x, y, 0)]
                Swag.require(color.x == cast(f32, x) + 0.5)
                Swag.require(color.y == cast(f32, y) + 0.5)
            }
        }
    }
}

// Perspective-correct interpolation follows `b * (1 / w)`, so the vertex with the larger `w` counts less.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{fromVarying: true}
    var state: RasterState
    state.varyingCount = 1
    let vertices: [3] VertexOutput = [
        valueVertex(0, 0, 8, {0, 0, 0, 1}, 1),
        valueVertex(8, 0, 8, {1, 0, 0, 1}, 4),
        valueVertex(0, 8, 8, {0, 0, 0, 1}, 1)]
    drawChecked(ref state, vertices, ref attachments, ref runner)

    var checked = 0
    for y in 8
    {
        for x in 8
        {
            let b1 = (cast(f32, x) + 0.5) / 8
            let b2 = (cast(f32, y) + 0.5) / 8
            let b0 = 1 - b1 - b2
            if b0 > 0
            {
                let expected = (b1 / 4) / (b0 + b1 / 4 + b2)
                let actual   = target.colors[target.slot(x, y, 0)].x
                Swag.require(actual > expected - 0.00001 and actual < expected + 0.00001)
                checked += 1
            }
        }
    }

    Swag.require(checked == 28)

    // The same triangle with `noperspective` interpolates the plain screen space weight.
    var linear = MemoryAttachment.create(8, 8, 1)
    var linearAttachments = colorOnly(ref linear)
    var linearState: RasterState
    linearState.varyingCount      = 1
    linearState.noPerspectiveMask = 1
    drawChecked(ref linearState, vertices, ref linearAttachments, ref runner)
    Swag.require(linear.colors[linear.slot(3, 1, 0)].x == 3.5 / 8)
}

// A flat varying takes the first vertex of a list triangle, and of a strip triangle the vertex of its index.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{fromVarying: true}
    var state: RasterState
    state.varyingCount = 1
    state.flatMask     = 1
    let vertices: [3] VertexOutput = [
        valueVertex(0, 0, 8, {5, 0, 0, 1}),
        valueVertex(8, 0, 8, {7, 0, 0, 1}),
        valueVertex(0, 8, 8, {9, 0, 0, 1})]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    Swag.require(red(ref target, 1, 1) == 5)
    Swag.require(red(ref target, 3, 2) == 5)

    // Swapping the first two vertices changes the provoking vertex, not the winding.
    var other = MemoryAttachment.create(8, 8, 1)
    var otherAttachments = colorOnly(ref other)
    let swapped: [3] VertexOutput = [vertices[1], vertices[0], vertices[2]]
    drawChecked(ref state, swapped, ref otherAttachments, ref runner)
    Swag.require(red(ref other, 1, 1) == 7)
}

// A flat varying survives clipping: it stays the value of the provoking vertex.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{fromVarying: true}
    var state: RasterState
    state.varyingCount = 1
    state.flatMask     = 1

    // The triangle extends past the near plane (z < 0 with zero to one depth).
    var a = valueVertex(0, 0, 8, {3, 0, 0, 1})
    var b = valueVertex(8, 0, 8, {4, 0, 0, 1})
    var c = valueVertex(0, 8, 8, {5, 0, 0, 1})
    a.position.z = 0.5
    b.position.z = 0.5
    c.position.z = -0.5
    let vertices: [3] VertexOutput = [a, b, c]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    Swag.require(red(ref target, 1, 1) == 3)
    Swag.require(red(ref target, 6, 0) == 3)

    // The cut runs along y = 4: nothing below it is drawn.
    Swag.require(red(ref target, 1, 5) == 0)
}

// Helper lanes carry extrapolated varyings so that derivatives are exact, and fragCoord is the pixel center.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{fromVarying: true, keep: true}
    var state: RasterState
    state.varyingCount = 1

    // Varying 0 is the window x and y; the triangle only covers the pixel (0, 0): the centers of its neighbours sit on the hypotenuse.
    let vertices: [3] VertexOutput = [
        valueVertex(0, 0, 8, {0, 0, 0, 1}),
        valueVertex(2, 0, 8, {2, 0, 0, 1}),
        valueVertex(0, 2, 8, {0, 2, 0, 1})]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    Swag.require(runner.recordedCount() == 1)
    let quad = runner.recordedQuad(0)
    Swag.require(quad.rasterizer == null)
    Swag.require(quad.x == 0 and quad.y == 0 and quad.primitiveId == 0)
    Swag.require(quad.lanes[0].active and
                 not quad.lanes[1].active and
                 not quad.lanes[2].active and
                 not quad.lanes[3].active)
    for lane in 4
    {
        Swag.require(quad.lanes[lane].varyings[0].x == cast(f32, lane & 1) + 0.5)
        Swag.require(quad.lanes[lane].varyings[0].y == cast(f32, lane >> 1) + 0.5)
        Swag.require(quad.lanes[lane].fragCoord.x == cast(f32, lane & 1) + 0.5)
        Swag.require(quad.lanes[lane].fragCoord.y == cast(f32, lane >> 1) + 0.5)
    }

    let dx = quad.ddx(0, 2)
    let dy = quad.ddy(0, 1)
    Swag.require(dx.x == 1 and dx.y == 0)
    Swag.require(dy.x == 0 and dy.y == 1)
    Swag.require(red(ref target, 0, 0) == 0.5)
    Swag.require(red(ref target, 1, 0) == 0)
}

// gl_FragCoord.z is the interpolated depth and .w the interpolated 1 / w.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{keep: true}
    var state: RasterState
    var a           = valueVertex(0, 0, 8, {0, 0, 0, 0}, 2)
    var b           = valueVertex(8, 0, 8, {0, 0, 0, 0}, 2)
    var c           = valueVertex(0, 8, 8, {0, 0, 0, 0}, 2)
    a.position.z = 0
    b.position.z = 1
    c.position.z = 0
    let vertices: [3] VertexOutput = [a, b, c]
    drawChecked(ref state, vertices, ref attachments, ref runner)

    // Pixel (0, 0): lane 0 of the first quad; depth = b1 = 0.5 / 8 over w = 2 (z / w: 0, 0.5, 0).
    let lane = runner.recordedQuad(0).lanes[0]
    Swag.require(lane.fragCoord.z == 0.5 / 8 * 0.5)
    Swag.require(lane.fragCoord.w == 0.5)
}

// Centroid varyings are evaluated at a covered sample when the pixel is partly covered.
#test
{
    var target      = MemoryAttachment.create(2, 2, 4)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{fromVarying: true}
    var state: RasterState
    state.samples      = 4
    state.varyingCount = 2
    state.centroidMask = 2

    // Varying 0 and 1 hold the window x; the triangle's left edge is the vertical line x = 0.5.
    var a = valueVertex(0.5, 0, 2, {0.5, 0, 0, 1})
    var b = valueVertex(2.5, 0, 2, {2.5, 0, 0, 1})
    var c = valueVertex(0.5, 4, 2, {0.5, 0, 0, 1})
    a.varyings[1] = a.varyings[0]
    b.varyings[1] = b.varyings[0]
    c.varyings[1] = c.varyings[0]

    // The color output reads varying 0 only; check varying 1 through a second runner below.
    drawChecked(ref state, [a, b, c], ref attachments, ref runner)

    // Pixel (0, 0): covered samples 1 and 3 (x = 0.875 and 0.625); center value is 0.5.
    Swag.require(red(ref target, 0, 0, 1) == 0.5)
    Swag.require(red(ref target, 0, 0, 0) == 0)

    var centroid = SolidRunner{keep: true}
    var scratch  = MemoryAttachment.create(2, 2, 4)
    var scratchAttachments = colorOnly(ref scratch)
    drawChecked(ref state, [a, b, c], ref scratchAttachments, ref centroid)
    let lane = centroid.recordedQuad(0).lanes[0]
    Swag.require(lane.varyings[0].x == 0.5)

    // The first covered sample is sample 1 at x = 0.875.
    Swag.require(lane.varyings[1].x == 0.875)
    Swag.require(lane.sampleMaskIn == 0b1010)
}
