//! Format: AV1 super-resolution.
//! Role: Widens the rows of a plane coded at a reduced width.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Widens `rows` rows of a plane from `sourceWidth` samples to `width`, which is larger.
//
// `lastColumn` is the last one the reduced plane codes, whole 4x4 luma units included: it is read past
// `sourceWidth` and repeats beyond. The planes do not overlap.
func upscaleRows!{T}(destination: [*] T, stride: u32, source: [*] const T, sourceStride, width, sourceWidth, lastColumn, rows, bitDepth: u32)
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
            kernels[index] = Simd.load(cast([*] const s16, UpscaleKernels.buffer) + cast(u32, (position & (Unit - 1)) >> 8) * 8)
            offsets[index] = cast(u32, (position >> 14) - 3 - start)
            position       += step
        }

        let inside = start >= 0 and start + offsets[7] + 8 <= cast(s64, lastColumn) + 1
        for row in rows
        {
            let line  = source + cast(u64, row) * sourceStride
            var input = line + start
            var window: [24] T
            if not inside
            {
                for index in offsets[7] + 8
                {
                    window[index] = line[cast(u64, clamp(start + index, 0, cast(s64, lastColumn)))]
                }

                input = window.buffer
            }

            #[Swag.Inline]
            func weigh(input: [*] const T, kernels: *const ([8] Simd.S16x8), offsets: *const ([8] u32), index: u32)->Simd.S32x8
            {
                let near = Simd.lowHalf(loadLanes!{T}(input + (deref offsets)[index], 8))
                let far  = Simd.lowHalf(loadLanes!{T}(input + (deref offsets)[index + 4], 8))
                return Simd.mulAddPairs(Simd.join(near, far), Simd.join((deref kernels)[index], (deref kernels)[index + 4]))
            }

            let sums = addLaneSums(weigh(input, ref kernels, ref offsets, 0),
                                   weigh(input, ref kernels, ref offsets, 1),
                                   weigh(input, ref kernels, ref offsets, 2),
                                   weigh(input, ref kernels, ref offsets, 3))
            let values = Simd.packSigned((sums + 64) >> 7)
            storeSome!{T}(destination + cast(u64, row) * stride + column, limitLanes!{T}(Simd.join(values, values), maximum), count)
        }
    }
}
