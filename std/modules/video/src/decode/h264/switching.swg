//! Format: H.264/AVC decoder component.
//! Supported: The primary and secondary SP slices of the Extended profile.
//! Not supported: SI slices.
//! Role: This file rebuilds the inter macroblocks of SP slices, which quantize their prediction with the residual.
//
#global namespace H264
#global internal

using Core

// An encoder can end two different predictions on the same picture when the prediction itself
// passes through a quantizer. The inter macroblocks of an SP slice therefore move their prediction
// to the transform domain, join the coded levels there, quantize the sum with a quantizer of the
// slice, and reconstruct from the result alone, section 8.6.

// What the header of an SP slice adds to that of a P slice.
struct SwitchingSlice
{
    isUsed:      bool
    isSecondary: bool     // The levels join the prediction after its quantization, not before.
    qs:          s32      // Quantizer of the sum.
}

// The quantizers of one colour plane in an SP slice.
private struct SwitchingScale
{
    isSecondary: bool
    qp: s32
    qs: s32
}

// What the forward transform gains at each position class of `Dequant4Scale`, times 16.
private const SwitchingGain: [3] u8 = [16, 20, 25]

// Table LevelScale2 of section 8.6.1: the forward quantizer, indexed by `(qs % 6) * 3` then
// position class.
private const SwitchingQuant: [18] u16 = [
    13107, 8066, 5243,
    11916, 7490, 4660,
    10082, 6554, 4194,
    9362, 5825, 3647,
    8192, 5243, 3355,
    7282, 4559, 2893]

private impl SwitchingScale
{
    // Joins a coded level with a transformed prediction and quantizes the sum. The DC values of
    // chroma went through one more transform, which `extraShift` accounts for.
    #[Swag.Inline]
    mtd const quantize(prediction, level: s32, class: u64, extraShift: u32)->s32
    {
        var sum = cast(s64, prediction)
        if not .isSecondary
        {
            let scale = cast(s64, Dequant4Scale[cast(u64, .qp % 6) * 3 + class]) * cast(s64, SwitchingGain[class])
            sum += ((cast(s64, level) * scale) << cast(u32, .qp / 6)) >> (6 - extraShift)
        }

        let shift     = 15 + cast(u32, .qs / 6) + extraShift
        let magnitude = (Math.abs(sum) * cast(s64, SwitchingQuant[cast(u64, .qs % 6) * 3 + class]) + (1_s64 << (shift - 1))) >> shift
        let quantized = cast(s32, magnitude)
        let joined    = sum < 0 ? -quantized : quantized
        return .isSecondary ? joined + level : joined
    }

    // Scales a quantized value back to a transform coefficient.
    #[Swag.Inline]
    mtd const dequantize(level: s32, class: u64)->s64
    {
        return (cast(s64, level) * cast(s64, Dequant4Scale[cast(u64, .qs % 6) * 3 + class])) << cast(u32, .qs / 6)
    }
}

// Returns the class of a position of a 4x4 block, whichever way the block is stored.
#[Swag.Inline]
private func positionClass(index: u64)->u64 => (index & 1) + ((index >> 2) & 1)

// Transforms a 4x4 block of samples, section 8.6.1. The result is stored transposed, as the
// entropy decoder stores its levels.
private func forward4x4(source: [*] const u8, stride: u64)->[16] s32
{
    var block: [16] s32

    // The first pass runs along the rows of samples, the second along the columns.
    for row in 4_u64
    {
        let line = source + row * stride
        let s0   = cast(s32, line[0]) + cast(s32, line[3])
        let s1   = cast(s32, line[1]) + cast(s32, line[2])
        let d0   = cast(s32, line[0]) - cast(s32, line[3])
        let d1   = cast(s32, line[1]) - cast(s32, line[2])
        block[row]      = s0 + s1
        block[4 + row]  = 2 * d0 + d1
        block[8 + row]  = s0 - s1
        block[12 + row] = d0 - 2 * d1
    }

    for column in 4_u64
    {
        let line = block.buffer + column * 4
        let s0   = line[0] + line[3]
        let s1   = line[1] + line[2]
        let d0   = line[0] - line[3]
        let d1   = line[1] - line[2]
        line[0] = s0 + s1
        line[1] = 2 * d0 + d1
        line[2] = s0 - s1
        line[3] = d0 - 2 * d1
    }

    return block
}

