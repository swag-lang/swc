#global namespace Pdf

using Core, Core.Errors, Core.Math, Pixel

// Decoding of image XObjects and inline images.
//
// Every sample representation a PDF may use for a raster - one to sixteen bits per
// component, indexed palettes, device and calibrated color spaces, decode arrays, stencil
// and soft masks - is expanded here into a Pixel image. Only the self-contained image
// codecs are delegated, and only to Pixel's own decoders.

// The families a color space reduces to once its calibration is applied.
enum ImageSpaceKind
{
    Gray
    Rgb
    Cmyk
    Lab
    Indexed
    Subtractive     // Separation and DeviceN tint spaces.
}

struct ImageSpace
{
    kind:              ImageSpaceKind = ImageSpaceKind.Gray
    components:        u32            = 1
    baseKind:          ImageSpaceKind = ImageSpaceKind.Rgb
    baseComponents:    u32            = 3
    palette:           Array!{u8}
    hival:             u32
    indexedDeviceBase: bool
    range:             [4] f32        = [-100, 100, -100, 100]
    tintFunction:      u32            = InvalidNode
    paintTintFunction: u32            = InvalidNode

    // The space could not be reduced to a color — a pattern, or an unresolvable name. A mark
    // painted with it is dropped rather than painted in a color the stream never asked for:
    // a gradient-filled chart region must not become an opaque black rectangle.
    unsupported: bool
}

private const GrayExpand0 = cast(Math.Simd.U8x16, [0_u8, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5])
private const GrayExpand1 = cast(Math.Simd.U8x16, [5_u8, 5, 6, 6, 6, 7, 7, 7, 8, 8, 8, 9, 9, 9, 10, 10])
private const GrayExpand2 = cast(Math.Simd.U8x16, [10_u8, 11, 11, 11, 12, 12, 12, 13, 13, 13, 14, 14, 14, 15, 15, 15])
private const CmykGather  = cast(Math.Simd.U8x16, [0_u8, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 0x80, 0x80, 0x80, 0x80])
private const CmykSpreadK = cast(Math.Simd.U8x16, [3_u8, 3, 3, 7, 7, 7, 11, 11, 11, 15, 15, 15, 0x80, 0x80, 0x80, 0x80])
private const RgbToRgba   = cast(Math.Simd.U8x16, [0_u8, 1, 2, 0x80, 3, 4, 5, 0x80, 6, 7, 8, 0x80, 9, 10, 11, 0x80])
private const BgrToRgba   = cast(Math.Simd.U8x16, [2_u8, 1, 0, 0x80, 5, 4, 3, 0x80, 8, 7, 6, 0x80, 11, 10, 9, 0x80])
private const RgbaAlpha   = cast(Math.Simd.U8x16, [0x80_u8, 0x80, 0x80, 0, 0x80, 0x80, 0x80, 1, 0x80, 0x80, 0x80, 2, 0x80, 0x80, 0x80, 3])
private const MaskBits    = cast(Math.Simd.U8x16, [128_u8, 64, 32, 16, 8, 4, 2, 1, 0, 0, 0, 0, 0, 0, 0, 0])

internal func expandGray8(destination: [*] u8, source: [*] const u8, count: u64)
{
    var src  = source
    var dst  = destination
    var left = count
    while left >= #sizeof(Math.Simd.U8x16)
    {
        let values = Math.Simd.load(src)
        Math.Simd.store(dst, Math.Simd.shuffle(values, GrayExpand0))
        Math.Simd.store(dst + 16, Math.Simd.shuffle(values, GrayExpand1))
        Math.Simd.store(dst + 32, Math.Simd.shuffle(values, GrayExpand2))
        src  += 16
        dst  += 48
        left -= 16
    }

    while left
    {
        dst[0], dst[1], dst[2] = deref src
        src  += 1
        dst  += 3
        left -= 1
    }
}

// PDF sixteen-bit samples are big endian. Quantization rounds each 16-bit word to the
// nearest multiple of 257, then keeps its eight-bit quotient.
internal func quantizeSamples16(destination: [*] u8, source: [*] const u8, count: u64)
{
    #[Swag.Inline]
    func quantize8(src: [*] const u8)->Math.Simd.S16x8
    {
        let word  = cast #bit(Math.Simd.U16x8, Math.Simd.load(src))
        let high  = cast #bit(Math.Simd.S16x8, word & 255_u16)
        let low   = cast #bit(Math.Simd.S16x8, word >> 8)
        let delta = low - high

        // The word equals high * 257 + delta. Each comparison yields zero
        // or all ones, so subtracting the upper mask adds one to the result.
        let above = cast #bit(Math.Simd.S16x8, delta > Math.Simd.splat(128_s16))
        let below = cast #bit(Math.Simd.S16x8, delta < Math.Simd.splat(-128_s16))
        return high - above + below
    }

    var src  = source
    var dst  = destination
    var left = count
    while left >= 16
    {
        Math.Simd.store(dst, Math.Simd.packUnsigned(quantize8(src), quantize8(src + 16)))
        src  += 32
        dst  += 16
        left -= 16
    }

    while left
    {
        let value = (cast(u32, src[0]) << 8) | src[1]
        deref dst = cast(u8, (value + 128) / 257)
        src       += 2
        dst       += 1
        left      -= 1
    }
}

private func buildGrayExpansionTable!{Bits: u64}()->[256] u32
{
    const Samples = 8 / Bits
    const Maximum = (1_u64 << Bits) - 1
    var result: #returntype
    for value in 256
    {
        for channel in Samples
        {
            let sample = (value >> (8 - Bits * (channel + 1))) & Maximum
            result[value] |= cast(u32, sample * 255 / Maximum) << (channel * 8)
        }
    }

    return result
}

private const GrayExpansion2 = #run buildGrayExpansionTable!{2}()
private const GrayExpansion4 = #run buildGrayExpansionTable!{4}()

// Expand each packed byte to gray samples, leaving row padding out of the result.
private func expandPackedGray!{Bits: u64}(destination: [*] u8, packed: [*] const u8, width, height, rowBytes: u64, inverted: bool)
{
    const Samples = 8 / Bits
    let mask = inverted ? 255_u8 : 0_u8
    let full = width / Samples
    let tail = width % Samples
    for y in height
    {
        let source = packed + y * rowBytes
        let target = destination + y * width
        for x in full
        {
            #static if Bits == 2
            {
                cast([*] u32, target)[x] = Math.nativeToLittleEndian(GrayExpansion2[source[x] ^ mask])
            }
            else
            {
                cast([*] u16, target)[x] = Math.nativeToLittleEndian(cast(u16, GrayExpansion4[source[x] ^ mask]))
            }
        }

        if tail
        {
            let colors = Bits == 2 ? GrayExpansion2[source[full] ^ mask] : GrayExpansion4[source[full] ^ mask]
            for i in tail
            {
                target[full * Samples + i] = cast(u8, (colors >> (i * 8)) & 255)
            }
        }
    }
}

internal func expandCmyk8(destination: [*] u8, source: [*] const u8, count: u64)
{
    var src  = source
    var dst  = destination
    var left = count
    while left >= 4
    {
        let values = Math.Simd.load(src)
        let cmy    = Math.Simd.shuffle(values, CmykGather)
        let k      = Math.Simd.shuffle(values, CmykSpreadK)
        let rgb    = Math.Simd.splat(255_u8) - Math.Simd.addSaturating(cmy, k)
        Math.Simd.storeLow8(dst, rgb)
        cast([*] u32, (dst + 8))[0] = cast #bit(Math.Simd.U32x4, rgb)[2]
        src  += 16
        dst  += 12
        left -= 4
    }

    var target: [3] u8
    while left
    {
        cmykToRgb(cast(f32, src[0]) / 255.0, cast(f32, src[1]) / 255.0, cast(f32, src[2]) / 255.0, cast(f32, src[3]) / 255.0, target)
        dst[0] = target[0]
        dst[1] = target[1]
        dst[2] = target[2]
        src    += 4
        dst    += 3
        left   -= 1
    }
}

private func invertSamples8(destination: [*] u8, source: [*] const u8, count: u64)
{
    var src  = source
    var dst  = destination
    var left = count
    let full = Math.Simd.splat(255_u8)
    while left >= 16
    {
        Math.Simd.store(dst, full - Math.Simd.load(src))
        src  += 16
        dst  += 16
        left -= 16
    }

    while left
    {
        deref dst = 255 - deref src
        src       += 1
        dst       += 1
        left      -= 1
    }
}

private func expandMask1!{Inverted: bool}(destination: [*] u8, source: [*] const u8, width, height, rowBytes: u64)
{
    for y in height
    {
        var dst  = destination + y * width
        var src  = source + y * rowBytes
        var left = width
        while left >= 8
        {
            let bits = Math.Simd.splat(deref src)
            #static if Inverted
            {
                Math.Simd.storeLow8(dst, (bits & MaskBits) == Math.Simd.splat(0_u8))
            }
            else
            {
                // Each low lane masks one bit, so equality tests whether that bit is set.
                Math.Simd.storeLow8(dst, (bits & MaskBits) == MaskBits)
            }

            src  += 1
            dst  += 8
            left -= 8
        }

        if left
        {
            let bits = deref src
            var bit  = 7_u32
            while left
            {
                #static if Inverted
                {
                    deref dst = bits & (1 << bit) == 0 ? 255 : 0
                }
                else
                {
                    deref dst = bits & (1 << bit) != 0 ? 255 : 0
                }

                dst  += 1
                bit  -= 1
                left -= 1
            }
        }
    }
}

private func colorKey8(destination: [*] u8, source: [*] const u8, count: u64, lower, upper: s64)
{
    if lower > 255 or upper < 0 or lower > upper
    {
        Memory.set(destination, 255, count)
        return
    }

    let low        = cast(u8, Math.max(lower, 0))
    let high       = cast(u8, Math.min(upper, 255))
    let lowVector  = Math.Simd.splat(low)
    let highVector = Math.Simd.splat(high)
    let zero       = Math.Simd.splat(0_u8)
    let full       = Math.Simd.splat(255_u8)
    var src        = source
    var dst        = destination
    var left       = count
    while left >= 16
    {
        let values  = Math.Simd.load(src)
        let outside = Math.Simd.subSaturating(lowVector, values) | Math.Simd.subSaturating(values, highVector)
        Math.Simd.store(dst, (outside == zero) ^ full)
        src  += 16
        dst  += 16
        left -= 16
    }

    while left
    {
        deref dst = deref src >= low and deref src <= high ? 0 : 255
        src       += 1
        dst       += 1
        left      -= 1
    }
}

private func colorKey1(destination: [*] u8, source: [*] const u8, width, height, rowBytes: u64, lower, upper: s64)
{
    let zero = lower <= 0 and upper >= 0
    let one  = lower <= 1 and upper >= 1
    if zero == one
    {
        Memory.set(destination, zero ? 0_u8 : 255_u8, width * height)
    }
    else if zero
    {
        expandMask1!{false}(destination, source, width, height, rowBytes)
    }
    else
    {
        expandMask1!{true}(destination, source, width, height, rowBytes)
    }
}

private func colorKeyPackedGray!{Bits: u64}(destination: [*] u8, source: [*] const u8, width, height, rowBytes: u64, lower, upper: s64)
{
    const Samples = 8 / Bits
    const Maximum = cast(s64, (1_u64 << Bits) - 1)
    if lower > Maximum or upper < 0 or lower > upper
    {
        Memory.set(destination, 255, width * height)
        return
    }

    if lower <= 0 and upper >= Maximum
    {
        Memory.set(destination, 0, width * height)
        return
    }

    var table: [256] u32
    for value in table.count
    {
        for lane in Samples
        {
            let sample = cast(s64, (value >> (8 - Bits * (lane + 1))) & cast(u64, Maximum))
            if sample < lower or sample > upper
            {
                table[value] |= 255_u32 << (lane * 8)
            }
        }
    }

    let full = width / Samples
    let tail = width % Samples
    for y in height
    {
        let src = source + y * rowBytes
        let dst = destination + y * width
        for x in full
        {
            let opacity = table[src[x]]
            #static if Bits == 2
            {
                cast([*] u32, dst)[x] = Math.nativeToLittleEndian(opacity)
            }
            else
            {
                cast([*] u16, dst)[x] = Math.nativeToLittleEndian(cast(u16, opacity))
            }
        }

        if tail
        {
            let opacity = table[src[full]]
            for i in tail
            {
                dst[full * Samples + i] = cast(u8, (opacity >> (i * 8)) & 255)
            }
        }
    }
}

private func colorKey16(destination: [*] u8, source: [*] const u8, count: u64, lower, upper: s64)
{
    using Math.Simd
    if lower > 65535 or upper < 0 or lower > upper
    {
        Memory.set(destination, 255, count)
        return
    }

    if lower <= 0 and upper >= 65535
    {
        Memory.set(destination, 0, count)
        return
    }

    let low        = cast(u16, Math.max(lower, 0))
    let high       = cast(u16, Math.min(upper, 65535))
    let lowVector  = splat(low)
    let highVector = splat(high)
    var src        = cast([*] const u16, source)
    var dst        = destination
    var left       = count
    while left >= 8
    {
        let samples = Math.bigEndianToNative(load(src))
        let outside = subSaturating(lowVector, samples) | subSaturating(samples, highVector)
        let opaque  = cast #bit(S16x8, (outside != splat(0_u16)) >> 8)
        storeLow8(dst, packUnsigned(opaque, opaque))
        src  += 8
        dst  += 8
        left -= 8
    }

    while left
    {
        let sample = Math.bigEndianToNative(deref src)
        deref dst = sample >= low and sample <= high ? 0 : 255
        src       += 1
        dst       += 1
        left      -= 1
    }
}

private struct RgbColorKey8
{
    minimum: u32
    maximum: u32
}

private impl RgbColorKey8
{
    mtd const opacity(r, g, b: u8)->u8
    {
        let lower   = cast([*] const u8, ref .minimum)
        let upper   = cast([*] const u8, ref .maximum)
        let matches = lower[3] == 0 and
                      r >= lower[0] and
                      r <= upper[0] and
                      g >= lower[1] and
                      g <= upper[1] and
                      b >= lower[2] and
                      b <= upper[2]
        return matches ? 0 : 255
    }
}

private func packedRgbColorKey8(bounds: [..] const s64)->RgbColorKey8
{
    var result: #returntype
    for channel in 3
    {
        let low  = bounds[channel * 2]
        let high = bounds[channel * 2 + 1]
        if low > 255 or high < 0 or low > high
        {
            // Every packed source lane has a zero fourth byte. Set its lower bound above zero
            // when no possible pixel can match the key.
            result.minimum |= 0xFF00_0000_u32
            break
        }

        result.minimum |= cast(u32, Math.max(low, 0)) << (channel * 8)
        result.maximum |= cast(u32, Math.min(high, 255)) << (channel * 8)
    }

    return result
}

private func opaqueRgbKey8(samples, low, high: Math.Simd.U8x16)->Math.Simd.U32x4
{
    using Math.Simd
    let outside = subSaturating(low, samples) | subSaturating(samples, high)
    return cast #bit(U32x4, outside) != splat(0_u32)
}

