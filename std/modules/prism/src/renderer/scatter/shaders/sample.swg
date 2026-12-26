#global internal
#global namespace Shading

struct ScatterSpan
{
    end:  u32     // Exclusive end of this triangle's samples in the batch.
    seed: u32     // Scrambles its two-dimensional sequence.
}

struct ScatterPush
{
    spans:       u32
    samples:     u32
    spanCount:   u32
    firstSample: u32
    sampleCount: u32
}

const ScatterUnit = 1_u32 << 24

// A reversible integer mix gives each face a different phase and decorrelates the attributes.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
func scatterMix(value: u32)->u32
{
    let first  = (value ^ (value >> 16)) * 0x7FEB352D_u32
    let second = (first ^ (first >> 15)) * 0x846CA68B_u32
    return second ^ (second >> 16)
}

// A randomly shifted R2 sequence, reflected across the diagonal into a uniform triangle.
// The two odd increments are the inverse powers of the plastic constant in unsigned fixed point.
// Return 24-bit values so all four lanes convert exactly to f32 on the host.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
func scatterSample(sequence, seed: u32)->U32x4
{
    var u = (seed + sequence * 0xC13FA9A9_u32) >> 8
    var v = (scatterMix(seed ^ 0x9E3779B9_u32) + sequence * 0x91E10DA5_u32) >> 8
    if u + v > ScatterUnit
    {
        u = ScatterUnit - u
        v = ScatterUnit - v
    }

    let variation = scatterMix(seed ^ scatterMix(sequence + 0x68BC21EB_u32))
    return [u, v, variation >> 8, scatterMix(variation ^ 0x02E5BE93_u32) >> 8]
}

#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func sampleScatter(push: ScatterPush)
{
    let output = Swag.Gpu.globalInvocationId().x
    if output >= push.sampleCount
    {
        return
    }

    let index = push.firstSample + output
    let spans = bufferAt!{ScatterSpan}(push.spans)
    var first = 0_u32
    var end   = push.spanCount
    while first < end
    {
        let middle = first + (end - first) / 2
        if spans[middle].end <= index
        {
            first = middle + 1
        }
        else
        {
            end = middle
        }
    }

    let origin  = first == 0 ? 0_u32 : spans[first - 1].end
    let samples = writableAt!{U32x4}(push.samples)
    samples[output] = scatterSample(index - origin, spans[first].seed)
}