// Replaces a 4x4 block of samples by the inverse transform of `coefficients`.
private func replace4x4(destination: [*] u8, stride: u64, coefficients: [*] s16)
{
    for row in 4_u64
    {
        Memory.clear(destination + row * stride, 4)
    }

    addIdct4x4(destination[0 until blockSpan(stride, 4, 4)], stride, coefficients[0 until 16])
}

impl Slice
{
    // Replaces the prediction of an inter macroblock of an SP slice, already in the picture, by its
    // reconstruction. A macroblock without a residual, skipped ones included, goes through the
    // quantizer too.
    mtd requantizeSwitchingMb(mb: *Mb, frame: *Frame)
    {
        let switching = .header.switching
        let luma      = SwitchingScale{switching.isSecondary, mb.qp, switching.qs}
        for raster in 16_u64
        {
            let x           = mb.mbX * 16 + cast(s32, raster & 3) * 4
            let y           = mb.mbY * 16 + cast(s32, raster >> 2) * 4
            let destination = frame.pixLuma(x, y)
            var block       = forward4x4(destination, frame.strideLuma)
            let isCoded     = not mb.skipped and mb.nzLuma[raster] != 0
            var coefficients: [16] s16
            for index in 16_u64
            {
                let class = positionClass(index)
                let level = isCoded ? cast(s32, mb.coefficients!{s16}().lumaCoeffs[raster * 16 + index]) : 0
                coefficients[index] = clampCoefficient!{s16}(luma.dequantize(luma.quantize(block[index], level, class, 0), class))
            }

            replace4x4(destination, frame.strideLuma, coefficients.buffer)
        }

        for plane in 2_u32
        {
            let offset = .pps!.chromaQpOffset[plane]
            .requantizeSwitchingChroma(mb, frame, plane, SwitchingScale{switching.isSecondary, chromaQpFor(mb.qp + offset, 0), chromaQpFor(switching.qs + offset, 0)})
        }
    }

    private mtd requantizeSwitchingChroma(mb: *Mb, frame: *Frame, plane: u32, scale: SwitchingScale)
    {
        // The DC values of the four blocks go through a transform of their own.
        var blocks: [4, 16] s32
        var dc:     [4] s32
        for index in 4_u64
        {
            let destination = frame.pixChroma(plane, mb.mbX * 8 + cast(s32, index & 1) * 4, mb.mbY * 8 + cast(s32, index >> 1) * 4)
            blocks[index] = forward4x4(destination, frame.strideChroma)
            dc[index]     = blocks[index, 0]
        }

        hadamard2x2!{s32}(dc)
        let hasDc = not mb.skipped and mb.cbpChroma != 0
        for index in 4_u64
        {
            let level = hasDc ? cast(s32, mb.coefficients!{s16}().chromaDc[cast(u64, plane) * 4 + index]) : 0
            dc[index] = scale.quantize(dc[index], level, 0, 1)
        }

        hadamard2x2!{s32}(dc)
        let counts = plane == 0 ? mb.nzCb.buffer : mb.nzCr.buffer
        for index in 4_u64
        {
            let isCoded = not mb.skipped and counts[index] != 0
            var coefficients: [16] s16
            coefficients[0] = clampCoefficient!{s16}(scale.dequantize(dc[index], 0) >> 1)
            for position in 1_u64 until 16
            {
                let class = positionClass(position)
                let level = isCoded ? cast(s32, mb.coefficients!{s16}().chromaAc[cast(u64, plane) * 64 + index * 16 + position]) : 0
                coefficients[position] = clampCoefficient!{s16}(scale.dequantize(scale.quantize(blocks[index, position], level, class, 0), class))
            }

            replace4x4(frame.pixChroma(plane, mb.mbX * 8 + cast(s32, index & 1) * 4, mb.mbY * 8 + cast(s32, index >> 1) * 4), frame.strideChroma, coefficients.buffer)
        }
    }
}
