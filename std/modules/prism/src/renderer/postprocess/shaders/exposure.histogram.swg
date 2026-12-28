#global internal
#global namespace Shading

// The push constants of the shader that counts the exposure histogram.
struct HistogramPush
{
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
private func countTexel(push: *const HistogramPush, texel: S32x2, partition: u32)
{
    if Swag.vecAny(texel >= push.size.xy)
    {
        return
    }

    let sample = exposureSample(push, texel, Swag.vecDot(fetchTexel(push.tables.y, texel).xyz, Luminance))
    let packed = sample.weight | (sample.moment << CountBits)
    discard Swag.Shader.atomicAdd(ref Partitions[sample.bin * PartitionCount + partition], packed)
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
        Partitions[local + i * BinCount] = 0
    }

    Swag.Shader.workgroupBarrier()

    let texel = cast(S32x2, Swag.Shader.workgroupId().xy) * 16 + cast(S32x2, Swag.Shader.localInvocationId().xy)
    countTexel(ref push, texel, partition)
    countTexel(ref push, texel + cast(S32x2, [8, 0]), partition)
    countTexel(ref push, texel + cast(S32x2, [0, 8]), partition)
    countTexel(ref push, texel + cast(S32x2, [8, 8]), partition)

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
