#global #[Swag.StrictSafety]
#global internal
#global namespace SoftGpu

using Swag, Core, Core.Math

// An attachment kept in memory, for exercising the rasterizer without a texture module.
//
// Normalized classes quantize to eight bits with round-to-nearest-even, so a stored value
// reads back as the number a GPU would.
struct MemoryAttachment
{
    w, h, sampleCount: u32
    class:   AttachmentFormat
    colors:  Array!{Math.Vector4}
    uints:   Array!{u32}
    depths:  Array!{f32}
    stencil: Array!{u8}
}

impl MemoryAttachment
{
    func create(w, h, samples: u32, class: AttachmentFormat = .Float32)->MemoryAttachment
    {
        var result: MemoryAttachment
        result.w           = w
        result.h           = h
        result.sampleCount = samples
        result.class       = class
        let count = cast(u64, w) * h * samples
        result.colors.resize(count)
        result.uints.resize(count * 4)
        result.depths.resize(count)
        result.stencil.resize(count)
        return result
    }

    mtd const slot(x, y, sample: u32)->u64 => (cast(u64, y) * .w + x) * .sampleCount + sample
}

func quantize(value: f32)->f32
{
    let clamped = saturate(value)
    return cast(f32, roundEven(clamped * 255.0)) / 255.0
}

impl IAttachment for MemoryAttachment
{
    mtd impl width()->u32   => .w
    mtd impl height()->u32  => .h
    mtd impl samples()->u32 => .sampleCount
    mtd impl formatClass()->AttachmentFormat => .class

    mtd impl loadFloat(x, y, sample: u32)->Math.Vector4 => .colors[.slot(x, y, sample)]

    mtd impl storeFloat(x, y, sample: u32, value: Math.Vector4)
    {
        var stored = value
        if .class == .Unorm8 or .class == .Srgb8
        {
            stored = Math.Vector4{quantize(value.x), quantize(value.y), quantize(value.z), quantize(value.w)}
        }

        .colors[.slot(x, y, sample)] = stored
    }

    mtd impl loadUint(x, y, sample: u32)->[4] u32
    {
        let base = .slot(x, y, sample) * 4
        return [.uints[base], .uints[base + 1], .uints[base + 2], .uints[base + 3]]
    }

    mtd impl storeUint(x, y, sample: u32, value: [4] u32)
    {
        let base = .slot(x, y, sample) * 4
        for i in 4_u32
        {
            .uints[base + i] = value[i]
        }
    }

    mtd impl loadDepth(x, y, sample: u32)->f32 => .depths[.slot(x, y, sample)]
    mtd impl storeDepth(x, y, sample: u32, value: f32) { .depths[.slot(x, y, sample)] = value }
    mtd impl loadStencil(x, y, sample: u32)->u8 => .stencil[.slot(x, y, sample)]
    mtd impl storeStencil(x, y, sample: u32, value: u8) { .stencil[.slot(x, y, sample)] = value }
}

// A quad's saved data. Its interpolation view belongs to the active draw.
private struct QuadSnapshot
{
    lanes:         [4] FragmentLane
    x, y:          u32
    primitiveId:   u32
    layer:         u32
    viewportIndex: u32
    sampleId:      u32
    varyingCount:  u32
}

// A fragment runner that shades every lane with one constant color, or with a varying.
struct SolidRunner
{
    color:       Math.Vector4
    fromVarying: bool     // Writes varying 0 instead of `color`.
    idColor:     bool     // Writes `(primitiveId + 1, frontFacing, sampleId, 1)` instead.
    quads:       u32      // Number of quads shaded.
    activeLanes: u32
    discardOdd:  bool     // Discards lanes of odd columns.
    depth:       f32
    writeDepth:  bool
    sampleMask:  u32 = 0xFFFFFFFF
    keep:        bool     // Records every quad.
    private recorded: Array!{QuadSnapshot}
}

impl SolidRunner
{
    // Returns the number of saved quads.
    mtd const recordedCount()->u64 => .recorded.count

    // Returns a saved quad by value.
    mtd const recordedQuad(index: u64)->FragmentQuad
        where result from nothing
    {
        let quad = ref .recorded[index]
        return {
            lanes: quad.lanes,
            x: quad.x, y: quad.y,
            primitiveId: quad.primitiveId,
            layer: quad.layer,
            viewportIndex: quad.viewportIndex,
            sampleId: quad.sampleId,
            varyingCount: quad.varyingCount}
    }
}

