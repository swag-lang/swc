//! Format: VP9 samples of both widths.
//! Role: Moves groups of samples between a plane and wider lanes, for bytes at eight bits and words above.
//
#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core, Core.Math

// Bytes only ever hold eight bits, so their limit is known without the depth.
#[Swag.Inline]
func maximumSample!{T}(bitDepth: u32)->s32 => T == u8 ? 255_s32 : (1_s32 << bitDepth) - 1

// Returns the samples of a plane held in bytes, as the type of its depth.
#[Swag.Inline]
func samplesOf!{T}(plane: [..] const u8)->[..] const T
    where result from plane
{
    #[Swag.Trusted("The plane holds samples of this width, and any bytes make valid ones")]
    {
        return Swag.makeSlice(cast([*] const T, plane.buffer), plane.count / #sizeof(T))
    }
}

#[Swag.Inline]
func mutableSamplesOf!{T}(plane: [..] u8)->[..] T
    where result from plane
{
    #[Swag.Trusted("The plane holds samples of this width, and any bytes make valid ones")]
    {
        return Swag.makeSlice(cast([*] T, plane.buffer), plane.count / #sizeof(T))
    }
}

#[Swag.Inline]
func fillSamples!{T}(destination: [..] T, value: T, count: u32)
{
    Slice.fill(destination[until count], value)
}

#[Swag.Inline]
func loadFour!{T}(source: [..] const T)->Simd.S32x4
{
    #static if T == u8
    {
        let bytes = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u32}(source)))
        return cast #bit(Simd.S32x4, Simd.widenLow(Simd.widenLow(bytes)))
    }
    else
    {
        return cast #bit(Simd.S32x4, Simd.widenLow(cast #bit(Simd.U16x8, Simd.splat(Slice.loadAt!{u64}(source)))))
    }
}

#[Swag.Inline]
func loadEight!{T}(source: [..] const T)->Simd.S16x8
{
    #static if T == u8
    {
        return cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(source)))))
    }
    else
    {
        return cast #bit(Simd.S16x8, Slice.loadAt!{Simd.U16x8}(source))
    }
}

#[Swag.Inline]
private func clampWords(samples: Simd.S16x8, maximum: s32)->Simd.S16x8
{
    return max(min(samples, Simd.splat(cast(s16, maximum))), Simd.splat(0_s16))
}

// Stores four samples limited to the range of the depth.
#[Swag.Inline]
func storeFour!{T}(destination: [..] T, samples: Simd.S32x4, maximum: s32)
{
    let words = Simd.packSigned(samples, samples)
    #static if T == u8
    {
        Slice.storeAt(destination, 0, cast #bit(Simd.U32x4, Simd.packUnsigned(words, words))[0])
    }
    else
    {
        Slice.storeAt(destination, 0, cast #bit(Simd.U64x2, clampWords(words, maximum))[0])
    }
}

// Stores eight samples limited to the range of the depth.
#[Swag.Inline]
func storeEight!{T}(destination: [..] T, samples: Simd.S16x8, maximum: s32)
{
    #static if T == u8
    {
        Slice.storeAt(destination, 0, cast #bit(Simd.U64x2, Simd.packUnsigned(samples, samples))[0])
    }
    else
    {
        Slice.storeAt(destination, 0, cast #bit(Simd.U16x8, clampWords(samples, maximum)))
    }
}

// Adds a residual to a square of four samples a side.
#[Swag.Inline]
func addSquare4!{T}(destination: [..] T, stride: u32, residual: *const ([4] Simd.S32x4), maximum: s32)
{
    var sums: [4] Simd.S32x4
    for row in 4_u32
    {
        sums[row] = (deref residual)[row] + loadFour!{T}(destination[row * stride until destination.count])
    }

    #static if T == u8
    {
        let packed = cast #bit(Simd.U32x4, Simd.packUnsigned(Simd.packSigned(sums[0], sums[1]), Simd.packSigned(sums[2], sums[3])))
        for row in 4_u32
        {
            Slice.storeAt(destination, row * stride, packed[row])
        }
    }
    else
    {
        for row in 4_u32
        {
            storeFour!{T}(destination[row * stride until destination.count], sums[row], maximum)
        }
    }
}
