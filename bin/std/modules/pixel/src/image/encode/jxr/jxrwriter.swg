//! Format: JPEG XR and Windows Media Photo.
//! Supported: lossless and quantized integer and floating-point Gray, RGB, and RGBA, spatial tile packets, and ICC profiles.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct Encoder {}

public enum ChromaSampling: u8
{
    Yuv444
    Yuv422
    Yuv420
}

public enum RgbPacking: u8
{
    Native
    Rgb555
    Rgb565
    Rgb101010
}

// Integer and half-float samples default to lossless coding. Full floats retain 13 fraction bits.
// Larger quantizer indices reduce precision in all three color bands. Opacity uses the lossless quantizer.
public struct EncodeOptions
{
    quantizer: u8

    // Apply reversible overlap to pixels at level 1 and to pixels and lowpass at level 2.
    overlap: u8

    // Encode Gray8 as black and white using 128 as the first white value.
    bilevel: bool

    // Chroma subsampling for integer RGB and RGBA data.
    chroma: ChromaSampling

    // Group tile packets by frequency band for progressive decoders.
    frequency: bool

    // Discard up to 15 low bits from highpass refinements for smaller output.
    trimFlexbits: u8

    // Quantize integer RGB to a packed JPEG XR pixel format.
    packing: RgbPacking
}

private const FloatFractionBits = 13_u32
private const FloatExponentBias = 64_u32

private struct WriteQuantizer
{
    step, reciprocal, dcBias, acBias: u64
}

private func makeQuantizer(index: u8)->WriteQuantizer
{
    let step = cast(u64, dequantizationStep(index, false, 0))
    return {step, ((1_u64 << 32) + step - 1) / step, step / 2, (step * 3 + 1) / 8}
}

#[Swag.Inline]
private func quantizeForWriting(value: s64, quantizer: const *WriteQuantizer, bias: u64)->s64
{
    let dividend = cast(u64, Math.abs(value)) + bias

    // The supported sample depths bound the lifted dividend below 2^32.
    // The rounded-up reciprocal can overestimate the quotient by one.
    let quotient = (dividend * quantizer.reciprocal) >> 32
    let exact    = cast(s64, quotient - cast(u64, quotient * quantizer.step > dividend))
    return value < 0 ? -exact : exact
}

private func quantizeAcBlock(values: *[16]s64, quantizer: const *WriteQuantizer)
{
    for index in 1 until 16
    {
        values[][index] = quantizeForWriting(values[][index], quantizer, quantizer.acBias)
    }
}

private struct TileLayout
{
    columns, rows, across, down: u32
    commonSpan: u32
}

private func tileLayout(width, height: u32, prefilter: bool)->TileLayout
{
    let columns = (width + 15) / 16
    let rows    = (height + 15) / 16
    let area    = prefilter ? cast(u64, columns) * rows * 256 : cast(u64, width) * height
    if area < 1_000_000
    {
        return {columns, rows, 1, 1, 0}
    }

    if prefilter
    {
        // Some readers transpose the cut coordinates when filtering hard edges.
        // Sharing the interior cuts preserves the reconstructed raster in those readers.
        let span  = Math.min(columns, rows)
        let count = Math.clamp(span / 32, 1_u32, 4096_u32)
        return {columns, rows, count, count, span}
    }

    return {columns, rows, Math.clamp(columns / 32, 1_u32, 4096_u32), Math.clamp(rows / 32, 1_u32, 4096_u32), 0}
}

private func tileCut(index, count, extent, commonSpan: u32)->u32
{
    return index == count ? extent : index * (commonSpan ? commonSpan : extent) / count
}

private func putDirectoryEntry(output: *ConcatBuffer, tag, typeId: u16, count, value: u32)
{
    output.addNative(Math.nativeToLittleEndian(tag))
    output.addNative(Math.nativeToLittleEndian(typeId))
    output.addNative(Math.nativeToLittleEndian(count))
    output.addNative(Math.nativeToLittleEndian(value))
}

private struct DirectoryFields
{
    imageLength, alphaOffset, alphaLength: ConcatBufferPosition
}

private func reserveDirectoryValue(output: *ConcatBuffer, tag: u16)->ConcatBufferPosition
{
    output.addNative(Math.nativeToLittleEndian(tag))
    output.addNative(Math.nativeToLittleEndian(4_u16))
    output.addNative(Math.nativeToLittleEndian(1_u32))
    let value = output.position()
    output.addNative(0_u32)
    return value
}

