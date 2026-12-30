//! Format: AV1 super-resolution.
//! Role: Widens the rows of a plane coded at a reduced width.
//
#global #[Swag.StrictSafety]
#global namespace Av1
#global internal

using Core, Core.Math

#[Swag.Inline]
private func loadUpscaleSamples!{T}(source: [..] const u8, column: u32)->Simd.S16x8
{
    #static if T == u8
    {
        let bytes = cast #bit(Simd.U8x16, Simd.splat(Slice.loadAt!{u64}(source, column)))
        return cast #bit(Simd.S16x8, Simd.widenLow(bytes))
    }
    else
    {
        return Slice.loadAt!{Simd.S16x8}(source, cast(u64, column) * #sizeof(T))
    }
}

#[Swag.Inline]
private func storeUpscaleSamples!{T}(destination: [..] u8, values: Simd.S16x8, maximum: s32)
{
    let lanes = limitLanes!{T}(Simd.join(values, values), maximum)
    var samples: [8] T
    #static if T == u8
    {
        let bytes = cast #bit(Simd.U64x2, Simd.packUnsigned(lanes))
        Slice.storeAt(samples[until], 0, bytes[0])
    }
    else
    {
        Slice.storeAt(samples[until], 0, Simd.lowHalf(lanes))
    }

    Slice.copy(destination, Slice.asBytes(samples[until])[until destination.count])
}

#[Swag.Inline]
private func upscaleGroup!{T}(input: [..] const u8, kernels: *const ([8] Simd.S16x8), offsets: *const ([8] u32))->Simd.S16x8
{
    #[Swag.Inline]
    func weigh(input: [..] const u8, kernels: *const ([8] Simd.S16x8), offsets: *const ([8] u32), index: u32)->Simd.S32x8
    {
        let near = loadUpscaleSamples!{T}(input, (deref offsets)[index])
        let far  = loadUpscaleSamples!{T}(input, (deref offsets)[index + 4])
        return Simd.mulAddPairs(Simd.join(near, far), Simd.join((deref kernels)[index], (deref kernels)[index + 4]))
    }

    let sums = addLaneSums(weigh(input, kernels, offsets, 0),
                           weigh(input, kernels, offsets, 1),
                           weigh(input, kernels, offsets, 2),
                           weigh(input, kernels, offsets, 3))
    return Simd.packSigned((sums + 64) >> 7)
}

// Widens `rows` rows of a plane from `sourceWidth` samples to `width`, which is larger.
//
// `lastColumn` is the last one the reduced plane codes, whole 4x4 luma units included: it is read past
// `sourceWidth` and repeats beyond. The planes do not overlap.
func upscaleRows!{T}(destination: [..] u8, stride: u32, source: [..] const u8, sourceStride, width, sourceWidth, lastColumn, rows, bitDepth: u32)
{
    const Unit = 1_s64 << 14
    let target = cast(s64, width)
    let origin = cast(s64, sourceWidth)
    let step   = (origin * Unit + target / 2) / target
    let error  = target * step - origin * Unit
    let first  = ((-(target - origin) * (Unit / 2) + target / 2) / target + 128 - error / 2) & (Unit - 1)

    let maximum = maximumSample!{T}(bitDepth)
    for group in (width + 7) / 8
    {
        // Eight samples of every row share the places they come from.
        let column   = group * 8
        let count    = min(width - column, 8_u32)
        var position = first - Unit + cast(s64, column) * step
        let start    = (position >> 14) - 3
        var kernels: [8] Simd.S16x8
        var offsets: [8] u32
        for index in 8_u32
        {
            let phase      = cast(u32, (position & (Unit - 1)) >> 8)
            kernels[index] = Slice.loadAt!{Simd.S16x8}(UpscaleKernels[phase][until])
            offsets[index] = cast(u32, (position >> 14) - 3 - start)
            position       += step
        }

        let inside = start >= 0 and start + offsets[7] + 8 <= cast(s64, lastColumn) + 1
        for row in rows
        {
            let from = cast(u64, row) * sourceStride * #sizeof(T)
            let line = source[from until from + (cast(u64, lastColumn) + 1) * #sizeof(T)]
            var values: Simd.S16x8
            if inside
            {
                values = upscaleGroup!{T}(line[cast(u64, start) * #sizeof(T) until], ref kernels, ref offsets)
            }
            else
            {
                var window: [24] T
                let samples = offsets[7] + 8
                for index in samples
                {
                    let column    = cast(u64, clamp(start + index, 0, cast(s64, lastColumn)))
                    window[index] = Slice.loadAt!{T}(line, column * #sizeof(T))
                }

                values = upscaleGroup!{T}(Slice.asBytes(window[until samples]), ref kernels, ref offsets)
            }

            let target = (cast(u64, row) * stride + column) * #sizeof(T)
            storeUpscaleSamples!{T}(destination[target until target + count * #sizeof(T)], values, maximum)
        }
    }
}
