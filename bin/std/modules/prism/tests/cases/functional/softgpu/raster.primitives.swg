#global namespace SoftGpu

using Swag, Core

// Returns the number of pixels of an 8x8 target that `vertices` write under `state`.
func drawnPixels(state: *const RasterState, vertices: [..] const VertexOutput)->u32
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    drawChecked(state, vertices, ref attachments, ref runner)
    return countWritten(ref target)
}

// Culling follows the Vulkan signed area: a rectangle wound top left, top right, bottom right is
// a back face with the default counter-clockwise front.
#test
{
    let quad = rectangle(8, 0, 0, 8, 8, 0)
    var state: RasterState
    Swag.require(drawnPixels(ref state, quad) == 64)

    state.cullMode = .Back
    Swag.require(drawnPixels(ref state, quad) == 0)
    state.cullMode = .Front
    Swag.require(drawnPixels(ref state, quad) == 64)
    state.cullMode = .FrontAndBack
    Swag.require(drawnPixels(ref state, quad) == 0)

    state.cullMode  = .Back
    state.frontFace = .Clockwise
    Swag.require(drawnPixels(ref state, quad) == 64)
    state.cullMode = .Front
    Swag.require(drawnPixels(ref state, quad) == 0)
}

// Every triangle of a strip keeps one winding: culling back faces draws the whole strip.
#test
{
    var state: RasterState
    state.topology = .TriangleStrip
    state.cullMode = .Back

    // Strip of four vertices: top left, bottom left, top right, bottom right.
    let strip: [4] VertexOutput = [pixelVertex(0, 0, 8), pixelVertex(0, 8, 8), pixelVertex(8, 0, 8), pixelVertex(8, 8, 8)]
    Swag.require(drawnPixels(ref state, strip) == 64)

    // A fan of the same four corners around the first goes clockwise on screen.
    state.topology  = .TriangleFan
    state.frontFace = .Clockwise
    let fan: [4] VertexOutput = [pixelVertex(0, 0, 8), pixelVertex(8, 0, 8), pixelVertex(8, 8, 8), pixelVertex(0, 8, 8)]
    Swag.require(drawnPixels(ref state, fan) == 64)
}

// An index equal to the restart value ends a strip; indices select vertices.
#test
{
    var state: RasterState
    state.topology         = .TriangleStrip
    state.primitiveRestart = true
    let vertices: [6] VertexOutput = [
        pixelVertex(0, 0, 8), pixelVertex(0, 4, 8), pixelVertex(4, 0, 8), pixelVertex(4, 4, 8),
        pixelVertex(5, 5, 8), pixelVertex(8, 8, 8)]
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}, idColor: true}

    // Two strips: vertices 0..3, restart, then 4 and 5 which cannot form a triangle on their own.
    let indices: [7] u32 = [0, 1, 2, 3, Raster.RestartIndex, 4, 5]
    expect Raster.drawIndexed(ref state, vertices, indices, ref attachments, cast(IFragmentRunner, runner))
    Swag.require(countWritten(ref target) == 16)

    // Without restart the vertices 3, restart-less 4 and 5 join the strip: the index is out of range.
    state.primitiveRestart = false
    var err: Swag.Error
    discard catch Raster.drawIndexed(ref state, vertices, indices, ref attachments, cast(IFragmentRunner, runner)) into err
    Swag.require(not err.isEmpty())
}

// The primitive id counts primitives from zero, and gl_FrontFacing follows the winding.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{idColor: true}
    var state:    RasterState
    let vertices: [6] VertexOutput = [
        pixelVertex(0, 0, 8), pixelVertex(4, 0, 8), pixelVertex(0, 4, 8),
        pixelVertex(4, 4, 8), pixelVertex(4, 8, 8), pixelVertex(8, 4, 8)]
    drawChecked(ref state, vertices, ref attachments, ref runner)
    let first  = target.colors[target.slot(0, 0, 0)]
    let second = target.colors[target.slot(5, 5, 0)]
    Swag.require(first.x == 1 and second.x == 2)

    // Clockwise on screen (y down) is a back face under counter-clockwise front.
    Swag.require(first.y == 0)

    // The second triangle runs the other way around.
    Swag.require(second.y == 1)
}

