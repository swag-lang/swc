#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// The numbers that `fragment-id.frag` reads, in the order it writes them.
struct FragmentIds
{
    primitive, layer, viewport, front: u32
}

// Draws `vertices` on an 8 by 8 target of four integers with `fragment-id.frag`:
// a pixel no primitive covers keeps `Untouched` in every component.
func drawIds(state: *const RasterState, vertices: [..] const VertexOutput, indices: [..] const u32 = [], loc: Swag.SourceCodeLocation = #callerlocation)->MemoryAttachment
{
    var target = MemoryAttachment.create(8, 8, 1, .Uint32)
    target.uints.fill(Untouched)
    var attachments = colorOnly(ref target)
    var module      = loadModule("fragment-id.spv", true, loc)
    var binds       = TestBindings{}
    let entry       = unwrap module.entry("main")
    Swag.require(entry.readsPrimitiveId and entry.readsLayer)
    var runner = CpuFragmentRunner{module: ref module, entry: entry, bindings: ref binds}
    if indices.count
    {
        expect Raster.drawIndexed(state, vertices, indices, ref attachments, cast(IFragmentRunner, ref runner))
    }
    else
    {
        expect Raster.draw(state, vertices, ref attachments, cast(IFragmentRunner, ref runner))
    }

    requireNoFault(ref module)
    return target
}

const Untouched = 0xFFFF_FFFF_u32

// Returns what the fragment of pixel (`x`, `y`) read.
func idsAt(target: *const MemoryAttachment, x, y: u32)->FragmentIds
{
    let at = target.slot(x, y, 0) * 4
    return {target.uints[at], target.uints[at + 1], target.uints[at + 2], target.uints[at + 3]}
}

// Triangles of a list count from zero, one that is culled or covers nothing included.
#test
{
    var state: RasterState
    state.cullMode = .Back
    let vertices: [12] VertexOutput = [
        pixelVertex(0, 0, 8), pixelVertex(0, 4, 8), pixelVertex(4, 0, 8),     // Front facing.
        pixelVertex(4, 0, 8), pixelVertex(8, 0, 8), pixelVertex(4, 4, 8),     // Culled.
        pixelVertex(2, 2, 8), pixelVertex(2, 2, 8), pixelVertex(2, 2, 8),     // Empty.
        pixelVertex(4, 4, 8), pixelVertex(4, 8, 8), pixelVertex(8, 4, 8)]     // Front facing.
    let target = drawIds(ref state, vertices)
    let first  = idsAt(ref target, 0, 0)
    Swag.require(first.primitive == 0 and first.front == 1 and first.layer == 0 and first.viewport == 0)
    Swag.require(idsAt(ref target, 5, 0).primitive == Untouched)
    Swag.require(idsAt(ref target, 4, 4).primitive == 3)
}

// Triangles of a strip count one by one, and go on counting after a restart; so do those of a fan.
#test
{
    var state: RasterState
    state.topology         = .TriangleStrip
    state.primitiveRestart = true
    let vertices: [8] VertexOutput = [
        pixelVertex(0, 0, 8), pixelVertex(0, 4, 8), pixelVertex(4, 0, 8), pixelVertex(4, 4, 8),
        pixelVertex(4, 4, 8), pixelVertex(4, 8, 8), pixelVertex(8, 4, 8), pixelVertex(8, 8, 8)]
    let indices: [9] u32 = [0, 1, 2, 3, Raster.RestartIndex, 4, 5, 6, 7]
    let strip = drawIds(ref state, vertices, indices)
    Swag.require(idsAt(ref strip, 0, 0).primitive == 0)
    Swag.require(idsAt(ref strip, 3, 3).primitive == 1)
    Swag.require(idsAt(ref strip, 4, 4).primitive == 2)
    Swag.require(idsAt(ref strip, 7, 7).primitive == 3)

    state.topology         = .TriangleFan
    state.primitiveRestart = false
    let corners: [5] VertexOutput = [pixelVertex(0, 0, 8), pixelVertex(8, 0, 8), pixelVertex(8, 8, 8), pixelVertex(0, 8, 8), pixelVertex(0, 4, 8)]
    let fan = drawIds(ref state, corners)
    Swag.require(idsAt(ref fan, 7, 1).primitive == 0)
    Swag.require(idsAt(ref fan, 1, 6).primitive == 1)
}

// Lines and points have a number of their own.
#test
{
    var state: RasterState
    state.topology = .LineStrip
    let line: [3] VertexOutput = [pixelVertex(0, 0.5, 8), pixelVertex(4, 0.5, 8), pixelVertex(8, 0.5, 8)]
    let lines = drawIds(ref state, line)
    Swag.require(idsAt(ref lines, 1, 0).primitive == 0 and idsAt(ref lines, 6, 0).primitive == 1)

    state.topology = .PointList
    let dots: [2] VertexOutput = [pixelVertex(1.5, 1.5, 8), pixelVertex(6.5, 6.5, 8)]
    let points = drawIds(ref state, dots)
    Swag.require(idsAt(ref points, 1, 1).primitive == 0 and idsAt(ref points, 6, 6).primitive == 1)
}

// The pieces of a clipped triangle keep its number and those of its provoking vertex, and the triangle that
// follows one clipped away counts it.
#test
{
    // Crosses the near plane, which cuts the corner `z < 0` off and leaves four vertices.
    var cut = [vertex(-1, -1, 0.5, 1), vertex(-1, 3, 0.5, 1), vertex(3, -1, -0.5, 1)]
    cut[0].layer, cut[0].viewportIndex = 5
    cut[1].layer, cut[2].layer         = 9

    // Entirely behind the eye.
    let behind = [vertex(-1, -1, 0, -1), vertex(1, -1, 0, -1), vertex(-1, 1, 0, -1)]
    var last   = [pixelVertex(6, 6, 8), pixelVertex(6, 8, 8), pixelVertex(8, 6, 8)]
    last[0].layer         = 2
    last[0].viewportIndex = 3
    let vertices: [9] VertexOutput = [
        behind[0], behind[1], behind[2],
        cut[0], cut[1], cut[2],
        last[0], last[1], last[2]]

    var state: RasterState
    let target  = drawIds(ref state, vertices)
    var covered = 0_u32
    for y in 8
    {
        for x in 8
        {
            let ids = idsAt(ref target, x, y)
            if ids.primitive == Untouched or (x == 6 and y == 6)
            {
                continue
            }

            covered += 1
            Swag.require(ids.primitive == 1 and ids.layer == 5 and ids.viewport == 5)
        }
    }

    Swag.require(covered > 32)
    let ids = idsAt(ref target, 6, 6)
    Swag.require(ids.primitive == 2 and ids.layer == 2 and ids.viewport == 3)
}

// The capability is accepted, the stage it is named after is not.
#test
{
    Swag.require(parseFailure(loadWords("geometry.spv").toSlice()).contains("geometry shaders are not executed"))
}
