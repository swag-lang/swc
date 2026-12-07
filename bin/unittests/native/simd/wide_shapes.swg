#global private
#global #[Swag.Safety(.Overflow, false)]

// Every 32-byte shape computes per lane; operations that move lanes work on each
// 16-byte half, and reductions, shuffles and gathers cover the whole vector.

alias F32x8  = #simd [8] f32
alias F64x4  = #simd [4] f64
alias S64x4  = #simd [4] s64
alias U16x16 = #simd [16] u16
alias S16x16 = #simd [16] s16
alias S32x8  = #simd [8] s32
alias U64x4  = #simd [4] u64

#[Swag.NoInline]
func blendFloats(a, b: F32x8, scale: f32)->F32x8 => Swag.mulAdd(Swag.min(a, b), Swag.vecSplatWide(scale), Swag.sqrt(Swag.max(a, b)))

#[Swag.NoInline]
func shiftSigned(value: S64x4, count: u8)->S64x4 => Swag.abs(value >> count) + value

#[Swag.NoInline]
func reverseQuads(value: F64x4, pattern: U64x4)->F64x4 => Swag.vecShuffle(value, pattern)

#[Swag.NoInline]
func mergeQuads(a, b: S64x4)->S64x4
{
    const Pattern: U64x4 = [7, 0, 5, 2]
    return Swag.vecShuffle2(a, b, Pattern)
}

#[Swag.NoInline]
func narrowHalves(a, b: S16x16)->#simd [32] u8 => Swag.vecNarrowSatU(a, b)

#[Swag.NoInline]
func widenHalves(value: U16x16)->#simd [8] u32 => Swag.vecWidenLo(value)

#[Swag.NoInline]
func gatherEight(table: [*] const s32, indices: #simd [8] u32)->S32x8 => Swag.vecGather(table, indices)

#test
{
    let a: F32x8 = [1, 4, 9, 16, 25, 36, 49, 64]
    let b: F32x8 = [4, 1, 16, 9, 36, 25, 64, 49]
    let r        = cast([8] f32, blendFloats(a, b, 0.5))
    let x        = cast([8] f32, a)
    let y        = cast([8] f32, b)
    for i in 8
    {
        let lo = Swag.min(x[i], y[i])
        let hi = Swag.max(x[i], y[i])
        Swag.require(r[i] == lo * 0.5 + Swag.sqrt(hi))
    }

    Swag.require(Swag.vecReduceMax(a) == 64)
}

#test
{
    let value: S64x4 = [-1000, 999, -0x1_0000_0000, 0x7FFF_0000_0000]
    let lanes        = cast([4] s64, value)
    for count in 64
    {
        let r = cast([4] s64, shiftSigned(value, cast(u8, count)))
        for i in 4
        {
            Swag.require(r[i] == Swag.abs(lanes[i] >> cast(u8, count)) + lanes[i])
        }
    }
}

#test
{
    let value: F64x4   = [1.5, 2.5, 3.5, 4.5]
    let lanes          = cast([4] f64, value)
    var raw:   [4] u64 = [3, 2, 1, 0]
    for 4
    {
        for i in 4 { raw[i] = (raw[i] + 1) % 4; }
        let r = cast([4] f64, reverseQuads(value, cast(U64x4, raw)))
        for i in 4 { Swag.require(r[i] == lanes[raw[i]]); }
    }

    let first:  S64x4 = [10, 11, 12, 13]
    let second: S64x4 = [20, 21, 22, 23]
    let merged        = cast([4] s64, mergeQuads(first, second))
    Swag.require(merged[0] == 23 and merged[1] == 10 and merged[2] == 21 and merged[3] == 12)
}

#test
{
    var left:  [16] s16
    var right: [16] s16
    for i in 16
    {
        left[i]  = cast(s16, i * 40 - 100)
        right[i] = cast(s16, i * 30 + 1)
    }

    // The low half packs left[0..7] then right[0..7]; the high half the remaining lanes.
    let packed = cast([32] u8, narrowHalves(cast(S16x16, left), cast(S16x16, right)))
    for half in 2
    {
        for i in 8
        {
            let l = Swag.min(Swag.max(left[half * 8 + i], 0), 255)
            let r = Swag.min(Swag.max(right[half * 8 + i], 0), 255)
            Swag.require(packed[half * 16 + i] == cast(u8, l))
            Swag.require(packed[half * 16 + 8 + i] == cast(u8, r))
        }
    }

    var words: [16] u16
    for i in 16 { words[i] = cast(u16, i * 4097); }
    let widened = cast([8] u32, widenHalves(cast(U16x16, words)))
    for i in 4
    {
        Swag.require(widened[i] == words[i])
        Swag.require(widened[4 + i] == words[8 + i])
    }

    var total: u16
    for i in 16 { total += words[i]; }
    Swag.require(Swag.vecReduceAdd(cast(U16x16, words)) == total)
}

#test
{
    var table: [40] s32
    for i in 40 { table[i] = cast(s32, i) * -3; }
    let indices: #simd [8] u32 = [39, 0, 7, 7, 21, 3, 30, 12]
    let lanes = cast([8] u32, indices)
    let r     = cast([8] s32, gatherEight(table.buffer, indices))
    for i in 8 { Swag.require(r[i] == table[lanes[i]]); }
}
