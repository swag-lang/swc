//! Role: Restores the Nikon HE 5/3 wavelet and Star-Tetrix components and assembles RGGB.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

#[Swag.Inline]
private func heUpdate(low, previous, current: s32)->s32 => low - #wrap ((previous + #wrap current + #wrap 2) >> 2)

#[Swag.Inline]
private func hePredict(high, left, right: s32)->s32 => high + #wrap ((left + #wrap right) >> 1)

private func heSynthesizeRow(row, scratch, even: [..] s32, widths: *const ([6] u32), levels: u32)
{
    using Math.Simd

    var level = levels
    while level
    {
        let count = (deref widths)[level - 1]
        let lows  = (deref widths)[level]
        let highs = count - lows
        let low   = row[until lows]
        let high  = row[lows until count]

        // The inverse update has one symmetric sample at each boundary.
        even[0] = heUpdate(low[0], high[0], high[0])
        var x = 1_u32
        while x + 3 < highs
        {
            let restored = Slice.loadAt!{S32x4}(low, x) - ((Slice.loadAt!{S32x4}(high, x - 1) + Slice.loadAt!{S32x4}(high, x) + splat(2_s32)) >> 2)
            Slice.storeAt(even, x, restored)
            x += 4
        }

        for at in x until lows
        {
            even[at] = heUpdate(low[at], high[at - 1], high[Math.min(at, highs - 1)])
        }

        x = 0
        while x + 4 < lows
        {
            let left = Slice.loadAt!{S32x4}(even, x)
            let odd  = Slice.loadAt!{S32x4}(high, x) + ((left + Slice.loadAt!{S32x4}(even, x + 1)) >> 1)
            let a    = cast #bit(U32x4, left)
            let b    = cast #bit(U32x4, odd)
            Slice.storeAt(scratch, x * 2, cast #bit(S32x4, interleaveLow(a, b)))
            Slice.storeAt(scratch, x * 2 + 4, cast #bit(S32x4, interleaveHigh(a, b)))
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

        Slice.copy(row[until count], scratch[until count])
        level -= 1
    }
}

private func heSynthesizeVertical(plane: [..] s32, width, height: u32)
{
    using Math.Simd

    // Widen each low line in place. The complete set of high lines is still available.
    let stride = cast(u64, width)
    let rows   = height / 2
    for y in rows
    {
        let at   = cast(u64, y) * 2 * stride
        let low  = plane[at until at + stride]
        let high = plane[at + stride until at + stride * 2]
        let up   = y ? plane[at - stride until at] : high
        var x: u32
        while width - x >= 4
        {
            let even = Slice.loadAt!{S32x4}(low, x) - ((Slice.loadAt!{S32x4}(up, x) + Slice.loadAt!{S32x4}(high, x) + splat(2_s32)) >> 2)
            Slice.storeAt(low, x, even)
            x += 4
        }

        for col in x until width
        {
            low[col] = heUpdate(low[col], up[col], high[col])
        }
    }

    // A high line uses the reconstructed even lines on either side of it.
    for y in rows
    {
        let at   = cast(u64, y) * 2 * stride
        let low  = plane[at until at + stride]
        let high = plane[at + stride until at + stride * 2]
        let down = y + 1 < rows ? plane[at + stride * 2 until at + stride * 3] : low
        var x: u32
        while width - x >= 4
        {
            let odd = Slice.loadAt!{S32x4}(high, x) + ((Slice.loadAt!{S32x4}(low, x) + Slice.loadAt!{S32x4}(down, x)) >> 1)
            Slice.storeAt(high, x, odd)
            x += 4
        }

        for col in x until width
        {
            high[col] = hePredict(high[col], low[col], down[col])
        }
    }
}

#[Swag.Inline]
private func heSum(a, b, c, d: s32)->s32 => a + #wrap b + #wrap c + #wrap d

private func restoreNikonGreen(yPlane, dPlane: [..] s32, rPlane, bPlane: [..] const s32, width, height: u32)
{
    using Math.Simd

    let stride = cast(u64, width)

    // Undo the spatial average on the upper green site.
    for y in height
    {
        let at    = cast(u64, y) * stride
        let green = yPlane[at until at + stride]
        let delta = dPlane[at until at + stride]
        let above = y ? dPlane[at - stride until at] : delta
        var x: u32
        while x + 4 < width
        {
            let sum = Slice.loadAt!{S32x4}(above, x) + Slice.loadAt!{S32x4}(above, x + 1) + Slice.loadAt!{S32x4}(delta, x) + Slice.loadAt!{S32x4}(delta, x + 1)
            Slice.storeAt(green, x, Slice.loadAt!{S32x4}(green, x) - (sum >> 3))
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
        let delta = dPlane[at until at + stride]
        let green = yPlane[at until at + stride]
        let below = y + 1 < height ? yPlane[at + stride until at + stride * 2] : green
        delta[0] = delta[0] + #wrap (heSum(green[0], green[0], below[0], below[0]) >> 2)
        var x = 1_u32
        while width - x >= 4
        {
            let sum = Slice.loadAt!{S32x4}(green, x - 1) + Slice.loadAt!{S32x4}(green, x) + Slice.loadAt!{S32x4}(below, x - 1) + Slice.loadAt!{S32x4}(below, x)
            Slice.storeAt(delta, x, Slice.loadAt!{S32x4}(delta, x) + (sum >> 2))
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
        let green  = yPlane[at until at + stride]
        let delta  = dPlane[at until at + stride]
        let red    = rPlane[at until at + stride]
        let blue   = bPlane[at until at + stride]
        let bAbove = y ? bPlane[at - stride until at] : blue
        let rBelow = y + 1 < height ? rPlane[at + stride until at + stride * 2] : red
        green[0] = green[0] - #wrap (heSum(red[0], red[1], bAbove[0], blue[0]) >> 3)
        delta[0] = delta[0] - #wrap (heSum(blue[0], blue[0], red[0], rBelow[0]) >> 3)
        var x = 1_u32
        while x + 4 < width
        {
            let r     = Slice.loadAt!{S32x4}(red, x)
            let b     = Slice.loadAt!{S32x4}(blue, x)
            let upper = r + Slice.loadAt!{S32x4}(red, x + 1) + Slice.loadAt!{S32x4}(bAbove, x) + b
            let lower = Slice.loadAt!{S32x4}(blue, x - 1) + b + r + Slice.loadAt!{S32x4}(rBelow, x)
            Slice.storeAt(green, x, Slice.loadAt!{S32x4}(green, x) - (upper >> 3))
            Slice.storeAt(delta, x, Slice.loadAt!{S32x4}(delta, x) - (lower >> 3))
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

private func buildNikonHeCurve(layout: *const NikonHeLayout)->Array!{u32}
{
    var result: Array!{u32}
    result.resizeUninitialized(65536)
    let table = result.toSlice()
    for index in 65_536
    {
        let distance = cast(s64, index) - layout.knee
        let scaled   = distance < 0 ? distance : (distance * layout.gain + 32768) >> 16
        let square   = scaled * scaled
        let signed   = distance < 0 ? -square : square
        table[index] = cast(u32, Math.clamp(layout.black + ((signed + 163840) >> 18), 0_s64, 16383_s64))
    }

    return #move result
}

#[Swag.Inline]
private func heCurveIndex(sample: s32)->u32 => cast(u32, Math.clamp(sample, -32768, 32767) + 32768)

#[Swag.Inline]
private func writeNikonHePairs(target: [..] u16, table: [..] const u32, a, b: Math.Simd.S32x4)
{
    using Math.Simd

    const Order = cast(U8x16, [0_u8, 1, 8, 9, 2, 3, 10, 11, 4, 5, 12, 13, 6, 7, 14, 15])
    let indices = cast #bit(U16x8, packSigned(a, b)) ^ splat(0x8000_u16)
    let pairs   = cast #bit(U16x8, shuffle(cast #bit(U8x16, indices), Order))
    Slice.storeAt(target, 0, packUnsigned(cast #bit(S32x4, Slice.gather(table, widenLow(pairs))), cast #bit(S32x4, Slice.gather(table, widenHigh(pairs)))))
}

private func assembleNikonHe(target: [..] u16, yPlane, rPlane, dPlane, bPlane: [..] const s32, layout: *const NikonHeLayout) fail
{
    using Math.Simd

    let curve  = buildNikonHeCurve(layout)
    let table  = curve.toSlice()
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
        let green     = yPlane[at until at + stride]
        let delta     = dPlane[at until at + stride]
        let red       = rPlane[at until at + stride]
        let blue      = bPlane[at until at + stride]
        let above     = y ? dPlane[at - stride until at] : delta
        let below     = y + 1 < height ? yPlane[at + stride until at + stride * 2] : green
        let top       = target[at * 4 until at * 4 + stride * 2]
        let down      = target[at * 4 + stride * 2 until at * 4 + stride * 4]
        let firstRed  = red[0] + #wrap (heSum(green[0], green[0], above[0], delta[0]) >> 2)
        let firstBlue = blue[0] + #wrap (heSum(delta[0], delta[1], green[0], below[0]) >> 2)
        top[0]  = cast(u16, table[heCurveIndex(firstRed)])
        top[1]  = cast(u16, table[heCurveIndex(green[0])])
        down[0] = cast(u16, table[heCurveIndex(delta[0])])
        down[1] = cast(u16, table[heCurveIndex(firstBlue)])

        var x = 1_u32
        while x + 4 < width
        {
            let g = Slice.loadAt!{S32x4}(green, x)
            let d = Slice.loadAt!{S32x4}(delta, x)
            let r = Slice.loadAt!{S32x4}(red, x) + ((Slice.loadAt!{S32x4}(green, x - 1) + g + Slice.loadAt!{S32x4}(above, x) + d) >> 2)
            let b = Slice.loadAt!{S32x4}(blue, x) + ((d + Slice.loadAt!{S32x4}(delta, x + 1) + g + Slice.loadAt!{S32x4}(below, x)) >> 2)
            writeNikonHePairs(top[x * 2 until x * 2 + 8], table, r, g)
            writeNikonHePairs(down[x * 2 until x * 2 + 8], table, d, b)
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

private func restoreNikonComponent(plane: [..] s32, width, height: u32, widths: *const ([6] u32)) fail
{
    var scratch: Array!{s32}
    let capacity = width + (width + 1) / 2
    scratch.resizeUninitialized(capacity)
    let target = scratch.toSlice()[until width]
    let even   = scratch.toSlice()[width to]
    for y in height
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon HE decoding was cancelled"}
        }

        let at = cast(u64, y) * width
        heSynthesizeRow(plane[at until at + width], target, even, widths, (y & 1) ? 1 : 5)
    }

    heSynthesizeVertical(plane, width, height)
}

internal func reconstructNikonHe(target: [..] u16, planes: [..] s32, layout: *const NikonHeLayout) fail
    where lends planes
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
        var parts = Swag.lanesOf(planes[until samples * Components], samples, Components)
        var group: Swag.TaskGroup
        for component in Components
        {
            // The difference of the greens has no transform.
            let plane = parts.take()
            if component == 2
            {
                continue
            }

            let sizes = widths
            group.spawn(func|plane, width, height, sizes|() fail
            {
                try restoreNikonComponent(plane, width, height, ref sizes)
            })
        }

        try group.join()
    }
    else
    {
        for component in [0_u32, 1, 3]
        {
            let at = cast(u64, component) * samples
            try restoreNikonComponent(planes[at until at + samples], width, height, ref widths)
        }
    }

    let green = planes[until samples]
    let red   = planes[samples until samples * 2]
    let delta = planes[samples * 2 until samples * 3]
    let blue  = planes[samples * 3 until samples * 4]
    restoreNikonGreen(green, delta, red, blue, width, height)
    try assembleNikonHe(target, green, red, delta, blue, layout)
}
