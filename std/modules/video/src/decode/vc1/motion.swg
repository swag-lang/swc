#global #[Swag.StrictSafety]
//! Format: VC-1 (SMPTE ST 421) decoder component.
//! Supported: Bicubic and bilinear interpolation at quarter samples, of blocks of a frame or of one field.
//! Not supported: This file does not predict motion vectors.
//! Role: This file owns the prediction of samples from a reference picture, section 8.3.6.5.
//
#global namespace Vc1
#global internal

using Core, Core.Errors

// Taps for a quarter, a half and three quarters of a sample.
private const Taps = [
    [-4_s16, 53, 18, -3],
    [-1_s16, 9, 9, -1],
    [-3_s16, 18, 53, -4]]

// How a picture interpolates its references.
struct Interpolation
{
    rounding:  s32     // RND.
    isBicubic: bool
}

#[Swag.Inline]
private func loadLine!{Size: u64}(source: [..] const u8, at: u64)->Math.Simd.U8x16
{
    #static if Size == 16
    {
        return Slice.loadAt!{Math.Simd.U8x16}(source, at)
    }
    else
    {
        return cast #bit(Math.Simd.U8x16, Math.Simd.splat(Slice.loadAt!{u64}(source, at)))
    }
}

#[Swag.Inline]
private func loadWords!{Size: u64}(source: [..] const u8, at: u64)->Math.Simd.S16x16 => cast #bit(Math.Simd.S16x16, Math.Simd.widen(loadLine!{Size}(source, at)))

// Writes one line of a prediction. With `Blend` the line is averaged, rounded up, into the first
// prediction the destination already holds.
#[Swag.Inline]
private func writeLine!{Size: u64, Blend: bool}(destination: [..] u8, at: u64, pixels: Math.Simd.U8x16)
{
    var line = pixels
    #static if Blend
    {
        line = Math.Simd.average(loadLine!{Size}(destination, at), line)
    }

    #static if Size == 16
    {
        Slice.storeAt(destination, at, line)
    }
    else
    {
        #static if Size == 8
        {
            Slice.storeAt(destination, at, cast #bit(Math.Simd.U64x2, line)[0])
        }
        else
        {
            Slice.storeAt(destination, at, cast #bit(Math.Simd.U32x4, line)[0])
        }
    }
}

// Applies four taps to samples that stand `step` apart.
#[Swag.Inline]
private func filterLine!{Size: u64}(source: [..] const u8, at, step: u64, taps: [4] s16, bias: s16, shift: u32)->Math.Simd.S16x16
{
    var sum = Math.Simd.splatWide(bias)
    sum += loadWords!{Size}(source, at) * Math.Simd.splatWide(taps[1])
    sum += loadWords!{Size}(source, at + step) * Math.Simd.splatWide(taps[2])
    sum += loadWords!{Size}(source, at - step) * Math.Simd.splatWide(taps[0])
    sum += loadWords!{Size}(source, at + 2 * step) * Math.Simd.splatWide(taps[3])
    return sum >> shift
}

// Predicts a block of `Size` samples and `rows` lines. The block starts at `x`, `y` of the
// reference, whose unit is a sample and a line of the frame. `step` is 2 to read one field, and the
// fractions count quarters of a sample, and of the distance between two lines that are read.
func predict!{Size: u64, Blend: bool}(destination: [..] u8, destinationStride: u64, reference: *const Reference, x, y, fractionX, fractionY: s32, rows: u64, step: s32, how: Interpolation)
{
    var scratch: [ScratchStride * ScratchRows] u8
    var stride = 0_u64
    let height = cast(s32, rows)
    if not fractionX and not fractionY
    {
        let source = reference.locate(x, y, Size, height, step, scratch, ref stride)
        for row in rows
        {
            writeLine!{Size, Blend}(destination, row * destinationStride, loadLine!{Size}(source, row * stride))
        }

        return
    }

    let rounding = cast(s16, how.rounding)
    if not how.isBicubic
    {
        let source = reference.locate(x, y, Size + 1, height + 1, step, scratch, ref stride)
        let right  = Math.Simd.splatWide(cast(s16, fractionX))
        let left   = Math.Simd.splatWide(cast(s16, 4 - fractionX))
        let below  = Math.Simd.splatWide(cast(s16, fractionY))
        let above  = Math.Simd.splatWide(cast(s16, 4 - fractionY))
        let bias   = Math.Simd.splatWide(8 - rounding)
        var line   = loadWords!{Size}(source, 0) * left + loadWords!{Size}(source, 1) * right
        for row in rows
        {
            let next = loadWords!{Size}(source, (row + 1) * stride) * left + loadWords!{Size}(source, (row + 1) * stride + 1) * right
            writeLine!{Size, Blend}(destination, row * destinationStride, Math.Simd.packUnsigned((line * above + next * below + bias) >> 4_u32))
            line = next
        }

        return
    }

    let around = reference.locate(x - 1, y - step, Size + 3, height + 3, step, scratch, ref stride)
    let source = stride + 1     // The first sample of the block in `around`.
    if not fractionY
    {
        let isHalf = fractionX == 2
        let bias   = (isHalf ? 8_s16 : 32_s16) - rounding
        for row in rows
        {
            let line = filterLine!{Size}(around, source + row * stride, 1, Taps[fractionX - 1], bias, isHalf ? 4 : 6)
            writeLine!{Size, Blend}(destination, row * destinationStride, Math.Simd.packUnsigned(line))
        }

        return
    }

    let isHalfDown = fractionY == 2
    if not fractionX
    {
        let bias = (isHalfDown ? 7_s16 : 31_s16) + rounding
        for row in rows
        {
            let line = filterLine!{Size}(around, source + row * stride, stride, Taps[fractionY - 1], bias, isHalfDown ? 4 : 6)
            writeLine!{Size, Blend}(destination, row * destinationStride, Math.Simd.packUnsigned(line))
        }

        return
    }

    // The lines are filtered down first. The sums across can pass the range of a word, which taking
    // the middle of that range away avoids.
    const Middle = 128_s16
    let isHalfAcross = fractionX == 2
    let shift        = isHalfDown and isHalfAcross ? 1_u32 : (isHalfDown or isHalfAcross ? 3_u32 : 5_u32)
    let bias         = cast(s16, (1_s32 << (shift - 1)) - 1) + rounding
    let taps         = Taps[fractionX - 1]
    var words: [32] s16
    for row in rows
    {
        let line = source + row * stride
        Slice.storeAt(words, 0, filterLine!{Size}(around, line - 1, stride, Taps[fractionY - 1], bias, shift))
        Slice.storeAt(words, 3, filterLine!{Size}(around, line + 2, stride, Taps[fractionY - 1], bias, shift))
        var sum = Math.Simd.splatWide(cast(s16, 64 - rounding - Middle * 128))
        sum += Slice.loadAt!{Math.Simd.S16x16}(words, 1) * Math.Simd.splatWide(taps[1])
        sum += Slice.loadAt!{Math.Simd.S16x16}(words, 2) * Math.Simd.splatWide(taps[2])
        sum += Slice.loadAt!{Math.Simd.S16x16}(words, 0) * Math.Simd.splatWide(taps[0])
        sum += Slice.loadAt!{Math.Simd.S16x16}(words, 3) * Math.Simd.splatWide(taps[3])
        writeLine!{Size, Blend}(destination, row * destinationStride, Math.Simd.packUnsigned((sum >> 7_u32) + Math.Simd.splatWide(Middle)))
    }
}
