#global internal
#global namespace Shading

// The push constants of the shader that counts the exposure histogram.
struct HistogramPush
{
    depth:  U32x4     // Optional surface mask, its width and height in render pixels.
    tables: U32x4     // Histogram buffer, source texture, sampler and fixed-point sub-bin scale.
    size:   S32x4     // Source width and height, then the number of global histogram stripes.
    range:  F32x4     // Lowest log2 luminance, range in stops, base weight and center/highlight weight.
}

private const BinCount       = 64_u32
private const PartitionCount = 4_u32
private const CountBits      = 12_u32
private const CountMask      = (1_u32 << CountBits) - 1

// Each partition sees at most 64 texels of weight 32, so its count fits in 12 bits.
// The remaining bits hold the weighted offset within the bin at a scale of up to 256.
private groupshared var Partitions: [BinCount * PartitionCount] u32

// Each group meters a 16 by 16 tile. The wide boxes are centered on that grid;
// the four inner boxes sit at its corners. Adjacent texels use the same boxes.
private const MeterTile    = 16_u32
private const WideGrid     = MeterTile + 2
private const InnerGrid    = MeterTile + 1
private groupshared var WideBoxes:  [WideGrid * WideGrid] F32x3
private groupshared var InnerBoxes: [InnerGrid * InnerGrid] F32x3

private func loadSceneBoxes(push: *const HistogramPush, local: u32, origin: S32x2)
{
    let source = PostSourcePush{source: push.tables.y, sampler: push.tables.z}
    let size   = cast(F32x2, push.size.xy) * 2
    var index  = local
    while index < WideGrid * WideGrid
    {
        let box = cast(S32x2, [index % WideGrid, index / WideGrid])
        WideBoxes[index] = postSourceBox(source, cast(F32x2, (origin + box) * 2 - 1), size)
        index += BinCount
    }

    index = local
    while index < InnerGrid * InnerGrid
    {
        let box = cast(S32x2, [index % InnerGrid, index / InnerGrid])
        InnerBoxes[index] = postSourceBox(source, cast(F32x2, (origin + box) * 2), size)
        index += BinCount
    }
}

private func meteredSceneColor(texel: S32x2)->F32x3
{
    let position = cast(U32x2, texel) & (MeterTile - 1)
    let wide  = position.y * WideGrid + position.x
    let inner = position.y * InnerGrid + position.x
    let corners = WideBoxes[wide] + WideBoxes[wide + 2] + WideBoxes[wide + 2 * WideGrid] + WideBoxes[wide + 2 * WideGrid + 2]
    let sides   = WideBoxes[wide + 1] + WideBoxes[wide + WideGrid] + WideBoxes[wide + WideGrid + 2] + WideBoxes[wide + 2 * WideGrid + 1]
    let core    = InnerBoxes[inner] + InnerBoxes[inner + 1] + InnerBoxes[inner + InnerGrid] + InnerBoxes[inner + InnerGrid + 1]
    let result  = WideBoxes[wide + WideGrid + 1] * 0.125 + corners * 0.03125 + sides * 0.0625 + core * 0.125
    return Swag.max(result, splat3(0))
}

// Returns the bin and offset of a texel, and its fixed-point weight. The center and
// highlights each add up to half a base sample. Bin zero holds black.
func exposureSample(push: *const HistogramPush, texel: S32x2, luminance: f32)->struct {bin, weight, moment: u32}
{
    const Middle: f32 = -2.4739311883     // log2 of 0.18, a middle gray.
    var bin = 0_u32
    var offset, highlight: f32
    if luminance > 0
    {
        let logLuminance = Swag.log2(luminance)
        let t = clamp((logLuminance - push.range.x) / push.range.y, 0.0_f32, 1.0_f32)
        let h = clamp((logLuminance - Middle) / (2 - Middle), 0.0_f32, 1.0_f32)
        let position = t * 63
        bin          = Swag.min(cast(u32, position), 62) + 1
        offset       = position - cast(f32, bin - 1)
        highlight    = h * h * (3 - 2 * h)
    }

    let centered      = (cast(F32x2, texel) + 0.5) / cast(F32x2, push.size.xy) * 2 - 1
    let radialSquared = Swag.vecDot(centered, centered) * 0.5
    let c             = clamp((radialSquared - 0.0225) / 0.7, 0.0_f32, 1.0_f32)
    let center        = 1 - c * c * (3 - 2 * c)
    let weight        = cast(u32, push.range.z) + cast(u32, center * push.range.w + 0.5) + cast(u32, highlight * push.range.w + 0.5)
    let moment        = cast(u32, offset * cast(f32, weight * push.tables.w) + 0.5)
    return {bin, weight, moment}
}