// Lines are rectangles of `lineWidth` pixels along the segment; the top and left edges own their pixels.
#test
{
    var state: RasterState
    state.topology = .LineList

    // From x = 1 to x = 7 at y = 4: the rectangle covers y in [3.5, 4.5), so row 3 centers (3.5) are inside
    // by the top edge rule and row 4 centers (4.5) are on the excluded bottom edge.
    let line: [2] VertexOutput = [pixelVertex(1, 4, 8), pixelVertex(7, 4, 8)]
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    drawChecked(ref state, line, ref attachments, ref runner)
    Swag.require(countWritten(ref target) == 6)
    for x in 1 until 7
    {
        Swag.require(red(ref target, x, 3) == 1)
    }

    // A strip joins consecutive segments.
    state.topology  = .LineStrip
    state.lineWidth = 2
    let strip: [3] VertexOutput = [pixelVertex(1, 1, 8), pixelVertex(7, 1, 8), pixelVertex(7, 7, 8)]
    var wide = MemoryAttachment.create(8, 8, 1)
    var wideAttachments         = colorOnly(ref wide)
    drawChecked(ref state, strip, ref wideAttachments, ref runner)
    Swag.require(red(ref wide, 3, 0) == 1 and red(ref wide, 3, 1) == 1 and red(ref wide, 3, 2) == 0)
    Swag.require(red(ref wide, 6, 4) == 1 and red(ref wide, 7, 4) == 1)
}

// Points are squares of the vertex's point size, centered on the vertex.
#test
{
    var state: RasterState
    state.topology = .PointList
    var point = pixelVertex(4, 4, 8)
    point.pointSize = 3
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    drawChecked(ref state, [point], ref attachments, ref runner)

    // The square spans 2.5 to 5.5 on both axes: centers 2.5, 3.5, 4.5 belong, 5.5 is on the right edge.
    Swag.require(countWritten(ref target) == 9)
    Swag.require(red(ref target, 2, 2) == 1 and red(ref target, 4, 4) == 1 and red(ref target, 5, 5) == 0)
}

// A vertex before the near plane is cut at it, with the varyings interpolated at the cut.
#test
{
    var state: RasterState
    var a = pixelVertex(0, 0, 8, 0.5)
    var b = pixelVertex(8, 0, 8, 0.5)
    var c = pixelVertex(0, 8, 8, -0.5)

    // The cut triangle is the quadrilateral (0, 0) (8, 0) (4, 4) (0, 4): rows 0 to 3, x + y < 7.
    Swag.require(drawnPixels(ref state, [a, b, c]) == 22)
}

// A triangle behind the eye, or wholly outside one plane, draws nothing.
#test
{
    var state:  RasterState
    let behind: [3] VertexOutput = [vertex(-1, -1, 0, -1), vertex(3, -1, 0, -1), vertex(-1, 3, 0, -1)]
    Swag.require(drawnPixels(ref state, behind) == 0)
    let far: [3] VertexOutput = [vertex(-1, -1, 2, 1), vertex(3, -1, 2, 1), vertex(-1, 3, 2, 1)]
    Swag.require(drawnPixels(ref state, far) == 0)
    let right: [3] VertexOutput = [vertex(2, -1, 0, 1), vertex(4, -1, 0, 1), vertex(2, 3, 0, 1)]
    Swag.require(drawnPixels(ref state, right) == 0)
}

// A vertex with w crossing zero is cut at the eye plane and the part in front is drawn.
#test
{
    var state: RasterState
    state.depthClamp = true
    let straddle: [3] VertexOutput = [vertex(-1, -1, 0.5, 1), vertex(1, -1, 0.5, 1), vertex(0, 3, 0.5, -1)]
    let count = drawnPixels(ref state, straddle)
    Swag.require(count > 0 and count <= 64)
}

