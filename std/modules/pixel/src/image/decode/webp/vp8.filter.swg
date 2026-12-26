//! Format: WebP still-image decoder component.
//! Supported: RIFF WebP containing lossy VP8 or lossless VP8L still images, including supported alpha chunks.
//! Not supported: Animated WebP and unsupported alpha preprocessing or compression methods.
//! Role: This file owns VP8 in-loop filtering.
//
#global namespace Webp
#global #[Swag.StrictSafety]

using Core, Math.Simd

#[Swag.Inline]
func vp8ByteDifference(first, second: U8x16)->U8x16
{
    return subSaturating(first, second) | subSaturating(second, first)
}

#[Swag.Inline]
private func vp8ByteAcross(p1, p0, q0, q1: U8x16)->U8x16
{
    let cross = vp8ByteDifference(p0, q0)

    // Clearing the low bit allows the word shift to halve each byte independently.
    let outer = vp8ByteDifference(p1, q1) & splat(0xFE_u8)
    let half  = cast #bit(U8x16, (cast #bit(U16x8, outer) >> 1))
    return addSaturating(addSaturating(cross, cross), half)
}

#[Swag.Inline]
func vp8RoundByteDelta(delta: S8x16, bias: s8)->S8x16
{
    let biased = addSaturating(delta, splat(bias))
    return packSigned(widenLow(biased) >> 3, widenHigh(biased) >> 3)
}

