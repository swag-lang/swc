#global #[Swag.StrictSafety]
//! Format: H.264/AVC decoder component.
//! Role: This file owns the edge filters of the 9- and 10-bit pictures, whose samples take 16 bits.
//
#global namespace H264
#global internal

using Core, Core.Math

// Section 8.7.2 as `deblock.swg` applies it to bytes, eight lines of an edge at a time. Samples of
// ten bits leave signed 16-bit lanes enough room for every sum below. The thresholds the tables give
// are for eight bits and grow with the depth.
//
// A filter takes the samples of its edge as a slice that starts at the first sample it reads before
// the edge: four samples left of a vertical luma edge or four rows above a horizontal one, two of
// each for chroma, and four samples before the edge for a single line.

// The strengths of eight lines, and what the depth makes of the thresholds.
private struct DeepThresholds
{
    alpha, beta: Simd.S16x8
    clip:        Simd.S16x8     // The clipping threshold of the normal filter.
    filtered:    Simd.U16x8     // Lines with a strength.
    strong:      Simd.U16x8     // Lines with the strength of an intra edge.
}

private func deepThresholds(strengths: *const EdgeStrength, firstLine, linesPerSegment: u64, indexA, alpha, beta: s32, bitDepth: u32)->DeepThresholds
{
    let scale = 1_s32 << (bitDepth - 8)
    var bs, clip: [8] s16
    for line in 8_u64
    {
        let strength = strengths.bs[(firstLine + line) / linesPerSegment]
        bs[line] = cast(s16, strength)
        if strength != 0 and strength < 4
        {
            clip[line] = cast(s16, cast(s32, DeblockTc0[cast(u64, indexA) * 3 + strength - 1]) * scale)
        }
    }

    let lanes = Core.Slice.loadAt!{Simd.S16x8}(bs)
    return {alpha: Simd.splat(cast(s16, alpha * scale)),
            beta: Simd.splat(cast(s16, beta * scale)),
            clip: Core.Slice.loadAt!{Simd.S16x8}(clip),
            filtered: lanes > Simd.splat(0_s16),
            strong: lanes == Simd.splat(4_s16)}
}

// The lines on which the samples at the edge are close enough to filter.
#[Swag.Inline]
private func deepActive(p1, p0, q0, q1: Simd.S16x8, limits: *const DeepThresholds)->Simd.U16x8
{
    return limits.filtered &
           (abs(p0 - q0) < limits.alpha) &
           (abs(p1 - p0) < limits.beta) &
           (abs(q1 - q0) < limits.beta)
}

#[Swag.Inline]
private func deepClip(value, limit: Simd.S16x8)->Simd.S16x8 => max(min(value, limit), -limit)

#[Swag.Inline]
private func deepLimit(value: Simd.S16x8, bitDepth: u32)->Simd.S16x8
{
    return max(min(value, Simd.splat(cast(s16, maximumSample!{u16}(bitDepth)))), Simd.splat(0_s16))
}

