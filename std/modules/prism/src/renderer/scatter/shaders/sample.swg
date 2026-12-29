#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct ScatterSpan
{
    end:  u32     // Exclusive end of this triangle's samples in the batch.
    seed: u32     // Scrambles its two-dimensional sequence.
}

struct ScatterPush
{
    spans:       ConstElements!{ScatterSpan}
    samples:     Elements!{U32x4}
    spanCount:   u32
    firstSample: u32
    sampleCount: u32
}

const ScatterUnit = 1_u32 << 24

// A randomly shifted R2 sequence, reflected across the diagonal into a uniform triangle.
// The two odd increments are the inverse powers of the plastic constant in unsigned fixed point.
// Return 24-bit values so all four lanes convert exactly to f32 on the host.
#[Swag.Inline, Swag.Safety(.Overflow, false)]
func scatterSample(sequence, seed: u32)->U32x4
{
    var u = (seed + sequence * 0xC13FA9A9_u32) >> 8
    var v = (mixBits(seed ^ 0x9E3779B9_u32) + sequence * 0x91E10DA5_u32) >> 8
    if u + v > ScatterUnit
    {
        u = ScatterUnit - u
        v = ScatterUnit - v
    }

    let variation = mixBits(seed ^ mixBits(sequence + 0x68BC21EB_u32))
    return [u, v, variation >> 8, mixBits(variation ^ 0x02E5BE93_u32) >> 8]
}

#[Swag.Shader.Compute(64)]
func sampleScatter(push: ScatterPush)
{
    let output = Swag.Shader.globalInvocationId().x
    if output >= push.sampleCount
    {
        return
    }

    let index = push.firstSample + output
    let spans = push.spans.items()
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
    let samples = push.samples.items()
    samples[output] = scatterSample(index - origin, spans[first].seed)
}
