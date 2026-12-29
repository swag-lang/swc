//! Format: Apple ProRes (SMPTE RDD 36) decoder component.
//! Supported: The inverse transform of 8 by 8 blocks to samples of ten or twelve bits.
//! Not supported: Other output depths. Shallower planes are reduced from these.
//! Role: This file owns the inverse transform and the conversion to samples.
//
// The format bounds the error of the inverse transform and leaves its arithmetic open. This one is
// that of FFmpeg, so that its output serves as a reference bit for bit.
//
#global #[Swag.StrictSafety]
#global namespace ProRes
#global internal

using Core, Core.Math

const ShallowDepth = 10_u32
const DeepDepth    = 12_u32

// The basis cos(k * pi / 16) * sqrt(2), with fourteen fractional bits for ten-bit samples.
const ShallowBasis: [8] s32 = [0, 22_725, 21_407, 19_265, 16_384, 12_873, 8867, 4520]

// The basis with fifteen fractional bits, for twelve-bit samples.
private const DeepBasis: [8] s32 = [0, 45_451, 42_813, 38_531, 32_767, 25_746, 17_734, 9041]

private const ShallowRowShift    = 15_u32
private const ShallowColumnShift = 18_u32
private const DeepRowShift       = 16_u32
private const DeepColumnShift    = 17_u32

// Half of the sample range, in the scale of the columns.
private const MiddleLevel = 8192_s32

// The lowest and highest codes of a video interface stay unused.
private const ReservedCodes = 4_s16

// The sixteen-bit form of a factor. One that exceeds it is short of 65536, which `lift` gives back.
#[Swag.ConstExpr]
private func low(factor: s32)->s16 => cast(s16, factor > Swag.S16.Max ? factor - 65_536 : factor)

#[Swag.Inline]
private func pairOf(first, second: s16)->Simd.S16x16
{
    let half = cast(Simd.S16x8, [first, second, first, second, first, second, first, second])
    return Simd.join(half, half)
}

#[Swag.Inline]
private func interleave(first, second: Simd.S16x8)->Simd.S16x16
{
    let x = cast #bit(Simd.U16x8, first)
    let y = cast #bit(Simd.U16x8, second)
    return cast #bit(Simd.S16x16, Simd.join(Simd.interleaveLow(x, y), Simd.interleaveHigh(x, y)))
}

// The lanes of `value` times 65536.
#[Swag.Inline]
private func lift(value: Simd.S16x8)->Simd.S32x8 => cast #bit(Simd.S32x8, interleave(Simd.splat(0_s16), value))

