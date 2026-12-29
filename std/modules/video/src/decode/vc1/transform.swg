#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: The inverse transforms of blocks of 8 or 4 samples a side, annex A.
//! Not supported: This file does not dequantize coefficients.
//! Role: This file owns the way from coefficients to differences of samples.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

private alias Rows = [8] Math.Simd.S16x8

// Applies the matrix of 8 values to each lane.
#[Swag.Inline]
private func pass8(rows: *Rows, bias: s32, shift, lowerBias: u32)
{
    let c0     = Math.Simd.widen((deref rows)[0]) * Math.Simd.splatWide(12_s32) + Math.Simd.splatWide(bias)
    let c4     = Math.Simd.widen((deref rows)[4]) * Math.Simd.splatWide(12_s32)
    let c2     = Math.Simd.widen((deref rows)[2])
    let c6     = Math.Simd.widen((deref rows)[6])
    let sum    = c0 + c4
    let gap    = c0 - c4
    let wide   = c2 * Math.Simd.splatWide(16_s32) + c6 * Math.Simd.splatWide(6_s32)
    let narrow = c2 * Math.Simd.splatWide(6_s32) - c6 * Math.Simd.splatWide(16_s32)
    let even0  = sum + wide
    let even1  = gap + narrow
    let even2  = gap - narrow
    let even3  = sum - wide

    let c1   = Math.Simd.widen((deref rows)[1])
    let c3   = Math.Simd.widen((deref rows)[3])
    let c5   = Math.Simd.widen((deref rows)[5])
    let c7   = Math.Simd.widen((deref rows)[7])
    let odd0 = c1 * Math.Simd.splatWide(16_s32) + c3 * Math.Simd.splatWide(15_s32) + c5 * Math.Simd.splatWide(9_s32) + c7 * Math.Simd.splatWide(4_s32)
    let odd1 = c1 * Math.Simd.splatWide(15_s32) - c3 * Math.Simd.splatWide(4_s32) - c5 * Math.Simd.splatWide(16_s32) - c7 * Math.Simd.splatWide(9_s32)
    let odd2 = c1 * Math.Simd.splatWide(9_s32) - c3 * Math.Simd.splatWide(16_s32) + c5 * Math.Simd.splatWide(4_s32) + c7 * Math.Simd.splatWide(15_s32)
    let odd3 = c1 * Math.Simd.splatWide(4_s32) - c3 * Math.Simd.splatWide(9_s32) + c5 * Math.Simd.splatWide(15_s32) - c7 * Math.Simd.splatWide(16_s32)

    let lower = Math.Simd.splatWide(cast(s32, lowerBias))
    (deref rows)[0] = Math.Simd.packSigned((even0 + odd0) >> shift)
    (deref rows)[1] = Math.Simd.packSigned((even1 + odd1) >> shift)
    (deref rows)[2] = Math.Simd.packSigned((even2 + odd2) >> shift)
    (deref rows)[3] = Math.Simd.packSigned((even3 + odd3) >> shift)
    (deref rows)[4] = Math.Simd.packSigned((even3 - odd3 + lower) >> shift)
    (deref rows)[5] = Math.Simd.packSigned((even2 - odd2 + lower) >> shift)
    (deref rows)[6] = Math.Simd.packSigned((even1 - odd1 + lower) >> shift)
    (deref rows)[7] = Math.Simd.packSigned((even0 - odd0 + lower) >> shift)
}