// Triangles far beyond the viewport still cover it exactly once, inside and beyond the guard band.
#test
{
    var target      = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 0, 0, 1}}
    var state: RasterState
    state.blend[0] = countingBlend()
    let guard: [3] VertexOutput = [vertex(-100, -100, 0, 1), vertex(300, -100, 0, 1), vertex(-100, 300, 0, 1)]
    drawChecked(ref state, guard, ref attachments, ref runner)
    for i in 64
    {
        Swag.require(red(ref target, i & 7, i >> 3) == 1)
    }

    var beyond = MemoryAttachment.create(8, 8, 1)
    var beyondAttachments      = colorOnly(ref beyond)
    let huge: [3] VertexOutput = [vertex(-100000, -100000, 0, 1), vertex(300000, -100000, 0, 1), vertex(-100000, 300000, 0, 1)]
    drawChecked(ref state, huge, ref beyondAttachments, ref runner)
    for i in 64
    {
        Swag.require(red(ref beyond, i & 7, i >> 3) == 1)
    }
}

// Scissor and viewport restrict the pixels a draw can write.
#test
{
    let quad = rectangle(8, 0, 0, 8, 8, 0)
    var state: RasterState
    state.scissorEnable = true
    state.scissor       = Raster.Rect{2, 3, 3, 2}
    Swag.require(drawnPixels(ref state, quad) == 6)

    var viewport: RasterState
    viewport.viewport.x      = 2
    viewport.viewport.y      = 2
    viewport.viewport.width  = 4
    viewport.viewport.height = 4

    // A clip space rectangle over the whole of ndc maps to the 4x4 viewport.
    let ndc: [3] VertexOutput = [vertex(-1, -1, 0, 1), vertex(3, -1, 0, 1), vertex(-1, 3, 0, 1)]
    Swag.require(drawnPixels(ref viewport, ndc) == 16)
}

// A degenerate or non-finite triangle draws nothing and does not fail.
#test
{
    var state: RasterState
    Swag.require(drawnPixels(ref state, [pixelVertex(1, 1, 8), pixelVertex(5, 5, 8), pixelVertex(7, 7, 8)]) == 0)
    let nan = vertex(Swag.F32.Max * 2 - Swag.F32.Max * 2, 0, 0, 1)
    Swag.require(drawnPixels(ref state, [nan, pixelVertex(5, 5, 8), pixelVertex(7, 1, 8)]) == 0)
}

// Attachments that disagree with each other or with the state make the draw fail.
#test
{
    var small       = MemoryAttachment.create(4, 4, 1)
    var large       = MemoryAttachment.create(8, 8, 1)
    var attachments = colorOnly(ref small)
    attachments.colors[1]  = cast(IAttachment, large)
    attachments.colorCount = 2
    var runner = SolidRunner{color: {1, 1, 1, 1}}
    var state: RasterState
    var err:   Swag.Error
    discard catch Raster.draw(ref state, rectangle(8, 0, 0, 8, 8, 0), ref attachments, cast(IFragmentRunner, runner)) into err
    Swag.require(not err.isEmpty())

    var multisampled = MemoryAttachment.create(4, 4, 4)
    var onlyOne      = colorOnly(ref multisampled)
    var err2: Swag.Error
    discard catch Raster.draw(ref state, rectangle(4, 0, 0, 4, 4, 0), ref onlyOne, cast(IFragmentRunner, runner)) into err2
    Swag.require(not err2.isEmpty())
}

// Sixteen-bit indices select vertices, and 0xFFFF restarts a strip.
#test
{
    var state: RasterState
    state.topology         = .TriangleStrip
    state.primitiveRestart = true
    let vertices: [4] VertexOutput = [pixelVertex(0, 0, 8), pixelVertex(0, 8, 8), pixelVertex(8, 0, 8), pixelVertex(8, 8, 8)]
    let indices:  [6] u16 = [0, 1, 2, 3, 0xFFFF, 0]
    var target            = MemoryAttachment.create(8, 8, 1)
    var attachments       = colorOnly(ref target)
    var runner            = SolidRunner{color: {1, 1, 1, 1}}
    expect Raster.drawIndexed(ref state, vertices, indices, ref attachments, cast(IFragmentRunner, runner))
    Swag.require(countWritten(ref target) == 64)
}
