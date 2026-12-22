//! Format: AV1 vector access.
//! Role: Moves samples between planes and vectors of sixteen words, without a byte past the block.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Loads the first `count` samples, words or weights of a line: 2, 4, 8 or 16. The other lanes are unspecified.
#[Swag.Inline]
func loadLanes!{T}(source: [*] const T, count: u32)->Simd.S16x16
{
    #static if #sizeof(T) == 1
    {
        var bytes: Simd.U8x16
        switch count
        {
        case 16: bytes = Simd.load(source)
        case 8:  bytes = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, source)[0]))
        case 4:  bytes = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, source)[0]))
        default: bytes = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u16, source)[0]))
        }

        return cast #bit(Simd.S16x16, Simd.widen(bytes))
    }
    else
    {
        switch count
        {
        case 16: return Simd.loadWide(cast([*] const s16, source))
        case 8:  return cast #bit(Simd.S16x16, Simd.join(Simd.load(cast([*] const s16, source)), Simd.splat(0_s16)))
        case 4:  return cast #bit(Simd.S16x16, Simd.splatWide(cast([*] const u64, source)[0]))
        default: return cast #bit(Simd.S16x16, Simd.splatWide(cast([*] const u32, source)[0]))
        }
    }
}

// Stores the first `count` of sixteen samples or words: 2, 4, 8 or 16.
#[Swag.Inline]
func storeLanes!{D}(destination: [*] D, lanes: Simd.S16x16, count: u32)
{
    #static if D == u8
    {
        let bytes = Simd.packUnsigned(lanes)
        switch count
        {
        case 16: Simd.store(destination, bytes)
        case 8:  Simd.storeLow8(destination, bytes)
        case 4:  Simd.storeLow4(destination, bytes)
        default: cast([*] u16, destination)[0] = cast #bit(Simd.U16x8, bytes)[0]
        }
    }
    else
    {
        let low = Simd.lowHalf(lanes)
        switch count
        {
        case 16: Simd.store(cast([*] s16, destination), lanes)
        case 8:  Simd.store(cast([*] s16, destination), low)
        case 4:  cast([*] u64, destination)[0] = cast #bit(Simd.U64x2, low)[0]
        default: cast([*] u32, destination)[0] = cast #bit(Simd.U32x4, low)[0]
        }
    }
}

// Limits samples to their depth. Bytes saturate when they are stored.
#[Swag.Inline]
func limitLanes!{D}(lanes: Simd.S16x16, maximum: s32)->Simd.S16x16
{
    #static if D == u16
    {
        return max(min(lanes, Simd.splatWide(cast(s16, maximum))), Simd.splatWide(0_s16))
    }
    else
    {
        return lanes
    }
}

// Stores the first `count` lanes, any number from 1: more than 16 stand for a whole vector.
#[Swag.Inline]
func storeSome!{T}(destination: [*] T, lanes: Simd.S16x16, count: u32)
{
    if count >= 16
    {
        storeLanes!{T}(destination, lanes, 16)
        return
    }

    var line: [16] T
    storeLanes!{T}(line.buffer, lanes, 16)
    Memory.copy(destination, line.buffer, count * #sizeof(T))
}

// How the sums of a pass become values: a rounded shift, that also removes a bias.
struct Rounding
{
    addend: s32
    shift:  u32
}

#[Swag.Inline]
func roundLanes(low, high: Simd.S32x8, rounding: Rounding)->Simd.S16x16
{
    let addend = Simd.splatWide(rounding.addend)
    return Simd.packSigned((low + addend) >> rounding.shift, (high + addend) >> rounding.shift)
}

// Eight double words from lanes 0 to 3 and 8 to 11 of sixteen words, then as many from the others.
struct SumLanes
{
    low:  Simd.S32x8
    high: Simd.S32x8
}

// Two weights as words, for [[mulPairs]].
#[Swag.Inline]
func pairLanes(first, second: s32)->Simd.S16x16 => cast #bit(Simd.S16x16, Simd.splatWide((first & 0xFFFF) | (second << 16)))

// Weighs sixteen words by one weight and others by another one, and adds both products.
#[Swag.Inline]
func mulPairs(first, second, weights: Simd.S16x16)->SumLanes
{
    let one = cast #bit(Simd.U16x16, first)
    let two = cast #bit(Simd.U16x16, second)
    return {Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveLow(one, two)), weights), Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveHigh(one, two)), weights)}
}

// The sum of each quarter of four vectors: those of their low halves in order, then of the high ones.
#[Swag.Inline]
func addLaneSums(zero, one, two, three: Simd.S32x8)->Simd.S32x8
{
    #[Swag.Inline]
    func addTurned(first, second: Simd.S32x8)->Simd.S32x8
    {
        let one = cast #bit(Simd.U32x8, first)
        let two = cast #bit(Simd.U32x8, second)
        return cast #bit(Simd.S32x8, Simd.interleaveLow(one, two)) + cast #bit(Simd.S32x8, Simd.interleaveHigh(one, two))
    }

    let even = cast #bit(Simd.U64x4, addTurned(zero, one))
    let odd  = cast #bit(Simd.U64x4, addTurned(two, three))
    return cast #bit(Simd.S32x8, Simd.interleaveLow(even, odd)) + cast #bit(Simd.S32x8, Simd.interleaveHigh(even, odd))
}

// Sixteen products of words by weights, then of others by others, added up in both halves.
#[Swag.Inline]
func weighLanes(first, second, firstWeights, secondWeights: Simd.S16x16, rounding: Rounding)->Simd.S16x16
{
    let samples = cast #bit(Simd.U16x16, first)
    let others  = cast #bit(Simd.U16x16, second)
    let weights = cast #bit(Simd.U16x16, firstWeights)
    let rest    = cast #bit(Simd.U16x16, secondWeights)
    return roundLanes(Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveLow(samples, others)), cast #bit(Simd.S16x16, Simd.interleaveLow(weights, rest))),
                      Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveHigh(samples, others)), cast #bit(Simd.S16x16, Simd.interleaveHigh(weights, rest))),
                      rounding)
}

// Blends samples by weights of the first ones out of 64, which rounds the same as the whole sum.
#[Swag.Inline]
func mixLanes(first, second, weights: Simd.S16x16)->Simd.S16x16
{
    return second + Swag.vecMulRoundQ15((first - second) << 3, weights << 6)
}
