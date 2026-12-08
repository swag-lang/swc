#global #[Swag.Proven(.BoundCheck)]
//! Role: Forms reversible JPEG 2000 5/3 subbands from centered integer samples.

#global namespace Jp2
#global private

using Core

private func analyzeLine53(line: [*] s32, count, step: u32, scratch: [*] s32)
{
    if count < 2
    {
        return
    }

    let evenCount = (count + 1) / 2
    let oddCount  = count / 2
    let even      = scratch
    let odd       = scratch + evenCount
    for x in evenCount
    {
        even[x] = line[x * 2 * step]
    }

    for x in oddCount
    {
        let right = Math.min(x + 1, evenCount - 1)
        odd[x] = line[(x * 2 + 1) * step] - ((even[x] + even[right]) >> 1)
    }

    for x in evenCount
    {
        let left  = x ? x - 1 : 0
        let right = Math.min(x, oddCount - 1)
        line[x * step] = even[x] + ((odd[left] + odd[right] + 2) >> 2)
    }

    for x in oddCount
    {
        line[(evenCount + x) * step] = odd[x]
    }
}

// The encoder uses tiles whose canvas origin is even at every analysis level.
internal func forward53(samples: [..] s32, width, height, levels: u32)
{
    if not levels
    {
        return
    }

    var scratch: Array!{s32}
    scratch.reserve(Math.max(width, height))
    let target = scratch.storage()
    var w      = width
    var h      = height
    for levels
    {
        for x in w
        {
            analyzeLine53(samples.buffer + x, h, width, target)
        }

        for y in h
        {
            analyzeLine53(samples.buffer + cast(u64, y) * width, w, 1, target)
        }

        w = (w + 1) / 2
        h = (h + 1) / 2
    }
}
