#global internal
#global namespace Shading

// The push constants of the shader that counts the exposure histogram.
struct HistogramPush
{
    tables: U32x4     // Histogram buffer and source texture.
    size:   S32x4     // Width and height of the source.
    range:  F32x4     // Lowest log2 luminance, range in stops, base weight and center/highlight weight.
}

private const BinCount       = 64_u32
private const PartitionCount = 4_u32

// Interleaved lanes use independent counters for frequently hit bins.
private groupshared var Counts: [BinCount * PartitionCount] u32

// Returns the bin of a texel of a luminance, zero for black, and its fixed-point weight: the center of the frame and the highlights each add
// up to half a base sample, so that the histogram keeps a useful precision without atomics on floats.
func exposureSample(push: *const HistogramPush, texel: S32x2, luminance: f32)->struct {bin, weight: u32}
{
    const Middle: f32 = -2.4739311883     // log2 of 0.18, a middle gray.
    var bin       = 0_u32
    var highlight = 0.0_f32
    if luminance > 0
    {
        let logLuminance = Swag.log2(luminance)
        let t = clamp((logLuminance - push.range.x) / push.range.y, 0.0_f32, 1.0_f32)
        let h = clamp((logLuminance - Middle) / (2 - Middle), 0.0_f32, 1.0_f32)
        bin       = Swag.min(cast(u32, t * 63), 62) + 1
        highlight = h * h * (3 - 2 * h)
    }

    let centered      = (cast(F32x2, texel) + 0.5) / cast(F32x2, push.size.xy) * 2 - 1
    let radialSquared = Swag.vecDot(centered, centered) * 0.5
    let c             = clamp((radialSquared - 0.0225) / 0.7, 0.0_f32, 1.0_f32)
    let center        = 1 - c * c * (3 - 2 * c)
    return {bin, cast(u32, push.range.z) + cast(u32, center * push.range.w + 0.5) + cast(u32, highlight * push.range.w + 0.5)}
}

// Counts a texel of the source, unless it lies outside.
private func countTexel(push: *const HistogramPush, texel: S32x2, partition: u32)
{
    if Swag.vecAny(texel >= push.size.xy)
    {
        return
    }

    let sample = exposureSample(push, texel, Swag.vecDot(fetchTexel(push.tables.y, texel).xyz, Luminance))
    discard Swag.Shader.atomicAdd(ref Counts[sample.bin * PartitionCount + partition], sample.weight)
}

// Counts the texels of the half-resolution post source by log2 luminance into the 64 bins of the exposure histogram: bin
// zero for black, bins 1 to 63 spread evenly over the metered range.
//
// Center and highlight weights use fixed-point counts. Each workgroup counts in shared memory first, then adds its counts
// to the buffer. Each invocation visits one texel in each quadrant of a 16 by 16 tile.
#[Swag.Shader.Compute(8, 8)]
func countExposure(push: HistogramPush)
{
    let local     = Swag.Shader.localInvocationIndex()
    let partition = local % PartitionCount
    for i in PartitionCount
    {
        Counts[local + i * BinCount] = 0
    }

    Swag.Shader.workgroupBarrier()

    let texel = cast(S32x2, Swag.Shader.workgroupId().xy) * 16 + cast(S32x2, Swag.Shader.localInvocationId().xy)
    countTexel(ref push, texel, partition)
    countTexel(ref push, texel + cast(S32x2, [8, 0]), partition)
    countTexel(ref push, texel + cast(S32x2, [0, 8]), partition)
    countTexel(ref push, texel + cast(S32x2, [8, 8]), partition)

    Swag.Shader.workgroupBarrier()

    var count = 0_u32
    for i in PartitionCount
    {
        count += Counts[local * PartitionCount + i]
    }

    if count != 0
    {
        discard Swag.Shader.atomicAdd(ref writableAt!{u32}(push.tables.x)[local], count)
    }
}