// Applies the matrix of 4 values to each lane.
#[Swag.Inline]
private func pass4(rows: *Rows, bias: s32, shift: u32)
{
    let c0   = Math.Simd.widen((deref rows)[0]) * Math.Simd.splatWide(17_s32) + Math.Simd.splatWide(bias)
    let c2   = Math.Simd.widen((deref rows)[2]) * Math.Simd.splatWide(17_s32)
    let c1   = Math.Simd.widen((deref rows)[1])
    let c3   = Math.Simd.widen((deref rows)[3])
    let sum  = c0 + c2
    let gap  = c0 - c2
    let odd0 = c1 * Math.Simd.splatWide(22_s32) + c3 * Math.Simd.splatWide(10_s32)
    let odd1 = c1 * Math.Simd.splatWide(10_s32) - c3 * Math.Simd.splatWide(22_s32)
    (deref rows)[0] = Math.Simd.packSigned((sum + odd0) >> shift)
    (deref rows)[1] = Math.Simd.packSigned((gap + odd1) >> shift)
    (deref rows)[2] = Math.Simd.packSigned((gap - odd1) >> shift)
    (deref rows)[3] = Math.Simd.packSigned((sum - odd0) >> shift)
}

#[Swag.Inline]
private func transpose(rows: *Rows)
{
    var lanes: [8] Math.Simd.U16x8
    for ref lane, index in lanes
    {
        deref lane = cast #bit(Math.Simd.U16x8, (deref rows)[index])
    }

    Math.Simd.transpose8x8(ref lanes)
    for lane, index in lanes
    {
        (deref rows)[index] = cast #bit(Math.Simd.S16x8, lane)
    }
}

// Transforms the `width` by `height` coefficients at the start of `block`, whose rows stand eight
// apart, into differences.
func inverse(block: [..] s16, width, height: u64)
{
    var rows: Rows
    for ref row, index in rows
    {
        deref row = Slice.loadAt!{Math.Simd.S16x8}(block, index * 8)
    }

    transpose(ref rows)
    if width == 8
    {
        pass8(ref rows, 4, 3, 0)
    }
    else
    {
        pass4(ref rows, 4, 3)
    }

    transpose(ref rows)
    if height == 8
    {
        pass8(ref rows, 64, 7, 1)
    }
    else
    {
        pass4(ref rows, 64, 7)
    }

    for row, index in rows
    {
        Slice.storeAt(block, index * 8, row)
    }
}

// Transforms a block of 8 by 8 whose first coefficient is the only one.
func inverseFlat(block: [..] s16)
{
    let across = (12 * cast(s32, block[0]) + 4) >> 3
    let upper  = Math.Simd.splat(cast(s16, Math.clamp((12 * across + 64) >> 7, Swag.S16.Min, Swag.S16.Max)))
    let lower  = Math.Simd.splat(cast(s16, Math.clamp((12 * across + 65) >> 7, Swag.S16.Min, Swag.S16.Max)))
    for row in 4_u64
    {
        Slice.storeAt(block, row * 8, upper)
        Slice.storeAt(block, (row + 4) * 8, lower)
    }
}

// Adds `width` by `height` differences, whose rows stand eight apart, to a prediction.
func addDifferences(target: [..] u8, stride: u64, block: [..] const s16, width, height: u64)
{
    for row in height
    {
        let line   = row * stride
        let before = cast #bit(Math.Simd.U8x16, Math.Simd.splat(Slice.loadAt!{u64}(target, line)))
        let words  = Math.Simd.addSaturating(cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(before)), Slice.loadAt!{Math.Simd.S16x8}(block, row * 8))
        let pixels = Math.Simd.packUnsigned(words, words)
        if width == 8
        {
            Slice.storeAt(target, line, cast #bit(Math.Simd.U64x2, pixels)[0])
        }
        else
        {
            Slice.storeAt(target, line, cast #bit(Math.Simd.U32x4, pixels)[0])
        }
    }
}

// Writes the 8 by 8 differences of an intra block around `middle`.
func storeSamples(target: [..] u8, targetStride: u64, block: [..] const s16, blockStride: u64, middle: s16)
{
    for row in 8_u64
    {
        let words = Math.Simd.addSaturating(Slice.loadAt!{Math.Simd.S16x8}(block, row * blockStride), Math.Simd.splat(middle))
        Slice.storeAt(target, row * targetStride, cast #bit(Math.Simd.U64x2, Math.Simd.packUnsigned(words, words))[0])
    }
}