// Filters across the edge between the fourth and the fifth vector of `lanes`, and tells whether it wrote any.
#[Swag.Inline]
func vp8FilterByteSamples!{INNER: bool, SKIP_UNCHANGED: bool = false}(lanes: [..] U8x16, edgeLimit, inLimit, hevLimit: U8x16)->bool
{
    let samples = lanes[0 until 8]
    let p3      = samples[0]
    let p2      = samples[1]
    let p1      = samples[2]
    let p0      = samples[3]
    let q0      = samples[4]
    let q1      = samples[5]
    let q2      = samples[6]
    let q3      = samples[7]

    let across  = vp8ByteAcross(p1, p0, q0, q1)
    let gap     = Math.max(vp8ByteDifference(p1, p0), vp8ByteDifference(q1, q0))
    let insideP = Math.max(vp8ByteDifference(p3, p2), vp8ByteDifference(p2, p1))
    let insideQ = Math.max(vp8ByteDifference(q3, q2), vp8ByteDifference(q2, q1))
    let inside  = Math.max(gap, Math.max(insideP, insideQ))
    let active  = (across <= edgeLimit) & (inside <= inLimit)
    if not anyTrue(active)
    {
        return false
    }

    let notHev = gap <= hevLimit
    let wide   = active & notHev
    let sign   = splat(0x80_u8)
    let sp1    = cast #bit(S8x16, (p1 ^ sign))
    let sp0    = cast #bit(S8x16, (p0 ^ sign))
    let sq0    = cast #bit(S8x16, (q0 ^ sign))
    let sq1    = cast #bit(S8x16, (q1 ^ sign))

    // An active lane has |q0 - p0| <= edgeLimit / 2, at most 96. Adding the
    // same signed step three times preserves the clipped VP8 delta.
    let step = subSaturating(sq0, sp0)
    var base = subSaturating(sp1, sq1)
    #static if INNER
    {
        base &= cast #bit(S8x16, ~notHev)
    }

    let delta = addSaturating(addSaturating(addSaturating(base, step), step), step)
    #static if SKIP_UNCHANGED
    {
        // Every VP8 adjustment rounds to zero for signed deltas in -2...2.
        // Wrapping by 130 maps that range to the five lowest signed byte values.
        let biased  = cast #bit(S8x16, (cast #bit(U8x16, delta) + splat(130_u8)))
        let changed = cast #bit(U8x16, (biased > splat(-124_s8)))
        if not anyTrue(active & changed)
        {
            return false
        }
    }

    #static if INNER
    {
        let adjust = delta & cast #bit(S8x16, active)
        let a1     = vp8RoundByteDelta(adjust, 4)
        let a2     = vp8RoundByteDelta(adjust, 3)
        let half   = average(cast #bit(U8x16, a1) ^ sign, splat(0_u8)) - splat(64_u8)
        let a3     = cast #bit(S8x16, (half & wide))
        samples[2] = cast #bit(U8x16, addSaturating(sp1, a3)) ^ sign
        samples[3] = cast #bit(U8x16, addSaturating(sp0, a2)) ^ sign
        samples[4] = cast #bit(U8x16, subSaturating(sq0, a1)) ^ sign
        samples[5] = cast #bit(U8x16, subSaturating(sq1, a3)) ^ sign
    }
    else
    {
        let narrow = delta & cast #bit(S8x16, (active & ~notHev))
        let strong = delta & cast #bit(S8x16, wide)
        let lo     = widenLow(strong) * 9
        let hi     = widenHigh(strong) * 9
        let loBias = lo + 63
        let hiBias = hi + 63
        let w2     = packSigned(loBias >> 7, hiBias >> 7)
        let w1     = packSigned((loBias + lo) >> 7, (hiBias + hi) >> 7)
        let w0     = packSigned((loBias + 2 * lo) >> 7, (hiBias + 2 * hi) >> 7)
        let a1     = w0 + vp8RoundByteDelta(narrow, 4)
        let a2     = w0 + vp8RoundByteDelta(narrow, 3)
        let sp2    = cast #bit(S8x16, (p2 ^ sign))
        let sq2    = cast #bit(S8x16, (q2 ^ sign))
        samples[1] = cast #bit(U8x16, addSaturating(sp2, w2)) ^ sign
        samples[2] = cast #bit(U8x16, addSaturating(sp1, w1)) ^ sign
        samples[3] = cast #bit(U8x16, addSaturating(sp0, a2)) ^ sign
        samples[4] = cast #bit(U8x16, subSaturating(sq0, a1)) ^ sign
        samples[5] = cast #bit(U8x16, subSaturating(sq1, w1)) ^ sign
        samples[6] = cast #bit(U8x16, subSaturating(sq2, w2)) ^ sign
    }

    return true
}

// The edge lies above the row that starts at the offset `edge` of `plane`.
func vp8FilterHorizontalLuma!{INNER: bool}(plane: [..] u8, edge, stride: u64, level, iLevel, hLevel: u8)
{
    let rows = plane[edge - 4 * stride until edge + 3 * stride + 16]
    var samples: [8] U8x16
    for row in 8_u64
    {
        samples[row] = Slice.loadAt!{U8x16}(rows, row * stride)
    }

    if not vp8FilterByteSamples!{INNER}(samples, splat(level), splat(iLevel), splat(hLevel))
    {
        return
    }

    const Start = INNER ? 2_u64 : 1_u64
    for row in Start until 8 - Start
    {
        Slice.storeAt(rows, row * stride, samples[row])
    }
}

func vp8FilterHorizontalChroma!{INNER: bool}(cb, cr: [..] u8, edge, stride: u64, level, iLevel, hLevel: u8)
{
    let cbRows = cb[edge - 4 * stride until edge + 3 * stride + 8]
    let crRows = cr[edge - 4 * stride until edge + 3 * stride + 8]
    var samples: [8] U8x16
    for row in 8_u64
    {
        samples[row] = cast #bit(U8x16, interleaveLow(splat(Slice.loadAt!{u64}(cbRows, row * stride)), splat(Slice.loadAt!{u64}(crRows, row * stride))))
    }

    if not vp8FilterByteSamples!{INNER}(samples, splat(level), splat(iLevel), splat(hLevel))
    {
        return
    }

    const Start = INNER ? 2_u64 : 1_u64
    for row in Start until 8 - Start
    {
        let lanes = cast #bit(U64x2, samples[row])
        Slice.storeAt(cbRows, row * stride, lanes[0])
        Slice.storeAt(crRows, row * stride, lanes[1])
    }
}

// A byte tile holds eight rows, with two rows in each vector. Its transpose
// has the same layout, with each row becoming one edge sample position.
#[Swag.Inline]
private func vp8TransposeByteTile(tile: *[4] U8x16)
{
    let a           = cast #bit(U16x8, interleaveLow((deref tile)[0], align((deref tile)[0], (deref tile)[0], 8)))
    let b           = cast #bit(U16x8, interleaveLow((deref tile)[1], align((deref tile)[1], (deref tile)[1], 8)))
    let c           = cast #bit(U16x8, interleaveLow((deref tile)[2], align((deref tile)[2], (deref tile)[2], 8)))
    let d           = cast #bit(U16x8, interleaveLow((deref tile)[3], align((deref tile)[3], (deref tile)[3], 8)))
    let leftTop     = cast #bit(U32x4, interleaveLow(a, b))
    let rightTop    = cast #bit(U32x4, interleaveHigh(a, b))
    let leftBottom  = cast #bit(U32x4, interleaveLow(c, d))
    let rightBottom = cast #bit(U32x4, interleaveHigh(c, d))
    (deref tile)[0] = cast #bit(U8x16, interleaveLow(leftTop, leftBottom))
    (deref tile)[1] = cast #bit(U8x16, interleaveHigh(leftTop, leftBottom))
    (deref tile)[2] = cast #bit(U8x16, interleaveLow(rightTop, rightBottom))
    (deref tile)[3] = cast #bit(U8x16, interleaveHigh(rightTop, rightBottom))
}

#[Swag.Inline]
private func vp8LoadByteRows(tile: [..] const u8, offset, stride: u64)->U8x16
{
    let first  = Slice.loadAt!{u64}(tile, offset)
    let second = Slice.loadAt!{u64}(tile, offset + stride)
    return cast #bit(U8x16, interleaveLow(splat(first), splat(second)))
}

#[Swag.Inline]
private func vp8StoreByteRows(tile: [..] u8, offset, stride: u64, pair: U8x16)
{
    let rows = cast #bit(U64x2, pair)
    Slice.storeAt(tile, offset, rows[0])
    Slice.storeAt(tile, offset + stride, rows[1])
}

// Returns the rows of a tile whose first byte is at the offset `first` of `plane`.
#[Swag.Inline]
private func vp8ByteTile(plane: [..] u8, first, stride: u64)->[..] u8
    where result from plane
        => plane[first until first + 7 * stride + 8]

// Pack corresponding columns from the two eight-row tiles into one vector.
#[Swag.Inline]
private func vp8LoadVerticalBytes(top, bottom: [..] const u8, stride: u64, samples: [..] U8x16)
{
    let columns = samples[0 until 8]
    var upper, lower: [4] U8x16
    for pair in 4_u64
    {
        let offset = pair * 2 * stride
        upper[pair] = vp8LoadByteRows(top, offset, stride)
        lower[pair] = vp8LoadByteRows(bottom, offset, stride)
    }

    vp8TransposeByteTile(ref upper)
    vp8TransposeByteTile(ref lower)
    for pair in 4_u64
    {
        let a = cast #bit(U64x2, upper[pair])
        let b = cast #bit(U64x2, lower[pair])
        columns[2 * pair]     = cast #bit(U8x16, interleaveLow(a, b))
        columns[2 * pair + 1] = cast #bit(U8x16, interleaveHigh(a, b))
    }
}

#[Swag.Inline]
private func vp8StoreVerticalBytes(top, bottom: [..] u8, stride: u64, samples: [..] const U8x16)
{
    let columns = samples[0 until 8]
    var upper, lower: [4] U8x16
    for pair in 4_u64
    {
        let a = cast #bit(U64x2, columns[2 * pair])
        let b = cast #bit(U64x2, columns[2 * pair + 1])
        upper[pair] = cast #bit(U8x16, interleaveLow(a, b))
        lower[pair] = cast #bit(U8x16, interleaveHigh(a, b))
    }

    vp8TransposeByteTile(ref upper)
    vp8TransposeByteTile(ref lower)
    for pair in 4_u64
    {
        let offset = pair * 2 * stride
        vp8StoreByteRows(top, offset, stride, upper[pair])
        vp8StoreByteRows(bottom, offset, stride, lower[pair])
    }
}

// Luma supplies two consecutive eight-row tiles and chroma supplies one per plane.
private func vp8FilterVerticalPair!{INNER: bool}(top, bottom: [..] u8, stride: u64, level, iLevel, hLevel: u8)
{
    var samples: [8] U8x16
    vp8LoadVerticalBytes(top, bottom, stride, samples)
    if vp8FilterByteSamples!{INNER, true}(samples, splat(level), splat(iLevel), splat(hLevel))
    {
        vp8StoreVerticalBytes(top, bottom, stride, samples)
    }
}

// All three inside edges share the sixteen columns of one macroblock, whose first byte is at the offset
// `first`. The byte filter saturates each update before the next edge reads the same column.
func vp8FilterVerticalLumaInner(plane: [..] u8, first, stride: u64, level, iLevel, hLevel: u8)
{
    let edgeLimit = splat(level)
    let inLimit   = splat(iLevel)
    let hevLimit  = splat(hLevel)
    let lower     = first + stride * 8
    var samples: [16] U8x16
    vp8LoadVerticalBytes(vp8ByteTile(plane, first, stride), vp8ByteTile(plane, lower, stride), stride, samples[0 until 8])
    vp8LoadVerticalBytes(vp8ByteTile(plane, first + 8, stride), vp8ByteTile(plane, lower + 8, stride), stride, samples[8 until 16])

    let changed4  = vp8FilterByteSamples!{true}(samples[0 until 8], edgeLimit, inLimit, hevLimit)
    let changed8  = vp8FilterByteSamples!{true}(samples[4 until 12], edgeLimit, inLimit, hevLimit)
    let changed12 = vp8FilterByteSamples!{true}(samples[8 until 16], edgeLimit, inLimit, hevLimit)
    if changed4 or changed8
    {
        vp8StoreVerticalBytes(vp8ByteTile(plane, first, stride), vp8ByteTile(plane, lower, stride), stride, samples[0 until 8])
    }

    if changed8 or changed12
    {
        vp8StoreVerticalBytes(vp8ByteTile(plane, first + 8, stride), vp8ByteTile(plane, lower + 8, stride), stride, samples[8 until 16])
    }
}

func vp8ComputeFilterParams(decoder: *Vp8Decoder)
{
    for segment in VP8_SEGMENTS
    {
        var baseLevel = cast(s32, decoder.filterHeader.level)
        if decoder.segmentHeader.useSegment
        {
            baseLevel = decoder.segmentHeader.filterStrength[segment]
            if decoder.segmentHeader.relativeDelta
            {
                baseLevel += decoder.filterHeader.level
            }
        }

        for mode in 2
        {
            let parameter = ref decoder.filterParams[segment][mode]
            parameter.inner = mode != 0
            var level = baseLevel
            if decoder.filterHeader.useDelta
            {
                level += decoder.filterHeader.referenceDelta[0]
                if mode
                {
                    level += decoder.filterHeader.modeDelta[0]
                }
            }

            if level <= 0
            {
                parameter.level = 0
                continue
            }

            level = Math.min(level, 63)
            var iLevel = level
            if decoder.filterHeader.sharpness
            {
                iLevel >>= decoder.filterHeader.sharpness > 4 ? 2 : 1
                iLevel = Math.min(iLevel, 9 - decoder.filterHeader.sharpness)
            }

            iLevel = Math.max(iLevel, 1)
            parameter.iLevel = cast(u8, iLevel)
            parameter.level  = cast(u8, (2 * level + iLevel))
            parameter.hLevel = level < 15 ? 0 : (level < 40 ? 1 : 2)
        }
    }
}

#[Swag.Inline]
private func vp8SimpleByteSamples(lanes: [..] U8x16, limit: U8x16)->bool
{
    let samples = lanes[0 until 4]
    let p1      = samples[0]
    let p0      = samples[1]
    let q0      = samples[2]
    let q1      = samples[3]
    let active  = vp8ByteAcross(p1, p0, q0, q1) <= limit
    if not anyTrue(active)
    {
        return false
    }

    let sign  = splat(0x80_u8)
    let sp1   = cast #bit(S8x16, (p1 ^ sign))
    let sp0   = cast #bit(S8x16, (p0 ^ sign))
    let sq0   = cast #bit(S8x16, (q0 ^ sign))
    let sq1   = cast #bit(S8x16, (q1 ^ sign))
    let step  = subSaturating(sq0, sp0)
    let extra = subSaturating(sp1, sq1)
    let delta = addSaturating(addSaturating(addSaturating(extra, step), step), step) & cast #bit(S8x16, active)
    let a1    = vp8RoundByteDelta(delta, 4)
    let a2    = vp8RoundByteDelta(delta, 3)
    samples[1] = cast #bit(U8x16, addSaturating(sp0, a2)) ^ sign
    samples[2] = cast #bit(U8x16, subSaturating(sq0, a1)) ^ sign
    return true
}

private func vp8SimpleHorizontal(plane: [..] u8, edge, stride: u64, level: u8)
{
    let rows = plane[edge - 2 * stride until edge + stride + 16]
    var samples: [4] U8x16
    for row in 4_u64
    {
        samples[row] = Slice.loadAt!{U8x16}(rows, row * stride)
    }

    if vp8SimpleByteSamples(samples, splat(level))
    {
        Slice.storeAt(rows, stride, samples[1])
        Slice.storeAt(rows, 2 * stride, samples[2])
    }
}

private func vp8SimpleVerticalBoundary(plane: [..] u8, edge, stride: u64, level: u8)
{
    let upper = vp8ByteTile(plane, edge - 4, stride)
    let lower = vp8ByteTile(plane, edge - 4 + stride * 8, stride)
    var samples: [8] U8x16
    vp8LoadVerticalBytes(upper, lower, stride, samples)
    if vp8SimpleByteSamples(samples[2 until 6], splat(level))
    {
        vp8StoreVerticalBytes(upper, lower, stride, samples)
    }
}

private func vp8SimpleVerticalInner(plane: [..] u8, first, stride: u64, level: u8)
{
    let lower = first + stride * 8
    let limit = splat(level)
    var samples: [16] U8x16
    vp8LoadVerticalBytes(vp8ByteTile(plane, first, stride), vp8ByteTile(plane, lower, stride), stride, samples[0 until 8])
    vp8LoadVerticalBytes(vp8ByteTile(plane, first + 8, stride), vp8ByteTile(plane, lower + 8, stride), stride, samples[8 until 16])
    let changed4  = vp8SimpleByteSamples(samples[2 until 6], limit)
    let changed8  = vp8SimpleByteSamples(samples[6 until 10], limit)
    let changed12 = vp8SimpleByteSamples(samples[10 until 14], limit)
    if changed4 or changed8
    {
        vp8StoreVerticalBytes(vp8ByteTile(plane, first, stride), vp8ByteTile(plane, lower, stride), stride, samples[0 until 8])
    }

    if changed8 or changed12
    {
        vp8StoreVerticalBytes(vp8ByteTile(plane, first + 8, stride), vp8ByteTile(plane, lower + 8, stride), stride, samples[8 until 16])
    }
}

func vp8SimpleFilter(decoder: *Vp8Decoder, mbY: s32)
{
    let plane  = decoder.y.toSlice()
    let stride = cast(u64, decoder.yStride)
    for mbX in decoder.mbWidth
    {
        let parameter = decoder.perMbFilterParams[decoder.mbWidth * mbY + mbX]
        if not parameter.level
        {
            continue
        }

        let level = parameter.level
        let edge  = (cast(u64, mbY) * stride + cast(u64, mbX)) * 16
        if mbX
        {
            vp8SimpleVerticalBoundary(plane, edge, stride, level + 4)
        }

        if parameter.inner
        {
            vp8SimpleVerticalInner(plane, edge, stride, level)
        }

        if mbY
        {
            vp8SimpleHorizontal(plane, edge, stride, level + 4)
        }

        if parameter.inner
        {
            vp8SimpleHorizontal(plane, edge + 4 * stride, stride, level)
            vp8SimpleHorizontal(plane, edge + 8 * stride, stride, level)
            vp8SimpleHorizontal(plane, edge + 12 * stride, stride, level)
        }
    }
}

func vp8NormalFilter(decoder: *Vp8Decoder, mbY: s32)
{
    let luma    = decoder.y.toSlice()
    let cb      = decoder.cb.toSlice()
    let cr      = decoder.cr.toSlice()
    let yStride = cast(u64, decoder.yStride)
    let cStride = cast(u64, decoder.cStride)
    for mbX in decoder.mbWidth
    {
        let parameter = decoder.perMbFilterParams[decoder.mbWidth * mbY + mbX]
        if not parameter.level
        {
            continue
        }

        let level  = parameter.level
        let iLevel = parameter.iLevel
        let hLevel = parameter.hLevel
        let yEdge  = (cast(u64, mbY) * yStride + cast(u64, mbX)) * 16
        let cEdge  = (cast(u64, mbY) * cStride + cast(u64, mbX)) * 8
        if mbX
        {
            vp8FilterVerticalPair!{false}(vp8ByteTile(luma, yEdge - 4, yStride), vp8ByteTile(luma, yEdge - 4 + 8 * yStride, yStride), yStride, level + 4, iLevel, hLevel)
            vp8FilterVerticalPair!{false}(vp8ByteTile(cb, cEdge - 4, cStride), vp8ByteTile(cr, cEdge - 4, cStride), cStride, level + 4, iLevel, hLevel)
        }

        if parameter.inner
        {
            vp8FilterVerticalLumaInner(luma, yEdge, yStride, level, iLevel, hLevel)
            vp8FilterVerticalPair!{true}(vp8ByteTile(cb, cEdge, cStride), vp8ByteTile(cr, cEdge, cStride), cStride, level, iLevel, hLevel)
        }

        if mbY
        {
            vp8FilterHorizontalLuma!{false}(luma, yEdge, yStride, level + 4, iLevel, hLevel)
            vp8FilterHorizontalChroma!{false}(cb, cr, cEdge, cStride, level + 4, iLevel, hLevel)
        }

        if parameter.inner
        {
            vp8FilterHorizontalLuma!{true}(luma, yEdge + 4 * yStride, yStride, level, iLevel, hLevel)
            vp8FilterHorizontalLuma!{true}(luma, yEdge + 8 * yStride, yStride, level, iLevel, hLevel)
            vp8FilterHorizontalLuma!{true}(luma, yEdge + 12 * yStride, yStride, level, iLevel, hLevel)
            vp8FilterHorizontalChroma!{true}(cb, cr, cEdge + 4 * cStride, cStride, level, iLevel, hLevel)
        }
    }
}

func vp8ApplyFilter(decoder: *Vp8Decoder, mbY: s32)
{
    if not decoder.filterHeader.level
    {
        return
    }

    if decoder.filterHeader.simple
    {
        vp8SimpleFilter(decoder, mbY)
    }
    else
    {
        vp8NormalFilter(decoder, mbY)
    }
}
