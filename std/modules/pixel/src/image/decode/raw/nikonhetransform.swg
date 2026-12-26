//! Role: Restores the Nikon HE 5/3 wavelet and Star-Tetrix components and assembles RGGB.

#global namespace Raw

using Swag, Core, Core.Errors

#[Swag.Inline]
private func heUpdate(low, previous, current: s32)->s32 => low - #wrap ((previous + #wrap current + #wrap 2) >> 2)

#[Swag.Inline]
private func hePredict(high, left, right: s32)->s32 => high + #wrap ((left + #wrap right) >> 1)

private func heSynthesizeRow(row, scratch, even: [*] s32, widths: *const ([6] u32), levels: u32)
{
    using Math.Simd

    var level = levels
    while level
    {
        let count = (deref widths)[level - 1]
        let lows  = (deref widths)[level]
        let highs = count - lows
        let high  = row + lows

        // The inverse update has one symmetric sample at each boundary.
        even[0] = heUpdate(row[0], high[0], high[0])
        var x = 1_u32
        while x + 3 < highs
        {
            let restored = load(row + x) - ((load(high + x - 1) + load(high + x) + splat(2_s32)) >> 2)
            store(even + x, restored)
            x += 4
        }

        for at in x until lows
        {
            even[at] = heUpdate(row[at], high[at - 1], high[Math.min(at, highs - 1)])
        }

        x = 0
        while x + 4 < lows
        {
            let left = load(even + x)
            let odd  = load(high + x) + ((left + load(even + x + 1)) >> 1)
            let a    = cast #bit(U32x4, left)
            let b    = cast #bit(U32x4, odd)
            store(scratch + x * 2, cast #bit(S32x4, interleaveLow(a, b)))
            store(scratch + x * 2 + 4, cast #bit(S32x4, interleaveHigh(a, b)))
            x += 4
        }

        for at in x until highs
        {
            scratch[at * 2]     = even[at]
            scratch[at * 2 + 1] = hePredict(high[at], even[at], even[Math.min(at + 1, lows - 1)])
        }

        if count & 1
        {
            scratch[count - 1] = even[lows - 1]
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
    let rows   = height / 2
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

private func restoreNikonGreen(yPlane, dPlane: [*] s32, rPlane, bPlane: [*] const s32, width, height: u32)
{
    using Math.Simd

    let stride = cast(u64, width)

    // Undo the spatial average on the upper green site.
    for y in height
    {
        let at    = cast(u64, y) * stride
        let green = yPlane + at
        let delta = dPlane + at
        let above = y ? delta - stride : delta
        var x: u32
        while x + 4 < width
        {
            let sum = load(above + x) + load(above + x + 1) + load(delta + x) + load(delta + x + 1)
            store(green + x, load(green + x) - (sum >> 3))
            x += 4
        }

        for atX in x until width
        {
            let next = Math.min(atX + 1, width - 1)
            green[atX] = green[atX] - #wrap (heSum(above[atX], above[next], delta[atX], delta[next]) >> 3)
        }
    }

    // Undo the green difference using the upper green plane restored above.
    for y in height
    {
        let at    = cast(u64, y) * stride
        let delta = dPlane + at
        let green = yPlane + at
        let below = y + 1 < height ? green + stride : green
        delta[0] = delta[0] + #wrap (heSum(green[0], green[0], below[0], below[0]) >> 2)
        var x = 1_u32
        while width - x >= 4
        {
            let sum = load(green + x - 1) + load(green + x) + load(below + x - 1) + load(below + x)
            store(delta + x, load(delta + x) + (sum >> 2))
            x += 4
        }

        for atX in x until width
        {
            delta[atX] = delta[atX] + #wrap (heSum(green[atX - 1], green[atX], below[atX - 1], below[atX]) >> 2)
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
        green[0] = green[0] - #wrap (heSum(red[0], red[1], bAbove[0], blue[0]) >> 3)
        delta[0] = delta[0] - #wrap (heSum(blue[0], blue[0], red[0], rBelow[0]) >> 3)
        var x = 1_u32
        while x + 4 < width
        {
            let r     = load(red + x)
            let b     = load(blue + x)
            let upper = r + load(red + x + 1) + load(bAbove + x) + b
            let lower = load(blue + x - 1) + b + r + load(rBelow + x)
            store(green + x, load(green + x) - (upper >> 3))
            store(delta + x, load(delta + x) - (lower >> 3))
            x += 4
        }

        for atX in x until width
        {
            let next = Math.min(atX + 1, width - 1)
            green[atX] = green[atX] - #wrap (heSum(red[atX], red[next], bAbove[atX], blue[atX]) >> 3)
            delta[atX] = delta[atX] - #wrap (heSum(blue[atX - 1], blue[atX], red[atX], rBelow[atX]) >> 3)
        }
    }
}

private func buildNikonHeCurve(layout: *const NikonHeLayout)->Array!{s32}
{
    var result: Array!{s32}
    result.reserve(65536)
    result.resizeUninitialized(65536)
    let table = result.storage()
    for index in 65_536
    {
        let distance = cast(s64, index) - layout.knee
        let scaled   = distance < 0 ? distance : (distance * layout.gain + 32768) >> 16
        let square   = scaled * scaled
        let signed   = distance < 0 ? -square : square
        table[index] = cast(s32, Math.clamp(layout.black + ((signed + 163840) >> 18), 0_s64, 16383_s64))
    }

    return #move result
}

#[Swag.Inline]
private func heCurveIndex(sample: s32)->u32 => cast(u32, Math.clamp(sample, -32768, 32767) + 32768)

#[Swag.Inline]
private func writeNikonHePairs(target: [*] u16, table: [*] const s32, a, b: Math.Simd.S32x4)
{
    using Math.Simd

    const Order = cast(U8x16, [0_u8, 1, 8, 9, 2, 3, 10, 11, 4, 5, 12, 13, 6, 7, 14, 15])
    let indices = cast #bit(U16x8, packSigned(a, b)) ^ splat(0x8000_u16)
    let pairs   = cast #bit(U16x8, shuffle(cast #bit(U8x16, indices), Order))
    store(target, packUnsigned(gather(table, widenLow(pairs)), gather(table, widenHigh(pairs))))
}

private func assembleNikonHe(target: [*] u16, yPlane, rPlane, dPlane, bPlane: [*] const s32, layout: *const NikonHeLayout) fail
{
    using Math.Simd

    let curve  = buildNikonHeCurve(layout)
    let table  = curve.storage()
    let width  = layout.width
    let height = layout.height
    let stride = cast(u64, width)
    for y in height
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon HE decoding was cancelled"}
        }

        let at        = cast(u64, y) * stride
        let green     = yPlane + at
        let delta     = dPlane + at
        let red       = rPlane + at
        let blue      = bPlane + at
        let above     = y ? delta - stride : delta
        let below     = y + 1 < height ? green + stride : green
        let top       = target + at * 4
        let down      = top + stride * 2
        let firstRed  = red[0] + #wrap (heSum(green[0], green[0], above[0], delta[0]) >> 2)
        let firstBlue = blue[0] + #wrap (heSum(delta[0], delta[1], green[0], below[0]) >> 2)
        top[0]  = cast(u16, table[heCurveIndex(firstRed)])
        top[1]  = cast(u16, table[heCurveIndex(green[0])])
        down[0] = cast(u16, table[heCurveIndex(delta[0])])
        down[1] = cast(u16, table[heCurveIndex(firstBlue)])

        var x = 1_u32
        while x + 4 < width
        {
            let g = load(green + x)
            let d = load(delta + x)
            let r = load(red + x) + ((load(green + x - 1) + g + load(above + x) + d) >> 2)
            let b = load(blue + x) + ((d + load(delta + x + 1) + g + load(below + x)) >> 2)
            writeNikonHePairs(top + x * 2, table, r, g)
            writeNikonHePairs(down + x * 2, table, d, b)
            x += 4
        }

        for atX in x until width
        {
            let next = Math.min(atX + 1, width - 1)
            let r    = red[atX] + #wrap (heSum(green[atX - 1], green[atX], above[atX], delta[atX]) >> 2)
            let b    = blue[atX] + #wrap (heSum(delta[atX], delta[next], green[atX], below[atX]) >> 2)
            top[atX * 2]      = cast(u16, table[heCurveIndex(r)])
            top[atX * 2 + 1]  = cast(u16, table[heCurveIndex(green[atX])])
            down[atX * 2]     = cast(u16, table[heCurveIndex(delta[atX])])
            down[atX * 2 + 1] = cast(u16, table[heCurveIndex(b)])
        }
    }
}

private func restoreNikonComponent(plane: [*] s32, width, height: u32, widths: *const ([6] u32)) fail
{
    var scratch: Array!{s32}
    let capacity = width + (width + 1) / 2
    scratch.reserve(capacity)
    scratch.resizeUninitialized(capacity)
    let target = scratch.storage()
    let even   = target + width
    for y in height
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon HE decoding was cancelled"}
        }

        heSynthesizeRow(plane + cast(u64, y) * width, target, even, widths, (y & 1) ? 1 : 5)
    }

    heSynthesizeVertical(plane, width, height)
}

internal func reconstructNikonHe(target: [*] u16, planes: [*] s32, layout: *const NikonHeLayout) fail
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
        const Components = 4
        var parts = Swag.lanesOf(Swag.makeSlice(planes, samples * Components), samples, Components)
        var group: Swag.TaskGroup
        for component in Components
        {
            // The difference of the greens has no transform.
            let plane = parts.take()
            if component == 2
            {
                continue
            }

            let sizes = cast(*const ([6] u32), ref widths)
            group.spawn(func|plane, width, height, sizes|() fail
            {
                try restoreNikonComponent(plane.buffer, width, height, sizes)
            })
        }

        try group.join()
    }
    else
    {
        for component in [0_u32, 1, 3]
        {
            let plane = planes + cast(u64, component) * samples
            try restoreNikonComponent(plane, width, height, ref widths)
        }
    }

    let green = planes
    let red   = planes + samples
    let delta = red + samples
    let blue  = delta + samples
    restoreNikonGreen(green, delta, red, blue, width, height)
    try assembleNikonHe(target, green, red, delta, blue, layout)
}