private func colorKeyRgb8(destination: [*] u8, source: [*] const u8, count: u64, key: *const RgbColorKey8)
{
    using Math.Simd
    const Colors = cast(U8x16, [0_u8, 4, 8, 12, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
    let low  = cast #bit(U8x16, splat(key.minimum))
    let high = cast #bit(U8x16, splat(key.maximum))
    var src  = source
    var dst  = destination
    var left = count
    while left >= 6
    {
        let pixels = shuffle(load(src), RgbToRgba)
        let opaque = cast #bit(U8x16, opaqueRgbKey8(pixels, low, high))
        storeLow4(dst, shuffle(opaque, Colors))
        src  += 12
        dst  += 4
        left -= 4
    }

    while left
    {
        deref dst = key.opacity(src[0], src[1], src[2])
        src       += 3
        dst       += 1
        left      -= 1
    }
}

private func colorKeyCmyk8(destination: [*] u8, source: [*] const u8, count: u64, bounds: [..] const s64)
{
    using Math.Simd
    var lower, upper: [4] u8
    for channel in 4
    {
        let low  = bounds[channel * 2]
        let high = bounds[channel * 2 + 1]
        if low > 255 or high < 0 or low > high
        {
            Memory.set(destination, 255, count)
            return
        }

        lower[channel] = cast(u8, Math.max(low, 0))
        upper[channel] = cast(u8, Math.min(high, 255))
    }

    const Alpha = cast(U8x16, [0_u8, 4, 8, 12, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
    let low = cast(U8x16, [
        lower[0], lower[1], lower[2], lower[3], lower[0], lower[1], lower[2], lower[3],
        lower[0], lower[1], lower[2], lower[3], lower[0], lower[1], lower[2], lower[3]])
    let high = cast(U8x16, [
        upper[0], upper[1], upper[2], upper[3], upper[0], upper[1], upper[2], upper[3],
        upper[0], upper[1], upper[2], upper[3], upper[0], upper[1], upper[2], upper[3]])
    var src  = source
    var dst  = destination
    var left = count
    while left >= 4
    {
        let samples = load(src)
        let outside = subSaturating(low, samples) | subSaturating(samples, high)
        let opaque  = cast #bit(U32x4, outside) != splat(0_u32)
        storeLow4(dst, shuffle(cast #bit(U8x16, opaque), Alpha))
        src  += 16
        dst  += 4
        left -= 4
    }

    while left
    {
        var matches = true
        for channel in 4
        {
            let sample = src[channel]
            if sample < lower[channel] or sample > upper[channel]
            {
                matches = false
                break
            }
        }

        deref dst = matches ? 0 : 255
        src       += 4
        dst       += 1
        left      -= 1
    }
}

internal func colorKeyRgb16(destination: [*] u8, source: [*] const u8, count: u64, bounds: [..] const s64)
{
    using Math.Simd

    const Samples = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 0x80, 0x80, 7, 6, 9, 8, 11, 10, 0x80, 0x80])
    const Opacity = cast(U8x16, [0_u8, 8, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
    var lowerBounds, upperBounds: [8] u16
    for channel in 3
    {
        let low  = bounds[channel * 2]
        let high = bounds[channel * 2 + 1]
        if low > 65535 or high < 0 or low > high
        {
            Memory.set(destination, 255, count)
            return
        }

        lowerBounds[channel], lowerBounds[channel + 4] = cast(u16, Math.max(low, 0))
        upperBounds[channel], upperBounds[channel + 4] = cast(u16, Math.min(high, 65535))
    }

    let low  = cast(U16x8, lowerBounds)
    let high = cast(U16x8, upperBounds)
    var src  = source
    var dst  = destination
    var left = count

    // Each load contains twelve bytes for two pixels and four bytes from the next pixel.
    while left >= 3
    {
        let pixels  = cast #bit(U16x8, shuffle(load(src), Samples))
        let outside = subSaturating(low, pixels) | subSaturating(pixels, high)
        let opaque  = cast #bit(U64x2, outside) != splat(0_u64)
        let bytes   = shuffle(cast #bit(U8x16, opaque), Opacity)
        cast([*] u16, dst)[0] = cast #bit(U16x8, bytes)[0]
        src  += 12
        dst  += 2
        left -= 2
    }

    while left
    {
        let words   = cast([*] const u16, src)
        var matches = true
        for channel in 3
        {
            let value = Math.bigEndianToNative(words[channel])
            if value < lowerBounds[channel] or value > upperBounds[channel]
            {
                matches = false
                break
            }
        }

        deref dst = matches ? 0 : 255
        src       += 6
        dst       += 1
        left      -= 1
    }
}

private func composeRgba8!{SwapRedBlue: bool}(destination: [*] u8, colors, alpha: [*] const u8, count: u64)
{
    const Channels = SwapRedBlue ? BgrToRgba : RgbToRgba
    var dst  = destination
    var rgb  = colors
    var mask = alpha
    var left = count

    // A sixteen-byte RGB load needs at least six pixels remaining in this row.
    while left >= 6
    {
        let packedRgb  = Math.Simd.shuffle(Math.Simd.load(rgb), Channels)
        let packedMask = cast #bit(Math.Simd.U8x16, Math.Simd.splat(cast([*] const u32, mask)[0]))
        Math.Simd.store(dst, packedRgb | Math.Simd.shuffle(packedMask, RgbaAlpha))
        rgb  += 12
        mask += 4
        dst  += 16
        left -= 4
    }

    while left
    {
        dst[0] = rgb[SwapRedBlue ? 2 : 0]
        dst[1] = rgb[1]
        dst[2] = rgb[SwapRedBlue ? 0 : 2]
        dst[3] = mask[0]
        rgb    += 3
        mask   += 1
        dst    += 4
        left   -= 1
    }
}

private func composeGrayRgba8(destination: [*] u8, gray, alpha: [*] const u8, count: u64)
{
    using Math.Simd
    const Gray = cast(U8x16, [0_u8, 0, 0, 0x80, 1, 1, 1, 0x80, 2, 2, 2, 0x80, 3, 3, 3, 0x80])
    var dst    = destination
    var colors = gray
    var mask   = alpha
    var left   = count
    while left >= 4
    {
        let values   = cast #bit(U8x16, splat(cast([*] const u32, colors)[0]))
        let coverage = cast #bit(U8x16, splat(cast([*] const u32, mask)[0]))
        store(dst, shuffle(values, Gray) | shuffle(coverage, RgbaAlpha))
        colors += 4
        mask   += 4
        dst    += 16
        left   -= 4
    }

    while left
    {
        let rgb = cast(u32, deref colors) * 0x0001_0101_u32
        cast([*] u32, dst)[0] = rgb | (cast(u32, deref mask) << 24)
        colors += 1
        mask   += 1
        dst    += 4
        left   -= 1
    }
}

private func composeStencil8(destination: [*] u8, alpha: [*] const u8, count: u64, color: u32)
{
    var dst  = destination
    var mask = alpha
    var left = count
    let rgb  = cast #bit(Math.Simd.U8x16, Math.Simd.splat(color))
    while left >= 4
    {
        let packedMask = cast #bit(Math.Simd.U8x16, Math.Simd.splat(cast([*] const u32, mask)[0]))
        Math.Simd.store(dst, rgb | Math.Simd.shuffle(packedMask, RgbaAlpha))
        mask += 4
        dst  += 16
        left -= 4
    }

    while left
    {
        cast([*] u32, dst)[0] = color | (cast(u32, mask[0]) << 24)
        mask += 1
        dst  += 4
        left -= 1
    }
}

// One decoded raster before it becomes a Pixel image.
internal struct SamplePlane
{
    colors:        Array!{u8}     // Gray or packed RGB bytes, top row first.
    alpha:         Array!{u8}     // Empty when fully opaque, one byte per pixel otherwise.
    grayscale:     bool
    alphaBottomUp: bool
    width:         s32
    height:        s32
}

private impl SamplePlane
{
    mtd const alphaRow(y: u64)->[*] const u8
    {
        let row = .alphaBottomUp ? cast(u64, .height) - y - 1 : y
        return .alpha.storage() + row * cast(u64, .width)
    }
}

func componentByte(value: f32)->u8 => cast(u8, Math.clamp(Math.round(value * 255.0), 0, 255))

// Normalize each possible sample once for an image with a custom Decode range.
private func buildSampleDecodeTable!{Entries: u64}(low, high: f32)->[Entries] u8
{
    var result: #returntype
    let range   = high - low
    let maximum = cast(f32, Entries - 1)
    for i in Entries
    {
        result[i] = componentByte(low + cast(f32, i) * range / maximum)
    }

    return result
}

// Map the samples of each possible input byte, then copy full or partial groups.
private func expandMappedGray!{Bits: u64}(destination: [*] u8, packed: [*] const u8, width, height, rowBytes: u64, low, high: f32)
{
    const Samples = 8 / Bits
    const Levels  = 1_u64 << Bits
    let levels = buildSampleDecodeTable!{Levels}(low, high)
    var groups: [256] u64
    for value in 256
    {
        for lane in Samples
        {
            let sample = (value >> (8 - Bits * (lane + 1))) & (Levels - 1)
            groups[value] |= cast(u64, levels[sample]) << (8 * lane)
        }
    }

    let full = width / Samples
    let tail = width % Samples
    for y in height
    {
        let source = packed + y * rowBytes
        let target = destination + y * width
        for x in full
        {
            let samples = groups[source[x]]
            #static switch Bits
            {
            case 1: cast([*] u64, target)[x] = Math.nativeToLittleEndian(samples)
            case 2: cast([*] u32, target)[x] = Math.nativeToLittleEndian(cast(u32, samples))
            case 4: cast([*] u16, target)[x] = Math.nativeToLittleEndian(cast(u16, samples))
            }
        }

        if tail
        {
            let samples = groups[source[full]]
            for lane in tail
            {
                target[full * Samples + lane] = cast(u8, (samples >> (8 * lane)) & 255)
            }
        }
    }
}

private func remapDeviceSamples8!{Channels: u64}(target: [..] u8, source: [..] const u8, low, high: [..] const f32)
{
    #static if Channels == 1
    {
        let level = buildSampleDecodeTable!{256}(low[0], high[0])
        for i in source.count
        {
            target[i] = level[source[i]]
        }
    }
    else
    {
        let red    = buildSampleDecodeTable!{256}(low[0], high[0])
        let green  = buildSampleDecodeTable!{256}(low[1], high[1])
        let blue   = buildSampleDecodeTable!{256}(low[2], high[2])
        var input  = source.buffer
        var output = target.buffer
        for _ in source.count / 3
        {
            output[0] = red[input[0]]
            output[1] = green[input[1]]
            output[2] = blue[input[2]]
            input     += 3
            output    += 3
        }
    }
}

private func remapGray16(target: [*] u8, source: [*] const u8, count: u64, low, high: f32)
{
    let level = buildSampleDecodeTable!{65536}(low, high)
    let words = cast([*] const u16, source)
    for i in count
    {
        target[i] = level[Math.bigEndianToNative(words[i])]
    }
}

private func remapRgb16(target: [*] u8, source: [*] const u8, count: u64, low, high: [..] const f32)
{
    let red    = buildSampleDecodeTable!{65536}(low[0], high[0])
    let green  = buildSampleDecodeTable!{65536}(low[1], high[1])
    let blue   = buildSampleDecodeTable!{65536}(low[2], high[2])
    var input  = cast([*] const u16, source)
    var output = target
    for _ in count
    {
        output[0] = red[Math.bigEndianToNative(input[0])]
        output[1] = green[Math.bigEndianToNative(input[1])]
        output[2] = blue[Math.bigEndianToNative(input[2])]
        input     += 3
        output    += 3
    }
}

func grayColor(value: f64)->Color
{
    let level = componentByte(cast(f32, value))
    return Color.fromRgb(level, level, level)
}

func rgbColor(r, g, b: f64)->Color => Color.fromRgb(componentByte(cast(f32, r)), componentByte(cast(f32, g)), componentByte(cast(f32, b)))

func cmykColor(c, m, y, k: f64)->Color
{
    var target: [3] u8
    cmykToRgb(cast(f32, c), cast(f32, m), cast(f32, y), cast(f32, k), target)
    return Color.fromRgb(target[0], target[1], target[2])
}

// Returns the color space a device operator such as `rg` or `k` selects.
func deviceSpace(kind: ImageSpaceKind, components: u32)->ImageSpace
{
    var result: #returntype
    result.kind       = kind
    result.components = components
    return result
}

// Returns the color a space starts at when it becomes current.
func initialSpaceColor(space: *const ImageSpace, parser: maybe *PdfParser = null)->Color
    where ends parser
{
    let count = Math.min(space.components, 8_u32)
    var values: [8] f32
    if space.kind == .Subtractive
    {
        for i in count
        {
            values[i] = 1
        }
    }
    else if space.kind == .Cmyk and count == 4
    {
        values[3] = 1
    }

    return spaceColor(space, values[0 until count], parser)
}

// Turns the operands of `sc` or `scn` into a color.
//
// An operator may carry fewer operands than its space declares; the missing ones stay at zero
// instead of reading whatever the previous color left behind.
func spaceColor(space: *const ImageSpace, values: [..] const f32, parser: maybe *PdfParser = null)->Color
    where ends parser
{
    var operands: [8] f32
    for i in Math.min(values.count, 8_u64)
    {
        operands[i] = values[i]
    }

    if parser and space.paintTintFunction != InvalidNode
    {
        var components: [4] f64
        if sampledPaintTint(parser, space.paintTintFunction, operands[0], components)
        {
            return cmykColor(components[0], components[1], components[2], components[3])
        }
    }

    var target: [3] u8
    if space.kind != .Indexed
    {
        writeColor(space.kind, space.components, operands, target)
        return Color.fromRgb(target[0], target[1], target[2])
    }

    if not values.count or not space.palette.count
    {
        return Color.fromArgb(Argb.Black)
    }

    let index = cast(u64, Math.clamp(Math.round(operands[0]), 0, space.hival))
    let entry = index * cast(u64, space.baseComponents)
    var base: [8] f32
    for i in Math.min(space.baseComponents, 8_u32)
    {
        base[i] = cast(f32, space.palette[entry + i]) / 255.0
    }

    writeColor(space.baseKind, space.baseComponents, base, target)
    return Color.fromRgb(target[0], target[1], target[2])
}

// Returns one sample of a row, whatever the declared bit depth.
private func sampleAt(data: [..] const u8, rowBase: u64, index: u64, bits: u32)->u32
{
    switch bits
    {
    case 8:
        return data[rowBase + index]

    case 16:
        let offset = rowBase + index * 2
        return cast(u32, data[offset]) << 8 | data[offset + 1]
    }

    let bit   = index * bits
    let byte  = data[rowBase + bit / 8]
    let shift = 8 - bits - cast(u32, (bit % 8))
    return (cast(u32, byte) >> shift) & ((1_u32 << bits) - 1)
}

// Reduces a color space named by a `cs`, `CS`, or `/ColorSpace` entry.
//
// A name that is not a device space is defined by the resource dictionary in force, which is
// why the content stream cannot resolve one on its own.
func resolveNamedColorSpace(parser: *PdfParser, name: string, resourcesId: u32, depth: u32, forPaint = false)->ImageSpace fail
    where ends parser
{
    switch name
    {
    case "DeviceGray", "G", "CalGray": return deviceSpace(.Gray, 1)
    case "DeviceRGB", "RGB", "CalRGB": return deviceSpace(.Rgb, 3)
    case "DeviceCMYK", "CMYK":         return deviceSpace(.Cmyk, 4)
    case "Pattern": fail UnsupportedFormatError{"PDF pattern color spaces are not supported"}
    }

    let named = parser.dictRaw(parser.dict(resourcesId, "ColorSpace"), name)
    if named == InvalidNode
    {
        fail UnsupportedFormatError{"PDF color space is not supported"}
    }

    return try resolveImageSpace(parser, named, resourcesId, depth + 1, forPaint)
}

// Reduces a color space object, however it is spelled, to the family and component count
// the sample decoder and the color operators both work from.
func resolveImageSpace(parser: *PdfParser, spaceRaw, resourcesId: u32, depth: u32, forPaint = false)->ImageSpace fail
    where ends parser
{
    var result: #returntype
    if depth >= 8
    {
        fail UnsupportedFormatError{"PDF color space nesting exceeds the supported depth"}
    }

    let spaceId = parser.resolve(spaceRaw)
    if spaceId == InvalidNode
    {
        result.kind       = .Rgb
        result.components = 3
        return result
    }

    if parser.nodes[spaceId].kind == .Name
    {
        return try resolveNamedColorSpace(parser, parser.nodes[spaceId].text.toString(), resourcesId, depth, forPaint)
    }

    if parser.nodes[spaceId].kind != .Array or not parser.nodes[spaceId].values.count
    {
        fail UnsupportedFormatError{"PDF image color space is not supported"}
    }

    let values = parser.nodes[spaceId].values
    let family = parser.name(values[0])
    switch family
    {
    case "ICCBased":

        // The profile itself is not applied; the component count decides the family.
        let stream = values.count > 1 ? parser.resolve(values[1]) : InvalidNode
        let count  = parser.integer(parser.dict(stream, "N"), 3)
        switch count
        {
        case 1:
            result.kind       = .Gray
            result.components = 1

        case 4:
            result.kind       = .Cmyk
            result.components = 4

        default:
            result.kind       = .Rgb
            result.components = 3
        }

        return result

    case "CalRGB":
        result.kind       = .Rgb
        result.components = 3
        return result

    case "CalGray":
        result.kind       = .Gray
        result.components = 1
        return result

    case "Lab":
        result.kind       = .Lab
        result.components = 3
        let parameters = values.count > 1 ? parser.resolve(values[1]) : InvalidNode
        let rangeId    = parser.dict(parameters, "Range")
        if rangeId != InvalidNode and
           parser.nodes[rangeId].kind == .Array and
           parser.nodes[rangeId].values.count >= 4
        {
            for i in 4_u64
            {
                result.range[i] = cast(f32, parser.number(parser.nodes[rangeId].values[i]))
            }
        }

        return result

    case "Indexed", "I":
        if values.count < 4
        {
            fail InvalidFormatError{"PDF indexed color space is incomplete"}
        }

        let baseName = parser.name(values[1])
        result.indexedDeviceBase = baseName == "DeviceGray" or baseName == "DeviceRGB" or baseName == "DeviceCMYK"
        let base = #move try resolveImageSpace(parser, values[1], resourcesId, depth + 1)
        if base.kind == .Indexed
        {
            fail InvalidFormatError{"PDF indexed color space cannot index another one"}
        }

        let hival = parser.integer(values[2])
        if hival < 0 or hival > 255
        {
            fail InvalidFormatError{"PDF indexed color space has an invalid high value"}
        }

        result.kind           = .Indexed
        result.components     = 1
        result.baseKind       = base.kind
        result.baseComponents = base.components
        result.range          = base.range
        result.hival          = cast(u32, hival)

        let lookup = parser.resolve(values[3])
        if lookup == InvalidNode
        {
            fail InvalidFormatError{"PDF indexed color space has no lookup table"}
        }

        if parser.nodes[lookup].kind == .String
        {
            result.palette = cast([..] const u8, parser.nodes[lookup].text.toString())
        }
        else
        {
            result.palette = #move try parser.decodeStream(lookup)
        }

        let needed = cast(u64, (result.hival + 1)) * cast(u64, base.components)
        if result.palette.count < needed
        {
            fail InvalidFormatError{"PDF indexed color space lookup table is truncated"}
        }

        return result

    case "Separation":
        result.kind       = .Subtractive
        result.components = 1
        if values.count >= 4
        {
            let alternate = parser.name(values[2])
            if alternate == "DeviceRGB" or alternate == "DeviceGray"
            {
                let spaces = parser.dict(resourcesId, "ColorSpace")
                let gray   = alternate == "DeviceGray"
                if parser.dictRaw(spaces, gray ? "DefaultGray" : "DefaultRGB") == InvalidNode
                {
                    result.tintFunction   = parser.resolve(values[3])
                    result.baseKind       = gray ? .Gray : .Rgb
                    result.baseComponents = gray ? 1 : 3
                }
            }
            else if forPaint and
                    alternate == "DeviceCMYK" and
                    parser.dictRaw(parser.dict(resourcesId, "ColorSpace"), "DefaultCMYK") == InvalidNode
            {
                let transform = parser.resolve(values[3])
                if parser.integer(parser.dict(transform, "FunctionType"), -1) == 0
                {
                    result.paintTintFunction = transform
                }
            }
        }

        return result

    case "DeviceN":
        let names = values.count > 1 ? parser.resolve(values[1]) : InvalidNode
        if names == InvalidNode or
           parser.nodes[names].kind != .Array or
           not parser.nodes[names].values.count
        {
            fail InvalidFormatError{"PDF DeviceN color space names no colorants"}
        }

        result.kind       = .Subtractive
        result.components = cast(u32, parser.nodes[names].values.count)
        return result
    }

    fail UnsupportedFormatError{"PDF image color space is not supported"}
}

internal const LabGammaBins = 4096

internal func labGammaByte(value: f32)->u8
{
    let gamma = value <= 0.0031308 ? 12.92 * value : 1.055 * Math.pow(value, 1.0 / 2.4) - 0.055
    return componentByte(gamma)
}

// A bin is narrow enough for the eight-bit sRGB transfer to change by at most one.
// Locate that boundary in f32 order, using the same rounding as the sample converter.
private func buildLabGammaTable()->struct {values: [LabGammaBins] u8, thresholds: [LabGammaBins] f32}
{
    var result: #returntype
    for bin in LabGammaBins
    {
        let start = cast(f32, bin) / LabGammaBins
        let end   = cast(f32, bin + 1) / LabGammaBins
        let value = labGammaByte(start)
        let next  = labGammaByte(end)
        result.values[bin]     = value
        result.thresholds[bin] = 2.0
        if next == value
        {
            continue
        }

        Swag.require(next == value + 1)
        var low  = cast #bit(u32, start)
        var high = cast #bit(u32, end)
        while high - low > 1
        {
            let middle = low + (high - low) / 2
            if labGammaByte(cast #bit(f32, middle)) == value
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        result.thresholds[bin] = cast #bit(f32, high)
    }

    return result
}

internal const LabGamma = #run buildLabGammaTable()

internal func linearSrgbByte(value: f32)->u8
{
    let clamped = Math.clamp(value, 0.0, 1.0)
    let bin     = cast(u64, clamped * LabGammaBins)
    if bin == LabGammaBins
    {
        return 255
    }

    return LabGamma.values[bin] + cast(u8, clamped >= LabGamma.thresholds[bin])
}

// Converts a CIE L*a*b* triple to sRGB, through the D50 white point PDF uses by default.
internal func labToRgb(lightness, a, b: f32, target: [..] u8)
{
    let fy = (lightness + 16.0) / 116.0
    let fx = fy + a / 500.0
    let fz = fy - b / 200.0

    func expand(t: f32)->f32
    {
        const Limit = 6.0_f32 / 29.0
        return t > Limit ? t * t * t : 3.0 * Limit * Limit * (t - 4.0_f32 / 29.0)
    }

    let x = 0.9642 * expand(fx)
    let y = 1.0 * expand(fy)
    let z = 0.8249 * expand(fz)

    target[0] = linearSrgbByte(3.1339 * x - 1.6170 * y - 0.4906 * z)
    target[1] = linearSrgbByte(-0.9785 * x + 1.9160 * y + 0.0333 * z)
    target[2] = linearSrgbByte(0.0720 * x - 0.2290 * y + 1.4057 * z)
}

private func labSampleLevels(low, high: f32)->[256] f32
{
    var result: #returntype
    let range = high - low
    for sample in result.count
    {
        result[sample] = low + cast(f32, sample) * range / 255.0
    }

    return result
}

// A decoded eight-bit triplet selects one value from each Lab sample range.
private func expandLab8(destination: [*] u8, source: [*] const u8, count: u64, low, high: [..] const f32)
{
    let light = labSampleLevels(low[0], high[0])
    let a     = labSampleLevels(low[1], high[1])
    let b     = labSampleLevels(low[2], high[2])
    var src   = source
    var dst   = destination
    for _ in count
    {
        labToRgb(light[src[0]], a[src[1]], b[src[2]], Swag.makeSlice(dst, 3))
        src += 3
        dst += 3
    }
}

internal func cmykToRgb(c, m, y, k: f32, target: [..] u8)
{
    target[0] = componentByte(1.0 - Math.min(1.0, c + k))
    target[1] = componentByte(1.0 - Math.min(1.0, m + k))
    target[2] = componentByte(1.0 - Math.min(1.0, y + k))
}

// Writes one pixel from already normalized components.
//
// `components` always carries the full working set, so a space whose operands were short still
// reads defined zeroes rather than the tail of an earlier color.
private func writeColor(kind: ImageSpaceKind, count: u32, components: [8] const f32, target: [..] u8)
{
    switch kind
    {
    case .Gray:
        target[0] = componentByte(components[0])
        target[1] = target[0]
        target[2] = target[0]

    case .Rgb:
        target[0] = componentByte(components[0])
        target[1] = componentByte(components[1])
        target[2] = componentByte(components[2])

    case .Cmyk:
        cmykToRgb(components[0], components[1], components[2], components[3], target)

    case .Lab:
        labToRgb(components[0], components[1], components[2], target)

    case .Subtractive:

        // Without evaluating the tint transform, the darkest colorant is the best neutral
        // approximation of the painted ink.
        var tint = 0.0_f32
        for i in Math.min(count, 8_u32)
        {
            tint = Math.max(tint, components[i])
        }

        target[0] = componentByte(1.0 - tint)
        target[1] = target[0]
        target[2] = target[0]

    case .Indexed:
        break
    }
}

private func readTintNumbers(parser: *PdfParser, id: u32, target: [..] f64)->bool
{
    if id == InvalidNode or
       parser.nodes[id].kind != .Array or
       parser.nodes[id].values.count != target.count
    {
        return false
    }

    for raw, i in parser.nodes[id].values
    {
        let value = parser.number(raw, Swag.F64.NaN)
        if not Math.isFinite(value)
        {
            return false
        }

        target[i] = value
    }

    return true
}

private func exponentialTintTable(parser: *PdfParser, id, channels: u32, colors: [..] [3] u8, low, high: f32)->bool
{
    let exponent        = parser.number(parser.dict(id, "N"), Swag.F64.NaN)
    let rangeId         = parser.dict(id, "Range")
    let firstId         = parser.dict(id, "C0")
    let lastId          = parser.dict(id, "C1")
    var domain: [2] f64
    var first:  [3] f64
    var last:   [3] f64 = [1, 1, 1]
    var range:  [6] f64 = [0, 1, 0, 1, 0, 1]
    if not Math.isFinite(exponent) or
       exponent <= 0 or
       not readTintNumbers(parser, parser.dict(id, "Domain"), domain) or
       ((channels != 1 or firstId != InvalidNode) and not readTintNumbers(parser, firstId, first[until channels])) or
       ((channels != 1 or lastId != InvalidNode) and not readTintNumbers(parser, lastId, last[until channels])) or
       (rangeId != InvalidNode and not readTintNumbers(parser, rangeId, range[until channels * 2])) or
       domain[0] < 0 or
       domain[1] > 1 or
       domain[0] > domain[1]
    {
        return false
    }

    for channel in channels
    {
        if first[channel] < 0 or
           first[channel] > 1 or
           last[channel] < 0 or
           last[channel] > 1 or
           range[channel * 2] > range[channel * 2 + 1]
        {
            return false
        }
    }

    let maximum = cast(f32, colors.count - 1)
    for sample in colors.count
    {
        let decoded  = low + cast(f32, sample) * (high - low) / maximum
        let tint     = Math.clamp(cast(f64, decoded), domain[0], domain[1])
        let fraction = Math.pow(tint, exponent)
        for channel in channels
        {
            let value = first[channel] + fraction * (last[channel] - first[channel])
            let color = Math.clamp(value, range[channel * 2], range[channel * 2 + 1])
            colors[sample][channel] = componentByte(cast(f32, color))
        }
    }

    return true
}

internal struct SampledTint
{
    size:     u64
    channels: u32
    bits:     u32
    domain:   [2] f64
    encode:   [2] f64
    range:    [8] f64
    decode:   [8] f64
    stored:   [..] const u8 = cast([..] const u8, "")
    inflated: Array!{u8}
}

// Reads a one-input sampled function and keeps its original sample values for interpolation.
private func loadSampledTint(parser: *PdfParser, id, channels: u32, result: *SampledTint)->bool
{
    let tableSize = parser.dict(id, "Size")
    if tableSize == InvalidNode or
       parser.nodes[tableSize].kind != .Array or
       parser.nodes[tableSize].values.count != 1 or
       parser.integer(parser.dict(id, "Order"), 1) != 1
    {
        return false
    }

    let size = parser.integer(parser.nodes[tableSize].values[0])
    let bits = parser.integer(parser.dict(id, "BitsPerSample"))
    if size < 1 or
       size > 4096 or
       (bits != 1 and
        bits != 2 and
        bits != 4 and
        bits != 8 and
        bits != 12 and
        bits != 16 and
        bits != 24 and
        bits != 32)
    {
        return false
    }

    let end      = cast(f64, size - 1)
    let encodeId = parser.dict(id, "Encode")
    let decodeId = parser.dict(id, "Decode")
    result.encode = [0, end]
    if not readTintNumbers(parser, parser.dict(id, "Domain"), result.domain) or
       not readTintNumbers(parser, parser.dict(id, "Range"), result.range[until channels * 2]) or
       (encodeId != InvalidNode and not readTintNumbers(parser, encodeId, result.encode)) or
       result.domain[0] >= result.domain[1] or
       not Math.isFinite(result.domain[1] - result.domain[0]) or
       not Math.isFinite(result.encode[1] - result.encode[0])
    {
        return false
    }

    result.decode = result.range
    if decodeId != InvalidNode and not readTintNumbers(parser, decodeId, result.decode[until channels * 2])
    {
        return false
    }

    for component in channels
    {
        let first = component * 2
        if result.range[first] > result.range[first + 1] or
           not Math.isFinite(result.decode[first + 1] - result.decode[first])
        {
            return false
        }
    }

    let selection = parser.dict(id, "Filter")
    let required  = (cast(u64, size) * channels * cast(u64, bits) + 7) / 8
    let stream    = parser.nodes[id].stream
    if selection != InvalidNode
    {
        let filter = parser.name(selection)
        if (filter != "FlateDecode" and filter != "Fl") or parser.dict(id, "DecodeParms") != InvalidNode
        {
            return false
        }

        // This is a one-dimensional table. Its declaration bounds the inflated stream.
        var zlib: Compress.ZLib
        result.inflated = #move catch zlib.decompress(stream, hintSize: required, maxOutputSize: required) { return false }
        if result.inflated.count != required
        {
            return false
        }
    }
    else
    {
        if stream.count != required
        {
            return false
        }

        result.stored = stream
    }

    result.size     = cast(u64, size)
    result.bits     = cast(u32, bits)
    result.channels = channels
    return true
}

private func sampledTintAt(transform: *const SampledTint, value: f64, output: [..] f64)
{
    let input   = transform.inflated.count ? transform.inflated.toSlice() : transform.stored
    let maximum = cast(f64, (1_u64 << transform.bits) - 1)
    let end     = cast(f64, transform.size - 1)
    let tint    = Math.clamp(value, transform.domain[0], transform.domain[1])
    let weight  = (tint - transform.domain[0]) / (transform.domain[1] - transform.domain[0])
    let indexed = Math.clamp(transform.encode[0] + weight * (transform.encode[1] - transform.encode[0]), 0.0, end)
    let left    = cast(u64, indexed)
    let right   = Math.min(left + 1, transform.size - 1)
    let portion = indexed - cast(f64, left)
    for channel in transform.channels
    {
        let lower      = cast(f64, functionSample(input, left * transform.channels + channel, transform.bits))
        let upper      = cast(f64, functionSample(input, right * transform.channels + channel, transform.bits))
        let normalized = (lower + portion * (upper - lower)) / maximum
        let i          = channel * 2
        let decoded    = transform.decode[i] + normalized * (transform.decode[i + 1] - transform.decode[i])
        output[channel] = Math.clamp(decoded, transform.range[i], transform.range[i + 1])
    }
}

// A color-space resource can be selected repeatedly across the pages of a document.
// Cache a small number of its sampled vector transforms, including unreadable ones.
private func sampledPaintTint(parser: *PdfParser, id: u32, tint: f32, components: [..] f64)->bool
{
    if not Math.isFinite(tint)
    {
        return false
    }

    var local:     SampledTint
    var transform: *const SampledTint = ref local
    if let entry = parser.sampledPaintTints.tryFind(id)
    {
        transform = ref entry.value
    }
    else
    {
        discard loadSampledTint(parser, id, 4, ref local)
        if parser.sampledPaintTints.count < 32
        {
            // A table can own at most 64 KiB, so the cache retains at most 2 MiB of samples.
            transform = ref parser.sampledPaintTints.add(id, #move local).value
        }
    }

    if not transform.size
    {
        return false
    }

    sampledTintAt(transform, Math.clamp(tint, 0, 1), components)
    for ref component in components
    {
        deref component = Math.clamp(deref component, 0, 1)
    }

    return true
}

private func sampledTintTable(parser: *PdfParser, id, channels: u32, colors: [..] [3] u8, low, high: f32)->bool
{
    var transform: SampledTint
    if not Math.isFinite(low) or
       not Math.isFinite(high) or
       not loadSampledTint(parser, id, channels, ref transform)
    {
        return false
    }

    var output: [3] f64
    let denominator = cast(f64, colors.count - 1)
    for sample in colors.count
    {
        let tint = cast(f64, low) + (cast(f64, high) - cast(f64, low)) * (cast(f64, sample) / denominator)
        sampledTintAt(ref transform, tint, output)
        for channel in channels
        {
            colors[sample][channel] = componentByte(cast(f32, output[channel]))
        }
    }

    return true
}

private enum TintInstructionKind
{
    Literal
    Duplicate
    Exchange
    Drop
    Add
    Subtract
    Multiply
}

private struct TintInstruction
{
    kind:    TintInstructionKind
    literal: f32
}

private const MaxTintCalculatorBytes = 1024_u64
private const MaxTintCalculatorStack = 16_u64

// Validate a straight-line arithmetic calculator and its complete stack layout.
private func tintCalculatorProgram(bytes: [..] const u8, instructions: [..] TintInstruction, count: *u64, outputs: u32)->bool
{
    var scanner = PdfParser{bytes: bytes}
    scanner.skip()
    if scanner.pos == bytes.count or bytes[scanner.pos] != '{'
    {
        return false
    }

    scanner.pos += 1
    var height = 1_u64
    for
    {
        scanner.skip()
        if scanner.pos == bytes.count
        {
            return false
        }

        if bytes[scanner.pos] == '}'
        {
            scanner.pos += 1
            break
        }

        if deref count == instructions.count
        {
            return false
        }

        let start = scanner.pos
        while scanner.pos < bytes.count and not isDelimiter(bytes[scanner.pos])
        {
            scanner.pos += 1
        }

        if scanner.pos == start
        {
            return false
        }

        let word = Swag.makeString(bytes.buffer + start, scanner.pos - start)
        var instruction: TintInstruction
        switch word
        {
        case "dup":
            instruction.kind = .Duplicate

        case "exch":
            instruction.kind = .Exchange

        case "pop":
            instruction.kind = .Drop

        case "add":
            instruction.kind = .Add

        case "sub":
            instruction.kind = .Subtract

        case "mul":
            instruction.kind = .Multiply

        default:
            let first = bytes[start]
            if not (isDigit(first) or first == '.' or first == '+' or first == '-')
            {
                return false
            }

            instruction.kind    = .Literal
            instruction.literal = cast(f32, catch StrConv.toF64(word) { return false })
            if not Math.isFinite(instruction.literal)
            {
                return false
            }
        }

        switch instruction.kind
        {
        case .Literal, .Duplicate:
            if height == MaxTintCalculatorStack or (instruction.kind == .Duplicate and not height)
            {
                return false
            }

            height += 1

        case .Drop:
            if not height
            {
                return false
            }

            height -= 1

        case .Exchange, .Add, .Subtract, .Multiply:
            if height < 2
            {
                return false
            }

            if instruction.kind != .Exchange
            {
                height -= 1
            }
        }

        instructions[deref count] = instruction
        deref count += 1
    }

    scanner.skip()
    return scanner.pos == bytes.count and height == outputs
}

private func calculatorTintTable(parser: *PdfParser, id, channels: u32, colors: [..] [3] u8, low, high: f32)->bool
{
    var domain: [2] f64
    var range:  [6] f64
    if not Math.isFinite(high - low) or
       not readTintNumbers(parser, parser.dict(id, "Domain"), domain) or
       not readTintNumbers(parser, parser.dict(id, "Range"), range[until channels * 2]) or
       domain[0] > domain[1] or
       domain[0] < 0 or
       domain[1] > 1
    {
        return false
    }

    for channel in channels
    {
        if range[channel * 2] > range[channel * 2 + 1]
        {
            return false
        }
    }

    let filterId = parser.dict(id, "Filter")
    var input    = parser.nodes[id].stream
    if input.count > MaxTintCalculatorBytes + 128
    {
        return false
    }

    var owned: Array!{u8}
    if filterId != InvalidNode
    {
        let filter = parser.name(filterId)
        if (filter != "FlateDecode" and filter != "Fl") or parser.dict(id, "DecodeParms") != InvalidNode
        {
            return false
        }

        var zlib: Compress.ZLib
        owned = #move catch zlib.decompress(input, maxOutputSize: MaxTintCalculatorBytes) { return false }
        input = owned.toSlice()
    }

    var instructions: [64] TintInstruction
    var count:        u64
    if input.count > MaxTintCalculatorBytes or not tintCalculatorProgram(input, instructions, ref count, channels)
    {
        return false
    }

    let maximum = cast(f32, colors.count - 1)
    for sample in colors.count
    {
        let tint   = low + cast(f32, sample) * (high - low) / maximum
        var stack: [MaxTintCalculatorStack] f32
        var height = 1_u64
        stack[0] = Math.clamp(tint, cast(f32, domain[0]), cast(f32, domain[1]))
        for instruction in instructions[until count]
        {
            switch instruction.kind
            {
            case .Literal:
                stack[height] = instruction.literal
                height        += 1

            case .Duplicate:
                stack[height] = stack[height - 1]
                height        += 1

            case .Exchange:
                let top = stack[height - 1]
                stack[height - 1] = stack[height - 2]
                stack[height - 2] = top

            case .Drop:
                height -= 1

            case .Add, .Subtract, .Multiply:
                height -= 1
                let a = stack[height - 1]
                let b = stack[height]
                var value: f32
                switch instruction.kind
                {
                case .Add:      value = a + b
                case .Subtract: value = a - b
                case .Multiply: value = a * b
                default:        unreachable
                }

                if not Math.isFinite(value)
                {
                    return false
                }

                stack[height - 1] = value
            }
        }

        for channel in channels
        {
            let bound = channel * 2
            let color = Math.clamp(cast(f64, stack[channel]), range[bound], range[bound + 1])
            colors[sample][channel] = componentByte(cast(f32, color))
        }
    }

    return true
}

// Prepare the alternate DeviceRGB color of each packed tint before expanding the image.
private func expandTintPlane(parser: *PdfParser, id, channels: u32, plane: *SamplePlane, data: [..] const u8, depth: u32, rowBytes: u64, low, high: f32)->bool
{
    let function = parser.integer(parser.dict(id, "FunctionType"), -1)
    var table: [256][3] u8
    let colors   = table[until 1_u32 << depth]
    switch function
    {
    case 0:
        if not sampledTintTable(parser, id, channels, colors, low, high)
        {
            return false
        }

    case 2:
        if not exponentialTintTable(parser, id, channels, colors, low, high)
        {
            return false
        }

    case 4:
        if not calculatorTintTable(parser, id, channels, colors, low, high)
        {
            return false
        }

    default:
        return false
    }

    let width  = cast(u64, plane.width)
    let height = cast(u64, plane.height)
    plane.colors.resize(width * height * channels)
    if channels == 1
    {
        plane.grayscale = true
        let target = plane.colors.storage()
        if depth == 8
        {
            for pixel in width * height
            {
                target[pixel] = colors[data[pixel]][0]
            }

            return true
        }

        for y in height
        {
            for x in width
            {
                target[y * width + x] = colors[sampleAt(data, y * rowBytes, x, depth)][0]
            }
        }

        return true
    }

    let target = cast([*] [3] u8, plane.colors.storage())
    if depth == 8
    {
        for pixel in width * height
        {
            target[pixel] = colors[data[pixel]]
        }

        return true
    }

    for y in height
    {
        for x in width
        {
            target[y * width + x] = colors[sampleAt(data, y * rowBytes, x, depth)]
        }
    }

    return true
}

// Looks up natural RGB samples from a complete eight-bit index table.
private func expandIndexedRgb8(destination: [*] u8, source: [*] const u8, count: u64, colors: [*] const s32)
{
    var src  = source
    var dst  = destination
    var left = count
    #static if not Core.BIG_ENDIAN
    {
        while left >= 5
        {
            let first = cast(u64, colors[src[0]]) | (cast(u64, colors[src[1]]) << 24)
            let last  = cast(u64, colors[src[2]]) | (cast(u64, colors[src[3]]) << 24)

            // With a fifth pixel left, both overlapping stores stay within the output.
            cast([*] u64, dst)[0]     = first
            cast([*] u64, dst + 6)[0] = last
            src                       += 4
            dst                       += 12
            left                      -= 4
        }
    }

    for i in left
    {
        let color = cast(u32, colors[src[i]])
        dst[0] = cast(u8, color & 255)
        dst[1] = cast(u8, (color >> 8) & 255)
        dst[2] = cast(u8, color >> 16)
        dst    += 3
    }
}

// Expands two high-first nibbles per pair, skipping each row's unused low nibble.
#static if not Core.BIG_ENDIAN
{
    #[Swag.NoInline]
    private func expandIndexedRgb4(destination: [*] u8, source: [*] const u8, width, height, rowBytes: u64, packedColors: [..] const u64)
    {
        var pairs: [256] u64
        for index in pairs.count
        {
            pairs[index] = packedColors[index >> 4] | (packedColors[index & 15] << 24)
        }

        let fullPairs = (width - 1) / 2
        let odd       = width & 1 != 0
        var nextColor = destination
        for y in height
        {
            let row = source + y * rowBytes
            for i in fullPairs
            {
                // The next pixel leaves room for both extra bytes of the store.
                cast([*] u64, nextColor)[0] = pairs[row[i]]
                nextColor += 6
            }

            let tail = pairs[row[fullPairs]]
            cast([*] u16, nextColor)[0] = cast(u16, tail & 0xFFFF)
            nextColor[2] = cast(u8, (tail >> 16) & 255)
            nextColor    += 3
            if not odd
            {
                cast([*] u16, nextColor)[0] = cast(u16, (tail >> 24) & 0xFFFF)
                nextColor[2] = cast(u8, tail >> 40)
                nextColor    += 3
            }
        }
    }
}

// Resolves the palette and Decode mapping before expanding the packed raster.
private func expandIndexedPlane(plane: *SamplePlane, space: *const ImageSpace, bytes: [..] const u8, depth: u32, rowBytes: u64, low, high, maxValue: f32)
{
    var palette: [256] Color
    let baseCount = Math.min(space.baseComponents, 8_u32)
    for index in space.hival + 1
    {
        let entry = cast(u64, index) * space.baseComponents
        var base: [8] f32
        for i in baseCount
        {
            base[i] = cast(f32, space.palette[entry + i]) / 255.0
        }

        // Eight-bit Lab palette components encode the base space's own ranges.
        if space.baseKind == .Lab and baseCount >= 3
        {
            base[0] *= 100.0
            base[1] = space.range[0] + base[1] * (space.range[1] - space.range[0])
            base[2] = space.range[2] + base[2] * (space.range[3] - space.range[2])
        }

        var rgb: [3] u8
        writeColor(space.baseKind, space.baseComponents, base, rgb)
        palette[index] = Color.fromRgb(rgb[0], rgb[1], rgb[2])
    }

    let span  = high - low
    let limit = cast(s32, space.hival)
    let width = cast(u64, plane.width)
    var dst   = plane.colors.storage()
    if depth == 8
    {
        var colors: [256] s32
        for raw in colors.count
        {
            let value = low + cast(f32, raw) * span / maxValue
            let color = palette[cast(s32, Math.clamp(Math.round(value), 0, limit))]
            colors[raw] = cast(s32, color.r) | (cast(s32, color.g) << 8) | (cast(s32, color.b) << 16)
        }

        expandIndexedRgb8(dst, bytes.buffer, width * cast(u64, plane.height), ref colors[0])
        return
    }

    #static if not Core.BIG_ENDIAN
    {
        let height = cast(u64, plane.height)
        if depth == 4 and width * height >= 256
        {
            var colors: [16] u64
            for raw in colors.count
            {
                let value = low + cast(f32, raw) * span / maxValue
                let color = palette[cast(s32, Math.clamp(Math.round(value), 0, limit))]
                colors[raw] = cast(u64, color.r) | (cast(u64, color.g) << 8) | (cast(u64, color.b) << 16)
            }

            expandIndexedRgb4(dst, bytes.buffer, width, height, rowBytes, colors)
            return
        }
    }

    if depth < 8
    {
        var colors: [256] Color
        for raw in 1_u32 << depth
        {
            let value = low + cast(f32, raw) * span / maxValue
            colors[raw] = palette[cast(s32, Math.clamp(Math.round(value), 0, limit))]
        }

        for y in cast(u64, plane.height)
        {
            for x in width
            {
                let color = colors[sampleAt(bytes, y * rowBytes, x, depth)]
                dst[0] = color.r
                dst[1] = color.g
                dst[2] = color.b
                dst    += 3
            }
        }

        return
    }

    for y in cast(u64, plane.height)
    {
        for x in width
        {
            let raw   = sampleAt(bytes, y * rowBytes, x, depth)
            let value = low + cast(f32, raw) * span / maxValue
            let color = palette[cast(s32, Math.clamp(Math.round(value), 0, limit))]
            dst[0] = color.r
            dst[1] = color.g
            dst[2] = color.b
            dst    += 3
        }
    }
}

private func reverseDeviceRows8!{Invert: bool}(buffer: [*] u8, stride, height: u64)
{
    using Math.Simd
    const Inversion = Invert ? 255_u8 : 0_u8
    let mask = splat(Inversion)
    for y in height / 2
    {
        let upper = buffer + y * stride
        let lower = buffer + (height - y - 1) * stride
        var x: u64
        while stride - x >= 16
        {
            let first  = load(upper + x) ^ mask
            let second = load(lower + x) ^ mask
            store(upper + x, second)
            store(lower + x, first)
            x += 16
        }

        for byte in x until stride
        {
            let first = upper[byte] ^ Inversion
            upper[byte] = lower[byte] ^ Inversion
            lower[byte] = first
        }
    }

    #static if Invert
    {
        if height & 1
        {
            let center = buffer + (height / 2) * stride
            invertSamples8(center, center, stride)
        }
    }
}

// Reads the samples of an image XObject into a top-down RGB plane.
// Opaque device images can expand directly into the renderer's bottom-up pixels.
private func decodeOpaqueSamples(image: *Image, bytes: [..] const u8, owned: *Array!{u8}, rowBytes: u64, plane: *const SamplePlane, space: ImageSpaceKind, bits: u32, invert: bool)
{
    let pixelFormat = space == .Gray ? PixelFormat.Gray8 : PixelFormat.RGB8
    let height      = cast(u64, plane.height)
    let width       = cast(u64, plane.width)
    let count       = height * rowBytes

    // Retain small decoded planes with modest spare capacity through the image lifetime.
    const MaxRetainedBytes = 16_777_216_u64
    if bits == 8 and
       space != .Cmyk and
       count <= MaxRetainedBytes and
       owned.count >= count and
       owned.capacity - count <= count / 2
    {
        if invert
        {
            reverseDeviceRows8!{true}(owned.storage(), rowBytes, height)
        }
        else
        {
            reverseDeviceRows8!{false}(owned.storage(), rowBytes, height)
        }

        owned.count  = count
        deref image  = #move Image.describe(plane.width, plane.height, pixelFormat)
        image.pixels = #move deref owned
        return
    }

    deref image = #move Image.create(plane.width, plane.height, pixelFormat)
    let stride = cast(u64, image.rowStride)
    for y in height
    {
        let source = bytes.buffer + y * rowBytes
        let target = image.pixels.storage() + (height - y - 1) * stride
        if space == .Gray and bits == 1
        {
            if invert
            {
                expandMask1!{true}(target, source, width, 1, rowBytes)
            }
            else
            {
                expandMask1!{false}(target, source, width, 1, rowBytes)
            }
        }
        else if space == .Cmyk
        {
            expandCmyk8(target, source, width)
        }
        else if bits == 16
        {
            quantizeSamples16(target, source, stride)
        }
        else if invert
        {
            invertSamples8(target, source, stride)
        }
        else
        {
            Memory.copy(target, source, stride)
        }
    }
}

// Transfers decoded samples when possible and copies borrowed samples only when retained.
private func takeImageSamples(owned: *Array!{u8}, samples: [..] const u8, count: u64, invert: bool)->Array!{u8}
{
    if owned.count
    {
        owned.resize(count)
    }
    else
    {
        owned.add(samples[until count])
    }

    if invert
    {
        invertSamples8(owned.storage(), owned.storage(), count)
    }

    return #move deref owned
}

// Writes a remapped plane into the owned storage, or allocates its final buffer.
private func takeMappedImageSamples8!{Channels: u64}(owned: *Array!{u8}, samples: [..] const u8, count: u64, low, high: [..] const f32)->Array!{u8}
{
    owned.resize(count)
    remapDeviceSamples8!{Channels}(owned.toSlice(), samples[until count], low, high)
    return #move deref owned
}

private func readSamplePlane(parser: *PdfParser, nodeId, resourcesId: u32, direct: maybe *Image, encodedSource: maybe *EncodedImageStream)->SamplePlane fail
{
    var result: #returntype
    let width  = parser.integer(parser.dict(nodeId, "Width"))
    let height = parser.integer(parser.dict(nodeId, "Height"))
    if width <= 0 or height <= 0 or width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail InvalidFormatError{"PDF image has invalid dimensions"}
    }

    result.width  = cast(s32, width)
    result.height = cast(s32, height)

    let bits = parser.integer(parser.dict(nodeId, "BitsPerComponent"), 8)
    if bits != 1 and bits != 2 and bits != 4 and bits != 8 and bits != 16
    {
        fail UnsupportedFormatError{"PDF image bit depth is not supported"}
    }

    let depth = cast(u32, bits)

    let space      = #move try resolveImageSpace(parser, parser.dictRaw(nodeId, "ColorSpace"), resourcesId, 0)
    let pixelCount = cast(u64, width) * cast(u64, height)
    let rowBytes   = (cast(u64, space.components) * cast(u64, depth) * cast(u64, width) + 7) / 8
    let byteCount  = rowBytes * cast(u64, height)
    var owned: Array!{u8}
    let bytes      = try parser.decodeStreamView(nodeId, ref owned, outputHint: byteCount, outputRows: cast(u64, height))
    if bytes.count < byteCount
    {
        fail InvalidFormatError{"PDF image stream is truncated"}
    }

    // `/Decode` remaps each raw sample onto the range the color space expects; every space
    // but Indexed and Lab defaults to zero through one.
    let maxValue = cast(f32, ((1_u64 << depth) - 1))
    var lowest:  [8] f32
    var highest: [8] f32
    let count    = Math.min(space.components, 8_u32)
    for i in count
    {
        lowest[i]  = 0
        highest[i] = 1
    }

    if space.kind == .Indexed
    {
        highest[0] = maxValue
    }
    else if space.kind == .Lab
    {
        highest[0] = 100
        lowest[1]  = space.range[0]
        highest[1] = space.range[1]
        lowest[2]  = space.range[2]
        highest[2] = space.range[3]
    }

    let decodeId = parser.dict(nodeId, "Decode")
    if decodeId != InvalidNode and
       parser.nodes[decodeId].kind == .Array and
       parser.nodes[decodeId].values.count >= cast(u64, count) * 2
    {
        for i in count
        {
            lowest[i]  = cast(f32, parser.number(parser.nodes[decodeId].values[i * 2]))
            highest[i] = cast(f32, parser.number(parser.nodes[decodeId].values[i * 2 + 1]))
        }
    }

    let gray          = space.kind == .Gray and space.components == 1
    let invertGray    = lowest[0] == 1 and highest[0] == 0
    let canonicalGray = gray and (invertGray or (lowest[0] == 0 and highest[0] == 1))
    let invertRgb8    = decodeId != InvalidNode and
                        depth == 8 and
                        space.kind == .Rgb and
                        space.components == 3 and
                        Slice.equals(lowest[0 until 3], [1.0_f32, 1.0, 1.0]) and
                        Slice.equals(highest[0 until 3], [0.0_f32, 0.0, 0.0])
    if direct and
       ((canonicalGray and depth == 1) or
        invertRgb8 or
        (decodeId == InvalidNode and
         ((gray and depth == 8) or
          (space.kind == .Rgb and space.components == 3 and (depth == 8 or depth == 16)) or
          (space.kind == .Cmyk and depth == 8 and space.components == 4))))
    {
        decodeOpaqueSamples(direct, bytes, ref owned, rowBytes, ref result, space.kind, depth, lowest[0] == 1)
        return result
    }

    if depth == 8 and
       space.kind == .Rgb and
       space.components == 3 and
       (decodeId == InvalidNode or invertRgb8 or pixelCount >= 256)
    {
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        if decodeId == InvalidNode or invertRgb8
        {
            result.colors = #move takeImageSamples(ref owned, bytes, byteCount, invertRgb8)
        }
        else
        {
            result.colors = #move takeMappedImageSamples8!{3}(ref owned, bytes, byteCount, lowest, highest)
        }

        return result
    }

    if canonicalGray or (gray and ((depth == 8 and pixelCount >= 256) or (depth == 16 and pixelCount >= 65536)))
    {
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        result.grayscale = true
        if depth == 8
        {
            if canonicalGray
            {
                result.colors = #move takeImageSamples(ref owned, bytes, byteCount, invertGray)
            }
            else
            {
                result.colors = #move takeMappedImageSamples8!{1}(ref owned, bytes, byteCount, lowest, highest)
            }

            return result
        }

        result.colors.resize(pixelCount)
        let source = bytes.buffer
        let target = result.colors.storage()
        switch depth
        {
        case 1:
            if invertGray
            {
                expandMask1!{true}(target, source, cast(u64, width), cast(u64, height), rowBytes)
            }
            else
            {
                expandMask1!{false}(target, source, cast(u64, width), cast(u64, height), rowBytes)
            }

        case 2:
            expandPackedGray!{2}(target, source, cast(u64, width), cast(u64, height), rowBytes, invertGray)

        case 4:
            expandPackedGray!{4}(target, source, cast(u64, width), cast(u64, height), rowBytes, invertGray)

        case 16:
            if canonicalGray
            {
                quantizeSamples16(target, source, pixelCount)
                if invertGray
                {
                    invertSamples8(target, target, pixelCount)
                }
            }
            else
            {
                remapGray16(target, source, pixelCount, lowest[0], highest[0])
            }
        }

        return result
    }

    if gray and depth < 8
    {
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        result.grayscale = true
        result.colors.resize(pixelCount)
        let source = bytes.buffer
        let target = result.colors.storage()
        switch depth
        {
        case 1: expandMappedGray!{1}(target, source, cast(u64, width), cast(u64, height), rowBytes, lowest[0], highest[0])
        case 2: expandMappedGray!{2}(target, source, cast(u64, width), cast(u64, height), rowBytes, lowest[0], highest[0])
        case 4: expandMappedGray!{4}(target, source, cast(u64, width), cast(u64, height), rowBytes, lowest[0], highest[0])
        }

        return result
    }

    if space.tintFunction != InvalidNode and
       depth <= 8 and
       expandTintPlane(parser, space.tintFunction, space.baseComponents, ref result, bytes, depth, rowBytes, lowest[0], highest[0])
    {
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        return result
    }

    result.colors.resize(pixelCount * 3)
    if space.kind == .Indexed
    {
        expandIndexedPlane(ref result, ref space, bytes, depth, rowBytes, lowest[0], highest[0], maxValue)
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        if encodedSource and space.indexedDeviceBase and depth <= 8 and decodeId == InvalidNode
        {
            let paletteBytes = cast(u64, space.hival + 1) * space.baseComponents
            if paletteBytes < result.colors.count
            {
                deref encodedSource = #move retainLosslessImage(parser, nodeId, result.width, result.colors.count - paletteBytes, 1, indexed: true)
                if encodedSource.bytes.count
                {
                    encodedSource.palette.add(space.palette.toSlice()[0 until paletteBytes])
                    encodedSource.paletteChannels = cast(u8, space.baseComponents)
                }
            }
        }

        return result
    }

    if depth == 16 and
       space.kind == .Rgb and
       space.components == 3 and
       (decodeId == InvalidNode or
        (Slice.equals(lowest[0 until 3], [0.0_f32, 0.0, 0.0]) and
         Slice.equals(highest[0 until 3], [1.0_f32, 1.0, 1.0])))
    {
        quantizeSamples16(result.colors.storage(), bytes.buffer, result.colors.count)
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        return result
    }

    if depth == 8 and space.kind == .Lab and space.components == 3 and pixelCount >= 256
    {
        expandLab8(result.colors.storage(), bytes.buffer, pixelCount, lowest, highest)
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        return result
    }

    if depth == 16 and space.kind == .Rgb and space.components == 3 and pixelCount >= 65536
    {
        remapRgb16(result.colors.storage(), bytes.buffer, pixelCount, lowest, highest)
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        return result
    }

    if depth == 8 and decodeId == InvalidNode and space.kind == .Cmyk and space.components == 4
    {
        expandCmyk8(result.colors.storage(), bytes.buffer, pixelCount)
        try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
        return result
    }

    var components: [8] f32
    var target:     [3] u8
    for y in cast(u64, height)
    {
        let rowBase = y * rowBytes
        for x in cast(u64, width)
        {
            for i in count
            {
                let raw = sampleAt(bytes, rowBase, x * cast(u64, space.components) + i, depth)
                components[i] = lowest[i] + cast(f32, raw) * (highest[i] - lowest[i]) / maxValue
            }

            let pixel = (y * cast(u64, width) + x) * 3
            writeColor(space.kind, space.components, components, target)
            result.colors[pixel + 0] = target[0]
            result.colors[pixel + 1] = target[1]
            result.colors[pixel + 2] = target[2]
        }
    }

    try applyColorKeyMask(parser, nodeId, ref result, bytes, space, depth, rowBytes)
    return result
}

// Applies `/Mask` in its color-key form, where sample ranges select transparent pixels.
private func applyColorKeyMask(parser: *PdfParser, nodeId: u32, plane: *SamplePlane, bytes: [..] const u8, space: ImageSpace, depth: u32, rowBytes: u64) fail
{
    let maskId = parser.dict(nodeId, "Mask")
    if maskId == InvalidNode or parser.nodes[maskId].kind != .Array
    {
        return
    }

    let ranges = parser.nodes[maskId].values
    if ranges.count < cast(u64, space.components) * 2
    {
        fail InvalidFormatError{"PDF color key mask does not cover every component"}
    }

    plane.alpha.resize(cast(u64, plane.width) * cast(u64, plane.height))
    if depth == 8 and space.components == 1
    {
        colorKey8(plane.alpha.storage(), bytes.buffer, plane.alpha.count, parser.integer(ranges[0]), parser.integer(ranges[1]))
        return
    }

    if space.components == 1
    {
        let destination = plane.alpha.storage()
        let width       = cast(u64, plane.width)
        let height      = cast(u64, plane.height)
        let lower       = parser.integer(ranges[0])
        let upper       = parser.integer(ranges[1])
        switch depth
        {
        case 1:  colorKey1(destination, bytes.buffer, width, height, rowBytes, lower, upper)
        case 2:  colorKeyPackedGray!{2}(destination, bytes.buffer, width, height, rowBytes, lower, upper)
        case 4:  colorKeyPackedGray!{4}(destination, bytes.buffer, width, height, rowBytes, lower, upper)
        case 16: colorKey16(destination, bytes.buffer, plane.alpha.count, lower, upper)
        }

        return
    }

    // Resolve indirect ranges once before walking the samples.
    var bounds: Array!{s64}
    bounds.resize(cast(u64, space.components) * 2)
    for i in bounds.count
    {
        bounds[i] = parser.integer(ranges[i])
    }

    if depth == 8 and space.kind == .Rgb and space.components == 3
    {
        let key = packedRgbColorKey8(bounds.toSlice())
        colorKeyRgb8(plane.alpha.storage(), bytes.buffer, plane.alpha.count, ref key)
        return
    }

    if depth == 16 and space.kind == .Rgb and space.components == 3
    {
        colorKeyRgb16(plane.alpha.storage(), bytes.buffer, plane.alpha.count, bounds.toSlice())
        return
    }

    if depth == 8 and space.kind == .Cmyk and space.components == 4
    {
        colorKeyCmyk8(plane.alpha.storage(), bytes.buffer, plane.alpha.count, bounds.toSlice())
        return
    }

    for y in cast(u64, plane.height)
    {
        let rowBase = y * rowBytes
        for x in cast(u64, plane.width)
        {
            var masked = true
            for i in space.components
            {
                let raw = cast(s64, sampleAt(bytes, rowBase, x * cast(u64, space.components) + i, depth))
                if raw < bounds[i * 2] or raw > bounds[i * 2 + 1]
                {
                    masked = false
                    break
                }
            }

            plane.alpha[y * cast(u64, plane.width) + x] = masked ? 0 : 255
        }
    }
}

private struct DeviceDecodeRanges
{
    minimum:   [3] f64
    maximum:   [3] f64 = [1.0, 1.0, 1.0]
    inverted:  u8
    identity:  bool    = true
    canonical: bool
}

private func readDeviceDecodeRanges(parser: *PdfParser, decodeId: u32, components: u8)->DeviceDecodeRanges
{
    let count = cast(u64, components) * 2
    var result: #returntype
    if decodeId == InvalidNode or
       parser.nodes[decodeId].kind != .Array or
       parser.nodes[decodeId].values.count < count
    {
        return result
    }

    result.canonical = parser.nodes[decodeId].values.count == count
    for channel in components
    {
        let lower = parser.nodes[decodeId].values[channel * 2]
        let upper = parser.nodes[decodeId].values[channel * 2 + 1]
        let start = parser.number(lower, Swag.F64.NaN)
        let end   = parser.number(upper, Swag.F64.NaN)
        if not Math.isFinite(start) or not Math.isFinite(end)
        {
            return {}
        }

        result.minimum[channel] = start
        result.maximum[channel] = end
        if start == 0 and end == 1
        {
            continue
        }

        result.identity = false
        if start == 1 and end == 0
        {
            result.inverted |= 1_u8 << channel
        }
        else
        {
            result.canonical = false
        }
    }

    return result
}

private func jpegMappedSample(ranges: DeviceDecodeRanges, channel, sample: u64)->u8
{
    let ratio = cast(f64, sample) / 255.0
    let value = ranges.minimum[channel] * (1.0 - ratio) + ranges.maximum[channel] * ratio
    return componentByte(cast(f32, Math.clamp(value, 0.0, 1.0)))
}

// Remap JPEG device samples before compositing. Returns their inversion bits when
// the original stream and its identity or reversed ranges can be written unchanged.
private func applyJpegDecode(parser: *PdfParser, decodeId: u32, raw: [..] const u8, image: *Image, components: u8)->s32
{
    // Pixel already knows that Gray8 came from a single-component frame. A BGR8 result
    // alone cannot distinguish a three-component frame from a converted grayscale or CMYK one.
    if image.pixelFormat != .Gray8 and not matchesJpegFrame(raw, image.width, image.height, components)
    {
        return -1
    }

    let ranges   = readDeviceDecodeRanges(parser, decodeId, components)
    let retained = ranges.canonical ? cast(s32, ranges.inverted) : -1
    if ranges.identity
    {
        return retained
    }

    let pixels = image.pixels.storage()
    if ranges.inverted == (1_u8 << components) - 1
    {
        invertSamples8(pixels, pixels, image.byteCount)
        return retained
    }

    var maps: [3][256] u8
    for channel in components
    {
        for sample in 256
        {
            maps[channel][sample] = jpegMappedSample(ranges, channel, sample)
        }
    }

    if components == 1
    {
        for i in image.byteCount
        {
            pixels[i] = maps[0][pixels[i]]
        }

        return retained
    }

    // The JPEG decoder stores three-component pixels in BGR order.
    var pixel = pixels
    for _ in image.byteCount / 3
    {
        pixel[0] = maps[2][pixel[0]]
        pixel[1] = maps[1][pixel[1]]
        pixel[2] = maps[0][pixel[2]]
        pixel    += 3
    }

    return retained
}

private struct JpegColorKey
{
    bounds: [8] s64
    exact:  bool
}

private func readJpegColorKey(parser: *PdfParser, keyId: u32, components: u8)->JpegColorKey fail
{
    let count = cast(u64, components) * 2
    if parser.nodes[keyId].values.count < count
    {
        fail InvalidFormatError{"PDF color key mask does not cover every component"}
    }

    var result: #returntype
    result.exact = parser.nodes[keyId].values.count == count
    for i in count
    {
        let bound = parser.resolve(parser.nodes[keyId].values[i])
        if bound == InvalidNode or parser.nodes[bound].kind != .Integer
        {
            result.exact = false
            continue
        }

        result.bounds[i] = parser.nodes[bound].integer
    }

    return result
}

// Canonical ranges change channel bytes by XOR after the key compares the original samples.
private func keyedRgbJpegImage(decoded: *const Image, inverted: u8, key: *const RgbColorKey8)->Image
{
    using Math.Simd
    var result = #move Image.create(decoded.width, decoded.height, .RGBA8)
    var channelMask: u32
    for channel in 3
    {
        if inverted & (1_u8 << channel)
        {
            channelMask |= 255_u32 << (channel * 8)
        }
    }

    let channels = splat(channelMask)
    let alpha    = splat(0xFF00_0000_u32)
    let low      = cast #bit(U8x16, splat(key.minimum))
    let high     = cast #bit(U8x16, splat(key.maximum))
    var src      = decoded.pixels.storage()
    var dst      = cast([*] u32, result.pixels.storage())
    var left     = cast(u64, decoded.width) * cast(u64, decoded.height)
    while left >= 6
    {
        let pixels = shuffle(load(src), BgrToRgba)
        let opaque = opaqueRgbKey8(pixels, low, high) & alpha
        store(dst, (cast #bit(U32x4, pixels) ^ channels) | opaque)
        src  += 12
        dst  += 4
        left -= 4
    }

    while left
    {
        let color   = cast(u32, src[2]) | (cast(u32, src[1]) << 8) | (cast(u32, src[0]) << 16)
        let opacity = cast(u32, key.opacity(src[2], src[1], src[0])) << 24
        deref dst = (color ^ channelMask) | opacity
        src       += 3
        dst       += 1
        left      -= 1
    }

    return #move result
}

// Each entry holds the mapped color and that sample's contribution to opacity.
// OR-ing the component entries writes a pixel whose alpha sees the original samples.
private func keyedJpegImage(decoded: *const Image, components: u8, ranges: DeviceDecodeRanges, colorKey: JpegColorKey)->Image
{
    if components == 3 and (ranges.canonical or ranges.identity)
    {
        let key = packedRgbColorKey8(colorKey.bounds)
        return keyedRgbJpegImage(decoded, ranges.inverted, ref key)
    }

    var maps: [3][256] u32
    for channel in components
    {
        let lower = colorKey.bounds[channel * 2]
        let upper = colorKey.bounds[channel * 2 + 1]
        for sample in 256
        {
            let value   = cast(u32, jpegMappedSample(ranges, channel, sample))
            let color   = components == 1 ? value * 0x0001_0101_u32 : (value << (channel * 8))
            let outside = cast(s64, sample) < lower or cast(s64, sample) > upper
            maps[channel][sample] = color | (outside ? 0xFF00_0000_u32 : 0)
        }
    }

    var result = #move Image.create(decoded.width, decoded.height, .RGBA8)
    let target = cast([*] u32, result.pixels.storage())
    let count  = cast(u64, decoded.width) * cast(u64, decoded.height)
    var source = decoded.pixels.storage()
    if components == 1
    {
        for i in count
        {
            target[i] = maps[0][source[i]]
        }
    }
    else
    {
        for i in count
        {
            target[i] = maps[2][source[0]] | maps[1][source[1]] | maps[0][source[2]]
            source    += 3
        }
    }

    return #move result
}

private func simpleJpegFilter(parser: *PdfParser, nodeId: u32)->bool
{
    let filter = parser.name(parser.dict(nodeId, "Filter"))
    return filter == "DCTDecode" or filter == "DCT"
}

// A page read for display decodes its JPEG from parser storage. Editable documents
// can transfer the owned stream to the image descriptor.
private func jpegStreamBytes(parser: *PdfParser, nodeId: u32, owned: *Array!{u8})->[..] const u8 fail
{
    if not parser.retainEncodedStreams
    {
        if simpleJpegFilter(parser, nodeId)
        {
            let id = parser.resolve(nodeId)
            return parser.nodes[id].stream
        }

        return try parser.decodeStreamView(nodeId, owned, true)
    }

    deref owned = #move try parser.decodeStream(nodeId, true)
    return owned.toSlice()
}

private func validImageIntent(parser: *PdfParser, intent: u32)->bool
{
    if intent == InvalidNode
    {
        return true
    }

    switch parser.name(intent)
    {
    case "AbsoluteColorimetric", "RelativeColorimetric", "Perceptual", "Saturation": return true
    }

    return false
}

// The codestream supplies its component precision. The PDF dimensions still define the XObject.
private func readJpxImage(parser: *PdfParser, nodeId: u32, cmyk = false, sampledChannels = 0_u32, sampledDeviceN = false, sampled: maybe *bool = null)->Image fail
{
    var owned: Array!{u8}
    let raw    = try parser.decodeStreamView(nodeId, ref owned, true)
    let width  = parser.integer(parser.dict(nodeId, "Width"))
    let height = parser.integer(parser.dict(nodeId, "Height"))
    if cmyk
    {
        if width <= 0 or width > Swag.S32.Max or height <= 0 or height > Swag.S32.Max
        {
            fail InvalidFormatError{"PDF JPEG 2000 CMYK image dimensions are invalid"}
        }

        let samples = #move try Jp2.decodeCmykSamples(raw, cast(s32, width), cast(s32, height))
        var image   = Image.create(cast(s32, width), cast(s32, height), .RGB8)
        expandCmyk8(image.pixels.storage(), samples.toSlice().buffer, samples.count / 4)
        return #move image
    }

    if sampledChannels and
       width > 0 and
       width <= Swag.S32.Max and
       height > 0 and
       height <= Swag.S32.Max
    {
        let w = cast(s32, width)
        let h = cast(s32, height)
        var samples: Array!{u8}
        if sampledDeviceN
        {
            samples = #move try Jp2.decodeIndependentComponents(raw, w, h, sampledChannels)
        }
        else
        {
            samples = #move try Jp2.decodeSubsampledComponents(raw, w, h, sampledChannels)
        }

        if samples.count
        {
            if sampled
            {
                deref sampled = true
            }

            if sampledDeviceN
            {
                var rgb    = Image.create(w, h, .RGB8)
                let input  = samples.toSlice().buffer
                let output = rgb.pixels.storage()
                for i in samples.count / sampledChannels
                {
                    output[i * 3]     = input[i * sampledChannels]
                    output[i * 3 + 1] = input[i * sampledChannels + 1]
                    output[i * 3 + 2] = sampledChannels == 2 ? 0 : input[i * sampledChannels + 4]
                }

                return #move rgb
            }

            var raster = Image.describe(w, h, sampledChannels == 1 ? .Gray8 : .RGB8)
            raster.pixels = #move samples
            return #move raster
        }
    }

    var image = #move try Jp2.decode(raw, {decodeMetadata: false})
    if width != image.width or height != image.height
    {
        fail InvalidFormatError{"PDF JPEG 2000 image and codestream dimensions disagree"}
    }

    return #move image
}

private func retainedFlatePredictor(parser: *PdfParser, parameters: u32, width, bits: s64, channels: u8)->u8
{
    if parameters != InvalidNode and parser.nodes[parameters].kind != .Dictionary
    {
        return 0
    }

    let predictor = parser.integer(parser.dict(parameters, "Predictor"), 1)
    if predictor == 1
    {
        return 1
    }

    if (predictor != 2 and (predictor < 10 or predictor > 15)) or
       parser.integer(parser.dict(parameters, "Columns"), 1) != width or
       parser.integer(parser.dict(parameters, "Colors"), 1) != channels or
       parser.integer(parser.dict(parameters, "BitsPerComponent"), 8) != bits
    {
        return 0
    }

    return cast(u8, predictor)
}

private func canRetainSoftMask(parser: *PdfParser, nodeId: u32)->bool
{
    return parser.name(parser.dict(nodeId, "ColorSpace")) == "DeviceGray" and
           parser.dict(nodeId, "Mask") == InvalidNode and
           parser.dict(nodeId, "SMask") == InvalidNode and
           not parser.boolean(parser.dict(nodeId, "ImageMask")) and
           validImageIntent(parser, parser.dict(nodeId, "Intent"))
}

private func retainedSoftMaskDescriptor(parser: *PdfParser, nodeId, decodeId: u32, width, height: s32, inverted: bool)->EncodedSoftMask
{
    let intent      = parser.dict(nodeId, "Intent")
    let interpolate = parser.dict(nodeId, "Interpolate")
    return {width: width, height: height, inverted: inverted, decodePresent: decodeId != InvalidNode,
            interpolate: parser.boolean(interpolate), interpolatePresent: interpolate != InvalidNode and parser.nodes[interpolate].kind == .Boolean,
            intent: String.from(parser.name(intent))}
}

// A PDF image holds eight-bit JPEG samples, so deeper files that a viewer meets anyway are rounded.
private func decodeEightBitJpeg(bytes: [..] const u8, options: DecodeOptions)->Image fail
{
    var image = try Jpg.decode(bytes, options)
    if image.pixelFormat == .Gray16
    {
        image.convertTo(.Gray8)
    }
    else if image.pixelFormat == .RGB16
    {
        image.convertTo(.BGR8)
    }

    return #move image
}

// Reads an image XObject as an 8-bit coverage plane, which is what a soft mask carries.
private func readMaskPlane(parser: *PdfParser, nodeId, _: u32, stencil: bool, encoded: maybe *EncodedSoftMask = null)->SamplePlane fail
{
    var result: #returntype
    let codec = parser.imageCodec(nodeId)
    if codec == "JPXDecode"
    {
        var decoded = #move try readJpxImage(parser, nodeId)
        if stencil or (decoded.pixelFormat != .Gray8 and decoded.pixelFormat != .Gray16)
        {
            fail UnsupportedFormatError{"PDF JPEG 2000 soft masks need grayscale samples"}
        }

        decoded.convertTo(.Gray8)
        result.width         = decoded.width
        result.height        = decoded.height
        result.alphaBottomUp = true
        result.alpha         = #move decoded.pixels
        return result
    }

    if codec == "DCTDecode" or codec == "DCT"
    {
        var owned: Array!{u8}
        let raw     = try jpegStreamBytes(parser, nodeId, ref owned)
        var decoded = #move try decodeEightBitJpeg(raw, {keepJpegGrayscale: true})
        result.width  = decoded.width
        result.height = decoded.height
        if decoded.pixelFormat == .Gray8
        {
            let decodeId  = stencil ? InvalidNode : parser.dict(nodeId, "Decode")
            let inversion = decodeId != InvalidNode ? applyJpegDecode(parser, decodeId, raw, ref decoded, 1) : 0
            if encoded and
               not stencil and
               inversion >= 0 and
               raw.count < decoded.byteCount and
               parser.dict(nodeId, "DecodeParms") == InvalidNode and
               simpleJpegFilter(parser, nodeId) and
               sameJpegDeclaration(parser, nodeId, ref decoded) and
               matchesJpegFrame(raw, decoded.width, decoded.height, 1) and
               canRetainSoftMask(parser, nodeId)
            {
                deref encoded = #move retainedSoftMaskDescriptor(parser, nodeId, decodeId, decoded.width, decoded.height, inversion != 0)
                encoded.bytes = #move owned
            }

            result.alphaBottomUp = true
            result.alpha         = #move decoded.pixels
            return result
        }

        let width  = cast(u64, decoded.width)
        let height = cast(u64, decoded.height)
        result.alpha.resize(width * height)
        for y in height
        {
            let source = decoded.pixels.storage() + (height - y - 1) * cast(u64, decoded.rowStride)
            let target = result.alpha.storage() + y * width
            for x in width
            {
                target[x] = source[x * decoded.bytesPerPixel]
            }
        }

        return result
    }

    let width  = parser.integer(parser.dict(nodeId, "Width"))
    let height = parser.integer(parser.dict(nodeId, "Height"))
    if width <= 0 or height <= 0 or width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail InvalidFormatError{"PDF image mask has invalid dimensions"}
    }

    let bits = stencil ? 1_s64 : parser.integer(parser.dict(nodeId, "BitsPerComponent"), 8)
    if bits != 1 and bits != 2 and bits != 4 and bits != 8 and bits != 16
    {
        fail UnsupportedFormatError{"PDF image mask bit depth is not supported"}
    }

    let depth     = cast(u32, bits)
    let rowBytes  = (cast(u64, depth) * cast(u64, width) + 7) / 8
    let byteCount = rowBytes * cast(u64, height)
    var owned: Array!{u8}
    let bytes     = try parser.decodeStreamView(nodeId, ref owned, outputHint: byteCount, outputRows: cast(u64, height))
    if bytes.count < byteCount
    {
        fail InvalidFormatError{"PDF image mask stream is truncated"}
    }

    // A stencil mask paints where the sample is zero, so its default decode inverts the
    // coverage a soft mask would produce.
    var lowest   = stencil ? 1.0_f32 : 0.0_f32
    var highest  = stencil ? 0.0_f32 : 1.0_f32
    let decodeId = parser.dict(nodeId, "Decode")
    if decodeId != InvalidNode and
       parser.nodes[decodeId].kind == .Array and
       parser.nodes[decodeId].values.count >= 2
    {
        let first  = cast(f32, parser.number(parser.nodes[decodeId].values[0]))
        let second = cast(f32, parser.number(parser.nodes[decodeId].values[1]))
        lowest  = stencil ? 1.0 - first : first
        highest = stencil ? 1.0 - second : second
    }

    let maxValue = cast(f32, ((1_u64 << depth) - 1))
    result.width  = cast(s32, width)
    result.height = cast(s32, height)
    let normal   = lowest == 0.0 and highest == 1.0
    let inverted = lowest == 1.0 and highest == 0.0
    if encoded and not stencil and (normal or inverted) and canRetainSoftMask(parser, nodeId)
    {
        let filter = parser.name(parser.dict(nodeId, "Filter"))
        if filter == "FlateDecode" or filter == "Fl"
        {
            let raw       = parser.nodes[nodeId].stream
            let predictor = retainedFlatePredictor(parser, parser.dict(nodeId, "DecodeParms"), width, bits, 1)
            if predictor and
               raw.count and
               raw.count < byteCount and
               (decodeId == InvalidNode or readDeviceDecodeRanges(parser, decodeId, 1).canonical)
            {
                deref encoded     = #move retainedSoftMaskDescriptor(parser, nodeId, decodeId, result.width, result.height, inverted)
                encoded.filter    = .Flate
                encoded.bits      = cast(u8, depth)
                encoded.predictor = predictor
                encoded.bytes.add(raw)
            }
        }
    }

    if depth == 8 and (normal or inverted)
    {
        result.alpha = #move takeImageSamples(ref owned, bytes, byteCount, inverted)
        return result
    }

    let columns = cast(u64, width)
    let rows    = cast(u64, height)
    let pixels  = columns * rows
    if depth == 8 and pixels >= 256
    {
        result.alpha = #move takeMappedImageSamples8!{1}(ref owned, bytes, pixels, [lowest], [highest])
        return result
    }

    result.alpha.reserve(pixels)
    result.alpha.count = pixels
    if normal or inverted
    {
        switch depth
        {
        case 2:
            expandPackedGray!{2}(result.alpha.storage(), bytes.buffer, columns, rows, rowBytes, inverted)
            return result

        case 4:
            expandPackedGray!{4}(result.alpha.storage(), bytes.buffer, columns, rows, rowBytes, inverted)
            return result

        case 16:
            quantizeSamples16(result.alpha.storage(), bytes.buffer, pixels)
            if inverted
            {
                invertSamples8(result.alpha.storage(), result.alpha.storage(), pixels)
            }

            return result
        }
    }
    else if depth == 16 and pixels >= 65536
    {
        remapGray16(result.alpha.storage(), bytes.buffer, pixels, lowest, highest)
        return result
    }

    if depth == 1 and width >= 8 and inverted
    {
        expandMask1!{true}(result.alpha.storage(), bytes.buffer, cast(u64, width), cast(u64, height), rowBytes)
        return result
    }

    if depth == 1 and width >= 8 and normal
    {
        expandMask1!{false}(result.alpha.storage(), bytes.buffer, cast(u64, width), cast(u64, height), rowBytes)
        return result
    }

    for y in cast(u64, height)
    {
        let rowBase = y * rowBytes
        for x in cast(u64, width)
        {
            let raw = sampleAt(bytes, rowBase, x, depth)
            result.alpha[y * cast(u64, width) + x] = componentByte(lowest + cast(f32, raw) * (highest - lowest) / maxValue)
        }
    }

    return result
}

// The colors that each alpha gives, made for the first image with a matte: the program does not hold these 64 KB.
private struct MatteDivision
{
    levels: [65536] u8
}

private var g_MatteDivision: Swag.Once!{MatteDivision}

private func buildMatteDivision()->MatteDivision
{
    var result: #returntype
    for level in 256
    {
        result.levels[level] = cast(u8, level)
    }

    for alpha in 1 until 256
    {
        for level in 256
        {
            result.levels[(alpha << 8) | level] = cast(u8, Math.min(255, level * 255 / alpha))
        }
    }

    return result
}

private func removeMattePixels!{Black: bool, WhiteTransparent: bool}(image: *Image, colors: [3] u8)
{
    let table = g_MatteDivision.get(func()->MatteDivision => buildMatteDivision())
    var pixel = image.pixels.storage()
    for _ in cast(u64, image.width) * cast(u64, image.height)
    {
        #static if WhiteTransparent
        {
            if not pixel[3]
            {
                pixel[0] = 255
                pixel[1] = 255
                pixel[2] = 255
                pixel    += 4
                continue
            }
        }

        // The zero-coverage row leaves hidden RGB unchanged. Once the quotient
        // reaches 255 the final color saturates, even after adding the matte.
        let values = table.levels.buffer + (cast(u32, pixel[3]) << 8)
        #static if Black
        {
            pixel[0] = values[pixel[0]]
            pixel[1] = values[pixel[1]]
            pixel[2] = values[pixel[2]]
        }
        else
        {
            for i in 3
            {
                let m = cast(s32, colors[i])
                let c = cast(s32, pixel[i]) - m
                let d = cast(s32, values[Math.abs(c)])
                pixel[i] = cast(u8, Math.clamp(c < 0 ? m - d : m + d, 0, 255))
            }
        }

        pixel += 4
    }
}

// Restore straight colors in RGBA8 while leaving the alpha samples alone.
private func removeMatteRgba8!{WhiteTransparent: bool}(image: *Image, colors: [3] u8)
{
    if colors[0] or colors[1] or colors[2]
    {
        removeMattePixels!{false, WhiteTransparent}(image, colors)
    }
    else
    {
        removeMattePixels!{true, WhiteTransparent}(image, colors)
    }
}

private func readSoftMaskMatte(parser: *PdfParser, id: u32, channels: u8)->SoftMaskMatte
{
    var result: #returntype
    if id == InvalidNode or
       parser.nodes[id].kind != .Array or
       parser.nodes[id].values.count != channels
    {
        return result
    }

    for channel in channels
    {
        let component = parser.number(parser.nodes[id].values[channel], Swag.F64.NaN)
        if not Math.isFinite(component)
        {
            return {}
        }

        result.values[channel] = component == 0 ? 0.0 : component
    }

    result.channels = channels
    return result
}

private func matteByteColors(matte: SoftMaskMatte)->[3] u8
{
    var result: #returntype
    for channel in matte.channels
    {
        result[channel] = componentByte(cast(f32, Math.clamp(matte.values[channel], 0.0, 1.0)))
    }

    if matte.channels == 1
    {
        result[1] = result[0]
        result[2] = result[0]
    }

    return result
}

// A source mask can carry a matte only when it matches the dimensions of the image.
private func retainSoftMaskMatte(parser: *PdfParser, maskId: u32, channels: u8, width, height: s32, mask: *EncodedSoftMask)->bool
{
    let id = parser.dict(maskId, "Matte")
    if id == InvalidNode
    {
        return true
    }

    if (channels != 1 and channels != 3) or mask.width != width or mask.height != height
    {
        return false
    }

    let matte = readSoftMaskMatte(parser, id, channels)
    if not matte.channels
    {
        return false
    }

    for i in channels where matte.values[i] < 0.0 or matte.values[i] > 1.0
    {
        return false
    }

    mask.matte = matte
    return true
}

// Remove the matte from the straight color samples before rendering applies coverage.
private func removeSoftMaskMatte(parser: *PdfParser, maskId: u32, mask: *const SamplePlane, image: *Image, colorName: string)
{
    if mask.width != image.width or
       mask.height != image.height or
       (colorName != "DeviceRGB" and colorName != "DeviceGray")
    {
        return
    }

    let channels = colorName == "DeviceGray" ? 1_u8 : 3_u8
    let matte    = readSoftMaskMatte(parser, parser.dict(maskId, "Matte"), channels)
    if not matte.channels
    {
        return
    }

    removeMatteRgba8!{false}(image, matteByteColors(matte))
}

// Turns a top-down plane into a Pixel image, whose rows run bottom-up.
private func planeToImage(plane: *const SamplePlane, fill: maybe *const Color)->Image
{
    let width  = cast(u64, plane.width)
    let height = cast(u64, plane.height)

    // A plane is stored top-down and an image bottom-up, so the rows are reversed on the way
    // out. Building a second buffer to hand to `create` would walk every pixel one more time
    // for nothing: the rows go straight into the image's own storage.
    if not plane.alpha.count and not fill
    {
        var result = #move Image.create(plane.width, plane.height, .RGB8)
        let target = result.pixels.storage()
        let source = plane.colors.storage()
        if plane.grayscale
        {
            for row in height
            {
                expandGray8(target + row * cast(u64, result.rowStride), source + (height - row - 1) * width, width)
            }
        }
        else
        {
            let stride = width * 3
            for row in height
            {
                Memory.copy(target + row * cast(u64, result.rowStride), source + (height - row - 1) * stride, stride)
            }
        }

        return #move result
    }

    var result = #move Image.create(plane.width, plane.height, .RGBA8)
    let pixels = result.pixels.storage()

    // A stencil carries coverage and nothing else: its colour is the fill in force, so there
    // are no samples to read.
    if fill
    {
        let color = cast(u32, fill.r) | (cast(u32, fill.g) << 8) | (cast(u32, fill.b) << 16)
        if plane.alphaBottomUp
        {
            composeStencil8(pixels, plane.alpha.storage(), width * height, color)
            return #move result
        }

        for y in height
        {
            let out = pixels + (height - y - 1) * cast(u64, result.rowStride)
            composeStencil8(out, plane.alphaRow(y), width, color)
        }

        return #move result
    }

    let source = plane.colors.storage()
    if plane.grayscale
    {
        for y in height
        {
            let out = pixels + (height - y - 1) * cast(u64, result.rowStride)
            composeGrayRgba8(out, source + y * width, plane.alphaRow(y), width)
        }

        return #move result
    }

    if width >= 6
    {
        for y in height
        {
            let out    = pixels + (height - y - 1) * cast(u64, result.rowStride)
            let colors = source + y * width * 3
            composeRgba8!{false}(out, colors, plane.alphaRow(y), width)
        }

        return #move result
    }

    for y in height
    {
        var out       = pixels + (height - y - 1) * cast(u64, result.rowStride)
        var component = source + y * width * 3
        var coverage  = plane.alphaRow(y)
        for _ in width
        {
            out[0]    = component[0]
            out[1]    = component[1]
            out[2]    = component[2]
            out[3]    = coverage[0]
            out       += 4
            component += 3
            coverage  += 1
        }
    }

    return #move result
}

private func composePackedRgba8!{Format: PixelFormat}(destination: [*] u8, colors, alpha: [*] const u8, count: u64)
{
    #static if Format == .Gray8
    {
        composeGrayRgba8(destination, colors, alpha, count)
    }
    else
    {
        composeRgba8!{Format == .BGR8}(destination, colors, alpha, count)
    }
}

// Composes a packed image with its mask directly into bottom-up RGBA pixels.
private func maskedPackedImage!{Format: PixelFormat}(decoded: *const Image, mask: *const SamplePlane)->Image
{
    var result     = #move Image.create(decoded.width, decoded.height, .RGBA8)
    let width      = cast(u64, decoded.width)
    let height     = cast(u64, decoded.height)
    let maskWidth  = cast(u64, mask.width)
    let maskHeight = cast(u64, mask.height)
    let sameHeight = height == maskHeight
    if width == maskWidth and sameHeight and mask.alphaBottomUp
    {
        composePackedRgba8!{Format}(result.pixels.storage(), decoded.pixels.storage(), mask.alpha.storage(), width * height)
        return #move result
    }

    var columns: Array!{u32}
    var maskRow: Array!{u8}
    if width != maskWidth
    {
        columns.resize(width)
        maskRow.resize(width)
        for x in width
        {
            columns[x] = cast(u32, x * maskWidth / width)
        }
    }

    var previousMaskRow = Swag.U64.Max
    for row in height
    {
        let y        = height - row - 1
        let maskY    = sameHeight ? y : y * maskHeight / height
        var coverage = mask.alphaRow(maskY)
        if columns.count
        {
            if maskY != previousMaskRow
            {
                for x in width
                {
                    maskRow[x] = coverage[columns[x]]
                }

                previousMaskRow = maskY
            }

            coverage = maskRow.storage()
        }

        let colors = decoded.pixels.storage() + row * cast(u64, decoded.rowStride)
        let target = result.pixels.storage() + row * cast(u64, result.rowStride)
        composePackedRgba8!{Format}(target, colors, coverage, width)
    }

    return #move result
}

// Tests the already decoded frame's shape before carrying the original compressed samples
// to an editable document. JPEG markers before the start of scan are length-prefixed.
private func matchesJpegFrame(bytes: [..] const u8, width, height: s32, channels: u8)->bool
{
    if bytes.count < 4 or bytes[0] != 0xFF or bytes[1] != 0xD8
    {
        return false
    }

    var cursor = 2_u64
    while bytes.count - cursor >= 4
    {
        if bytes[cursor] != 0xFF
        {
            return false
        }

        cursor += 1
        while cursor < bytes.count and bytes[cursor] == 0xFF
        {
            cursor += 1
        }

        if bytes.count - cursor < 3
        {
            return false
        }

        let marker = bytes[cursor]
        cursor += 1
        if marker == 0xDA or marker == 0xD9
        {
            return false
        }

        let length = (cast(u64, bytes[cursor]) << 8) | bytes[cursor + 1]
        if length < 2 or length > bytes.count - cursor
        {
            return false
        }

        if marker == 0xC0 or marker == 0xC1 or marker == 0xC2
        {
            if length < 8
            {
                return false
            }

            let y = (cast(s32, bytes[cursor + 3]) << 8) | bytes[cursor + 4]
            let x = (cast(s32, bytes[cursor + 5]) << 8) | bytes[cursor + 6]
            return bytes[cursor + 2] == 8 and bytes[cursor + 7] == channels and x == width and y == height
        }

        cursor += length
    }

    return false
}

// Resolve only name chains that end in a direct JPEG device space.
private func resolveJpegDeviceName(parser: *PdfParser, name: string, resourcesId: u32)->string
{
    if name == ""
    {
        return ""
    }

    let spaces = parser.dict(resourcesId, "ColorSpace")
    if spaces == InvalidNode
    {
        return ""
    }

    var current = name
    for _ in 8
    {
        switch current
        {
        case "DeviceGray": return parser.dictRaw(spaces, "DefaultGray") == InvalidNode ? "DeviceGray" : ""
        case "DeviceRGB":  return parser.dictRaw(spaces, "DefaultRGB") == InvalidNode ? "DeviceRGB" : ""
        case "DeviceCMYK", "G", "RGB", "CMYK", "CalGray", "CalRGB", "Pattern": return ""
        }

        let target = parser.dict(spaces, current)
        if target == InvalidNode or parser.nodes[target].kind != .Name
        {
            break
        }

        current = parser.nodes[target].text.toString()
    }

    return ""
}

// The DCT filter can be wrapped by other stream filters with their own parameters.
private func jpegColorTransform(parser: *PdfParser, nodeId, parameters: u32)->s64
{
    var codecParameters = parameters
    if parser.nodes[parameters].kind == .Array
    {
        let filter = parser.dict(nodeId, "Filter")
        let index  = parser.nodes[filter].kind == .Array ? parser.nodes[filter].values.count - 1 : 0
        codecParameters = parser.filterParameters(nodeId, index)
    }

    return parser.integer(parser.dict(codecParameters, "ColorTransform"), -1)
}

// An explicit transform can be written back when the DCT filter owns its complete dictionary.
private func reusableJpegColorTransform(parser: *PdfParser, nodeId, parameters: u32)->s8
{
    if parser.nodes[parameters].kind != .Dictionary or parser.nodes[parameters].entries.count != 1
    {
        return -1
    }

    if not simpleJpegFilter(parser, nodeId)
    {
        return -1
    }

    let transform = parser.integer(parser.dict(parameters, "ColorTransform"), -1)
    return transform == 0 or transform == 1 ? cast(s8, transform) : -1
}

private func sameJpegDeclaration(parser: *PdfParser, nodeId: u32, image: *const Image)->bool
{
    return parser.integer(parser.dict(nodeId, "Width")) == image.width and
           parser.integer(parser.dict(nodeId, "Height")) == image.height and
           parser.integer(parser.dict(nodeId, "BitsPerComponent"), 8) == 8
}

private func retainedJpegDescriptor(parser: *PdfParser, nodeId, decodeId: u32, channels, inverted: u8, transform: s8, preserveOptional = false)->EncodedImageStream
{
    let interpolate = parser.dict(nodeId, "Interpolate")
    var result      = EncodedImageStream{channels: channels, invertedSamples: inverted, interpolate: parser.boolean(interpolate), jpegColorTransform: transform}
    if transform >= 0 or preserveOptional
    {
        result.decodePresent      = decodeId != InvalidNode
        result.interpolatePresent = interpolate != InvalidNode and parser.nodes[interpolate].kind == .Boolean
    }

    return result
}

private func retainedJpegChannels(parser: *PdfParser, colorName: string, raw: [..] const u8, image: *const Image, canKeepSamples: bool)->u8
{
    let colorBytes = image.pixelFormat == .Gray8 ? image.byteCount * 3 : image.byteCount
    if not parser.retainEncodedStreams or
       raw.count >= colorBytes or
       not canKeepSamples
    {
        return 0
    }

    var channels: u8
    switch colorName
    {
    case "DeviceGray": channels = 1
    case "DeviceRGB":  channels = 3
    case "DeviceCMYK": channels = 4
    default: return 0
    }

    return matchesJpegFrame(raw, image.width, image.height, channels) ? channels : 0
}

// A fractional device decode is applied to the original JPEG samples on reopening.
private func retainRangedJpeg(parser: *PdfParser, nodeId, resourcesId, decodeId: u32, colorName: string, raw: [..] const u8, image: *const Image)->EncodedImageStream
{
    var result: #returntype
    if not simpleJpegFilter(parser, nodeId) or
       not sameJpegDeclaration(parser, nodeId, image) or
       parser.dict(nodeId, "Intent") != InvalidNode
    {
        return result
    }

    let spaces    = parser.dict(resourcesId, "ColorSpace")
    let alternate = colorName == "DeviceGray" ? "DefaultGray" : "DefaultRGB"
    if parser.dictRaw(spaces, alternate) != InvalidNode
    {
        return result
    }

    let interpolate = parser.dict(nodeId, "Interpolate")
    if interpolate != InvalidNode and parser.nodes[interpolate].kind != .Boolean
    {
        return result
    }

    let channels = retainedJpegChannels(parser, colorName, raw, image, true)
    if not channels
    {
        return result
    }

    let ranges = readDeviceDecodeRanges(parser, decodeId, channels)
    if ranges.identity or
       ranges.canonical or
       parser.nodes[decodeId].values.count != cast(u64, channels) * 2
    {
        return result
    }

    result = #move retainedJpegDescriptor(parser, nodeId, decodeId, channels, 0, -1, preserveOptional: true)
    for channel in channels
    {
        let start = ranges.minimum[channel]
        let end   = ranges.maximum[channel]
        result.decodeBounds.add(start == 0 ? 0.0 : start)
        result.decodeBounds.add(end == 0 ? 0.0 : end)
    }

    return result
}

// Keep a single supported lossless filter whose dictionary can be reconstructed.
private func retainLosslessImage(parser: *PdfParser, nodeId: u32, width: s32, colorBytes: u64, channels: u8, resourcesId = InvalidNode, indexed = false)->EncodedImageStream
{
    var result: #returntype
    if not parser.retainEncodedStreams or parser.boolean(parser.dict(nodeId, "ImageMask"), false)
    {
        return result
    }

    let bits     = parser.integer(parser.dict(nodeId, "BitsPerComponent"), 8)
    let decodeId = parser.dict(nodeId, "Decode")
    var ranges: DeviceDecodeRanges
    if decodeId != InvalidNode
    {
        // The fallback writer can quantize 16-bit samples to a substantially smaller stream.
        if bits == 16 or indexed or (channels != 1 and channels != 3)
        {
            return result
        }

        let space = parser.name(parser.dict(nodeId, "ColorSpace"))
        if space != (channels == 1 ? "DeviceGray" : "DeviceRGB")
        {
            return result
        }

        let spaces = parser.dict(resourcesId, "ColorSpace")
        if parser.dictRaw(spaces, channels == 1 ? "DefaultGray" : "DefaultRGB") != InvalidNode
        {
            return result
        }

        ranges = readDeviceDecodeRanges(parser, decodeId, channels)
        if not ranges.canonical
        {
            return result
        }
    }

    let parameters = parser.dict(nodeId, "DecodeParms")
    if parameters != InvalidNode and parser.nodes[parameters].kind != .Dictionary
    {
        return result
    }

    var predictor = 1_u8
    var codec: EncodedImageFilter
    var fax:   EncodedFaxParameters
    switch parser.name(parser.dict(nodeId, "Filter"))
    {
    case "FlateDecode", "Fl":
        codec     = .Flate
        predictor = retainedFlatePredictor(parser, parameters, width, bits, channels)
        if not predictor
        {
            return result
        }

    case "CCITTFaxDecode", "CCF":
        codec = .Ccitt
        if indexed or
           channels != 1 or
           bits != 1 or
           parser.integer(parser.dict(parameters, "Columns"), 1728) != width
        {
            return result
        }

        fax.k           = parser.integer(parser.dict(parameters, "K"), 0)
        fax.rows        = parser.integer(parser.dict(parameters, "Rows"), -1)
        fax.damagedRows = parser.integer(parser.dict(parameters, "DamagedRowsBeforeError"), 0)
        fax.blackIs1    = parser.boolean(parser.dict(parameters, "BlackIs1"), false)
        fax.byteAlign   = parser.boolean(parser.dict(parameters, "EncodedByteAlign"), false)
        fax.endOfLine   = parser.boolean(parser.dict(parameters, "EndOfLine"), false)
        fax.endOfBlock  = parser.boolean(parser.dict(parameters, "EndOfBlock"), true)

    case "JBIG2Decode":
        let spaces = parser.dict(resourcesId, "ColorSpace")
        if indexed or
           channels != 1 or
           bits != 1 or
           parameters != InvalidNode or
           parser.name(parser.dict(nodeId, "ColorSpace")) != "DeviceGray" or
           parser.dictRaw(spaces, "DefaultGray") != InvalidNode or
           parser.dict(nodeId, "Intent") != InvalidNode
        {
            return result
        }

        codec = .Jbig2

    default:
        return result
    }

    let interpolate = parser.dict(nodeId, "Interpolate")
    let data        = parser.nodes[nodeId].stream
    if not data.count or
       data.count >= colorBytes or
       (codec == .Jbig2 and interpolate != InvalidNode and parser.nodes[interpolate].kind != .Boolean)
    {
        return result
    }

    result.bytes.add(data)
    result.filter             = codec
    result.channels           = channels
    result.bits               = cast(u8, bits)
    result.predictor          = predictor
    result.interpolate        = parser.boolean(interpolate)
    result.decodePresent      = decodeId != InvalidNode
    result.invertedSamples    = ranges.inverted
    result.interpolatePresent = (result.decodePresent or codec == .Jbig2) and
                                interpolate != InvalidNode and
                                parser.nodes[interpolate].kind == .Boolean
    result.fax = fax
    return result
}

private func readLosslessImageMask(parser: *PdfParser, nodeId, maskId, resourcesId: u32, colorName: string, plane: *const SamplePlane, encoded: *EncodedImageStream)->SamplePlane fail
{
    let channels = colorName == "DeviceGray" ? 1_u8 : 3_u8
    let intent   = parser.dict(nodeId, "Intent")
    let spaces   = parser.dict(resourcesId, "ColorSpace")
    let filter   = parser.name(parser.dict(nodeId, "Filter"))
    if not validImageIntent(parser, intent) or
       parser.dictRaw(spaces, "DefaultGray") != InvalidNode or
       (channels == 3 and parser.dictRaw(spaces, "DefaultRGB") != InvalidNode) or
       parser.integer(parser.dict(nodeId, "BitsPerComponent"), 8) != 8 or
       (filter != "FlateDecode" and filter != "Fl")
    {
        return try readMaskPlane(parser, maskId, resourcesId, false)
    }

    let colorBytes = cast(u64, plane.width) * cast(u64, plane.height) * channels
    var source     = #move retainLosslessImage(parser, nodeId, plane.width, colorBytes, channels, resourcesId)
    var retained: EncodedSoftMask
    var result     = #move try readMaskPlane(parser, maskId, resourcesId, false, source.bytes.count ? ref retained : null)
    if retained.bytes.count and retainSoftMaskMatte(parser, maskId, channels, plane.width, plane.height, ref retained)
    {
        let interpolate = parser.dict(nodeId, "Interpolate")
        source.interpolatePresent = interpolate != InvalidNode and parser.nodes[interpolate].kind == .Boolean
        retained.imageIntent      = String.from(parser.name(intent))
        source.retainMask(#move retained)
        deref encoded = #move source
    }

    return #move result
}

// Keeps one reference in the cache while each page owns its own reference.
private func cacheDecodedImage(parser: *PdfParser, nodeId, resourcesId: u32, deviceOnly: bool, image: #move Image)->ImageReference
{
    var encoded: EncodedImageStream
    return cacheDecodedImage(parser, nodeId, resourcesId, deviceOnly, #move image, #move encoded)
}

private func cacheDecodedImage(parser: *PdfParser, nodeId, resourcesId: u32, deviceOnly: bool, image: #move Image, encoded: #move EncodedImageStream)->ImageReference
{
    // A small image with or without alpha can be magnified by pixel replication, as a reference
    // renderer does once an image grows fourfold and does not ask for smooth sampling.
    let opaque = image.byteCount <= 256 * 1024 and
                 (image.pixelFormat == .RGB8 or
                  image.pixelFormat == .BGR8 or
                  image.pixelFormat == .Gray8 or
                  image.pixelFormat == .RGBA8 or
                  image.pixelFormat == .BGRA8 or
                  image.pixelFormat == .GrayAlpha8)
    var source      = #move encoded
    let record      = parser.retainEncodedStreams and not source.interpolatePresent
    let hint        = opaque or record ? parser.dict(nodeId, "Interpolate") : InvalidNode
    let interpolate = parser.boolean(hint)
    if record and hint != InvalidNode and parser.nodes[hint].kind == .Boolean
    {
        source.interpolate        = interpolate
        source.interpolatePresent = true
    }

    let size   = image.byteCount + source.byteCount()
    var result = #move ImageReference.create(#move image, #move source, opaque and not interpolate)
    if parser.imageCacheBytes + size <= imageCacheBudget()
    {
        parser.imageCacheBytes += size
        if deviceOnly
        {
            parser.deviceImageCache[nodeId] = result
        }
        else
        {
            parser.imageCache[imageCacheKey(nodeId, resourcesId)] = result
        }
    }

    return #move result
}

// Supports a small set of exact DeviceN tint functions used by common JPX files.
private func jpxDeviceNToRgb(parser: *PdfParser, colorSpace: u32)->u32
{
    let values = parser.nodes[colorSpace].values
    if values.count != 4 or
       parser.name(values[0]) != "DeviceN" or
       parser.name(values[2]) != "DeviceRGB"
    {
        return 0
    }

    let names = parser.resolve(values[1])
    if names == InvalidNode or
       parser.nodes[names].kind != .Array or
       (parser.nodes[names].values.count != 2 and parser.nodes[names].values.count != 5)
    {
        return 0
    }

    let channels = parser.nodes[names].values.count
    let tint     = parser.resolve(values[3])
    if tint == InvalidNode or
       parser.nodes[tint].kind != .Dictionary or
       parser.integer(parser.dict(tint, "FunctionType")) != 4 or
       parser.hasStreamFilters(tint)
    {
        return 0
    }

    for colorant, i in parser.nodes[names].values
    {
        let name = parser.name(colorant)
        if not name.count or name == "None" or name == "All"
        {
            return 0
        }

        for earlier in i
        {
            if parser.name(parser.nodes[names].values[earlier]) == name
            {
                return 0
            }
        }
    }

    var domain: [10] f64
    var range:  [6] f64
    if not readTintNumbers(parser, parser.dict(tint, "Domain"), domain[until channels * 2]) or
       not readTintNumbers(parser, parser.dict(tint, "Range"), range)
    {
        return 0
    }

    for i in channels * 2
    {
        if domain[i] != cast(f64, i % 2)
        {
            return 0
        }
    }

    for number, i in range
    {
        if number != cast(f64, i % 2)
        {
            return 0
        }
    }

    let bytes = parser.nodes[tint].stream
    if not bytes.count or bytes.count > 64
    {
        return 0
    }

    var function = PdfParser{bytes: bytes}
    function.skip()
    if not function.startsWith("{")
    {
        return 0
    }

    function.pos += 1
    var code: Array!{u8}
    for
    {
        function.skip()
        if function.pos >= bytes.count or function.startsWith("}")
        {
            break
        }

        code.add(bytes[function.pos])
        function.pos += 1
    }

    if not function.startsWith("}")
    {
        return 0
    }

    function.pos += 1
    function.skip()
    if function.pos != bytes.count
    {
        return 0
    }

    let instructions = code.toSlice()
    if channels == 2 and Slice.equals(instructions, "0")
    {
        return 2
    }

    if channels == 5 and Slice.equals(instructions, "exchpopexchpop")
    {
        return 5
    }

    return 0
}

private func decodeJpxImage(parser: *PdfParser, nodeId, resourcesId, maskId, explicitMask: u32, stencil: bool, sampled: *bool)->Image fail
{
    let alpha = parser.integer(parser.dict(nodeId, "SMaskInData"))
    if alpha < 0 or alpha > 2 or (alpha and (maskId != InvalidNode or explicitMask != InvalidNode))
    {
        fail UnsupportedFormatError{"PDF JPEG 2000 embedded alpha mode is unsupported"}
    }

    if explicitMask != InvalidNode and parser.nodes[explicitMask].kind == .Array
    {
        fail UnsupportedFormatError{"PDF JPEG 2000 color-key masks are unsupported"}
    }

    let colorSpace = parser.dict(nodeId, "ColorSpace")
    let name       = parser.name(colorSpace)
    let cmyk       = name == "DeviceCMYK"
    if cmyk and parser.dictRaw(parser.dict(resourcesId, "ColorSpace"), "DefaultCMYK") != InvalidNode
    {
        fail UnsupportedFormatError{"PDF JPEG 2000 custom default CMYK space is unsupported"}
    }

    var sampledChannels, deviceNChannels: u32
    if not alpha and
       maskId == InvalidNode and
       explicitMask == InvalidNode and
       parser.integer(parser.dict(nodeId, "BitsPerComponent"), 8) == 8 and
       parser.dictRaw(nodeId, "Decode") == InvalidNode and
       parser.dictRaw(nodeId, "DecodeParms") == InvalidNode
    {
        let spaces = parser.dict(resourcesId, "ColorSpace")
        if name == "DeviceGray" and parser.dictRaw(spaces, "DefaultGray") == InvalidNode
        {
            sampledChannels = 1
        }
        else if parser.dictRaw(spaces, "DefaultRGB") == InvalidNode and name == "DeviceRGB"
        {
            sampledChannels = 3
        }
    }

    if not alpha and
       maskId == InvalidNode and
       explicitMask == InvalidNode and
       parser.integer(parser.dict(nodeId, "BitsPerComponent"), 8) == 8 and
       parser.dictRaw(nodeId, "Decode") == InvalidNode and
       parser.dictRaw(nodeId, "DecodeParms") == InvalidNode and
       parser.dictRaw(parser.dict(resourcesId, "ColorSpace"), "DefaultRGB") == InvalidNode and
       colorSpace != InvalidNode and
       parser.nodes[colorSpace].kind == .Array and
       parser.nodes[colorSpace].values.count > 0 and
       parser.name(parser.nodes[colorSpace].values[0]) == "DeviceN"
    {
        deviceNChannels = jpxDeviceNToRgb(parser, colorSpace)
        if deviceNChannels
        {
            sampledChannels = deviceNChannels
        }
    }

    let deviceN       = deviceNChannels != 0
    var image         = #move try readJpxImage(parser, nodeId, cmyk, sampledChannels, deviceN, sampled)
    let embeddedAlpha = image.pixelFormat.hasAlpha()
    let gray          = image.pixelFormat.channels() <= 2
    if colorSpace != InvalidNode and not cmyk and not (deviceN and deref sampled)
    {
        let device = name == "DeviceGray" or name == "DeviceRGB" ? name : resolveJpegDeviceName(parser, name, resourcesId)
        if (gray and device != "DeviceGray") or (not gray and device != "DeviceRGB")
        {
            fail UnsupportedFormatError{"PDF JPEG 2000 color space needs matching device gray or RGB samples"}
        }
    }

    if alpha and not embeddedAlpha
    {
        fail InvalidFormatError{"PDF JPEG 2000 image is missing its declared alpha channel"}
    }

    image.convertTo(alpha ? .RGBA8 : (gray ? .Gray8 : .RGB8))
    if alpha == 2
    {
        // SMaskInData describes the PDF samples even when the JP2 header marks straight alpha.
        let matteId = parser.dict(nodeId, "Matte")
        let matte   = readSoftMaskMatte(parser, matteId, gray ? 1_u8 : 3_u8)
        if matteId != InvalidNode and not matte.channels
        {
            fail InvalidFormatError{"PDF JPEG 2000 matte needs one value per color channel"}
        }

        removeMatteRgba8!{true}(ref image, matteByteColors(matte))
    }

    if maskId == InvalidNode
    {
        return #move image
    }

    let mask = #move try readMaskPlane(parser, maskId, resourcesId, stencil)
    if gray
    {
        return maskedPackedImage!{PixelFormat.Gray8}(ref image, ref mask)
    }

    return maskedPackedImage!{PixelFormat.RGB8}(ref image, ref mask)
}

// Keep the compressed samples when the writer can reproduce their image declaration.
private func retainOpaqueJpxImage(parser: *PdfParser, nodeId, resourcesId: u32, gray: bool, image: *const Image)->EncodedImageStream
{
    var result: #returntype
    let bytes = parser.nodes[nodeId].stream
    if not bytes.count or
       bytes.count >= image.byteCount or
       parser.name(parser.dict(nodeId, "Filter")) != "JPXDecode" or
       parser.integer(parser.dict(nodeId, "BitsPerComponent")) != 8 or
       parser.dict(nodeId, "Decode") != InvalidNode or
       parser.dict(nodeId, "DecodeParms") != InvalidNode or
       parser.dict(nodeId, "SMaskInData") != InvalidNode or
       parser.dict(nodeId, "Matte") != InvalidNode or
       parser.dict(nodeId, "Intent") != InvalidNode
    {
        return result
    }

    let spaces    = parser.dict(resourcesId, "ColorSpace")
    let alternate = gray ? "DefaultGray" : "DefaultRGB"
    if parser.dictRaw(spaces, alternate) != InvalidNode
    {
        return result
    }

    let interpolate = parser.dict(nodeId, "Interpolate")
    if interpolate != InvalidNode and parser.nodes[interpolate].kind != .Boolean
    {
        return result
    }

    result.filter             = .Jpx
    result.channels           = gray ? 1 : 3
    result.interpolate        = parser.boolean(interpolate)
    result.interpolatePresent = interpolate != InvalidNode
    result.bytes.add(bytes)
    return result
}

// Separate byte and entry limits bound both decoded pixels and hash-table storage.
private const MinJpxPreviewBytes = 16 * 1024 * 1024_u64
private const MinJpxPreviews     = 256_u64

private func maxJpxPreviewBytes()->u64 => Hardware.memoryShare(MinJpxPreviewBytes)

private func maxJpxPreviews()->u64 => Hardware.itemShare(MinJpxPreviews, 1024 * 1024_u64)

// A reduced image is shared by placements that select the same dimensions.
internal func decodeJpxRasterPreview(parser: *PdfParser, nodeId, resourcesId: u32, transform: Transform2)->ImageReference
{
    if parser.name(parser.dict(nodeId, "Filter")) != "JPXDecode" or
       parser.dictRaw(nodeId, "ImageMask") != InvalidNode or
       parser.dictRaw(nodeId, "SMask") != InvalidNode or
       parser.dictRaw(nodeId, "Mask") != InvalidNode or
       parser.dictRaw(nodeId, "SMaskInData") != InvalidNode or
       parser.dictRaw(nodeId, "Matte") != InvalidNode or
       parser.dictRaw(nodeId, "Decode") != InvalidNode or
       parser.dictRaw(nodeId, "DecodeParms") != InvalidNode
    {
        return {}
    }

    let diagonal = transform.m12 == 0 and transform.m21 == 0
    if not diagonal and (transform.m11 != 0 or transform.m22 != 0)
    {
        return {}
    }

    let sourceWidth  = parser.integer(parser.dict(nodeId, "Width"))
    let sourceHeight = parser.integer(parser.dict(nodeId, "Height"))
    let targetWidth  = Math.ceil(Math.abs(diagonal ? transform.m11 : transform.m12) * parser.jpxPreviewScale)
    let targetHeight = Math.ceil(Math.abs(diagonal ? transform.m22 : transform.m21) * parser.jpxPreviewScale)
    if sourceWidth <= 0 or
       sourceWidth > Swag.S32.Max or
       sourceHeight <= 0 or
       sourceHeight > Swag.S32.Max or
       targetWidth <= 0 or
       targetHeight <= 0 or
       not Math.isFinite(targetWidth) or
       not Math.isFinite(targetHeight) or
       targetWidth > cast(f32, sourceWidth / 2) or
       targetHeight > cast(f32, sourceHeight / 2)
    {
        return {}
    }

    let colorId = parser.dictRaw(nodeId, "ColorSpace")
    let color   = parser.name(colorId)
    if colorId != InvalidNode and color != "DeviceGray" and color != "DeviceRGB"
    {
        return {}
    }

    let spaces = parser.dict(resourcesId, "ColorSpace")
    if parser.dictRaw(spaces, "DefaultGray") != InvalidNode or
       parser.dictRaw(spaces, "DefaultRGB") != InvalidNode
    {
        return {}
    }

    let bytes         = parser.nodes[nodeId].stream
    let width         = cast(s32, sourceWidth)
    let height        = cast(s32, sourceHeight)
    let minimumWidth  = cast(u32, targetWidth)
    let minimumHeight = cast(u32, targetHeight)
    var preview       = #move catch Jp2.loadPreview(bytes, width, height, minimumWidth, minimumHeight, {decodePixels: false, decodeMetadata: false}) orelse Image{}
    if not preview.width or
       preview.byteCount > maxJpxPreviewBytes() or
       (color == "DeviceGray" and preview.pixelFormat != .Gray8) or
       (color == "DeviceRGB" and preview.pixelFormat != .RGB8)
    {
        return {}
    }

    let key = JpxPreviewKey{imageCacheKey(nodeId, resourcesId), preview.width, preview.height}
    if let cached = parser.jpxPreviewCache.tryFind(key)
    {
        var result: #returntype = cached.value
        return result
    }

    preview = #move catch Jp2.loadPreview(bytes, width, height, minimumWidth, minimumHeight, {decodeMetadata: false}) orelse Image{}
    if not preview.width
    {
        return {}
    }

    let size = preview.byteCount
    if parser.jpxPreviewCacheBytes + size > maxJpxPreviewBytes() or parser.jpxPreviewCache.count >= maxJpxPreviews()
    {
        parser.jpxPreviewCache.clear()
        parser.jpxPreviewCacheBytes = 0
    }

    var result = #move ImageReference.create(#move preview)
    parser.jpxPreviewCache[key] = result
    parser.jpxPreviewCacheBytes += size
    return #move result
}

// A stencil can reuse its packed coverage independently of the color of each paint operation.
private func retainStencilStream(parser: *PdfParser, imageId: u32, width, height: s32, fill: Color)->EncodedImageStream
{
    var result: #returntype
    let filter = parser.name(parser.dict(imageId, "Filter"))
    if (filter != "FlateDecode" and filter != "Fl") or
       parser.integer(parser.dict(imageId, "BitsPerComponent"), 1) != 1 or
       parser.dictRaw(imageId, "ColorSpace") != InvalidNode or
       parser.dictRaw(imageId, "Mask") != InvalidNode or
       parser.dictRaw(imageId, "SMask") != InvalidNode or
       parser.dictRaw(imageId, "Intent") != InvalidNode or
       fill.a != 255
    {
        return result
    }

    let raw       = parser.nodes[imageId].stream
    let predictor = retainedFlatePredictor(parser, parser.dict(imageId, "DecodeParms"), width, 1, 1)
    if not raw.count or raw.count >= cast(u64, width) * cast(u64, height) * 4 or not predictor
    {
        return result
    }

    let decode = parser.dict(imageId, "Decode")
    let ranges = readDeviceDecodeRanges(parser, decode, 1)
    if decode != InvalidNode and not ranges.canonical
    {
        return result
    }

    let interpolate = parser.dict(imageId, "Interpolate")
    if interpolate != InvalidNode and parser.nodes[interpolate].kind != .Boolean
    {
        return result
    }

    result.bytes.add(raw)
    result.channels           = 1
    result.bits               = 1
    result.filter             = .Flate
    result.predictor          = predictor
    result.invertedSamples    = ranges.inverted
    result.stencilTint        = fill.argb
    result.decodePresent      = decode != InvalidNode
    result.interpolate        = parser.boolean(interpolate)
    result.interpolatePresent = interpolate != InvalidNode
    return result
}

internal struct StencilImageKey
{
    nodeId, tint, retain: u32
}

private func readStencilPlane(parser: *PdfParser, nodeId, resourcesId: u32, cache: bool, scratch: *SamplePlane)->*const SamplePlane fail
{
    if cache
    {
        if let stored = parser.stencilPlanes.tryFind(nodeId)
        {
            return ref stored.value
        }
    }

    deref scratch = #move try readMaskPlane(parser, nodeId, resourcesId, true)
    if cache and scratch.alpha.count <= 64 * 1024 and parser.stencilPlanes.count < 64
    {
        let size = scratch.alpha.capacity + 4 * #sizeof(HashTableEntry!{u32, SamplePlane})
        if size <= imageCacheBudget() - parser.imageCacheBytes
        {
            let stored = parser.stencilPlanes.add(nodeId, #move deref scratch)
            parser.imageCacheBytes += size
            return ref stored.value
        }
    }

    return scratch
}

private func decodeStencil(parser: *PdfParser, nodeId, resourcesId: u32, fill: Color, retain, cache: bool)->ImageReference fail
{
    // Share tinted XObjects with matching uses. Different colors share only the coverage.
    let key = StencilImageKey{nodeId, fill.argb, cast(u32, retain)}
    if cache
    {
        if let stored = parser.tintedStencils.tryFind(key)
        {
            var shared: #returntype = stored.value
            return shared
        }
    }

    var scratch: SamplePlane
    let plane = try readStencilPlane(parser, nodeId, resourcesId, cache, ref scratch)
    var image = #move planeToImage(plane, ref fill)
    var encoded: EncodedImageStream
    if retain
    {
        encoded = #move retainStencilStream(parser, nodeId, image.width, image.height, fill)
    }

    let size   = image.pixels.capacity + encoded.bytes.capacity + 4 * #sizeof(HashTableEntry!{StencilImageKey, ImageReference})
    let sharp  = image.byteCount <= 256 * 1024 and not parser.boolean(parser.dict(nodeId, "Interpolate"))
    var result = #move ImageReference.create(#move image, #move encoded, sharp, true)
    if cache and
       parser.tintedStencils.count < 128 and
       size <= imageCacheBudget() - parser.imageCacheBytes
    {
        discard parser.tintedStencils.add(key, result)
        parser.imageCacheBytes += size
    }

    return #move result
}

internal func decodeImage(parser: *PdfParser, nodeId, resourcesId: u32, fillColor: Color, keepStencil = false, cacheStencil = false)->ImageReference fail
{
    if parser.boolean(parser.dict(nodeId, "ImageMask"))
    {
        return try decodeStencil(parser, nodeId, resourcesId, fillColor, keepStencil and parser.retainEncodedStreams, cacheStencil)
    }

    let resourceIndependent = parser.deviceImageCache.tryFind(nodeId)
    if resourceIndependent
    {
        var result: #returntype = resourceIndependent.value
        return result
    }

    let local = parser.imageCache.tryFind(imageCacheKey(nodeId, resourcesId))
    if local
    {
        var result: #returntype = local.value
        return result
    }

    // A soft mask, or a stencil named through /Mask, supplies the alpha channel.
    var maskId       = parser.dict(nodeId, "SMask")
    let explicitMask = parser.dict(nodeId, "Mask")
    var stencil      = false
    if maskId == InvalidNode
    {
        if explicitMask != InvalidNode and parser.nodes[explicitMask].kind == .Dictionary
        {
            maskId  = explicitMask
            stencil = true
        }
    }

    // Named spaces share cached pixels only under the resource dictionary that resolved them.
    let colorName     = parser.name(parser.dict(nodeId, "ColorSpace"))
    let literalDevice = colorName == "DeviceRGB" or colorName == "DeviceGray" or colorName == "DeviceCMYK"
    let unmasked      = maskId == InvalidNode and explicitMask == InvalidNode
    let deviceOnly    = unmasked and literalDevice
    let codec         = parser.imageCodec(nodeId)
    if codec == "JPXDecode"
    {
        var sampled = false
        var image   = #move try decodeJpxImage(parser, nodeId, resourcesId, maskId, explicitMask, stencil, ref sampled)
        if parser.retainEncodedStreams and
           unmasked and
           (colorName == "DeviceGray" or colorName == "DeviceRGB")
        {
            // Resource defaults can change whether the source dictionary can be reproduced.
            var encoded = #move retainOpaqueJpxImage(parser, nodeId, resourcesId, colorName == "DeviceGray", ref image)
            return cacheDecodedImage(parser, nodeId, resourcesId, false, #move image, #move encoded)
        }

        return cacheDecodedImage(parser, nodeId, resourcesId, deviceOnly and not sampled and colorName != "DeviceCMYK", #move image)
    }

    // A default gray space affects whether a JBIG2 stream can be kept for saving.
    let shareDeviceRaster = deviceOnly and
                            (not parser.retainEncodedStreams or
                             codec != "" or
                             colorName != "DeviceGray" or
                             parser.name(parser.dict(nodeId, "Filter")) != "JBIG2Decode")
    let deviceChannels = colorName == "DeviceGray" ? 1_u8 : (colorName == "DeviceCMYK" ? 4_u8 : 3_u8)
    var encodedSource: EncodedImageStream
    var plane, mask:   SamplePlane
    if codec != ""
    {
        if codec != "DCTDecode" and codec != "DCT"
        {
            fail UnsupportedFormatError{"PDF image codec is not supported"}
        }

        let jpegColor          = literalDevice ? colorName : resolveJpegDeviceName(parser, colorName, resourcesId)
        let parameters         = parser.dict(nodeId, "DecodeParms")
        let colorTransform     = jpegColor == "DeviceRGB" and parameters != InvalidNode ? jpegColorTransform(parser, nodeId, parameters) : -1
        let supportedRgbDecode = parameters == InvalidNode or colorTransform == 0 or colorTransform == 1
        var retainedTransform  = -1_s8
        if parser.retainEncodedStreams and
           parameters != InvalidNode and
           (jpegColor == "DeviceGray" or jpegColor == "DeviceRGB")
        {
            retainedTransform = reusableJpegColorTransform(parser, nodeId, parameters)
        }

        let hasKey = maskId == InvalidNode and
                     explicitMask != InvalidNode and
                     parser.nodes[explicitMask].kind == .Array
        var keyComponents: u8
        if hasKey
        {
            switch jpegColor
            {
            case "DeviceGray": keyComponents = 1
            case "DeviceRGB" where supportedRgbDecode:         keyComponents = 3
            case "DeviceCMYK" where parameters == InvalidNode: keyComponents = 4
            }
        }

        var owned: Array!{u8}
        let raw     = try jpegStreamBytes(parser, nodeId, ref owned)
        let options = DecodeOptions{keepJpegGrayscale: jpegColor == "DeviceGray",
                                    keepJpegRgbSamples: colorTransform == 0}
        var decoded:         Image
        var canReuseDecode = false
        var invertedSamples: u8
        let decodeId       = parser.dict(nodeId, "Decode")
        if colorName == "DeviceCMYK" and
           parameters == InvalidNode and
           (deviceOnly or maskId != InvalidNode or hasKey)
        {
            var ranges: [4] Vector2 = [{0, 1}, {0, 1}, {0, 1}, {0, 1}]
            if decodeId != InvalidNode and
               parser.nodes[decodeId].kind == .Array and
               parser.nodes[decodeId].values.count >= 8
            {
                canReuseDecode = parser.nodes[decodeId].values.count == 8
                for component in 4
                {
                    let lower = parser.nodes[decodeId].values[component * 2]
                    let upper = parser.nodes[decodeId].values[component * 2 + 1]
                    if canReuseDecode
                    {
                        let startNode = parser.resolve(lower)
                        let endNode   = parser.resolve(upper)
                        if startNode == InvalidNode or endNode == InvalidNode
                        {
                            canReuseDecode = false
                        }
                        else
                        {
                            let startKind = parser.nodes[startNode].kind
                            let endKind   = parser.nodes[endNode].kind
                            canReuseDecode = (startKind == .Integer or startKind == .Real) and
                                             (endKind == .Integer or endKind == .Real)
                        }
                    }

                    let start = parser.number(lower)
                    let end   = parser.number(upper)
                    ranges[component] = {cast(f32, start), cast(f32, end)}
                    if start == 1 and end == 0
                    {
                        invertedSamples |= 1_u8 << component
                    }
                    else if start != 0 or end != 1
                    {
                        canReuseDecode = false
                    }
                }
            }

            if hasKey and keyComponents == 4
            {
                let colorKey = try readJpegColorKey(parser, explicitMask, keyComponents)
                var keyed    = try Jpg.decodeCmykKeyed(raw, ranges, colorKey.bounds)
                return cacheDecodedImage(parser, nodeId, resourcesId, false, #move keyed)
            }

            decoded = #move try Jpg.decodeCmyk(raw, ranges)
        }
        else
        {
            decoded = #move try decodeEightBitJpeg(raw, options)
            if (keyComponents == 1 and decoded.pixelFormat == .Gray8) or
               (keyComponents == 3 and matchesJpegFrame(raw, decoded.width, decoded.height, 3))
            {
                let ranges   = readDeviceDecodeRanges(parser, decodeId, keyComponents)
                let colorKey = try readJpegColorKey(parser, explicitMask, keyComponents)
                var keyed    = #move keyedJpegImage(ref decoded, keyComponents, ranges, colorKey)
                if parser.retainEncodedStreams and
                   raw.count < keyed.byteCount and
                   colorKey.exact and
                   (decodeId == InvalidNode or ranges.canonical) and
                   (parameters == InvalidNode or retainedTransform >= 0) and
                   sameJpegDeclaration(parser, nodeId, ref keyed)
                {
                    var encoded = #move retainedJpegDescriptor(parser, nodeId, decodeId, keyComponents, ranges.inverted, retainedTransform)
                    encoded.colorKey.add(colorKey.bounds[0 until cast(u64, keyComponents) * 2])
                    encoded.bytes = #move owned
                    return cacheDecodedImage(parser, nodeId, resourcesId, false, #move keyed, #move encoded)
                }

                return cacheDecodedImage(parser, nodeId, resourcesId, false, #move keyed)
            }

            if decodeId != InvalidNode and (maskId != InvalidNode or explicitMask == InvalidNode)
            {
                var directions = -1_s32
                switch jpegColor
                {
                case "DeviceGray": directions = applyJpegDecode(parser, decodeId, raw, ref decoded, 1)
                case "DeviceRGB" where supportedRgbDecode: directions = applyJpegDecode(parser, decodeId, raw, ref decoded, 3)
                }

                if directions >= 0
                {
                    canReuseDecode  = true
                    invertedSamples = cast(u8, directions)
                }
            }
        }

        // An unmasked photograph is already the answer. It comes back bottom-up, which is how
        // an image stores its rows, so routing it through the sample plane would flip it to
        // top-down and back, and copy every pixel three more times on the way. That is most of
        // what loading an illustrated document used to cost.
        if maskId == InvalidNode
        {
            var result: Image
            if decoded.pixelFormat == .Gray8 or
               decoded.pixelFormat == .RGB8 or
               decoded.pixelFormat == .BGR8
            {
                result = #move decoded
            }
            else
            {
                result = decoded.convertedTo(.RGB8)
            }

            if parser.retainEncodedStreams and
               unmasked and
               decodeId != InvalidNode and
               not canReuseDecode and
               parameters == InvalidNode and
               (colorName == "DeviceGray" or colorName == "DeviceRGB")
            {
                var encoded = #move retainRangedJpeg(parser, nodeId, resourcesId, decodeId, colorName, raw, ref result)
                if encoded.decodeBounds.count
                {
                    encoded.bytes = #move owned
                }

                // Eligibility depends on the default color space of the active resources.
                return cacheDecodedImage(parser, nodeId, resourcesId, false, #move result, #move encoded)
            }

            let canKeepSamples = unmasked and
                                 (decodeId == InvalidNode or canReuseDecode) and
                                 (parameters == InvalidNode or (retainedTransform >= 0 and sameJpegDeclaration(parser, nodeId, ref result)))
            let channels = retainedJpegChannels(parser, jpegColor, raw, ref result, canKeepSamples)
            if channels
            {
                var encoded = #move retainedJpegDescriptor(parser, nodeId, decodeId, channels, invertedSamples, retainedTransform)
                encoded.bytes = #move owned
                return cacheDecodedImage(parser, nodeId, resourcesId, deviceOnly, #move result, #move encoded)
            }

            return cacheDecodedImage(parser, nodeId, resourcesId, deviceOnly, #move result)
        }

        var retainedMask:     EncodedSoftMask
        var pairChannels:     u8
        var fractionalDecode: DeviceDecodeRanges
        var canRetainFractionalDecode = false
        var primaryIntent = InvalidNode
        let jpegChannels  = jpegColor == "DeviceGray" ? 1_u8 : (jpegColor == "DeviceRGB" ? 3_u8 : 0_u8)
        if parser.retainEncodedStreams and
           jpegChannels and
           decodeId != InvalidNode and
           not canReuseDecode and
           (parameters == InvalidNode or retainedTransform >= 0)
        {
            let ranges = readDeviceDecodeRanges(parser, decodeId, jpegChannels)
            if parser.nodes[decodeId].kind == .Array and
               parser.nodes[decodeId].values.count == cast(u64, jpegChannels) * 2 and
               not ranges.identity and
               not ranges.canonical
            {
                fractionalDecode = ranges
                canRetainFractionalDecode = true
            }
        }

        if parser.retainEncodedStreams and
           not stencil and
           explicitMask == InvalidNode and
           (jpegColor == "DeviceRGB" or jpegColor == "DeviceGray" or colorName == "DeviceCMYK") and
           (decodeId == InvalidNode or canReuseDecode or canRetainFractionalDecode) and
           (parameters == InvalidNode or retainedTransform >= 0) and
           simpleJpegFilter(parser, nodeId) and
           sameJpegDeclaration(parser, nodeId, ref decoded)
        {
            primaryIntent = parser.dict(nodeId, "Intent")
            let spaces       = parser.dict(resourcesId, "ColorSpace")
            let defaultSpace = jpegColor == "DeviceCMYK" ? "DefaultCMYK" : "DefaultRGB"
            if validImageIntent(parser, primaryIntent) and
               parser.dictRaw(spaces, "DefaultGray") == InvalidNode and
               (jpegColor == "DeviceGray" or parser.dictRaw(spaces, defaultSpace) == InvalidNode)
            {
                pairChannels = retainedJpegChannels(parser, jpegColor, raw, ref decoded, true)
            }
        }

        mask = #move try readMaskPlane(parser, maskId, resourcesId, stencil, pairChannels ? ref retainedMask : null)
        if mask.alpha.count
        {
            var composed: Image
            switch decoded.pixelFormat
            {
            case .Gray8: composed = #move maskedPackedImage!{PixelFormat.Gray8}(ref decoded, ref mask)
            case .BGR8:  composed = #move maskedPackedImage!{PixelFormat.BGR8}(ref decoded, ref mask)
            case .RGB8:  composed = #move maskedPackedImage!{PixelFormat.RGB8}(ref decoded, ref mask)
            default:     break
            }

            if composed.isValid()
            {
                if not stencil
                {
                    removeSoftMaskMatte(parser, maskId, ref mask, ref composed, jpegColor)
                }

                if retainedMask.bytes.count and retainSoftMaskMatte(parser, maskId, pairChannels, composed.width, composed.height, ref retainedMask)
                {
                    let retainedInverted = canRetainFractionalDecode ? 0_u8 : invertedSamples
                    var encoded = #move retainedJpegDescriptor(parser, nodeId, decodeId, pairChannels, retainedInverted, retainedTransform, preserveOptional: true)
                    if canRetainFractionalDecode
                    {
                        for channel in pairChannels
                        {
                            encoded.decodeBounds.add(fractionalDecode.minimum[channel])
                            encoded.decodeBounds.add(fractionalDecode.maximum[channel])
                        }
                    }

                    retainedMask.imageIntent = String.from(parser.name(primaryIntent))
                    encoded.retainMask(#move retainedMask)
                    encoded.bytes = #move owned
                    return cacheDecodedImage(parser, nodeId, resourcesId, deviceOnly, #move composed, #move encoded)
                }

                return cacheDecodedImage(parser, nodeId, resourcesId, deviceOnly, #move composed)
            }
        }

        plane.width  = decoded.width
        plane.height = decoded.height
        plane.colors.resize(cast(u64, decoded.width) * cast(u64, decoded.height) * 3)

        // Pixel hands back a bottom-up image; the plane is top-down until it is flipped back.
        let swapRedBlue = decoded.pixelFormat == .BGR8 or decoded.pixelFormat == .BGRA8
        let step        = cast(u64, decoded.bytesPerPixel)
        for y in cast(u64, decoded.height)
        {
            var out    = plane.colors.storage() + y * cast(u64, decoded.width) * 3
            var sample = decoded.pixels.storage() + (cast(u64, decoded.height) - y - 1) * cast(u64, decoded.width) * step
            if decoded.pixelFormat == .Gray8
            {
                expandGray8(out, sample, cast(u64, decoded.width))
                continue
            }

            for _ in cast(u64, decoded.width)
            {
                out[0] = sample[swapRedBlue ? 2 : 0]
                out[1] = sample[1]
                out[2] = sample[swapRedBlue ? 0 : 2]
                out    += 3
                sample += step
            }
        }
    }
    else
    {
        var direct: Image
        let retainIndexed = parser.retainEncodedStreams and
                            not deviceOnly and
                            maskId == InvalidNode and
                            explicitMask == InvalidNode
        plane = #move try readSamplePlane(parser, nodeId, resourcesId, deviceOnly ? ref direct : null, retainIndexed ? ref encodedSource : null)
        if direct.isValid()
        {
            var encoded = #move retainLosslessImage(parser, nodeId, direct.width, direct.byteCount, deviceChannels, resourcesId)
            return cacheDecodedImage(parser, nodeId, resourcesId, shareDeviceRaster, #move direct, #move encoded)
        }

        if maskId != InvalidNode
        {
            if parser.retainEncodedStreams and
               explicitMask == InvalidNode and
               (colorName == "DeviceGray" or colorName == "DeviceRGB")
            {
                mask = #move try readLosslessImageMask(parser, nodeId, maskId, resourcesId, colorName, ref plane, ref encodedSource)
            }
            else
            {
                mask = #move try readMaskPlane(parser, maskId, resourcesId, stencil)
            }
        }
    }

    if mask.alpha.count
    {
        let width  = cast(u64, plane.width)
        let height = cast(u64, plane.height)
        if mask.width == plane.width and mask.height == plane.height
        {
            plane.alphaBottomUp = mask.alphaBottomUp
            plane.alpha         = #move mask.alpha
        }
        else
        {
            plane.alpha.resize(width * height)
            let sourceWidth  = cast(u64, mask.width)
            let sourceHeight = cast(u64, mask.height)
            let sourceStep   = sourceWidth / width
            let sourceRest   = sourceWidth % width
            let rowStep      = sourceHeight / height
            let rowRest      = sourceHeight % height
            var sourceY      = 0_u64
            var rowRemainder = 0_u64

            // Each index and remainder is the quotient and remainder of the destination
            // coordinate scaled by the corresponding source and destination dimensions.
            for y in height
            {
                let source      = mask.alphaRow(sourceY)
                let destination = plane.alpha.storage() + y * width
                var sourceX     = 0_u64
                var remainder   = 0_u64
                for x in width
                {
                    destination[x] = source[sourceX]
                    sourceX        += sourceStep
                    remainder      += sourceRest
                    if remainder >= width
                    {
                        remainder -= width
                        sourceX   += 1
                    }
                }

                sourceY      += rowStep
                rowRemainder += rowRest
                if rowRemainder >= height
                {
                    rowRemainder -= height
                    sourceY      += 1
                }
            }
        }
    }

    var result = #move planeToImage(ref plane, null)
    if maskId != InvalidNode and not stencil
    {
        removeSoftMaskMatte(parser, maskId, ref mask, ref result, colorName)
    }

    if deviceOnly
    {
        var encoded = #move retainLosslessImage(parser, nodeId, result.width, result.byteCount, deviceChannels, resourcesId)
        return cacheDecodedImage(parser, nodeId, resourcesId, shareDeviceRaster, #move result, #move encoded)
    }

    return cacheDecodedImage(parser, nodeId, resourcesId, deviceOnly, #move result, #move encodedSource)
}
