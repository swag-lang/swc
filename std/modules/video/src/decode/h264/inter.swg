#global namespace H264
#global internal

//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Bit depths above 10, planes of different depths, SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
//! Role: This file owns motion compensation, interpolation, and weighted prediction.
//

using Core, Core.Math

// Inter prediction, section 8.4.2.2: quarter-sample luma interpolation with the six-tap
// half-sample filter, eighth-sample bilinear chroma interpolation, and the weighted sample
// prediction of section 8.4.2.3.
//
// Every routine reads one reference plane through a base pointer and stride. Motion vectors
// staying within the replicated padding read the plane directly; longer excursions first copy
// a clamped window, so any vector the entropy decoder can produce is safe.

// The six-tap half-sample filter, on unclipped integers.
#[Swag.Inline]
func tap6(a, b, c, d, e, f: s32)->s32 => a - 5 * b + 20 * c + 20 * d - 5 * e + f

// Eight unclipped six-tap sums on widened byte lanes, as `(4 * inner - outer) * 5
// + edges`: one multiply where `20 * inner - 5 * outer` takes two. Every sum fits
// s16: the positive taps reach 20 * 510 + 510 = 10710 and the negative ones
// -2550, so the arithmetic never wraps.
#[Swag.Inline]
private func tap6Raw16(inner, outer, edges: Simd.U16x8)->Simd.S16x8
{
    let widened = cast #bit(Simd.S16x8, inner)
    return ((widened << 2) - cast #bit(Simd.S16x8, outer)) * 5 + cast #bit(Simd.S16x8, edges)
}

// Eight six-tap half-samples on widened byte lanes; the caller's saturating
// pack is exactly the scalar clamp.
#[Swag.Inline]
private func tap6Half16(inner, outer, edges: Simd.U16x8)->Simd.S16x8 => (tap6Raw16(inner, outer, edges) + 16) >> 5

// The rounding term of the center half-sample, added once to the edge pair.
const CenterBias = 512_s16

// One vertical six-tap over eight 16-bit horizontal sums, with the center
// rounding shift, without leaving 16-bit lanes.
//
// With `x` the edge pair plus the rounding term, `y` the outer pair and `z` the
// inner one, `(x - 5y + 20z) >> 10` is `((((x - y) >> 2) - y + z) >> 2) + z) >> 6`:
// each floored shift drops only low bits the later ones would drop too, so the
// chain is exact. Its intermediates stay in 16 bits: the sums reach -2550 to
// 10710, so `x - y` is at most 27032 and every later step is smaller, except
// the one adding `z`, which saturates. That clamp only fires when the exact
// result lies beyond a byte either way, where it keeps the sign and the
// magnitude past 255, so the caller's unsigned pack is still the scalar clamp.
#[Swag.Inline]
private func tap6Center16(inner, outer, edges: Simd.S16x8)->Simd.S16x8
{
    let partial = Simd.addSaturating(((edges - outer) >> 2) - outer, inner)
    return ((partial >> 2) + inner) >> 6
}

// Eight overlapping outputs from adjacent unsigned pixel pairs. PMADDUBSW
// cannot saturate: each outside pair lies in [-1275, 255] and the middle
// pair in [0, 10200]. Their rounded sum is still a signed word.
#[Swag.Inline]
private func tap6Byte8(pixels: Simd.U8x16)->Simd.S16x8
{
    const First        = cast(Simd.U8x16, [0_u8, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8])
    const Middle       = cast(Simd.U8x16, [2_u8, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10])
    const Last         = cast(Simd.U8x16, [4_u8, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12])
    const FrontWeights = cast(Simd.S8x16, [1_s8, -5, 1, -5, 1, -5, 1, -5, 1, -5, 1, -5, 1, -5, 1, -5])
    const RearWeights  = cast(Simd.S8x16, [-5_s8, 1, -5, 1, -5, 1, -5, 1, -5, 1, -5, 1, -5, 1, -5, 1])

    let front = Simd.mulAddPairs(Simd.shuffle(pixels, First), FrontWeights)
    let inner = Simd.mulAddPairs(Simd.shuffle(pixels, Middle), Simd.splat(20_s8))
    let rear  = Simd.mulAddPairs(Simd.shuffle(pixels, Last), RearWeights)
    return (front + inner + rear + 16) >> 5
}

// Sixteen horizontal outputs read exactly the twenty-one bytes their taps use.
#[Swag.Inline]
private func tap6Row16(line: [*] const u8)->Simd.U8x16
{
    let first = Simd.load(line)
    let last  = Simd.load(line + 5)
    return Simd.packUnsigned(tap6Byte8(first), tap6Byte8(Simd.align(last, last, 3)))
}

// Eight six-tap half-samples in the low lanes: one sixteen-byte load per tap
// covers the thirteen bytes the shifted lanes read.
#[Swag.Inline]
private func tap6Row8(line: [*] const u8, stride: u64)->Simd.U8x16
{
    let r0 = Simd.load(line)
    let r1 = Simd.load(line + stride)
    let r2 = Simd.load(line + 2 * stride)
    let r3 = Simd.load(line + 3 * stride)
    let r4 = Simd.load(line + 4 * stride)
    let r5 = Simd.load(line + 5 * stride)

    let lo = tap6Half16(Simd.widenLow(r2) + Simd.widenLow(r3), Simd.widenLow(r1) + Simd.widenLow(r4), Simd.widenLow(r0) + Simd.widenLow(r5))
    return Simd.packUnsigned(lo, lo)
}

// Copies the `width` by `height` window at `x`, `y` with edge clamping, including the two
// extra samples each side the six-tap filter reads. The plane holds rows `firstRow` until `endRow`.
private func copyClamped(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, x, y, width, height, planeWidth, firstRow, endRow: s32)
{
    for row in cast(u64, height)
    {
        let srcY = Math.clamp(y + cast(s32, row), firstRow, endRow - 1)
        for column in cast(u64, width)
        {
            let srcX = Math.clamp(x + cast(s32, column), -FramePadding, planeWidth + FramePadding - 1)
            dst[row * dstStride + column] = src[cast(u64, (srcY + FramePadding)) * srcStride + cast(u64, (srcX + FramePadding))]
        }
    }
}

// Produces the clipped horizontal half-sample plane at integer rows.
private func halfHorizontal(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, width, height: s32)
{
    if width == 16
    {
        for row in cast(u64, height)
        {
            Simd.store(dst + row * dstStride, tap6Row16(src + row * srcStride - 2))
        }

        return
    }

    if width == 8 or width == 4
    {
        for row in cast(u64, height)
        {
            let half = tap6Row8(src + row * srcStride - 2, 1)
            if width == 8
            {
                Simd.storeLow8(dst + row * dstStride, half)
            }
            else
            {
                Simd.storeLow4(dst + row * dstStride, half)
            }
        }

        return
    }

    for row in cast(u64, height)
    {
        let line = src + row * srcStride - 2
        let out  = dst + row * dstStride
        for column in cast(u64, width)
        {
            let sum = tap6(cast(s32, line[column]), cast(s32, line[column + 1]), cast(s32, line[column + 2]), cast(s32, line[column + 3]), cast(s32, line[column + 4]), cast(s32, line[column + 5]))
            out[column] = clampPixel((sum + 16) >> 5)
        }
    }
}

// Produces the horizontal half-samples averaged with `anchor`, in one pass.
private func halfHorizontalAvg(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, anchor: [*] u8, anchorStride: u64, width, height: s32)
{
    if width == 16
    {
        for row in cast(u64, height)
        {
            let half  = tap6Row16(src + row * srcStride - 2)
            let other = Simd.load(anchor + row * anchorStride)
            Simd.store(dst + row * dstStride, Simd.average(half, other))
        }

        return
    }

    if width == 8 or width == 4
    {
        for row in cast(u64, height)
        {
            let half  = tap6Row8(src + row * srcStride - 2, 1)
            let other = Simd.load(anchor + row * anchorStride)
            let mixed = Simd.average(half, other)
            if width == 8
            {
                Simd.storeLow8(dst + row * dstStride, mixed)
            }
            else
            {
                Simd.storeLow4(dst + row * dstStride, mixed)
            }
        }

        return
    }

    for row in cast(u64, height)
    {
        let line  = src + row * srcStride - 2
        let out   = dst + row * dstStride
        let other = anchor + row * anchorStride
        for column in cast(u64, width)
        {
            let sum  = tap6(cast(s32, line[column]), cast(s32, line[column + 1]), cast(s32, line[column + 2]), cast(s32, line[column + 3]), cast(s32, line[column + 4]), cast(s32, line[column + 5]))
            let half = cast(s32, clampPixel((sum + 16) >> 5))
            out[column] = cast(u8, ((half + cast(s32, other[column]) + 1) >> 1))
        }
    }
}

// Vertical six-tap half-samples of a 4, 8, or 16 wide block, optionally averaged
// with `anchor`. The six source rows the filter reads slide down the block in
// registers, so each output row loads and widens one new source row instead of
// all six.
#[Swag.Inline]
private func halfVerticalRows(dst: [*] u8, dstStride: u64, src: [*] const u8, srcStride: u64, anchor: [*] const u8, anchorStride: u64, averaged: bool, width, height: s32)
{
    var line  = src - 2 * srcStride
    var out   = dst
    var other = anchor
    if width == 16
    {
        let b0 = Simd.load(line)
        let b1 = Simd.load(line + srcStride)
        let b2 = Simd.load(line + 2 * srcStride)
        let b3 = Simd.load(line + 3 * srcStride)
        let b4 = Simd.load(line + 4 * srcStride)
        var l0 = Simd.widenLow(b0)
        var l1 = Simd.widenLow(b1)
        var l2 = Simd.widenLow(b2)
        var l3 = Simd.widenLow(b3)
        var l4 = Simd.widenLow(b4)
        var h0 = Simd.widenHigh(b0)
        var h1 = Simd.widenHigh(b1)
        var h2 = Simd.widenHigh(b2)
        var h3 = Simd.widenHigh(b3)
        var h4 = Simd.widenHigh(b4)
        line += 5 * srcStride
        for _ in cast(u64, height)
        {
            let b5   = Simd.load(line)
            let l5   = Simd.widenLow(b5)
            let h5   = Simd.widenHigh(b5)
            var half = Simd.packUnsigned(tap6Half16(l2 + l3, l1 + l4, l0 + l5), tap6Half16(h2 + h3, h1 + h4, h0 + h5))
            if averaged
            {
                half = Simd.average(half, Simd.load(other))
            }

            Simd.store(out, half)
            l0    = l1
            l1    = l2
            l2    = l3
            l3    = l4
            l4    = l5
            h0    = h1
            h1    = h2
            h2    = h3
            h3    = h4
            h4    = h5
            line  += srcStride
            out   += dstStride
            other += anchorStride
        }

        return
    }

    var r0 = Simd.widenLow(Simd.load(line))
    var r1 = Simd.widenLow(Simd.load(line + srcStride))
    var r2 = Simd.widenLow(Simd.load(line + 2 * srcStride))
    var r3 = Simd.widenLow(Simd.load(line + 3 * srcStride))
    var r4 = Simd.widenLow(Simd.load(line + 4 * srcStride))
    line += 5 * srcStride
    for _ in cast(u64, height)
    {
        let r5   = Simd.widenLow(Simd.load(line))
        let sum  = tap6Half16(r2 + r3, r1 + r4, r0 + r5)
        var half = Simd.packUnsigned(sum, sum)
        if averaged
        {
            half = Simd.average(half, Simd.load(other))
        }

        if width == 8
        {
            Simd.storeLow8(out, half)
        }
        else
        {
            Simd.storeLow4(out, half)
        }

        r0    = r1
        r1    = r2
        r2    = r3
        r3    = r4
        r4    = r5
        line  += srcStride
        out   += dstStride
        other += anchorStride
    }
}

// Produces the clipped vertical half-sample plane at integer columns.
private func halfVertical(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, width, height: s32)
{
    if width == 16 or width == 8 or width == 4
    {
        halfVerticalRows(dst, dstStride, src, srcStride, src, 0, false, width, height)
        return
    }

    for row in cast(u64, height)
    {
        let line = src + row * srcStride - 2 * srcStride
        let out  = dst + row * dstStride
        for column in cast(u64, width)
        {
            let sum = tap6(cast(s32, line[column]), cast(s32, line[column + srcStride]), cast(s32, line[column + 2 * srcStride]), cast(s32, line[column + 3 * srcStride]), cast(s32, line[column + 4 * srcStride]), cast(s32, line[column + 5 * srcStride]))
            out[column] = clampPixel((sum + 16) >> 5)
        }
    }
}

// Produces the vertical half-samples averaged with `anchor`, in one pass.
private func halfVerticalAvg(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, anchor: [*] u8, anchorStride: u64, width, height: s32)
{
    if width == 16 or width == 8 or width == 4
    {
        halfVerticalRows(dst, dstStride, src, srcStride, anchor, anchorStride, true, width, height)
        return
    }

    for row in cast(u64, height)
    {
        let line  = src + row * srcStride - 2 * srcStride
        let out   = dst + row * dstStride
        let other = anchor + row * anchorStride
        for column in cast(u64, width)
        {
            let sum  = tap6(cast(s32, line[column]), cast(s32, line[column + srcStride]), cast(s32, line[column + 2 * srcStride]), cast(s32, line[column + 3 * srcStride]), cast(s32, line[column + 4 * srcStride]), cast(s32, line[column + 5 * srcStride]))
            let half = cast(s32, clampPixel((sum + 16) >> 5))
            out[column] = cast(u8, ((half + cast(s32, other[column]) + 1) >> 1))
        }
    }
}

// Produces the clipped center half-sample plane, filtering the unclipped horizontal sums
// vertically.
private func halfCenter(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, width, height: s32)
{
    // A sixteen-wide block is two strips of eight, as FFmpeg's kernel walks it.
    if width == 16
    {
        halfCenterStrip(dst, dstStride, src, srcStride, 8, height)
        halfCenterStrip(dst + 8, dstStride, src + 8, srcStride, 8, height)
        return
    }

    if width == 8 or width == 4
    {
        halfCenterStrip(dst, dstStride, src, srcStride, width, height)
        return
    }

    // Horizontal six-tap sums for every row the vertical filter reads.
    var sums: [21 * 16] s32
    let sumStride = cast(u64, width)
    for row in cast(u64, (height + 5))
    {
        let line = src + row * srcStride - 2 * srcStride - 2
        for column in cast(u64, width)
        {
            sums[row * sumStride + column] = tap6(cast(s32, line[column]), cast(s32, line[column + 1]), cast(s32, line[column + 2]), cast(s32, line[column + 3]), cast(s32, line[column + 4]), cast(s32, line[column + 5]))
        }
    }

    for row in cast(u64, height)
    {
        let base = (row + 2) * sumStride
        let out  = dst + row * dstStride
        for column in cast(u64, width)
        {
            let sum = tap6(sums[base - 2 * sumStride + column], sums[base - sumStride + column], sums[base + column], sums[base + sumStride + column], sums[base + 2 * sumStride + column], sums[base + 3 * sumStride + column])
            out[column] = clampPixel((sum + 512) >> 10)
        }
    }
}

// Eight unclipped horizontal six-tap sums of one row, in the low lanes of the widened
// bytes: the sixteen-byte loads cover the thirteen bytes the shifted lanes read.
#[Swag.Inline]
private func centerSums8(line: [*] const u8)->Simd.S16x8
{
    let r0 = Simd.widenLow(Simd.load(line))
    let r1 = Simd.widenLow(Simd.load(line + 1))
    let r2 = Simd.widenLow(Simd.load(line + 2))
    let r3 = Simd.widenLow(Simd.load(line + 3))
    let r4 = Simd.widenLow(Simd.load(line + 4))
    let r5 = Simd.widenLow(Simd.load(line + 5))
    return tap6Raw16(r2 + r3, r1 + r4, r0 + r5)
}

// Center half-samples down one strip of up to eight columns. The horizontal sums of the six
// rows the vertical filter reads slide down the strip in registers: each output row filters
// one new source row horizontally, and no row of sums is stored or reloaded.
private func halfCenterStrip(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, width, height: s32)
{
    var line = src - 2 * srcStride - 2
    var s0   = centerSums8(line)
    var s1   = centerSums8(line + srcStride)
    var s2   = centerSums8(line + 2 * srcStride)
    var s3   = centerSums8(line + 3 * srcStride)
    var s4   = centerSums8(line + 4 * srcStride)
    line += 5 * srcStride

    let bias = Simd.splat(CenterBias)
    var out  = dst
    for _ in cast(u64, height)
    {
        let s5     = centerSums8(line)
        let half   = tap6Center16(s2 + s3, s1 + s4, s0 + s5 + bias)
        let packed = Simd.packUnsigned(half, half)
        if width == 4
        {
            Simd.storeLow4(out, packed)
        }
        else
        {
            Simd.storeLow8(out, packed)
        }

        s0   = s1
        s1   = s2
        s2   = s3
        s3   = s4
        s4   = s5
        line += srcStride
        out  += dstStride
    }
}

// Averages two planes with upward rounding.
//
// Each packed average rounds upward independently on its byte lanes. Narrow rows
// load only the bytes they own, then keep the low four or eight result lanes.
func averagePlanes(dst: [*] u8, dstStride: u64, a: [*] u8, aStride: u64, b: [*] u8, bStride: u64, width, height: s32)
{
    var pd = dst
    var pa = a
    var pb = b
    switch width
    {
    case 16:
        for _ in cast(u64, height)
        {
            let va = Simd.load(pa)
            let vb = Simd.load(pb)
            Simd.store(pd, Simd.average(va, vb))
            pd += dstStride
            pa += aStride
            pb += bStride
        }

    case 8:
        for _ in cast(u64, height)
        {
            let a0 = cast([*] const u64, pa)[0]
            let b0 = cast([*] const u64, pb)[0]
            let av = cast #bit(Simd.U8x16, Simd.splat(a0))
            let bv = cast #bit(Simd.U8x16, Simd.splat(b0))
            cast([*] u64, pd)[0] = cast #bit(Simd.U64x2, Simd.average(av, bv))[0]
            pd += dstStride
            pa += aStride
            pb += bStride
        }

    case 4:
        for _ in cast(u64, height)
        {
            let a0 = cast([*] const u32, pa)[0]
            let b0 = cast([*] const u32, pb)[0]
            let av = cast #bit(Simd.U8x16, Simd.splat(a0))
            let bv = cast #bit(Simd.U8x16, Simd.splat(b0))
            cast([*] u32, pd)[0] = cast #bit(Simd.U32x4, Simd.average(av, bv))[0]
            pd += dstStride
            pa += aStride
            pb += bStride
        }

    default:
        for _ in cast(u64, height)
        {
            for column in cast(u64, width)
            {
                pd[column] = cast(u8, ((cast(s32, pa[column]) + cast(s32, pb[column]) + 1) >> 1))
            }

            pd += dstStride
            pa += aStride
            pb += bStride
        }
    }
}

// Motion-compensates one full-resolution block into `dst`, with the six-tap luma filter.
//
// The destination is scratch or the current picture, never the reference picture itself.
// `plane` is the colour plane, luma being zero: a 4:4:4 colour plane is interpolated exactly as
// luma, over a plane of the same size. `x`, `y` is the full-sample position in the reference
// frame, `fracX`, `fracY` the quarter-sample phase, already split from the motion vector by the
// caller.
func mcLuma(dst: [*] u8, dstStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    let planeWidth = reference.mbWidth * 16
    var planeBase  = unwrap reference.crTarget
    if plane == 0
    {
        planeBase = unwrap reference.lumaTarget
    }
    else if plane == 1
    {
        planeBase = unwrap reference.cbTarget
    }

    let planePitch = reference.planeStride(plane)

    // A window outside the replicated padding goes through a clamped copy first. The
    // right bound uses the sixteen-byte span of the packed row loads whatever the
    // block width, so the narrow filters may read wide. The window lives in this branch
    // only: a local array is cleared where it is declared, and the vectors that stay
    // inside the padding, nearly all of them, have no use for one.
    if x - 2 < -FramePadding or
       y - 2 < reference.firstRow or
       x + 19 > planeWidth + FramePadding or
       y + height + 3 > reference.lumaEndRow
    {
        var window: [21 * 24] u8
        copyClamped(window.buffer, 21, planeBase, planePitch, x - 2, y - 2, width + 5, height + 5, planeWidth, reference.firstRow, reference.lumaEndRow)
        interpolateLuma(dst, dstStride, window.buffer + 2 * 21 + 2, 21, fracX, fracY, width, height)
        return
    }

    interpolateLuma(dst, dstStride, planeBase + cast(u64, (y + FramePadding)) * planePitch + cast(u64, (x + FramePadding)), planePitch, fracX, fracY, width, height)
}

// Interpolates one block from the full-sample position `src` at quarter-sample phase
// `fracX`, `fracY`, section 8.4.2.2.1.
private func interpolateLuma(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, fracX, fracY, width, height: s32)
{
    if fracX == 0 and fracY == 0
    {
        copyPlane(dst, dstStride, src, srcStride, width, height)
        return
    }

    // Each remaining position needs at most one intermediate plane, declared by the
    // positions that use it: the averaging half of section 8.4.2.2.1 rides in the last
    // filter pass instead of a pass of its own.
    if fracY == 0
    {
        if fracX == 2
        {
            halfHorizontal(dst, dstStride, src, srcStride, width, height)
        }
        else
        {
            halfHorizontalAvg(dst, dstStride, src, srcStride, fracX == 1 ? src : src + 1, srcStride, width, height)
        }

        return
    }

    if fracX == 0
    {
        if fracY == 2
        {
            halfVertical(dst, dstStride, src, srcStride, width, height)
        }
        else
        {
            halfVerticalAvg(dst, dstStride, src, srcStride, fracY == 1 ? src : src + srcStride, srcStride, width, height)
        }

        return
    }

    if fracX == 2 and fracY == 2
    {
        halfCenter(dst, dstStride, src, srcStride, width, height)
        return
    }

    if fracX == 2
    {
        // Positions f and q: the center half against the nearest horizontal half row.
        if width == 16
        {
            halfCenter(dst, dstStride, src, srcStride, width, height)
            halfHorizontalAvg(dst, dstStride, fracY == 1 ? src : src + srcStride, srcStride, dst, dstStride, width, height)
            return
        }

        var planeA: [16 * 16] u8
        halfCenter(planeA.buffer, 16, src, srcStride, width, height)
        halfHorizontalAvg(dst, dstStride, fracY == 1 ? src : src + srcStride, srcStride, planeA.buffer, 16, width, height)
        return
    }

    if fracY == 2
    {
        // Positions i and k: the center half against the nearest vertical half column.
        if width == 16
        {
            halfCenter(dst, dstStride, src, srcStride, width, height)
            halfVerticalAvg(dst, dstStride, fracX == 1 ? src : src + 1, srcStride, dst, dstStride, width, height)
            return
        }

        var planeA: [16 * 16] u8
        halfCenter(planeA.buffer, 16, src, srcStride, width, height)
        halfVerticalAvg(dst, dstStride, fracX == 1 ? src : src + 1, srcStride, planeA.buffer, 16, width, height)
        return
    }

    // Diagonal quarter positions e, g, p, r: nearest horizontal half against nearest
    // vertical half. Full-width rows can hold the first half until the second is averaged in.
    if width == 16
    {
        halfHorizontal(dst, dstStride, fracY == 1 ? src : src + srcStride, srcStride, width, height)
        halfVerticalAvg(dst, dstStride, fracX == 1 ? src : src + 1, srcStride, dst, dstStride, width, height)
        return
    }

    var planeA: [16 * 16] u8
    halfHorizontal(planeA.buffer, 16, fracY == 1 ? src : src + srcStride, srcStride, width, height)
    halfVerticalAvg(dst, dstStride, fracX == 1 ? src : src + 1, srcStride, planeA.buffer, 16, width, height)
}

// Copies one byte plane. Block widths are 4, 8, or 16, so whole rows move as words;
// x86-64 reads and writes them unaligned.
func copyPlane(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, width, height: s32)
{
    var d = dst
    var s = src
    switch width
    {
    case 16:
        for _ in cast(u64, height)
        {
            Simd.store(d, Simd.load(s))
            d += dstStride
            s += srcStride
        }

    case 8:
        for _ in cast(u64, height)
        {
            cast([*] u64, d)[0] = cast([*] const u64, s)[0]
            d += dstStride
            s += srcStride
        }

    case 4:
        for _ in cast(u64, height)
        {
            cast([*] u32, d)[0] = cast([*] const u32, s)[0]
            d += dstStride
            s += srcStride
        }

    default:
        for _ in cast(u64, height)
        {
            for column in cast(u64, width)
            {
                d[column] = s[column]
            }

            d += dstStride
            s += srcStride
        }
    }
}

// Motion-compensates one chroma block into `dst`, section 8.4.2.2.2.
//
// `x`, `y` is the full-sample chroma position, `fracX`, `fracY` the eighth-sample phase.
#[Swag.NoInline]
func mcChroma(dst: [*] u8, dstStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    mcChromaPlane(dst, dstStride, reference, plane, x, y, fracX, fracY, width, height)
}

#[Swag.Inline]
func mcChromaPlane(dst: [*] u8, dstStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    let planeWidth = reference.mbWidth * 8
    let base       = plane == 0 ? unwrap reference.cbTarget : unwrap reference.crTarget

    // The right bound uses the sixteen-byte span of the packed row loads whatever the
    // block width, so the narrow blends may read wide.
    if x < -FramePadding or
       y < reference.firstRow or
       x + 17 > planeWidth + FramePadding or
       y + height + 1 > reference.chromaEndRow
    {
        interpolateChromaClamped(dst, dstStride, base, reference, x, y, fracX, fracY, width, height)
        return
    }

    interpolateChroma(dst, dstStride, base + cast(u64, (y + FramePadding)) * reference.strideChroma + cast(u64, (x + FramePadding)), reference.strideChroma, fracX, fracY, width, height)
}

// Builds the padded source window only for vectors that reach past the frame padding.
#[Swag.NoInline]
private func interpolateChromaClamped(dst: [*] u8, dstStride: u64, base: [*] u8, reference: *Frame, x, y, fracX, fracY, width, height: s32)
{
    var window: [9 * 19] u8
    copyClamped(window.buffer, 9, base, reference.strideChroma, x, y, width + 1, height + 1, reference.mbWidth * 8, reference.firstRow, reference.chromaEndRow)
    interpolateChroma(dst, dstStride, window.buffer, 9, fracX, fracY, width, height)
}

// Motion-compensates the same chroma block of both planes, `dstB` from Cb and `dstR` from Cr.
// The two planes share their geometry, so the window test and the source offset are taken once,
// and a whole-sample vector of a two-, four- or eight-wide block copies both planes in one loop.
func mcChromaPair(dstB, dstR: [*] u8, dstStride: u64, reference: *Frame, x, y, fracX, fracY, width, height: s32)
{
    let planeWidth = reference.mbWidth * 8
    if x < -FramePadding or
       y < reference.firstRow or
       x + 17 > planeWidth + FramePadding or
       y + height + 1 > reference.chromaEndRow
    {
        mcChroma(dstB, dstStride, reference, 0, x, y, fracX, fracY, width, height)
        mcChroma(dstR, dstStride, reference, 1, x, y, fracX, fracY, width, height)
        return
    }

    let offset = cast(u64, (y + FramePadding)) * reference.strideChroma + cast(u64, (x + FramePadding))
    let srcB   = unwrap reference.cbTarget + offset
    let srcR   = unwrap reference.crTarget + offset
    if fracX == 0 and fracY == 0
    {
        if width == 8
        {
            let srcStride = reference.strideChroma
            var inB       = srcB
            var inR       = srcR
            var outB      = dstB
            var outR      = dstR
            for _ in cast(u64, height)
            {
                cast([*] u64, outB)[0] = cast([*] const u64, inB)[0]
                cast([*] u64, outR)[0] = cast([*] const u64, inR)[0]
                inB                    += srcStride
                inR                    += srcStride
                outB                   += dstStride
                outR                   += dstStride
            }

            return
        }

        if width == 4
        {
            let srcStride = reference.strideChroma
            var inB       = srcB
            var inR       = srcR
            var outB      = dstB
            var outR      = dstR
            for _ in cast(u64, height)
            {
                cast([*] u32, outB)[0] = cast([*] const u32, inB)[0]
                cast([*] u32, outR)[0] = cast([*] const u32, inR)[0]
                inB                    += srcStride
                inR                    += srcStride
                outB                   += dstStride
                outR                   += dstStride
            }

            return
        }

        if width == 2
        {
            let srcStride = reference.strideChroma
            var inB       = srcB
            var inR       = srcR
            var outB      = dstB
            var outR      = dstR
            for _ in cast(u64, height)
            {
                cast([*] u16, outB)[0] = cast([*] const u16, inB)[0]
                cast([*] u16, outR)[0] = cast([*] const u16, inR)[0]
                inB                    += srcStride
                inR                    += srcStride
                outB                   += dstStride
                outR                   += dstStride
            }

            return
        }
    }

    interpolateChroma(dstB, dstStride, srcB, reference.strideChroma, fracX, fracY, width, height)
    interpolateChroma(dstR, dstStride, srcR, reference.strideChroma, fracX, fracY, width, height)
}

// Blends one chroma block from the full-sample position `src` at eighth-sample phase
// `fracX`, `fracY`, section 8.4.2.2.2.
private func interpolateChroma(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, fracX, fracY, width, height: s32)
{
    // A zero phase on both axes is a plain copy, and a zero phase on one axis collapses the
    // bilinear blend to a two-tap filter; the skipped macroblocks of a still scene all take
    // the copy path.
    if fracX == 0 and fracY == 0
    {
        copyPlane(dst, dstStride, src, srcStride, width, height)
        return
    }

    if width == 2
    {
        interpolateChroma2(dst, dstStride, src, srcStride, fracX, fracY, height)
        return
    }

    var out  = dst
    var line = src
    if fracY == 0
    {
        let wl = (8 - fracX) * 8
        let wr = fracX * 8
        if width == 8 or width == 4
        {
            let weights = chromaWeights(wl, wr)
            for _ in cast(u64, height)
            {
                storeChromaBlend(out, width, chromaPairs(Simd.load(line), Simd.load(line + 1), weights))
                out  += dstStride
                line += srcStride
            }

            return
        }

        for _ in cast(u64, height)
        {
            for column in cast(u64, width)
            {
                out[column] = cast(u8, ((wl * cast(s32, line[column]) + wr * cast(s32, line[column + 1]) + 32) >> 6))
            }

            out  += dstStride
            line += srcStride
        }

        return
    }

    if fracX == 0
    {
        let wt = (8 - fracY) * 8
        let wb = fracY * 8
        if width == 8 or width == 4
        {
            // Each source row is the lower row of one output and the upper row of the next,
            // so it is loaded once.
            let weights = chromaWeights(wt, wb)
            var upper   = Simd.load(line)
            for _ in cast(u64, height)
            {
                line += srcStride
                let lower = Simd.load(line)
                storeChromaBlend(out, width, chromaPairs(upper, lower, weights))
                upper = lower
                out   += dstStride
            }

            return
        }

        for _ in cast(u64, height)
        {
            for column in cast(u64, width)
            {
                out[column] = cast(u8, ((wt * cast(s32, line[column]) + wb * cast(s32, line[column + srcStride]) + 32) >> 6))
            }

            out  += dstStride
            line += srcStride
        }

        return
    }

    let wlt = (8 - fracX) * (8 - fracY)
    let wrt = fracX * (8 - fracY)
    let wlb = (8 - fracX) * fracY
    let wrb = fracX * fracY
    if width == 8 or width == 4
    {
        // Each row carries its own vertical weight folded into its horizontal pair, so the two
        // rows are two multiplies and one sum rather than four multiplies and three sums. The
        // interleaved pairs of a source row serve as the lower row of one output and the upper
        // row of the next, so each row is loaded and interleaved once, as FFmpeg's kernel does.
        let topWeights    = chromaWeights(wlt, wrt)
        let bottomWeights = chromaWeights(wlb, wrb)
        var upper         = Simd.interleaveLow(Simd.load(line), Simd.load(line + 1))
        for _ in cast(u64, height)
        {
            line += srcStride
            let lower = Simd.interleaveLow(Simd.load(line), Simd.load(line + 1))
            storeChromaBlend(out, width, Simd.mulAddPairs(upper, topWeights) + Simd.mulAddPairs(lower, bottomWeights))
            upper = lower
            out   += dstStride
        }

        return
    }

    for _ in cast(u64, height)
    {
        let below = line + srcStride
        for column in cast(u64, width)
        {
            let value = wlt * cast(s32, line[column]) + wrt * cast(s32, line[column + 1]) + wlb * cast(s32, below[column]) + wrb * cast(s32, below[column + 1])
            out[column] = cast(u8, ((value + 32) >> 6))
        }

        out  += dstStride
        line += srcStride
    }
}

// Fractional chroma for two-pixel rows; source windows provide the wider loads,
// but only the two low bytes are written.
#[Swag.NoInline]
private func interpolateChroma2(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, fracX, fracY, height: s32)
{
    var out  = dst
    var line = src
    if fracY == 0
    {
        let weights = chromaWeights((8 - fracX) * 8, fracX * 8)
        for _ in cast(u64, height)
        {
            storeChromaBlend2(out, chromaPairs(Simd.load(line), Simd.load(line + 1), weights))
            out  += dstStride
            line += srcStride
        }

        return
    }

    if fracX == 0
    {
        let weights = chromaWeights((8 - fracY) * 8, fracY * 8)
        var upper   = Simd.load(line)
        for _ in cast(u64, height)
        {
            line += srcStride
            let lower = Simd.load(line)
            storeChromaBlend2(out, chromaPairs(upper, lower, weights))
            upper = lower
            out   += dstStride
        }

        return
    }

    let topWeights    = chromaWeights((8 - fracX) * (8 - fracY), fracX * (8 - fracY))
    let bottomWeights = chromaWeights((8 - fracX) * fracY, fracX * fracY)
    var upper         = Simd.interleaveLow(Simd.load(line), Simd.load(line + 1))
    for _ in cast(u64, height)
    {
        line += srcStride
        let lower = Simd.interleaveLow(Simd.load(line), Simd.load(line + 1))
        storeChromaBlend2(out, Simd.mulAddPairs(upper, topWeights) + Simd.mulAddPairs(lower, bottomWeights))
        upper = lower
        out   += dstStride
    }
}

// The two weights of one bilinear blend, packed as the byte pair the multiply below reads.
#[Swag.Inline]
private func chromaWeights(first, second: s32)->Simd.S8x16 => cast #bit(Simd.S8x16, Simd.splat(cast(u16, (first | (second << 8)))))

// Eight blended chroma samples from two rows of bytes and one weight pair.
//
// The two samples a weight pair covers are neighbours, so interleaving the rows puts each pair
// in adjacent bytes and the machine multiplies and sums a pair in the one instruction meant for
// exactly this shape, reading bytes and answering 16-bit lanes. Widening each sample to 16 bits
// first, then multiplying twice and adding, does the same work over half as many lanes. This is
// how the reference decoder's own chroma kernel is written.
#[Swag.Inline]
private func chromaPairs(low, high: Simd.U8x16, weights: Simd.S8x16)->Simd.S16x8 => Simd.mulAddPairs(Simd.interleaveLow(low, high), weights)

// Rounds, narrows, and stores one row of blended chroma lanes. The weights of
// one blend sum to 64, so the accumulators peak at 64 * 255 + 32, well inside
// the lanes, and the shifted lanes are plain bytes.
#[Swag.Inline]
private func storeChromaBlend(out: [*] u8, width: s32, value: Simd.S16x8)
{
    let packed = Simd.packUnsigned((value + 32) >> 6, (value + 32) >> 6)
    if width == 8
    {
        Simd.storeLow8(out, packed)
    }
    else
    {
        Simd.storeLow4(out, packed)
    }
}

// Two-pixel blocks write only their low two result bytes.
#[Swag.Inline]
private func storeChromaBlend2(out: [*] u8, value: Simd.S16x8)
{
    let packed = Simd.packUnsigned((value + 32) >> 6, (value + 32) >> 6)
    cast([*] u16, out)[0] = cast #bit(Simd.U16x8, packed)[0]
}

// Applies one explicit weight to a predicted block, section 8.4.2.3.2.
#[Swag.Inline]
private func storeWeightedRow(dst: [*] u8, width: s32, value: Simd.U8x16)
{
    switch width
    {
    case 16: Simd.store(dst, value)
    case 8:  Simd.storeLow8(dst, value)
    case 4:  Simd.storeLow4(dst, value)
    case 2:  deref cast(*u16, dst) = cast #bit(Simd.U16x8, value)[0]
    default: Swag.assert(false)
    }
}

func weightUni(dst: [*] u8, dstStride: u64, src: [*] u8, srcStride: u64, width, height: s32, logDenom, weight, offset: s32)
{
    #[Swag.Inline]
    func weightRows!{Width: s32}(dst: [*] u8, src: [*] const u8, dstStride, srcStride: u64, height, logDenom, weight, offset: s32)
    {
        let shift    = cast(u32, logDenom)
        let rounding = logDenom > 0 ? 1_s16 << (shift - 1) : 0_s16
        let weights  = Simd.splat(cast(s16, weight))
        let bias     = Simd.splat(rounding)
        let offsets  = Simd.splat(cast(s16, offset))
        var out      = dst
        var line     = src
        for _ in height
        {
            let pixels = Simd.load(line)
            let low    = ((cast #bit(Simd.S16x8, Simd.widenLow(pixels)) * weights + bias) >> shift) + offsets
            var high   = low
            if Width == 16
            {
                high = ((cast #bit(Simd.S16x8, Simd.widenHigh(pixels)) * weights + bias) >> shift) + offsets
            }

            storeWeightedRow(out, Width, Simd.packUnsigned(low, high))
            out  += dstStride
            line += srcStride
        }
    }

    if srcStride >= 16 and (width == 2 or width == 4 or width == 8 or width == 16)
    {
        switch width
        {
        case 2:  weightRows!{2}(dst, src, dstStride, srcStride, height, logDenom, weight, offset)
        case 4:  weightRows!{4}(dst, src, dstStride, srcStride, height, logDenom, weight, offset)
        case 8:  weightRows!{8}(dst, src, dstStride, srcStride, height, logDenom, weight, offset)
        case 16: weightRows!{16}(dst, src, dstStride, srcStride, height, logDenom, weight, offset)
        }

        return
    }

    // A zero denominator shifts by nothing with no rounding term, so one expression serves
    // both spellings of section 8.4.2.3.2.
    let rounding = logDenom > 0 ? 1_s32 << cast(u32, (logDenom - 1)) : 0_s32
    var out      = dst
    var line     = src
    for _ in cast(u64, height)
    {
        for column in cast(u64, width)
        {
            out[column] = clampPixel(((cast(s32, line[column]) * weight + rounding) >> cast(u32, logDenom)) + offset)
        }

        out  += dstStride
        line += srcStride
    }
}

// Combines two predicted blocks with explicit or implicit weights.
#[Swag.Inline]
private func weightBiQuads(pixels: Simd.S16x8, weights: Simd.S16x8, rounding, shift, offset: s32)->Simd.S32x4 => ((Simd.mulAddPairs(pixels, weights) + rounding) >> cast(u32, shift)) + offset

#[Swag.Inline]
private func weightBiRow(pixels0, pixels1: Simd.U8x16, logDenom, weight0, weight1, offset0, offset1: s32)->Simd.U8x16
{
    let rounding = 1_s32 << cast(u32, logDenom)
    let offset   = (offset0 + offset1 + 1) >> 1
    let shift    = logDenom + 1

    // Explicit weights are in [-128, 127], and the default or implicit weights also fit s16.
    // Pairing the two source samples and weights keeps the sum in signed 32-bit lanes.
    let packedWeights = cast(u32, cast #wrap(u16, weight0)) | (cast(u32, cast #wrap(u16, weight1)) << 16)
    let weights       = cast #bit(Simd.S16x8, Simd.splat(packedWeights))
    let p0Low         = Simd.widenLow(pixels0)
    let p0High        = Simd.widenHigh(pixels0)
    let p1Low         = Simd.widenLow(pixels1)
    let p1High        = Simd.widenHigh(pixels1)
    let r0            = weightBiQuads(cast #bit(Simd.S16x8, Simd.interleaveLow(p0Low, p1Low)), weights, rounding, shift, offset)
    let r1            = weightBiQuads(cast #bit(Simd.S16x8, Simd.interleaveHigh(p0Low, p1Low)), weights, rounding, shift, offset)
    let r2            = weightBiQuads(cast #bit(Simd.S16x8, Simd.interleaveLow(p0High, p1High)), weights, rounding, shift, offset)
    let r3            = weightBiQuads(cast #bit(Simd.S16x8, Simd.interleaveHigh(p0High, p1High)), weights, rounding, shift, offset)
    let low           = Simd.packUnsigned(r0, r1)
    let high          = Simd.packUnsigned(r2, r3)
    return Simd.packUnsigned(cast #bit(Simd.S16x8, low), cast #bit(Simd.S16x8, high))
}

// Only the low eight lanes are written by narrow blocks.
#[Swag.Inline]
private func weightBiRow8(pixels0, pixels1: Simd.U8x16, logDenom, weight0, weight1, offset0, offset1: s32)->Simd.U8x16
{
    let rounding      = 1_s32 << cast(u32, logDenom)
    let offset        = (offset0 + offset1 + 1) >> 1
    let shift         = logDenom + 1
    let packedWeights = cast(u32, cast #wrap(u16, weight0)) | (cast(u32, cast #wrap(u16, weight1)) << 16)
    let weights       = cast #bit(Simd.S16x8, Simd.splat(packedWeights))
    let p0            = Simd.widenLow(pixels0)
    let p1            = Simd.widenLow(pixels1)
    let r0            = weightBiQuads(cast #bit(Simd.S16x8, Simd.interleaveLow(p0, p1)), weights, rounding, shift, offset)
    let r1            = weightBiQuads(cast #bit(Simd.S16x8, Simd.interleaveHigh(p0, p1)), weights, rounding, shift, offset)
    let low           = Simd.packUnsigned(r0, r1)
    return Simd.packUnsigned(cast #bit(Simd.S16x8, low), cast #bit(Simd.S16x8, low))
}

func weightBi(dst: [*] u8, dstStride: u64, src0, src1: [*] u8, srcStride: u64, width, height: s32, logDenom, weight0, weight1, offset0, offset1: s32)
{
    if srcStride >= 16 and (width == 2 or width == 4 or width == 8 or width == 16)
    {
        if width != 16
        {
            var out   = dst
            var line0 = src0
            var line1 = src1
            for _ in cast(u64, height)
            {
                storeWeightedRow(out, width, weightBiRow8(Simd.load(line0), Simd.load(line1), logDenom, weight0, weight1, offset0, offset1))
                out   += dstStride
                line0 += srcStride
                line1 += srcStride
            }

            return
        }

        var out   = dst
        var line0 = src0
        var line1 = src1
        for _ in cast(u64, height)
        {
            storeWeightedRow(out, width, weightBiRow(Simd.load(line0), Simd.load(line1), logDenom, weight0, weight1, offset0, offset1))
            out   += dstStride
            line0 += srcStride
            line1 += srcStride
        }

        return
    }

    let rounding = 1_s32 << cast(u32, logDenom)
    let offset   = (offset0 + offset1 + 1) >> 1
    var out      = dst
    var line0    = src0
    var line1    = src1
    for _ in cast(u64, height)
    {
        for column in cast(u64, width)
        {
            out[column] = clampPixel(((cast(s32, line0[column]) * weight0 + cast(s32, line1[column]) * weight1 + rounding) >> cast(u32, (logDenom + 1))) + offset)
        }

        out   += dstStride
        line0 += srcStride
        line1 += srcStride
    }
}
