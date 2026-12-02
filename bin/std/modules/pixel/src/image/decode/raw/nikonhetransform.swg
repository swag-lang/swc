//! Role: Restores the Nikon HE 5/3 wavelet and Star-Tetrix components and assembles RGGB.

#global namespace Raw

using Swag, Core, Core.Errors

#[Swag.Inline]
private func heUpdate(low, previous, current: s32)->s32 => low - #wrap ((previous + #wrap current + #wrap 2) >> 2)

#[Swag.Inline]
private func hePredict(high, left, right: s32)->s32 => high + #wrap ((left + #wrap right) >> 1)

private func heSynthesizeRow(row, scratch: [*] s32, widths: const *[6] u32, levels: u32)
{
    var level = levels
    while level
    {
        let count = widths[][level - 1]
        let lows  = widths[][level]
        let highs = count - lows
        let high  = row + lows
        for x in lows
        {
            let previous = high[x ? x - 1 : 0]
            let current  = high[Math.min(x, highs - 1)]
            scratch[x * 2] = heUpdate(row[x], previous, current)
        }

        for x in highs
        {
            let right = Math.min(x + 1, lows - 1)
            scratch[x * 2 + 1] = hePredict(high[x], scratch[x * 2], scratch[right * 2])
        }

        Memory.copy(row, scratch, cast(u64, count) * #sizeof(s32))
        level -= 1
    }
}

private func heSynthesizeVertical(plane: [*] s32, width, height: u32)
{
    using Math.Simd

    // Widen each low line in place. The complete set of high lines is still available.
    let stride = cast(u64, width)
    let rows = height / 2
    for y in rows
    {
        let low  = plane + (cast(u64, y) * 2) * stride
        let high = low + stride
        let up   = y ? low - stride : high
        var x: u32
        while width - x >= 4
        {
            let even = load(low + x) - ((load(up + x) + load(high + x) + splat(2_s32)) >> 2)
            store(low + x, even)
            x += 4
        }
        for at in x until width
        {
            low[at] = heUpdate(low[at], up[at], high[at])
        }
    }

    // A high line uses the reconstructed even lines on either side of it.
    for y in rows
    {
        let low  = plane + (cast(u64, y) * 2) * stride
        let high = low + stride
        let down = y + 1 < rows ? high + stride : low
        var x: u32
        while width - x >= 4
        {
            let odd = load(high + x) + ((load(low + x) + load(down + x)) >> 1)
            store(high + x, odd)
            x += 4
        }
        for at in x until width
        {
            high[at] = hePredict(high[at], low[at], down[at])
        }
    }
}

#[Swag.Inline]
private func heSum(a, b, c, d: s32)->s32 => a + #wrap b + #wrap c + #wrap d

private func restoreNikonGreen(yPlane, dPlane: [*] s32, rPlane, bPlane: const [*] s32, width, height: u32)
{
    let stride = cast(u64, width)
    // Undo the spatial average on the upper green site.
    for y in height
    {
        let at     = cast(u64, y) * stride
        let green  = yPlane + at
        let delta  = dPlane + at
        let above  = y ? delta - stride : delta
        for x in width
        {
            let next = Math.min(x + 1, width - 1)
            green[x] = green[x] - #wrap (heSum(above[x], above[next], delta[x], delta[next]) >> 3)
        }
    }

    // Undo the green difference using the upper green plane restored above.
    for y in height
    {
        let at    = cast(u64, y) * stride
        let delta = dPlane + at
        let green = yPlane + at
        let below = y + 1 < height ? green + stride : green
        for x in width
        {
            let previous = x ? x - 1 : 0
            delta[x] = delta[x] + #wrap (heSum(green[previous], green[x], below[previous], below[x]) >> 2)
        }
    }

    // Recover both green planes from their four neighbouring chroma sites.
    for y in height
    {
        let at     = cast(u64, y) * stride
        let green  = yPlane + at
        let delta  = dPlane + at
        let red    = rPlane + at
        let blue   = bPlane + at
        let bAbove = y ? blue - stride : blue
        let rBelow = y + 1 < height ? red + stride : red
        for x in width
        {
            let previous = x ? x - 1 : 0
            let next     = Math.min(x + 1, width - 1)
            green[x] = green[x] - #wrap (heSum(red[x], red[next], bAbove[x], blue[x]) >> 3)
            delta[x] = delta[x] - #wrap (heSum(blue[previous], blue[x], red[x], rBelow[x]) >> 3)
        }
    }
}

private func buildNikonHeCurve(layout: const *NikonHeLayout)->Array!{u16}
{
    var result: Array!{u16}
    result.reserve(65536)
    result.count = 65536
    let table = result.storage()
    for index in 65_536
    {
        let distance = cast(s64, index) - layout.knee
        let scaled   = distance < 0 ? distance : (distance * layout.gain + 32768) >> 16
        let square   = scaled * scaled
        let signed   = distance < 0 ? -square : square
        table[index] = cast(u16, Math.clamp(layout.black + ((signed + 163840) >> 18), 0_s64, 16383_s64))
    }

    return #move result
}

#[Swag.Inline]
private func heCurveIndex(sample: s32)->u32 => cast(u32, Math.clamp(sample, -32768, 32767) + 32768)

private func assembleNikonHe(target: [*] u16, yPlane, rPlane, dPlane, bPlane: const [*] s32,
                            layout: const *NikonHeLayout) fail
{
    let curve = buildNikonHeCurve(layout)
    let table = curve.storage()
    let width  = layout.width
    let height = layout.height
    let stride = cast(u64, width)
    for y in height
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon HE decoding was cancelled"}
        }

        let at    = cast(u64, y) * stride
        let green = yPlane + at
        let delta = dPlane + at
        let red   = rPlane + at
        let blue  = bPlane + at
        let above = y ? delta - stride : delta
        let below = y + 1 < height ? green + stride : green
        let top   = target + at * 4
        let down  = top + stride * 2
        for x in width
        {
            let previous = x ? x - 1 : 0
            let next     = Math.min(x + 1, width - 1)
            let r = red[x]  + #wrap (heSum(green[previous], green[x], above[x], delta[x]) >> 2)
            let b = blue[x] + #wrap (heSum(delta[x], delta[next], green[x], below[x]) >> 2)
            top[x * 2]      = table[heCurveIndex(r)]
            top[x * 2 + 1]  = table[heCurveIndex(green[x])]
            down[x * 2]     = table[heCurveIndex(delta[x])]
            down[x * 2 + 1] = table[heCurveIndex(b)]
        }
    }
}