// Counts a texel of the source, unless it lies outside.
private func countTexel!{Direct: bool}(push: *const HistogramPush, texel: S32x2, partition: u32)
{
    if Swag.vecAny(texel >= push.size.xy)
    {
        return
    }

    // Exposure samples are taken after upscaling. Match their centers to
    // the render depth buffer before letting the panorama affect the meter.
    if push.depth.y > 0
    {
        let pixel = (cast(U32x2, texel) * 2 + 1) * push.depth.yz / (cast(U32x2, push.size.xy) * 2)
        if fetchTexel(push.depth.x, cast(S32x2, pixel)).x >= 1
        {
            return
        }
    }

    var color: F32x3
    #static if Direct
    {
        let sampled = meteredSceneColor(texel)
        // Match the half-float scene source that the other path writes and reads.
        let rg = Swag.Shader.unpackHalf2x16(Swag.Shader.packHalf2x16(sampled.xy))
        let b  = Swag.Shader.unpackHalf2x16(Swag.Shader.packHalf2x16([sampled.z, 1])).x
        color = [rg.x, rg.y, b]
    }
    else
    {
        color = fetchTexel(push.tables.y, texel).xyz
    }

    let sample = exposureSample(push, texel, Swag.vecDot(color, Luminance))
    let packed = sample.weight | (sample.moment << CountBits)
    discard Swag.Shader.atomicAdd(ref Partitions[sample.bin * PartitionCount + partition], packed)
}

// Counts the texels of the half-resolution post source by log2 luminance into the 64 bins of the exposure histogram: bin
// zero for black, bins 1 to 63 spread evenly over the metered range.
//
// Center and highlight weights use fixed-point counts. Each workgroup counts in shared memory first, then adds its counts
// to the buffer. Each invocation visits one texel in each quadrant of a 16 by 16 tile.
private func countExposureSamples!{Direct: bool}(push: HistogramPush)
{
    let local     = Swag.Shader.localInvocationIndex()
    let partition = local % PartitionCount
    for i in PartitionCount
    {
        Partitions[local + i * BinCount] = 0
    }

    let origin = cast(S32x2, Swag.Shader.workgroupId().xy) * cast(s32, MeterTile)
    #static if Direct
    {
        loadSceneBoxes(ref push, local, origin)
    }

    Swag.Shader.workgroupBarrier()

    let texel = origin + cast(S32x2, Swag.Shader.localInvocationId().xy)
    countTexel!{Direct}(ref push, texel, partition)
    countTexel!{Direct}(ref push, texel + cast(S32x2, [8, 0]), partition)
    countTexel!{Direct}(ref push, texel + cast(S32x2, [0, 8]), partition)
    countTexel!{Direct}(ref push, texel + cast(S32x2, [8, 8]), partition)

    Swag.Shader.workgroupBarrier()

    var count, moment: u32
    for i in PartitionCount
    {
        let packed = Partitions[local * PartitionCount + i]
        count  += packed & CountMask
        moment += packed >> CountBits
    }

    // Spread neighboring workgroups' updates across independent global counters.
    let group     = Swag.Shader.workgroupId().xy
    let stripe    = (group.x + group.y * 3) & (cast(u32, push.size.z) - 1)
    let first     = stripe * BinCount * 2 + local
    let histogram = writableAt!{u32}(push.tables.x)
    if count != 0
    {
        discard Swag.Shader.atomicAdd(ref histogram[first], count)
    }

    if moment != 0
    {
        discard Swag.Shader.atomicAdd(ref histogram[first + BinCount], moment)
    }
}

#[Swag.Shader.Compute(8, 8)]
func countExposure(push: HistogramPush)
{
    countExposureSamples!{false}(push)
}

#[Swag.Shader.Compute(8, 8)]
func countSceneExposure(push: HistogramPush)
{
    countExposureSamples!{true}(push)
}
