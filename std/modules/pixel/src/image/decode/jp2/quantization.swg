#global #[Swag.StrictSafety]
//! Format: JPEG 2000 QCD and QCC quantization fields.
//! Role: Resolves subband parameters and places inverse-quantized code blocks in a raster.

#global namespace Jp2

using Core, Core.Errors

internal enum QuantizationStyle: u8
{
    None
    ScalarDerived
    ScalarExpounded
}

internal struct QuantizationStep
{
    exponent, mantissa: u32
}

internal struct Quantization
{
    style:     QuantizationStyle
    guardBits: u32
    steps:     Array!{QuantizationStep}
}

internal struct BandQuantization
{
    magnitudeBits: u32
    halfStep:      f32
}

// Reads Sqcd or Sqcc and the subband steps. The caller consumes any QCC component index.
internal func readQuantization(payload: [..] const u8)->Quantization fail
{
    if payload.count < 2
    {
        fail InvalidFormatError{"JPEG 2000 quantization segment is truncated"}
    }

    let style = payload[0] & 31
    if style > 2
    {
        fail UnsupportedFormatError{"JPEG 2000 quantization style is unsupported"}
    }

    let entries = payload.count - 1
    let size    = style == 0 ? 1_u64 : 2_u64
    let count   = entries / size
    if entries % size or (style == 1 and count != 1) or count > 97
    {
        fail InvalidFormatError{"JPEG 2000 quantization segment has an invalid step table"}
    }

    var result = Quantization{style: style == 0 ? QuantizationStyle.None : (style == 1 ? .ScalarDerived : .ScalarExpounded), guardBits: payload[0] >> 5}
    result.steps.resize(count)
    for index in count
    {
        let first    = cast(u32, payload[1 + index * size])
        let mantissa = size == 1 ? 0_u32 : ((first & 7) << 8) | payload[2 + index * size]
        let exponent = first >> 3
        result.steps[index] = {exponent, mantissa}
    }

    return result
}

// Index zero is LL. Remaining bands appear as HL, LH and HH for each resolution.
internal func bandQuantization(quantization: *const Quantization, index, precision: u32)->BandQuantization fail
{
    if index >= 97 or
       not precision or
       precision > 32 or
       not quantization.steps.count or
       (quantization.style != .ScalarDerived and index >= quantization.steps.count)
    {
        fail InvalidFormatError{"JPEG 2000 subband has no usable quantization step"}
    }

    var step: QuantizationStep
    if quantization.style == .ScalarDerived
    {
        step = quantization.steps[0]
        if index
        {
            step.exponent -= Math.min(step.exponent, (index - 1) / 3)
        }
    }
    else
    {
        step = quantization.steps[index]
    }

    let bits      = step.exponent + quantization.guardBits
    let magnitude = bits ? bits - 1 : 0_u32
    let gain      = index ? (index % 3 ? 1_u32 : 2_u32) : 0_u32
    let power     = cast(s32, precision + gain) - cast(s32, step.exponent) - 1
    let factor    = cast #bit(f32, cast(u32, power + 127) << 23)
    return {magnitude, (1.0_f32 + cast(f32, step.mantissa) * (1.0_f32 / 2048)) * factor}
}

private func checkBlock(targetCount, sourceCount: u64, stride, width, height: u32) fail
{
    if not width or
       not height or
       width > stride or
       cast(u64, width) * height != sourceCount or
       cast(u64, height - 1) * stride + width > targetCount
    {
        fail InvalidFormatError{"JPEG 2000 code block exceeds its subband"}
    }
}

internal func storeQuantized53(target: [..] s32, stride: u32, source: [..] const s32, width, height: u32) fail
{
    try checkBlock(target.count, source.count, stride, width, height)
    for y in height
    {
        let first  = cast(u64, y) * stride
        let start  = cast(u64, y) * width
        let output = target[first until first + width]
        let input  = source[start until start + width]
        for x in width
        {
            // The Tier-1 midpoint is in half units, including for negative coefficients.
            output[x] = input[x] / 2
        }
    }
}

internal func storeQuantized97(target: [..] f32, stride: u32, source: [..] const s32, width, height: u32, step: BandQuantization) fail
{
    try checkBlock(target.count, source.count, stride, width, height)
    if step.halfStep <= 0 or not Math.isFinite(step.halfStep)
    {
        fail InvalidFormatError{"JPEG 2000 code block needs a positive quantization step"}
    }

    for y in height
    {
        let first  = cast(u64, y) * stride
        let start  = cast(u64, y) * width
        let output = target[first until first + width]
        let input  = source[start until start + width]
        for x in width
        {
            output[x] = cast(f32, input[x]) * step.halfStep
        }
    }
}