private func restoreNikonComponent(plane: [*] s32, width, height: u32, widths: const *[6] u32) fail
{
    var scratch: Array!{s32}
    scratch.reserve(width)
    scratch.count = width
    for y in height
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon HE decoding was cancelled"}
        }
        heSynthesizeRow(plane + cast(u64, y) * width, scratch.storage(), widths, (y & 1) ? 1 : 5)
    }

    heSynthesizeVertical(plane, width, height)
}

internal func reconstructNikonHe(target: [*] u16, planes: [*] s32, layout: const *NikonHeLayout) fail
{
    let width   = layout.width
    let height  = layout.height
    let samples = cast(u64, width) * height
    var widths: [6] u32
    widths[0] = width
    for level in 1_u32 to 5
    {
        widths[level] = (widths[level - 1] + 1) / 2
    }

    if samples >= 250_000 and Swag.workerCount() >= 2
    {
        var group: Swag.TaskGroup
        for component in [0_u32, 1, 3]
        {
            let plane = planes + cast(u64, component) * samples
            let sizes = &widths
            group.spawn(func|plane, width, height, sizes|() fail
            {
                try restoreNikonComponent(plane, width, height, sizes)
            })
        }
        try group.join()
    }
    else
    {
        for component in [0_u32, 1, 3]
        {
            let plane = planes + cast(u64, component) * samples
            try restoreNikonComponent(plane, width, height, &widths)
        }
    }

    let green = planes
    let red   = planes + samples
    let delta = red + samples
    let blue  = delta + samples
    restoreNikonGreen(green, delta, red, blue, width, height)
    try assembleNikonHe(target, green, red, delta, blue, layout)
}