// Filters the sixteen lines of an edge of a full-size plane.
func filterDeepLuma!{Vertical: bool}(samples: [..] u16, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32, bitDepth: u32)
{
    for half in 2_u64
    {
        let limits = deepThresholds(strengths, half * 8, 4, indexA, alpha, beta, bitDepth)
        let first  = half * 8 * (Vertical ? stride : 1_u64)
        var r0     = loadDeepLine(samples, first)
        var r1     = loadDeepLine(samples, first + stride)
        var r2     = loadDeepLine(samples, first + 2 * stride)
        var r3     = loadDeepLine(samples, first + 3 * stride)
        var r4     = loadDeepLine(samples, first + 4 * stride)
        var r5     = loadDeepLine(samples, first + 5 * stride)
        var r6     = loadDeepLine(samples, first + 6 * stride)
        var r7     = loadDeepLine(samples, first + 7 * stride)
        #static if Vertical
        {
            transpose8x8Lanes()
        }

        let p3     = r0
        let p2     = r1
        let p1     = r2
        let p0     = r3
        let q0     = r4
        let q1     = r5
        let q2     = r6
        let q3     = r7
        let active = deepActive(p1, p0, q0, q1, ref limits)
        if not Simd.anyTrue(active)
        {
            continue
        }

        // A side whose inner samples are flat takes a wider filter.
        let flatP = abs(p2 - p0) < limits.beta
        let flatQ = abs(q2 - q0) < limits.beta
        if Simd.anyTrue(active & ~limits.strong)
        {
            let normal = active & ~limits.strong
            let clip   = limits.clip - cast #bit(Simd.S16x8, flatP) - cast #bit(Simd.S16x8, flatQ)
            let delta  = deepClip((((q0 - p0) << 2) + (p1 - q1) + 4) >> 3, clip)
            let middle = (p0 + q0 + 1) >> 1
            r2 = Simd.select(normal & flatP, p1 + deepClip((p2 + middle - (p1 << 1)) >> 1, limits.clip), r2)
            r3 = Simd.select(normal, deepLimit(p0 + delta, bitDepth), r3)
            r4 = Simd.select(normal, deepLimit(q0 - delta, bitDepth), r4)
            r5 = Simd.select(normal & flatQ, q1 + deepClip((q2 + middle - (q1 << 1)) >> 1, limits.clip), r5)
        }

        let strong = active & limits.strong
        if Simd.anyTrue(strong)
        {
            let near  = strong & (abs(p0 - q0) < (limits.alpha >> 2) + 2)
            let wideP = near & flatP
            let wideQ = near & flatQ
            let sum   = p0 + q0
            r1 = Simd.select(wideP, (2 * p3 + 3 * p2 + p1 + sum + 4) >> 3, r1)
            r2 = Simd.select(wideP, (p2 + p1 + sum + 2) >> 2, r2)
            r3 = Simd.select(strong, Simd.select(wideP, (p2 + 2 * (p1 + sum) + q1 + 4) >> 3, (2 * p1 + p0 + q1 + 2) >> 2), r3)
            r4 = Simd.select(strong, Simd.select(wideQ, (q2 + 2 * (q1 + sum) + p1 + 4) >> 3, (2 * q1 + q0 + p1 + 2) >> 2), r4)
            r5 = Simd.select(wideQ, (q2 + q1 + sum + 2) >> 2, r5)
            r6 = Simd.select(wideQ, (2 * q3 + 3 * q2 + q1 + sum + 4) >> 3, r6)
        }

        #static if Vertical
        {
            transpose8x8Lanes()
            storeDeepLine(samples, first, r0)
            storeDeepLine(samples, first + 7 * stride, r7)
        }

        storeDeepLine(samples, first + stride, r1)
        storeDeepLine(samples, first + 2 * stride, r2)
        storeDeepLine(samples, first + 3 * stride, r3)
        storeDeepLine(samples, first + 4 * stride, r4)
        storeDeepLine(samples, first + 5 * stride, r5)
        storeDeepLine(samples, first + 6 * stride, r6)
    }
}

// Filters an edge of a subsampled colour plane: eight lines, or the sixteen of a vertical edge in 4:2:2.
func filterDeepChroma!{Vertical: bool, Lines: u64}(samples: [..] u16, stride: u64, strengths: *const EdgeStrength, indexA, alpha, beta: s32, bitDepth: u32)
{
    for part in Lines / 8
    {
        let limits = deepThresholds(strengths, part * 8, Lines / 4, indexA, alpha, beta, bitDepth)
        let first  = part * 8 * (Vertical ? stride : 1_u64)
        var p1, p0, q0, q1: Simd.S16x8
        #static if Vertical
        {
            // Four samples of each line, as two transposed halves.
            let upper = loadDeepColumns(samples, first, stride)
            let lower = loadDeepColumns(samples, first + 4 * stride, stride)
            p1 = joinDeepLow(upper[0], lower[0])
            p0 = joinDeepHigh(upper[0], lower[0])
            q0 = joinDeepLow(upper[1], lower[1])
            q1 = joinDeepHigh(upper[1], lower[1])
        }
        else
        {
            p1 = loadDeepLine(samples, first)
            p0 = loadDeepLine(samples, first + stride)
            q0 = loadDeepLine(samples, first + 2 * stride)
            q1 = loadDeepLine(samples, first + 3 * stride)
        }

        let active = deepActive(p1, p0, q0, q1, ref limits)
        if not Simd.anyTrue(active)
        {
            continue
        }

        let delta = deepClip((((q0 - p0) << 2) + (p1 - q1) + 4) >> 3, limits.clip + 1)
        let newP  = Simd.select(limits.strong, (2 * p1 + p0 + q1 + 2) >> 2, deepLimit(p0 + delta, bitDepth))
        let newQ  = Simd.select(limits.strong, (2 * q1 + q0 + p1 + 2) >> 2, deepLimit(q0 - delta, bitDepth))
        let outP  = Simd.select(active, newP, p0)
        let outQ  = Simd.select(active, newQ, q0)
        #static if Vertical
        {
            for line in 8_u64
            {
                let edge = first + line * stride + 2
                samples[edge - 1] = cast(u16, outP[line])
                samples[edge]     = cast(u16, outQ[line])
            }
        }
        else
        {
            storeDeepLine(samples, first + stride, outP)
            storeDeepLine(samples, first + 2 * stride, outQ)
        }
    }
}