private func writeFileHeader(output: *ConcatBuffer, width, height: u32, gray, alpha: bool, depth: ComponentDepth, profile: const [..]u8)->DirectoryFields
{
    const DirectoryOffset  = 24_u32
    const Signature: [4]u8 = [0x49, 0x49, 0xBC, 1]
    let entries        = (alpha ? 8_u16 : 6_u16) + (profile.count ? 1_u16 : 0_u16)
    let directoryEnd   = DirectoryOffset + 2 + cast(u32, entries) * 12 + 4
    let profilePadding = cast(u32, profile.count & 1)
    let profileStorage = profile.count > 4 ? cast(u32, profile.count) + profilePadding : 0_u32
    let streamOffset   = directoryEnd + profileStorage
    output.addBytes(Signature)
    output.addNative(Math.nativeToLittleEndian(DirectoryOffset))
    if alpha and depth == .Byte
    {
        output.addBytes(RgbaGuid)
    }
    else if depth == .Float and not gray and not alpha
    {
        output.addBytes(RgbFloatGuid)
    }
    else
    {
        output.addBytes(PixelGuidPrefix)
        var pixel: u8
        switch depth
        {
        case .Bilevel:      pixel = 0x05
        case .Float:        pixel = gray ? 0x11_u8 : 0x19_u8
        case .Half:         pixel = gray ? 0x3E_u8 : alpha ? 0x3A_u8 : 0x3B_u8
        case .Word:         pixel = gray ? 0x0B_u8 : alpha ? 0x16_u8 : 0x15_u8
        case .Packed555:    pixel = 0x09
        case .Packed565:    pixel = 0x0A
        case .Packed101010: pixel = 0x14
        default:            pixel = gray ? 0x08_u8 : 0x0D_u8
        }

        output.addNative(pixel)
    }

    output.addNative(Math.nativeToLittleEndian(entries))

    if profile.count
    {
        var value = directoryEnd
        if not profileStorage
        {
            value = 0
            for byte, index in profile
            {
                value |= cast(u32, byte) << (index * 8)
            }
        }

        putDirectoryEntry(output, 0x8773, 7, cast(u32, profile.count), value)
    }

    putDirectoryEntry(output, 0xBC01, 1, 16, 8)     // Pixel-format GUID
    putDirectoryEntry(output, 0xBC02, 4, 1, 0)      // Identity orientation
    putDirectoryEntry(output, 0xBC80, 4, 1, width)
    putDirectoryEntry(output, 0xBC81, 4, 1, height)
    putDirectoryEntry(output, 0xBCC0, 4, 1, streamOffset)
    var fields: DirectoryFields
    fields.imageLength = reserveDirectoryValue(output, 0xBCC1)
    if alpha
    {
        fields.alphaOffset = reserveDirectoryValue(output, 0xBCC2)
        fields.alphaLength = reserveDirectoryValue(output, 0xBCC3)
    }

    output.addNative(0_u32)     // No subsequent directory.
    if profileStorage
    {
        output.addBytes(profile, false)
        if profilePadding
        {
            output.addNative(0_u8)
        }
    }

    return fields
}

private func writeStreamHeader(output: *BitOutput, width, height: u32, model: ColorModel, depth: ComponentDepth, tiles: TileLayout, options: EncodeOptions)
{
    let gray  = model == .Gray
    let short = tiles.columns <= 255 and tiles.rows <= 255
    let size  = short ? 16_u32 : 32_u32
    let tiled = tiles.across > 1 or tiles.down > 1
    output.put(0x574D5048, 32)
    output.put(0x4F544F00, 32)
    output.put(options.overlap ? 0x19_u32 : 0x11_u32, 8)     // Each filtered tile has its own hard edges.
    let index = tiled or options.frequency
    output.put((tiled ? 0x80_u32 : 0_u32) |
               (options.frequency ? 0x40_u32 : 0_u32) |
               (index ? 4_u32 : 0_u32) |
               options.overlap,
               8)
    output.put((short ? 0xC0_u32 : 0x40_u32) | (options.trimFlexbits ? 0x10_u32 : 0_u32), 8)     // Long coefficient words.
    output.put((gray ? 0_u32 : 0x70_u32) | cast(u32, depth), 8)
    output.put(width - 1, size)
    output.put(height - 1, size)
    if tiled
    {
        let extentBits = short ? 8_u32 : 16_u32
        output.put(tiles.across - 1, 12)
        output.put(tiles.down - 1, 12)
        for i in 1 until tiles.across
        {
            let first = tileCut(cast(u32, i - 1), tiles.across, tiles.columns, tiles.commonSpan)
            let last  = tileCut(cast(u32, i), tiles.across, tiles.columns, tiles.commonSpan)
            output.put(last - first, extentBits)
        }

        for i in 1 until tiles.down
        {
            let first = tileCut(cast(u32, i - 1), tiles.down, tiles.rows, tiles.commonSpan)
            let last  = tileCut(cast(u32, i), tiles.down, tiles.rows, tiles.commonSpan)
            output.put(last - first, extentBits)
        }
    }

    output.put(cast(u32, model) << 5, 8)
    if not gray
    {
        output.put(0, 8)     // Chroma samples are co-sited with luma.
    }

    if depth == .Word
    {
        output.put(0, 8)     // Preserve all 16 sample bits.
    }
    else if depth == .Float
    {
        output.put(FloatFractionBits, 8)
        output.put(FloatExponentBias, 8)
    }

    for band in 3
    {
        if band
        {
            output.bit(false)     // Explicit band quantizer.
        }

        output.bit(true)     // Uniform quantization for this plane.
        if not gray
        {
            output.put(0, 2)     // One quantizer shared by all components.
        }

        output.put(options.quantizer, 8)
    }

    output.align()
}

private func writeProfile(output: *BitOutput)
{
    output.put(4, 16)      // Profile record size.
    output.put(111, 8)     // Advanced profile.
    output.put(255, 8)     // Unrestricted level.
    output.put(1, 16)      // Last profile record.
}

private func writeTileOffset(output: *BitOutput, offset: u32)
{
    if offset < 0xFB00
    {
        output.put(offset, 16)
    }
    else
    {
        output.put(0xFB, 8)
        output.put(offset, 32)
    }
}

