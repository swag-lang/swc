#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core

// Returns the mask of the samples of pixel (0, 0) that hold a nonzero red value.
func writtenSamples(target: *MemoryAttachment, x: u32 = 0, y: u32 = 0)->u32
{
    var mask = 0_u32
    for s in target.sampleCount
    {
        if red(target, x, y, s) != 0
        {
            mask |= 1_u32 << s
        }
    }

    return mask
}

// Draws a triangle covering everything right of x = 0.5 (or below y = 0.5) in a 2x2 target.
func halfPixel(samples: u32, vertical: bool)->u32
{
    var target      = MemoryAttachment.create(2, 2, samples)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 1, 1, 1}}
    var state: RasterState
    state.samples = samples
    if vertical
    {
        // A very large right triangle whose left edge is the vertical line x = 0.5.
        let vertices: [3] VertexOutput = [pixelVertex(0.5, -8, 2), pixelVertex(0.5, 8, 2), pixelVertex(16, 0, 2)]
        drawChecked(ref state, vertices, ref attachments, ref runner)
    }
    else
    {
        let vertices: [3] VertexOutput = [pixelVertex(-8, 0.5, 2), pixelVertex(16, 0.5, 2), pixelVertex(0, 16, 2)]
        drawChecked(ref state, vertices, ref attachments, ref runner)
    }

    return writtenSamples(ref target)
}

// The standard sample positions decide which samples a straight edge covers.
#test
{
    // Samples of two: (0.75, 0.75) and (0.25, 0.25).
    Swag.require(halfPixel(2, true) == 0b01)

    // Samples of four: (0.375, 0.125), (0.875, 0.375), (0.125, 0.625), (0.625, 0.875).
    Swag.require(halfPixel(4, true) == 0b1010)
    Swag.require(halfPixel(4, false) == 0b1100)

    // Samples of eight with x at least one half: positions 0, 2, 6 and 7.
    Swag.require(halfPixel(8, true) == 0b11000101)
}

// A rectangle drawn as two triangles hits every sample exactly once, also along the diagonal.
#test
{
    var target      = MemoryAttachment.create(8, 8, 4)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 0, 0, 1}}
    var state: RasterState
    state.samples  = 4
    state.blend[0] = countingBlend()
    drawChecked(ref state, rectangle(8, 0.3, 0.7, 7.6, 7.1, 0), ref attachments, ref runner)
    var interior = 0
    for y in 8
    {
        for x in 8
        {
            for s in 4
            {
                let hits = red(ref target, x, y, s)
                Swag.require(hits == 0 or hits == 1)
                interior += hits == 1 ? 1 : 0
            }
        }
    }

    // Pixels fully inside are fully covered.
    Swag.require(writtenSamples(ref target, 3, 3) == 0b1111)
    Swag.require(interior > 6 * 6 * 4)
}

// Resolve averages the samples in a fixed order: half the samples red gives half red.
#test
{
    var target      = MemoryAttachment.create(2, 2, 4)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 0.5, 0, 1}}
    var state: RasterState
    state.samples = 4
    let vertices: [3] VertexOutput = [pixelVertex(0.5, -8, 2), pixelVertex(0.5, 8, 2), pixelVertex(16, 0, 2)]
    drawChecked(ref state, vertices, ref attachments, ref runner)

    var resolved = MemoryAttachment.create(2, 2, 1)
    Raster.resolveColor(cast(IAttachment, target), cast(IAttachment, resolved))
    Swag.require(resolved.colors[resolved.slot(0, 0, 0)].x == 0.5)
    Swag.require(resolved.colors[resolved.slot(0, 0, 0)].y == 0.25)
    Swag.require(resolved.colors[resolved.slot(1, 0, 0)].x == 1)
}

// Alpha to coverage keeps the first `round(alpha * samples)` samples.
#test
{
    let alphas: [5] f32 = [0, 0.25, 0.5, 0.75, 1]
    let masks:  [5] u32 = [0, 0b0001, 0b0011, 0b0111, 0b1111]
    for i in 5
    {
        var target      = MemoryAttachment.create(2, 2, 4)
        var attachments = colorOnly(ref target)
        var runner      = SolidRunner{color: {1, 0, 0, alphas[i]}}
        var state: RasterState
        state.samples         = 4
        state.alphaToCoverage = true
        drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0), ref attachments, ref runner)
        Swag.require(writtenSamples(ref target, 1, 1) == masks[i])
    }
}

// The shader's sample mask output removes samples, and the input mask reports the coverage.
#test
{
    var target      = MemoryAttachment.create(2, 2, 4)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{color: {1, 0, 0, 1}, sampleMask: 0b0101, keep: true}
    var state: RasterState
    state.samples = 4
    state.shaderMayDiscard = true
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0), ref attachments, ref runner)
    Swag.require(writtenSamples(ref target, 0, 0) == 0b0101)

    // The mask reports the coverage of the primitive, not the shader's own output.
    var full = false
    for i in runner.recordedCount()
    {
        let quad = runner.recordedQuad(i)
        for lane in 4
        {
            full = full or quad.lanes[lane].sampleMaskIn == 0b1111
        }
    }

    Swag.require(full)
}

// Sample shading runs the shader once per sample, with the sample id and a single bit input mask.
#test
{
    var target      = MemoryAttachment.create(2, 2, 4)
    var attachments = colorOnly(ref target)
    var runner      = SolidRunner{idColor: true, keep: true}
    var state: RasterState
    state.samples       = 4
    state.sampleShading = true
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0), ref attachments, ref runner)
    for s in 4
    {
        Swag.require(target.colors[target.slot(0, 0, s)].z == cast(f32, s))
    }

    var perSample = 0
    for i in runner.recordedCount()
    {
        let quad = runner.recordedQuad(i)
        if quad.x == 0 and quad.y == 0
        {
            perSample += 1
            Swag.require(quad.lanes[0].sampleMaskIn == 1_u32 << quad.sampleId)
        }
    }

    // Four samples times the quad touched by both triangles of the rectangle.
    Swag.require(perSample == 8)
}

// Depth is tested per sample: a triangle in front of half of the samples covers only those.
#test
{
    var color       = MemoryAttachment.create(2, 2, 4)
    var depth       = depthTarget(2, 4)
    var attachments = colorAndDepth(ref color, ref depth)
    var state: RasterState
    state.samples    = 4
    state.depthTest  = true
    state.depthWrite = true
    var runner = SolidRunner{color: {1, 0, 0, 1}}
    let left: [3] VertexOutput = [pixelVertex(0.5, -8, 2, 0.5), pixelVertex(0.5, 8, 2, 0.5), pixelVertex(16, 0, 2, 0.5)]
    drawChecked(ref state, left, ref attachments, ref runner)

    // A full-pixel rectangle behind: only the samples left of x = 0.5 pass.
    runner.color = Math.Vector4{0.5, 0, 0, 1}
    drawChecked(ref state, rectangle(2, 0, 0, 2, 2, 0.75), ref attachments, ref runner)
    Swag.require(red(ref color, 0, 0, 0) == 0.5)
    Swag.require(red(ref color, 0, 0, 1) == 1)
    Swag.require(red(ref color, 0, 0, 2) == 0.5)
    Swag.require(red(ref color, 0, 0, 3) == 1)
}