// Transforms the eight columns `rows` holds. Sums wrap at 32 bits, which no valid block reaches.
#[Swag.Inline]
func transformColumns!{IsDeep: bool}(rows: *[8] Simd.S16x8, bias: s32, shift: u32)
{
    const Basis = IsDeep ? DeepBasis : ShallowBasis
    const W1    = low(Basis[1])
    const W2    = low(Basis[2])
    const W3    = low(Basis[3])
    const W4    = low(Basis[4])
    const W5    = low(Basis[5])
    const W6    = low(Basis[6])
    const W7    = low(Basis[7])

    let row1   = (deref rows)[1]
    let row2   = (deref rows)[2]
    let row3   = (deref rows)[3]
    let row5   = (deref rows)[5]
    let row6   = (deref rows)[6]
    let row7   = (deref rows)[7]
    let rows04 = interleave((deref rows)[0], (deref rows)[4])
    let rows26 = interleave(row2, row6)
    let rows13 = interleave(row1, row3)
    let rows57 = interleave(row5, row7)

    let offset = Simd.splatWide(bias)
    let sum    = Simd.mulAddPairs(rows04, pairOf(W4, W4)) + offset
    let diff   = Simd.mulAddPairs(rows04, pairOf(W4, -W4)) + offset
    var outer  = Simd.mulAddPairs(rows26, pairOf(W2, W6))
    var inner  = Simd.mulAddPairs(rows26, pairOf(W6, -W2))
    var odd0   = Simd.mulAddPairs(rows13, pairOf(W1, W3)) + Simd.mulAddPairs(rows57, pairOf(W5, W7))
    var odd1   = Simd.mulAddPairs(rows13, pairOf(W3, -W7)) + Simd.mulAddPairs(rows57, pairOf(-W1, -W5))
    var odd2   = Simd.mulAddPairs(rows13, pairOf(W5, -W1)) + Simd.mulAddPairs(rows57, pairOf(W7, W3))
    var odd3   = Simd.mulAddPairs(rows13, pairOf(W7, -W5)) + Simd.mulAddPairs(rows57, pairOf(W3, -W1))
    #static if IsDeep
    {
        // The first three factors do not fit sixteen bits.
        outer = outer + lift(row2)
        inner = inner - lift(row6)
        odd0  = odd0 + lift(row1 + row3)
        odd1  = odd1 + lift(row1 - row5)
        odd2  = odd2 + lift(row7 - row3)
        odd3  = odd3 + lift(row5 - row7)
    }

    let even0 = sum + outer
    let even1 = diff + inner
    let even2 = diff - inner
    let even3 = sum - outer
    (deref rows)[0] = Simd.packSigned((even0 + odd0) >> shift)
    (deref rows)[1] = Simd.packSigned((even1 + odd1) >> shift)
    (deref rows)[2] = Simd.packSigned((even2 + odd2) >> shift)
    (deref rows)[3] = Simd.packSigned((even3 + odd3) >> shift)
    (deref rows)[4] = Simd.packSigned((even3 - odd3) >> shift)
    (deref rows)[5] = Simd.packSigned((even2 - odd2) >> shift)
    (deref rows)[6] = Simd.packSigned((even1 - odd1) >> shift)
    (deref rows)[7] = Simd.packSigned((even0 - odd0) >> shift)
}

// Writes the samples of `block`, whose rows and columns are exchanged, `stride` counts samples.
func writeBlock!{IsDeep: bool}(block: [..] const s16, target: [..] u16, stride: u64)
{
    var rows: [8] Simd.S16x8
    for index in 8_u64
    {
        rows[index] = Slice.loadAt!{Simd.S16x8}(block, index * 8)
    }

    // The exchange makes this the pass over the rows of the block.
    #static if IsDeep
    {
        // A row that holds its first coefficient alone takes half of it, rounded up, which the
        // full sum does not always give.
        let first = rows[0]
        let rest  = rows[1] | rows[2] | rows[3] | rows[4] | rows[5] | rows[6] | rows[7]
        let alone = cast #bit(Simd.U16x8, rest == Simd.splat(0_s16))
        let half  = (first >> 1_u32) + (first & Simd.splat(1_s16))
        transformColumns!{true}(ref rows, 1_s32 << (DeepRowShift - 1), DeepRowShift)
        for index in 8_u64
        {
            rows[index] = Simd.select(alone, half, rows[index])
        }
    }
    else
    {
        transformColumns!{false}(ref rows, 1_s32 << (ShallowRowShift - 1), ShallowRowShift)
    }

    #[Swag.Trusted("Eight vectors of signed and of unsigned lanes have the same bytes, and any bytes make both")]
    {
        Simd.transpose8x8(cast(*[8] Simd.U16x8, cast(*void, ref rows)))
    }

    // The rounding term is a whole number of the central factor.
    #static if IsDeep
    {
        const Rounding = (1_s32 << (DeepColumnShift - 1)) / DeepBasis[4]
        transformColumns!{true}(ref rows, DeepBasis[4] * (MiddleLevel + Rounding), DeepColumnShift)
        const Depth = DeepDepth
    }
    else
    {
        const Rounding = (1_s32 << (ShallowColumnShift - 1)) / ShallowBasis[4]
        transformColumns!{false}(ref rows, ShallowBasis[4] * (MiddleLevel + Rounding), ShallowColumnShift)
        const Depth = ShallowDepth
    }

    let lowest  = Simd.splat(ReservedCodes)
    let highest = Simd.splat(cast(s16, (1_s32 << Depth) - 1 - ReservedCodes))
    for index in 8_u64
    {
        let samples = Math.min(Math.max(rows[index], lowest), highest)
        Slice.storeAt(target, index * stride, cast #bit(Simd.U16x8, samples))
    }
}