private func(Input, Output) preparePackedInput(image: const *Image, depth: ComponentDepth)->Image
{
    const InputMaximum = #sizeof(Input) == 1 ? 255_u32 : 65535_u32
    const InputRound   = InputMaximum / 2
    const InputFormat  = #sizeof(Output) == 1 ? PixelFormat.RGB8 : PixelFormat.RGB16
    const OutputBias   = (#sizeof(Output) == 1 ? 128_u32 : 32768_u32)
    let maximum      = depth == .Packed101010 ? 1023_u32 : 31_u32
    let scale        = depth == .Packed565 ? 1_u32 : 0_u32
    let greenMaximum = depth == .Packed565 ? 63_u32 : maximum
    let offset       = OutputBias - (greenMaximum + 1) / 2
    let source       = cast(const [*]Input, image.pixels.storage())
    let blueFirst    = image.pixelFormat == .BGR8
    var converted    = Image.create(image.width, image.height, InputFormat)
    let target       = cast([*]Output, converted.pixels.storage())
    for i in image.byteCount / (3 * #sizeof(Input))
    {
        let at    = i * 3
        let blue  = cast(u32, source[at + (blueFirst ? 0 : 2)])
        let green = cast(u32, source[at + 1])
        let red   = cast(u32, source[at + (blueFirst ? 2 : 0)])

        // Packed samples are coded in the low-to-high order of their BGR word.
        target[at + 0] = cast(Output, offset + (((blue * maximum + InputRound) / InputMaximum) << scale))
        target[at + 1] = cast(Output, offset + ((green * greenMaximum + InputRound) / InputMaximum))
        target[at + 2] = cast(Output, offset + (((red * maximum + InputRound) / InputMaximum) << scale))
    }

    return #move converted
}

#[Swag.Inline]
private func reducedFloat(bits: u32)->s64
{
    const FractionMask = 0x7FFFFF_u32
    const LeadingBit   = 1_u32 << 23
    const Shift        = 23 - FloatFractionBits
    let exponent    = (bits >> 23) & 255
    var significand = (bits & FractionMask) | (exponent ? LeadingBit : 0_u32)
    var adjusted    = cast(s32, Math.max(exponent, 1_u32)) - 127 + cast(s32, FloatExponentBias)
    if adjusted < 1
    {
        // Normalize to the smallest coded exponent. Very small values round to zero.
        significand >>= Math.min(cast(u32, 1 - adjusted), 24_u32)
        adjusted    = 0
    }

    let fraction  = ((significand & FractionMask) + (1_u32 << (Shift - 1))) >> Shift
    let magnitude = cast(s64, (cast(u32, adjusted) << FloatFractionBits) + fraction)
    return bits & 0x80000000 ? -magnitude : magnitude
}

#[Swag.Inline]
private func(Channel) inputSample(value: Channel)->s64
{
    #static if Channel == s32
    {
        return reducedFloat(cast #bit(u32, value))
    }
    else if Channel == s8
    {
        return cast(s64, (cast #bit(u8, value)) >> 7)
    }
    else if Channel == s16
    {
        // The JPEG XR half-float plane stores a signed magnitude. Both IEEE zeros map to zero.
        let bits      = cast(s64, value)
        let magnitude = bits & 0x7FFF
        return bits < 0 ? -magnitude : magnitude
    }
    else
    {
        const Bias = 1_s64 << (#sizeof(Channel) * 8 - 1)
        return cast(s64, value) - Bias
    }
}

#[Swag.Inline]
private func(Channel) readColor(source: const [*]Channel, blueFirst: bool)->[3]s64
{
    let red   = inputSample!{Channel}(source[blueFirst ? 2 : 0])
    let green = inputSample!{Channel}(source[1])
    let blue  = inputSample!{Channel}(source[blueFirst ? 0 : 2])
    let v     = blue - red
    let u     = green - red - ((v + 1) >> 1)
    return [green + ((-u) >> 1), u, v]
}

private func(Model: ColorModel) finishWriteLowpass(lows: *LowMacroblock, quantizer: const *WriteQuantizer)
{
    const Color = Model != ColorModel.Gray
    for component in (Color ? 3 : 1)
    {
        let coefficients = &lows.coefficients[component]
        let rows         = blockRows(Model, component)
        let columns      = blockColumns(Model, component)
        let count        = rows * columns
        if columns == 4
        {
            coefficients[] = forward4x4(coefficients)
        }
        else
        {
            forwardChromaLow(coefficients, rows)
        }

        if quantizer.step > 1
        {
            coefficients[][0] = quantizeForWriting(coefficients[][0], quantizer, quantizer.dcBias)
            for index in 1 until count
            {
                coefficients[][index] = quantizeForWriting(coefficients[][index], quantizer, quantizer.acBias)
            }
        }

        lows.dc[component] = coefficients[][0]
    }
}

private func(Channel, Color: bool) transformMacroblock(image: const *Image, left, top: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, opacity: bool, quantizer: const *WriteQuantizer)
{
    let width           = cast(u64, image.width)
    let height          = cast(u64, image.height)
    let stride          = cast(u64, image.rowStride)
    let data            = image.pixels.storage()
    let blueFirst       = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    let samplesPerPixel = cast(u64, image.bytesPerPixel) / #sizeof(Channel)
    let grayIndex       = opacity ? samplesPerPixel - 1 : 0
    for row in 4
    {
        for column in 4
        {
            var samples: [3][16]s64
            for y in 4
            {
                let sourceY = Math.min(top + row * 4 + y, height - 1)
                let source  = cast(const [*]Channel, data + (height - 1 - sourceY) * stride)
                for x in 4
                {
                    let sourceX = Math.min(left + column * 4 + x, width - 1)
                    let sample  = y * 4 + x
                    #static if Color
                    {
                        let components = readColor!{Channel}(source + sourceX * samplesPerPixel, blueFirst)
                        samples[0][sample] = components[0]
                        samples[1][sample] = components[1]
                        samples[2][sample] = components[2]
                    }
                    else
                    {
                        samples[0][sample] = inputSample!{Channel}(source[sourceX * samplesPerPixel + grayIndex])
                    }
                }
            }

            let block = row * 4 + column
            for component in (Color ? 3 : 1)
            {
                highs[][component][block] = forward4x4(&samples[component])
                lows.coefficients[component][block] = highs[][component][block][0]
                if quantizer.step > 1
                {
                    quantizeAcBlock(&highs[][component][block], quantizer)
                }
            }
        }
    }

    finishWriteLowpass!{Color ? ColorModel.Yuv444 : ColorModel.Gray}(lows, quantizer)
}

private func extendChroma(coordinate: s64, size: u64)->u64
{
    let padded    = cast(s64, (size + 15) & ~15_u64)
    let reflected = Math.abs(coordinate)
    let extended  = reflected >= padded ? 2 * (padded - 1) - reflected : reflected
    return Math.min(cast(u64, extended), size - 1)
}

#[Swag.Inline]
private func reduceChroma(samples: const [*]s64, stride: u64)->s64
{
    return (samples[0] + 4 * (samples[stride] + samples[stride * 3]) + 6 * samples[stride * 2] + samples[stride * 4] + 8) >> 4
}

#[Swag.ConstExpr]
private func byteChannelShuffle(channel, block: u64)->Math.Simd.U8x16
{
    var indices: [16]u8
    for pixel in 16
    {
        let at = pixel * 3 + channel
        indices[pixel] = at / 16 == block ? cast(u8, at & 15) : 0x80
    }

    return cast(Math.Simd.U8x16, indices)
}

#[Swag.Inline]
private func(Channel: u64) separateByteChannel(first, second, third: Math.Simd.U8x16)->Math.Simd.U8x16
{
    using Math.Simd
    const First  = byteChannelShuffle(Channel, 0)
    const Second = byteChannelShuffle(Channel, 1)
    const Third  = byteChannelShuffle(Channel, 2)
    return shuffle(first, First) | shuffle(second, Second) | shuffle(third, Third)
}

#[Swag.Inline]
private func storeWideSamples(target: [*]s64, samples: Math.Simd.S16x8)
{
    using Math.Simd
    let lo = widenLow(samples)
    let hi = widenHigh(samples)
    store(target, widenLow(lo))
    store(target + 2, widenHigh(lo))
    store(target + 4, widenLow(hi))
    store(target + 6, widenHigh(hi))
}

#[Swag.Inline]
private func writeColorVectors(luma: [*]s64?, first, second: [*]s64, red, green, blue: Math.Simd.U16x8)
{
    using Math.Simd
    let r = cast #bit(S16x8, red)
    let g = cast #bit(S16x8, green)
    let b = cast #bit(S16x8, blue)
    let v = b - r
    let u = g - r - ((v + 1) >> 1)
    storeWideSamples(first, u)
    storeWideSamples(second, v)
    if luma
    {
        storeWideSamples(luma, g - ((u + 1) >> 1) - 128)
    }
}

private func(Channel) readChromaLine(source: const [*]Channel, luma: [*]s64?, line: *[2][19]s64, columns: const *[19]u64, blueFirst, contiguousRgb: bool)
{
    #static if Channel == u8
    {
        if contiguousRgb
        {
            using Math.Simd
            let start  = source + columns[][2]
            let first  = load(start)
            let second = load(start + 16)
            let third  = load(start + 32)
            let low    = separateByteChannel!{0}(first, second, third)
            let green  = separateByteChannel!{1}(first, second, third)
            let high   = separateByteChannel!{2}(first, second, third)
            let red    = blueFirst ? high : low
            let blue   = blueFirst ? low : high
            let middle = luma ? luma + 8 : null
            writeColorVectors(luma, line[][0].buffer + 2, line[][1].buffer + 2, widenLow(red), widenLow(green), widenLow(blue))
            writeColorVectors(middle, line[][0].buffer + 10, line[][1].buffer + 10, widenHigh(red), widenHigh(green), widenHigh(blue))
            for x in [0_u64, 1, 18]
            {
                let color = readColor!{Channel}(source + columns[][x], blueFirst)
                line[][0][x] = color[1]
                line[][1][x] = color[2]
            }

            return
        }
    }
    else
    {
        discard contiguousRgb
    }

    for x in columns[].count
    {
        let color = readColor!{Channel}(source + columns[][x], blueFirst)
        if luma and x >= 2 and x < 18
        {
            luma[x - 2] = color[0]
        }

        line[][0][x] = color[1]
        line[][1][x] = color[2]
    }
}

private func(Channel, Model: ColorModel) sampleChromaMacroblock(image: const *Image, left, top: u64, luma: [*]s64, target: [2][*]s64, lumaStride, chromaStride: u64)
{
    const Vertical = Model == ColorModel.Yuv420
    const RowCount = Vertical ? 19_u64 : 16_u64
    const Offset   = Vertical ? 2_u64 : 0_u64
    let width         = cast(u64, image.width)
    let height        = cast(u64, image.height)
    let stride        = cast(u64, image.rowStride)
    let data          = image.pixels.storage()
    let blueFirst     = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    let step          = cast(u64, image.bytesPerPixel) / #sizeof(Channel)
    let contiguousRgb = step == 3 and left + 16 <= width
    var columns: [19]u64
    for index in columns.count
    {
        columns[index] = extendChroma(cast(s64, left + index) - 2, width) * step
    }

    #static if Vertical
    {
        var horizontal: [2][RowCount][8]s64
    }

    for y in RowCount
    {
        let sourceY   = extendChroma(cast(s64, top + y) - cast(s64, Offset), height)
        let source    = cast(const [*]Channel, data + (height - 1 - sourceY) * stride)
        var line: [2][19]s64
        let targetRow = y >= Offset and y < Offset + 16 ? luma + (y - Offset) * lumaStride : null
        readChromaLine!{Channel}(source, targetRow, &line, &columns, blueFirst, contiguousRgb)

        for component in 2
        {
            #static if Vertical
            {
                let output = horizontal[component][y].buffer
            }
            else
            {
                let output = target[component] + y * chromaStride
            }

            for x in 8
            {
                output[x] = reduceChroma(line[component].buffer + x * 2, 1)
            }
        }
    }

    #static if Vertical
    {
        for component in 2
        {
            for y in 8
            {
                for x in 8
                {
                    target[component][y * chromaStride + x] = reduceChroma(horizontal[component][y * 2].buffer + x, 8)
                }
            }
        }
    }
}

private func(Channel, Model: ColorModel) transformChromaMacroblock(image: const *Image, left, top: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, quantizer: const *WriteQuantizer)
{
    const ChromaRows = Model == ColorModel.Yuv420 ? 8 : 16
    var luma:   [16][16]s64
    var chroma: [2][ChromaRows][8]s64
    sampleChromaMacroblock!{Channel, Model}(image, left, top, luma[0].buffer, [chroma[0][0].buffer, chroma[1][0].buffer], 16, 8)
    for component in 3
    {
        let columns = blockColumns(Model, component)
        let rows    = blockRows(Model, component)
        for row in rows
        {
            for col in columns
            {
                var samples: [16]s64
                for y in 4
                {
                    for x in 4
                    {
                        let px = col * 4 + x
                        let py = row * 4 + y
                        samples[y * 4 + x] = component ? chroma[component - 1][py][px] : luma[py][px]
                    }
                }

                let block        = row * columns + col
                let coefficients = &highs[][component][block]
                coefficients[] = forward4x4(&samples)
                lows.coefficients[component][block] = coefficients[][0]
                if quantizer.step > 1
                {
                    quantizeAcBlock(coefficients, quantizer)
                }
            }
        }
    }

    finishWriteLowpass!{Model}(lows, quantizer)
}

private struct PrefilteredTile
{
    coefficients, lowpass: [3]Array!{s64}
    widths: [3]u64
}

private func(Channel, Model: ColorModel) prepareOverlap(image: const *Image, left, top, width, height: u64, overlap: u8, opacity: bool)->PrefilteredTile
{
    const Color  = Model != ColorModel.Gray
    const Narrow = Model == ColorModel.Yuv420 or Model == ColorModel.Yuv422
    const Colors = Color ? 3 : 1
    let filterLowpass = overlap == 2
    var tile:    PrefilteredTile
    var heights: [3]u64
    for component in Colors
    {
        let span  = width / 4 * blockColumns(Model, component)
        let lines = height / 4 * blockRows(Model, component)
        tile.widths[component] = span
        heights[component]     = lines
        tile.coefficients[component].resize(span * lines)
        if filterLowpass
        {
            tile.lowpass[component].resize(span * lines / 16)
        }
    }

    #static if Narrow
    {
        let first      = tile.coefficients[1].storage()
        let second     = tile.coefficients[2].storage()
        let luma       = tile.coefficients[0].storage()
        let span       = tile.widths[1]
        let chromaRows = cast(u64, blockRows(Model, 1)) * 4
        for y in height / 16
        {
            for x in width / 16
            {
                let lumaAt   = y * 16 * width + x * 16
                let chromaAt = y * chromaRows * span + x * 8
                sampleChromaMacroblock!{Channel, Model}(image, left + x * 16, top + y * 16, luma + lumaAt, [first + chromaAt, second + chromaAt], width, span)
            }
        }
    }
    else
    {
        let samplesPerPixel = cast(u64, image.bytesPerPixel) / #sizeof(Channel)
        let stride          = cast(u64, image.rowStride)
        let frameWidth      = cast(u64, image.width)
        let frameHeight     = cast(u64, image.height)
        let grayIndex       = opacity ? samplesPerPixel - 1 : 0
        let blueFirst       = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
        let pixels          = image.pixels.storage()
        for y in height
        {
            let row = cast(const [*]Channel, pixels + (frameHeight - 1 - Math.min(top + y, frameHeight - 1)) * stride)
            for x in width
            {
                let source = row + Math.min(left + x, frameWidth - 1) * samplesPerPixel
                let index  = y * width + x
                #static if Color
                {
                    let values = readColor!{Channel}(source, blueFirst)
                    tile.coefficients[0][index] = values[0]
                    tile.coefficients[1][index] = values[1]
                    tile.coefficients[2][index] = values[2]
                }
                else
                {
                    tile.coefficients[0][index] = inputSample!{Channel}(source[grayIndex])
                }
            }
        }
    }

    for component in Colors
    {
        let planeWidth  = tile.widths[component]
        let planeHeight = heights[component]
        let values      = tile.coefficients[component].storage()
        let low         = tile.lowpass[component].storage()
        let lowWidth    = planeWidth / 4
        let lowHeight   = planeHeight / 4
        prefilterRegion(values, planeWidth, planeHeight)
        for y in lowHeight
        {
            for x in lowWidth
            {
                let target = values + (y * planeWidth + x) * 4
                var samples: [16]s64
                for blockRow in 4
                {
                    Memory.copy(samples.buffer + blockRow * 4, target + blockRow * planeWidth, 4 * #sizeof(s64))
                }

                let coefficients = forward4x4(&samples)
                if filterLowpass
                {
                    low[y * lowWidth + x] = coefficients[0]
                }

                // Reuse the prefiltered pixel grid as the highpass coefficient grid.
                for blockRow in 4
                {
                    Memory.copy(target + blockRow * planeWidth, coefficients.buffer + blockRow * 4, 4 * #sizeof(s64))
                }
            }
        }

        if filterLowpass
        {
            if Narrow and component
            {
                filterNarrowRegion!{true}(low, lowWidth, lowWidth, lowHeight)
            }
            else
            {
                prefilterRegion(low, lowWidth, lowHeight)
            }
        }
    }

    return #move tile
}

private func(Model: ColorModel) loadPrefilteredMacroblock(tile: const *PrefilteredTile, x, y: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, quantizer: const *WriteQuantizer)
{
    const Color = Model != ColorModel.Gray
    for component in (Color ? 3 : 1)
    {
        let width         = tile.widths[component]
        let lowWidth      = width / 4
        let columns       = blockColumns(Model, component)
        let rows          = blockRows(Model, component)
        let plane         = tile.coefficients[component].storage()
        let low           = tile.lowpass[component].storage()
        let filterLowpass = tile.lowpass[component].count != 0
        for row in rows
        {
            for column in columns
            {
                let col          = x * columns + column
                let line         = y * rows + row
                let source       = plane + (line * width + col) * 4
                let block        = row * columns + column
                let coefficients = &highs[][component][block]
                for blockRow in 4
                {
                    Memory.copy(coefficients[].buffer + blockRow * 4, source + blockRow * width, 4 * #sizeof(s64))
                }

                lows.coefficients[component][block] = filterLowpass ? low[line * lowWidth + col] : coefficients[][0]
                if quantizer.step > 1
                {
                    quantizeAcBlock(coefficients, quantizer)
                }
            }
        }
    }

    finishWriteLowpass!{Model}(lows, quantizer)
}

private func(Model: ColorModel) subtractHighPrediction(highs: *[3][16][16]s64, prediction: HighPrediction, channels: u8)
{
    if prediction == .None
    {
        return
    }

    let horizontal = prediction == .Left
    let step       = horizontal ? 4 : 1
    for component in channels
    {
        let blocks  = &highs[][component]
        let columns = blockColumns(Model, component)
        let count   = columns * blockRows(Model, component)
        let stride  = horizontal ? 1 : columns
        for reverse in count - stride
        {
            let index = count - 1 - reverse
            if horizontal and not (index & (columns - 1))
            {
                continue
            }

            for axis in 1 until 4
            {
                let coefficient = axis * step
                blocks[][index][coefficient] -= blocks[][index - stride][coefficient]
            }
        }
    }
}

private struct TileOutputs
{
    dc, low, high, flex: *BitOutput
}

private func writeTileMarker(output: *BitOutput, tile, band: u32, trim = 0_u8)
{
    output.put(0x100 | ((tile & 31) << 3) | band, 32)
    if trim
    {
        output.put(trim, 4)
    }
}

private func(Channel, Model: ColorModel) writeTile(outputs: TileOutputs, image: const *Image, leftEdge, topEdge, columns, rows: u32, opacity: bool, quantizer: const *WriteQuantizer, overlap, trim: u8)
{
    const Color  = Model != ColorModel.Gray
    const Narrow = Model == ColorModel.Yuv420 or Model == ColorModel.Yuv422
    let plane = PlaneHeader{model: Model, channels: Color ? 3 : 1}
    var dc:   DcContext
    var low:  LowContext
    var high: HighContext
    dc.reset()
    low.reset()
    high.reset()
    var previous: Array!{LowMacroblock}
    var masks:    Array!{[16]u32}
    previous.resize(columns)
    masks.resize(columns)
    let edge = LowMacroblock{}
    var diagonal:    LowMacroblock
    var prefiltered: PrefilteredTile
    if overlap
    {
        prefiltered = prepareOverlap!{Channel, Model}(image, leftEdge * 16, topEdge * 16, columns * 16, rows * 16, overlap, opacity)
    }

    for y in rows
    {
        for x in columns
        {
            var block: LowMacroblock
            var highs: [3][16][16]s64
            if overlap
            {
                loadPrefilteredMacroblock!{Model}(&prefiltered, x, y, &block, &highs, quantizer)
            }
            else
            {
                #static if Narrow
                {
                    transformChromaMacroblock!{Channel, Model}(image, (leftEdge + x) * 16, (topEdge + y) * 16, &block, &highs, quantizer)
                }
                else
                {
                    transformMacroblock!{Channel, Color}(image, (leftEdge + x) * 16, (topEdge + y) * 16, &block, &highs, opacity, quantizer)
                }
            }

            let left   = x ? &previous[x - 1] : &edge
            let above  = y ? &previous[x] : &edge
            let choice = dcPredictor(&left.dc, &above.dc, &diagonal.dc, plane.model, x, y)
            var predicted: LowMacroblock
            applyDcPrediction(&predicted.dc, &left.dc, &above.dc, choice, &plane)
            predictLow(&predicted, left, above, choice, &plane)
            #static if Model == ColorModel.Yuv422
            {
                if choice == .Above
                {
                    // The decoder predicts coefficient 5 from the reconstructed coefficient 1.
                    predicted.coefficients[1][5] = block.coefficients[1][1]
                    predicted.coefficients[2][5] = block.coefficients[2][1]
                }
            }

            var residual = block
            for component in plane.channels
            {
                residual.dc[component] -= predicted.dc[component]
                for coefficient in 1 until 16
                {
                    residual.coefficients[component][coefficient] -= predicted.coefficients[component][coefficient]
                }
            }

            let reset = (x & 15) == 0
            let adapt = reset or x + 1 == columns
            dc.encode(outputs.dc, &plane, &residual.dc, adapt)
            low.encode!{Model}(outputs.low, &plane, &residual.coefficients, reset, adapt)
            let direction = highPredictor(&block.coefficients, &plane)
            subtractHighPrediction!{Model}(&highs, direction, plane.channels)
            let leftMask  = x ? &masks[x - 1] : null
            let aboveMask = y ? &masks[x] : null
            var current: [16]u32
            high.encode!{Model}(outputs.high, outputs.flex, &plane, &highs, &current, leftMask, aboveMask, direction, trim, reset, adapt)
            masks[x] = current

            if y
            {
                diagonal = above[]
            }

            previous[x] = block
        }
    }
}

private struct TileWriteWork
{
    image:     const *Image
    layout:    TileLayout
    packets:   [..]ConcatBuffer
    opacity:   bool
    quantizer: WriteQuantizer
    overlap:   u8
    bands:     u32
    trim:      u8
}

private func(Channel, Model: ColorModel) writeTileLane(work: const *TileWriteWork, lane, lanes: u32)
{
    let tiles = work.layout
    let count = tiles.across * tiles.down
    var index = lane
    while index < count
    {
        let x      = index % tiles.across
        let y      = index / tiles.across
        let left   = tileCut(x, tiles.across, tiles.columns, tiles.commonSpan)
        let top    = tileCut(y, tiles.down, tiles.rows, tiles.commonSpan)
        let right  = tileCut(x + 1, tiles.across, tiles.columns, tiles.commonSpan)
        let bottom = tileCut(y + 1, tiles.down, tiles.rows, tiles.commonSpan)
        let packet = index * work.bands
        if work.bands == 1
        {
            var bits = BitOutput{&work.packets[packet]}
            writeTileMarker(&bits, index, 0, work.trim)
            let outputs = TileOutputs{&bits, &bits, &bits, &bits}
            writeTile!{Channel, Model}(outputs, work.image, left, top, right - left, bottom - top, work.opacity, &work.quantizer, work.overlap, work.trim)
            bits.finish()
        }
        else
        {
            var dc   = BitOutput{&work.packets[packet + 0]}
            var low  = BitOutput{&work.packets[packet + 1]}
            var high = BitOutput{&work.packets[packet + 2]}
            var flex = BitOutput{&work.packets[packet + 3]}
            writeTileMarker(&dc, index, 1)
            writeTileMarker(&low, index, 2)
            writeTileMarker(&high, index, 3)
            writeTileMarker(&flex, index, 4, work.trim)
            let outputs = TileOutputs{&dc, &low, &high, &flex}
            writeTile!{Channel, Model}(outputs, work.image, left, top, right - left, bottom - top, work.opacity, &work.quantizer, work.overlap, work.trim)
            dc.finish()
            low.finish()
            high.finish()
            flex.finish()
        }

        index += lanes
    }
}

private func(Channel, Model: ColorModel) writeTilePackets(work: const *TileWriteWork)
{
    let allocator = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    let lanes     = Math.min(Math.min(Swag.workerCount() + 1, 4_u32), work.layout.across * work.layout.down)
    if lanes < 2 or not allocator or Swag.kindOf(allocator) != defaultAllocator
    {
        writeTileLane!{Channel, Model}(work, 0, 1)
        return
    }

    var jobs: Swag.TaskGroup
    for lane in 1 until lanes
    {
        let index = cast(u32, lane)
        jobs.spawn(func|work, index, lanes, allocator|()
        {
            Memory.withAllocator(allocator)
            {
                writeTileLane!{Channel, Model}(work, index, lanes)
            }
        })
    }

    writeTileLane!{Channel, Model}(work, 0, lanes)
}

private func(Channel, Model: ColorModel) writeImageStream(output: *ConcatBuffer, image: const *Image, tiles: TileLayout, depth: ComponentDepth, opacity: bool, options: EncodeOptions)
{
    var bits         = BitOutput{output}
    let quantization = makeQuantizer(options.quantizer)
    writeStreamHeader(&bits, cast(u32, image.width), cast(u32, image.height), Model, depth, tiles, options)
    let count = tiles.across * tiles.down
    if count == 1 and not options.frequency
    {
        writeProfile(&bits)
        writeTileMarker(&bits, 0, 0, options.trimFlexbits)
        let outputs = TileOutputs{&bits, &bits, &bits, &bits}
        writeTile!{Channel, Model}(outputs, image, 0, 0, tiles.columns, tiles.rows, opacity, &quantization, options.overlap, options.trimFlexbits)
        bits.finish()
        return
    }

    let bands = options.frequency ? 4_u32 : 1_u32
    var packets: Array!{ConcatBuffer}
    packets.resize(count * bands)
    let work = TileWriteWork{image, tiles, packets.toSlice(), opacity, quantization, options.overlap, bands, options.trimFlexbits}
    writeTilePackets!{Channel, Model}(&work)

    var positions: Array!{u32}
    positions.resize(packets.count)
    var offset: u32
    for band in bands
    {
        for tile in count
        {
            let index = tile * bands + band
            positions[index] = offset
            offset += cast(u32, packets[index].count())
        }
    }

    bits.put(1, 16)     // Index entries are grouped by tile.
    for position in positions
    {
        writeTileOffset(&bits, position)
    }

    writeProfile(&bits)
    bits.finish()

    for band in bands
    {
        for tile in count
        {
            let packet = &packets[tile * bands + band]
            for &bucket in packet[] where bucket.count
            {
                output.addBytes(Swag.makeSlice(bucket.data, bucket.count), false)
            }

            packet.release()
        }
    }
}

private func(Channel) writeStreams(output: *ConcatBuffer, image: const *Image, tiles: TileLayout, depth: ComponentDepth, gray, alpha: bool, options: EncodeOptions)->u64
{
    if gray
    {
        writeImageStream!{Channel, ColorModel.Gray}(output, image, tiles, depth, false, options)
    }
    else
    {
        #static if Channel == u8 or Channel == u16
        {
            switch options.chroma
            {
            case .Yuv420: writeImageStream!{Channel, ColorModel.Yuv420}(output, image, tiles, depth, false, options)
            case .Yuv422: writeImageStream!{Channel, ColorModel.Yuv422}(output, image, tiles, depth, false, options)
            default:      writeImageStream!{Channel, ColorModel.Yuv444}(output, image, tiles, depth, false, options)
            }
        }
        else
        {
            writeImageStream!{Channel, ColorModel.Yuv444}(output, image, tiles, depth, false, options)
        }
    }

    let alphaStart = output.count()
    if alpha
    {
        let opacitySettings = EncodeOptions{overlap: options.overlap, frequency: options.frequency}
        writeImageStream!{Channel, ColorModel.Gray}(output, image, tiles, depth, true, opacitySettings)
    }

    return alphaStart
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"JPEG XR - Windows Media Photo", ".jxr;.wdp;.hdp"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, opt: any?) fail
    {
        var settings: EncodeOptions
        if opt
        {
            if Swag.kindOf(opt) != EncodeOptions
            {
                fail BadParameterError{"JPEG XR encoder options must be Jxr.EncodeOptions"}
            }

            settings = cast(const *EncodeOptions, opt.buffer)[]
        }

        if settings.overlap > 2
        {
            fail BadParameterError{"JPEG XR overlap must be between zero and two"}
        }

        if settings.trimFlexbits > 15
        {
            fail BadParameterError{"JPEG XR flexbit trimming must be between zero and fifteen"}
        }

        let format = img.pixelFormat
        let gray   = format == .Gray8 or format == .Gray16 or format == .GrayF16 or format == .GrayF32
        let alpha  = format == .RGBA8 or
                     format == .BGRA8 or
                     format == .RGBA16 or
                     format == .RGBAF16 or
                     format == .RGBAF32
        let wide = format == .Gray16 or format == .RGB16 or format == .RGBA16
        let half = format == .GrayF16 or format == .RGBF16 or format == .RGBAF16
        let full = format == .GrayF32 or format == .RGBF32 or format == .RGBAF32
        if not gray and
           not alpha and
           not wide and
           not half and
           not full and
           format != .RGB8 and
           format != .BGR8
        {
            fail UnsupportedFormatError{"JPEG XR writing requires 8-/16-bit integer or floating-point Gray, RGB or RGBA pixels"}
        }

        if settings.bilevel and format != .Gray8
        {
            fail BadParameterError{"JPEG XR bilevel writing requires Gray8 pixels"}
        }

        if settings.chroma != .Yuv444
        {
            if settings.chroma != .Yuv420 and settings.chroma != .Yuv422
            {
                fail BadParameterError{"unsupported JPEG XR chroma sampling"}
            }

            if gray or half or full
            {
                fail BadParameterError{"JPEG XR chroma subsampling requires integer RGB or RGBA pixels"}
            }
        }

        var depth = settings.bilevel ? ComponentDepth.Bilevel : full ? ComponentDepth.Float : half ? ComponentDepth.Half :
                    wide ? ComponentDepth.Word : ComponentDepth.Byte
        let packed = settings.packing != .Native
        if packed
        {
            if format != .RGB8 and format != .BGR8 and format != .RGB16
            {
                fail BadParameterError{"packed JPEG XR writing requires RGB8, BGR8 or RGB16 pixels"}
            }

            switch settings.packing
            {
            case .Rgb555:    depth = .Packed555
            case .Rgb565:    depth = .Packed565
            case .Rgb101010: depth = .Packed101010
            default:         fail BadParameterError{"unsupported JPEG XR RGB packing"}
            }
        }

        let width  = cast(u32, img.width)
        let height = cast(u32, img.height)
        let tiles  = tileLayout(width, height, settings.overlap != 0)
        if not width or not height or cast(u64, tiles.columns) * tiles.rows > 524288
        {
            fail UnsupportedFormatError{"JPEG XR transform grid exceeds the pixel limit"}
        }

        if settings.chroma != .Yuv444 and settings.overlap == 2 and tiles.columns < 2
        {
            fail BadParameterError{"JPEG XR subsampled lowpass overlap requires two macroblock columns"}
        }

        var profile: const [..]u8 = []
        for &record in img.metadata where record.value.count and record.isTag("ICC")
        {
            profile = record.value.toSlice()
            break
        }

        // All directory offsets are stored in 32 bits.
        const MaximumDirectoryEnd = 24_u32 + 2 + 9 * 12 + 4
        if profile.count > Swag.U32.Max - MaximumDirectoryEnd - 1
        {
            fail UnsupportedFormatError{"JPEG XR color profile exceeds the directory range"}
        }

        var prepared: Image
        if packed
        {
            if depth == .Packed101010
            {
                prepared = wide ? preparePackedInput!{u16, u16}(&img, depth) : preparePackedInput!{u8, u16}(&img, depth)
            }
            else
            {
                prepared = wide ? preparePackedInput!{u16, u8}(&img, depth) : preparePackedInput!{u8, u8}(&img, depth)
            }
        }

        let source = packed ? &prepared : &img
        let begin  = buf.count()
        let fields = writeFileHeader(buf, width, height, gray, alpha, depth, profile)
        let start  = buf.count()
        var alphaStart: u64
        switch depth
        {
        case .Bilevel: alphaStart = writeStreams!{s8}(buf, source, tiles, depth, gray, alpha, settings)
        case .Float:   alphaStart = writeStreams!{s32}(buf, source, tiles, depth, gray, alpha, settings)
        case .Half:    alphaStart = writeStreams!{s16}(buf, source, tiles, depth, gray, alpha, settings)
        case .Word, .Packed101010: alphaStart = writeStreams!{u16}(buf, source, tiles, depth, gray, alpha, settings)
        default:       alphaStart = writeStreams!{u8}(buf, source, tiles, depth, gray, alpha, settings)
        }

        if buf.count() - begin > Swag.U32.Max
        {
            fail UnsupportedFormatError{"JPEG XR stream exceeds the directory range"}
        }

        let end       = buf.position()
        let alphaSize = cast(u32, buf.count() - alphaStart)
        buf.setPosition(fields.imageLength)
        buf.addNative(Math.nativeToLittleEndian(cast(u32, alphaStart - start)))
        if alpha
        {
            buf.setPosition(fields.alphaOffset)
            buf.addNative(Math.nativeToLittleEndian(cast(u32, alphaStart - begin)))
            buf.setPosition(fields.alphaLength)
            buf.addNative(Math.nativeToLittleEndian(alphaSize))
        }

        buf.setPosition(end)
    }
}
