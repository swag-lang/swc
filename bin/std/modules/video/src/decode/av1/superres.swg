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
    for row in rows
    {
        let output   = destination + cast(u64, row) * stride
        let input    = source + cast(u64, row) * sourceStride
        var position = first - Unit
        for column in width
        {
            let kernel = cast([*] const s16, UpscaleKernels.buffer) + cast(u32, (position & (Unit - 1)) >> 8) * 8
            let start  = (position >> 14) - 3
            var sum    = 64_s32
            for tap in 8_s64
            {
                sum += cast(s32, input[cast(u64, clamp(start + tap, 0, cast(s64, lastColumn)))]) * kernel[tap]
            }

            output[column] = cast(T, clamp(sum >> 7, 0, maximum))
            position       += step
        }
    }
}