// Filters one line across an edge, for the edges whose strength or quantizer changes from line to line.
func filterDeepLine(samples: [..] u16, isLuma: bool, strength: u32, indexA, alpha, beta: s32, bitDepth: u32)
{
    let scale   = 1_s32 << (bitDepth - 8)
    let maximum = maximumSample!{u16}(bitDepth)
    let p2      = isLuma ? cast(s32, samples[1]) : 0
    let p1      = cast(s32, samples[2])
    let p0      = cast(s32, samples[3])
    let q0      = cast(s32, samples[4])
    let q1      = cast(s32, samples[5])
    let q2      = isLuma ? cast(s32, samples[6]) : 0
    if strength == 0 or
       abs(p0 - q0) >= alpha * scale or
       abs(p1 - p0) >= beta * scale or
       abs(q1 - q0) >= beta * scale
    {
        return
    }

    let flatP = isLuma and abs(p2 - p0) < beta * scale
    let flatQ = isLuma and abs(q2 - q0) < beta * scale
    if strength < 4
    {
        let limit = cast(s32, DeblockTc0[cast(u64, indexA) * 3 + strength - 1]) * scale
        let clip  = isLuma ? limit + (flatP ? 1 : 0) + (flatQ ? 1 : 0) : limit + 1
        let delta = clamp((((q0 - p0) << 2) + (p1 - q1) + 4) >> 3, -clip, clip)
        samples[3] = clampSample!{u16}(p0 + delta, maximum)
        samples[4]       = clampSample!{u16}(q0 - delta, maximum)
        if flatP
        {
            samples[2] = cast(u16, p1 + clamp((p2 + ((p0 + q0 + 1) >> 1) - 2 * p1) >> 1, -limit, limit))
        }

        if flatQ
        {
            samples[5] = cast(u16, q1 + clamp((q2 + ((p0 + q0 + 1) >> 1) - 2 * q1) >> 1, -limit, limit))
        }

        return
    }

    let near = abs(p0 - q0) < ((alpha * scale) >> 2) + 2
    if near and flatP
    {
        samples[3] = cast(u16, (p2 + 2 * p1 + 2 * p0 + 2 * q0 + q1 + 4) >> 3)
        samples[2] = cast(u16, (p2 + p1 + p0 + q0 + 2) >> 2)
        samples[1] = cast(u16, (2 * cast(s32, samples[0]) + 3 * p2 + p1 + p0 + q0 + 4) >> 3)
    }
    else
    {
        samples[3] = cast(u16, (2 * p1 + p0 + q1 + 2) >> 2)
    }

    if near and flatQ
    {
        samples[4] = cast(u16, (q2 + 2 * q1 + 2 * q0 + 2 * p0 + p1 + 4) >> 3)
        samples[5] = cast(u16, (q2 + q1 + q0 + p0 + 2) >> 2)
        samples[6] = cast(u16, (2 * cast(s32, samples[7]) + 3 * q2 + q1 + q0 + p0 + 4) >> 3)
    }
    else
    {
        samples[4] = cast(u16, (2 * q1 + q0 + p1 + 2) >> 2)
    }
}

#[Swag.Inline]
private func loadDeepLine(samples: [..] const u16, offset: u64)->Simd.S16x8 => Core.Slice.loadAt!{Simd.S16x8}(samples, offset)

#[Swag.Inline]
private func storeDeepLine(samples: [..] u16, offset: u64, values: Simd.S16x8)
{
    Core.Slice.storeAt(samples, offset, cast #bit(Simd.U16x8, values))
}

// Reads the first four samples of four lines: columns 0 and 1 in the first vector, 2 and 3 in the second.
#[Swag.Inline]
private func loadDeepColumns(samples: [..] const u16, offset, stride: u64)->[2] Simd.U64x2
{
    let a0 = cast #bit(Simd.U32x4, Simd.interleaveLow(Core.Slice.loadAt!{Simd.U16x8}(samples, offset), Core.Slice.loadAt!{Simd.U16x8}(samples, offset + stride)))
    let a1 = cast #bit(Simd.U32x4, Simd.interleaveLow(Core.Slice.loadAt!{Simd.U16x8}(samples, offset + 2 * stride), Core.Slice.loadAt!{Simd.U16x8}(samples, offset + 3 * stride)))
    return [cast #bit(Simd.U64x2, Simd.interleaveLow(a0, a1)), cast #bit(Simd.U64x2, Simd.interleaveHigh(a0, a1))]
}

#[Swag.Inline]
private func joinDeepLow(upper, lower: Simd.U64x2)->Simd.S16x8 => cast #bit(Simd.S16x8, Simd.interleaveLow(upper, lower))

#[Swag.Inline]
private func joinDeepHigh(upper, lower: Simd.U64x2)->Simd.S16x8 => cast #bit(Simd.S16x8, Simd.interleaveHigh(upper, lower))
