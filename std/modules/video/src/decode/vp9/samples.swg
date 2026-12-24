//! Format: VP9 samples of both widths.
//! Role: Moves groups of samples between a plane and wider lanes, for bytes at eight bits and words above.
//
#global namespace Vp9
#global internal

using Core, Core.Math

// Bytes only ever hold eight bits, so their limit is known without the depth.
#[Swag.Inline]
func maximumSample!{T}(bitDepth: u32)->s32 => T == u8 ? 255_s32 : (1_s32 << bitDepth) - 1

#[Swag.Inline]
func fillSamples!{T}(destination: [*] T, value: T, count: u32)
{
    #static if T == u8
    {
        Memory.set(destination, value, count)
    }
    else
    {
        for index in count
        {
            destination[index] = value
        }
    }
}

#[Swag.Inline]
func loadFour!{T}(source: [*] const T)->Simd.S32x4
{
    #static if T == u8
    {
        let bytes = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, source)[0]))
        return cast #bit(Simd.S32x4, Simd.widenLow(Simd.widenLow(bytes)))
    }
    else
    {
        return cast #bit(Simd.S32x4, Simd.widenLow(cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, source)[0]))))
    }
}

#[Swag.Inline]
func loadEight!{T}(source: [*] const T)->Simd.S16x8
{
    #static if T == u8
    {
        return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, source)[0]))))
    }
    else
    {
        return cast #bit(Simd.S16x8, Simd.load(source))
    }
}

#[Swag.Inline]
private func clampWords(samples: Simd.S16x8, maximum: s32)->Simd.S16x8
{
    return max(min(samples, Simd.splat(cast(s16, maximum))), Simd.splat(0_s16))
}

// Stores four samples limited to the range of the depth.
#[Swag.Inline]
func storeFour!{T}(destination: [*] T, samples: Simd.S32x4, maximum: s32)
{
    let words = Simd.packSigned(samples, samples)
    #static if T == u8
    {
        Simd.storeLow4(destination, Simd.packUnsigned(words, words))
    }
    else
    {
        Simd.storeLow8(cast([*] u8, destination), cast #bit(Simd.U8x16, clampWords(words, maximum)))
    }
}

// Stores eight samples limited to the range of the depth.
#[Swag.Inline]
func storeEight!{T}(destination: [*] T, samples: Simd.S16x8, maximum: s32)
{
    #static if T == u8
    {
        Simd.storeLow8(destination, Simd.packUnsigned(samples, samples))
    }
    else
    {
        Simd.store(destination, cast #bit(Simd.U16x8, clampWords(samples, maximum)))
    }
}

// Adds a residual to a square of four samples a side.
#[Swag.Inline]
func addSquare4!{T}(destination: [*] T, stride: u32, residual: *const ([4] Simd.S32x4), maximum: s32)
{
    var sums: [4] Simd.S32x4
    for row in 4_u32
    {
        sums[row] = (deref residual)[row] + loadFour!{T}(destination + row * stride)
    }

    #static if T == u8
    {
        let packed = cast #bit(Simd.U32x4, Simd.packUnsigned(Simd.packSigned(sums[0], sums[1]), Simd.packSigned(sums[2], sums[3])))
        for row in 4_u32
        {
            cast([*] u32, destination + row * stride)[0] = packed[row]
        }
    }
    else
    {
        for row in 4_u32
        {
            storeFour!{T}(destination + row * stride, sums[row], maximum)
        }
    }
}