impl IFragmentRunner for SolidRunner
{
    mtd impl shade(quad: *FragmentQuad, result: *FragmentResult)
    {
        .quads += 1
        if .keep
        {
            let saved: QuadSnapshot = {
                lanes: quad.lanes,
                x: quad.x, y: quad.y,
                primitiveId: quad.primitiveId,
                layer: quad.layer,
                viewportIndex: quad.viewportIndex,
                sampleId: quad.sampleId,
                varyingCount: quad.varyingCount}
            .recorded.add(saved)
        }

        for lane in 4
        {
            let l = ref quad.lanes[lane]
            if l.active
            {
                .activeLanes += 1
            }

            var color = .color
            if .fromVarying
            {
                color = l.varyings[0]
            }

            if .idColor
            {
                color = Math.Vector4{cast(f32, quad.primitiveId + 1), l.frontFacing ? 1 : 0, cast(f32, quad.sampleId), 1}
            }

            for output in 4
            {
                result.lanes[lane].colors[output] = color
            }

            result.lanes[lane].sampleMask = .sampleMask
            if .discardOdd and (lane & 1)
            {
                result.lanes[lane].discarded = true
            }

            if .writeDepth
            {
                result.lanes[lane].writesDepth = true
                result.lanes[lane].depth       = .depth
            }
        }
    }
}

// Returns a vertex at clip position (`x`, `y`, `z`, `w`) carrying `color` in varying 0.
func vertex(x, y, z, w: f32, color: Math.Vector4 = {0, 0, 0, 0})->VertexOutput
{
    var result: VertexOutput
    result.position    = Math.Vector4{x, y, z, w}
    result.varyings[0] = color
    return result
}

// Returns a vertex at pixel (`px`, `py`) of a `size` by `size` target, at window depth `z`.
func pixelVertex(px, py: f32, size: f32, z: f32 = 0, color: Math.Vector4 = {0, 0, 0, 0})->VertexOutput
{
    return vertex(px / size * 2 - 1, py / size * 2 - 1, z, 1, color)
}

// Counts the written samples (`x` of the color is nonzero) in a single sample attachment.
func countWritten(target: *MemoryAttachment)->u32
{
    var total = 0_u32
    for y in target.h
    {
        for x in target.w
        {
            if target.colors[target.slot(x, y, 0)].x != 0
            {
                total += 1
            }
        }
    }

    return total
}

// Returns attachments over `color` alone.
func colorOnly(color: *MemoryAttachment)->Attachments
{
    var result: Attachments
    result.colors[0]  = cast(IAttachment, color)
    result.colorCount = 1
    return result
}

// Returns attachments over `color` and `depth`.
func colorAndDepth(color, depth: *MemoryAttachment)->Attachments
    where result from color or depth
{
    var result = colorOnly(color)
    result.depth = cast(IAttachment, depth)
    return result
}

// Returns the red channel of pixel (`x`, `y`), sample zero.
func red(target: *MemoryAttachment, x, y: u32, sample: u32 = 0)->f32 => target.colors[target.slot(x, y, sample)].x

// Returns the additive blend state used to count how many times a pixel is shaded.
func countingBlend()->Raster.BlendState
{
    var blend: Raster.BlendState
    blend.enable   = true
    blend.srcColor = .One
    blend.dstColor = .One
    blend.srcAlpha = .One
    blend.dstAlpha = .One
    return blend
}

// Draws `vertices` and requires success.
func drawChecked(state: *const RasterState, vertices: [..] const VertexOutput, attachments: *const Attachments, runner: *SolidRunner)
{
    expect Raster.draw(state, vertices, attachments, cast(IFragmentRunner, runner))
}

// Returns two triangles covering the pixel rectangle from (`x0`, `y0`) to (`x1`, `y1`) of a `size` target at depth `z`.
func rectangle(size, x0, y0, x1, y1, z: f32, color: Math.Vector4 = {0, 0, 0, 0})->[6] VertexOutput
{
    let a = pixelVertex(x0, y0, size, z, color)
    let b = pixelVertex(x1, y0, size, z, color)
    let c = pixelVertex(x1, y1, size, z, color)
    let d = pixelVertex(x0, y1, size, z, color)
    return [a, b, c, a, c, d]
}

// Returns a target of `size` pixels with a depth attachment cleared to `clear`.
func depthTarget(size, samples: u32, clear: f32 = 1)->MemoryAttachment
{
    var depth = MemoryAttachment.create(size, size, samples)
    Raster.clearDepth(cast(IAttachment, depth), {}, clear)
    return depth
}
