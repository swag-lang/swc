//! Format: JPEG XR and Windows Media Photo.
//! Supported: lossless and quantized integer and floating-point Gray, RGB, and RGBA, spatial tile packets, and ICC or XMP metadata.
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
    Rgbe
}

public enum FixedPoint: u8
{
    Native
    Fixed16
    Fixed32
}

public enum Subbands: u8
{
    All
    WithoutFlexbits
    WithoutHighpass
    DcOnly
}

// Integer and half-float samples default to lossless coding. Full floats retain 13 fraction bits.
// Larger quantizer indices reduce precision in all three color bands. Opacity uses the lossless quantizer.
public struct EncodeOptions
{
    public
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

        // Write integer RGB with reduced precision or RGBF32 with a shared exponent.
        packing: RgbPacking

        // Keep the selected frequency bands in the color image. Alpha keeps all bands.
        subbands: Subbands

        // Store color and lossless alpha in the same codestream.
        interleavedAlpha: bool

        // Store integer or full-float samples with associated alpha.
        associatedAlpha: bool

        // Convert 32-bit floats to signed fixed point with either a 13-bit or a 24-bit fraction.
        // The 32-bit stream retains 14 fraction bits to bound the integer lifting intermediates.
        fixedPoint: FixedPoint
    }
}

private const FloatFractionBits = 13_u32
private const FloatExponentBias = 64_u32
private const FixedDwordShift   = 10_u32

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
private func quantizeForWriting(value: s64, quantizer: *const WriteQuantizer, bias: u64)->s64
{
    let dividend = cast(u64, Math.abs(value)) + bias

    // The supported sample depths bound the lifted dividend below 2^32.
    // The rounded-up reciprocal can overestimate the quotient by one.
    let quotient = (dividend * quantizer.reciprocal) >> 32
    let exact    = cast(s64, quotient - cast(u64, quotient * quantizer.step > dividend))
    return value < 0 ? -exact : exact
}

private func quantizeAcBlock(values: *[16]s64, quantizer: *const WriteQuantizer)
{
    for index in 1 until 16
    {
        (deref values)[index] = quantizeForWriting((deref values)[index], quantizer, quantizer.acBias)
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
    output.addLittleEndian(tag)
    output.addLittleEndian(typeId)
    output.addLittleEndian(count)
    output.addLittleEndian(value)
}

private struct DirectoryFields
{
    imageLength, alphaOffset, alphaLength: ConcatBufferPosition
}

private func reserveDirectoryValue(output: *ConcatBuffer, tag: u16)->ConcatBufferPosition
{
    output.addLittleEndian(tag)
    output.addLittleEndian(4_u16)
    output.addLittleEndian(1_u32)
    let value = output.position()
    output.addNative(0_u32)
    return value
}

private func metadataStorage(payload: [..] const u8)->u32 => payload.count > 4 ? cast(u32, (payload.count + 1) & ~1_u64) : 0_u32

private func putMetadataEntry(output: *ConcatBuffer, tag, typeId: u16, payload: [..] const u8, offset: u32)
{
    if not payload.count
    {
        return
    }

    var value = offset
    if payload.count <= 4
    {
        value = 0
        for byte, index in payload
        {
            value |= cast(u32, byte) << (index * 8)
        }
    }

    putDirectoryEntry(output, tag, typeId, cast(u32, payload.count), value)
}

private func putMetadataPayload(output: *ConcatBuffer, payload: [..] const u8)
{
    if payload.count > 4
    {
        output.addBytes(payload, false)
        if payload.count & 1
        {
            output.addNative(0_u8)
        }
    }
}

private func writeFileHeader(output: *ConcatBuffer, width, height: u32, gray, alpha, separateAlpha, associated: bool, depth: ComponentDepth, profile, xmp: [..] const u8)->DirectoryFields
{
    const DirectoryOffset  = 24_u32
    const Signature: [4]u8 = [0x49, 0x49, 0xBC, 1]
    let entries       = (separateAlpha ? 8_u16 : 6_u16) + cast(u16, profile.count != 0) + cast(u16, xmp.count != 0)
    let directoryEnd  = DirectoryOffset + 2 + cast(u32, entries) * 12 + 4
    let profileOffset = directoryEnd + metadataStorage(xmp)
    let streamOffset  = profileOffset + metadataStorage(profile)
    output.addBytes(Signature)
    output.addLittleEndian(DirectoryOffset)
    if alpha and depth == .Byte
    {
        output.addBytes(associated ? PremultipliedRgbaGuid : RgbaGuid)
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
        case .Float:        pixel = gray ? 0x11_u8 : associated ? 0x1A_u8 : 0x19_u8
        case .Half:         pixel = gray ? 0x3E_u8 : alpha ? 0x3A_u8 : 0x3B_u8
        case .Word:         pixel = gray ? 0x0B_u8 : alpha ? (associated ? 0x17_u8 : 0x16_u8) : 0x15_u8
        case .Packed555:    pixel = 0x09
        case .Packed565:    pixel = 0x0A
        case .Packed101010: pixel = 0x14
        case .Rgbe:         pixel = 0x3D
        case .SignedWord:   pixel = gray ? 0x13_u8 : alpha ? 0x1D_u8 : 0x12_u8
        case .SignedDword:  pixel = gray ? 0x3F_u8 : alpha ? 0x1E_u8 : 0x18_u8
        default:            pixel = gray ? 0x08_u8 : 0x0D_u8
        }

        output.addNative(pixel)
    }

    output.addLittleEndian(entries)

    putMetadataEntry(output, 0x02BC, 1, xmp, directoryEnd)
    putMetadataEntry(output, 0x8773, 7, profile, profileOffset)
    putDirectoryEntry(output, 0xBC01, 1, 16, 8)     // Pixel-format GUID
    putDirectoryEntry(output, 0xBC02, 4, 1, 0)      // Identity orientation
    putDirectoryEntry(output, 0xBC80, 4, 1, width)
    putDirectoryEntry(output, 0xBC81, 4, 1, height)
    putDirectoryEntry(output, 0xBCC0, 4, 1, streamOffset)
    var fields: DirectoryFields
    fields.imageLength = reserveDirectoryValue(output, 0xBCC1)
    if separateAlpha
    {
        fields.alphaOffset = reserveDirectoryValue(output, 0xBCC2)
        fields.alphaLength = reserveDirectoryValue(output, 0xBCC3)
    }

    output.addNative(0_u32)     // No subsequent directory.
    putMetadataPayload(output, xmp)
    putMetadataPayload(output, profile)

    return fields
}

private func writeStreamHeader(output: *BitOutput, width, height: u32, model: ColorModel, depth: ComponentDepth, tiles: TileLayout, rgbOutput, associated: bool, options: EncodeOptions)
{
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
    output.put((short ? 0xC0_u32 : 0x40_u32) |
               (options.trimFlexbits ? 0x10_u32 : 0_u32) |
               (associated ? 2_u32 : 0_u32) | cast(u32, options.interleavedAlpha),
               8)     // Long coefficient words.
    let pixelCode = depth == .Rgbe ? 0x81_u32 : (rgbOutput ? 0x70_u32 : 0_u32) | cast(u32, depth)
    output.put(pixelCode, 8)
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

    writePlaneHeader(output, model, depth, options.quantizer, options.subbands)
    if options.interleavedAlpha
    {
        writePlaneHeader(output, .Gray, depth, 0, .All)
    }
}

private func writePlaneHeader(output: *BitOutput, model: ColorModel, depth: ComponentDepth, quantizer: u8, bands: Subbands)
{
    let gray = model == .Gray
    output.put((cast(u32, model) << 5) | cast(u32, bands), 8)
    if not gray
    {
        output.put(0, 8)     // Chroma samples are co-sited with luma.
    }

    if depth == .Word or depth == .SignedWord or depth == .SignedDword
    {
        output.put(depth == .SignedDword ? FixedDwordShift : 0_u32, 8)
    }
    else if depth == .Float
    {
        output.put(FloatFractionBits, 8)
        output.put(FloatExponentBias, 8)
    }

    for band in Math.min(3_u32, 4 - cast(u32, bands))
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

        output.put(quantizer, 8)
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

private func preparePackedInput!{Input, Output}(image: *const Image, depth: ComponentDepth)->Image
{
    const InputMaximum = #sizeof(Input) == 1 ? 255_u32 : 65535_u32
    const InputRound   = InputMaximum / 2
    const InputFormat  = #sizeof(Output) == 1 ? PixelFormat.RGB8 : PixelFormat.RGB16
    const OutputBias   = (#sizeof(Output) == 1 ? 128_u32 : 32768_u32)
    let maximum      = depth == .Packed101010 ? 1023_u32 : 31_u32
    let scale        = depth == .Packed565 ? 1_u32 : 0_u32
    let greenMaximum = depth == .Packed565 ? 63_u32 : maximum
    let offset       = OutputBias - (greenMaximum + 1) / 2
    let source       = cast([*] const Input, image.pixels.storage())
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

private func prepareFixedInput!{Sample}(image: *const Image)->Image
{
    const Word         = Sample == u16
    const Bias         = 1_s64 << (#sizeof(Sample) * 8 - 1)
    const Shift        = Word ? 0_u32 : FixedDwordShift
    const FractionBits = (Word ? 13_u32 : 24_u32) - Shift
    const Limit        = Bias >> Shift
    const Scale        = cast(f64, 1_u32 << FractionBits)
    var format = image.pixelFormat
    #static if Word
    {
        switch format
        {
        case .GrayF32:      format = .Gray16
        case .GrayAlphaF32: format = .GrayAlpha16
        case .RGBAF32:      format = .RGBA16
        default:            format = .RGB16
        }
    }

    var result = Image.create(image.width, image.height, format)
    let source = cast([*] const f32, image.pixels.storage())
    let output = cast([*]Sample, result.pixels.storage())
    for index in image.byteCount / 4
    {
        let input = source[index]
        let value = input == input ? Math.round(Math.clamp(cast(f64, input) * Scale, cast(f64, -Limit), cast(f64, Limit - 1))) : 0_f64
        output[index] = cast(Sample, cast(s64, value) + Bias)
    }

    return #move result
}

#[Swag.Inline]
private func rgbeComponent(value, scale: f32, exponent: u32)->u16
{
    // Normalize the shared-exponent byte to the codestream's per-component exponent.
    let mantissa = cast(u32, Math.min(value * scale, 255.0_f32))
    let shift    = Math.min(exponent - 1, Swag.leadingZeros((mantissa << 1) | 1) - 23)
    let power    = exponent - shift
    let fraction = shift ? ((mantissa << 1) | 1) << (shift - 1) : mantissa
    let sample   = power == 1 ? fraction : (power << 7) | (fraction & 127)
    return cast(u16, 32768 + sample)
}

private func prepareRgbeInput(image: *const Image)->Image
{
    var result = Image.create(image.width, image.height, .RGB16)
    let source = cast([*] const f32, image.pixels.storage())
    let output = cast([*]u16, result.pixels.storage())
    for index in image.byteCount / 12
    {
        let at      = index * 3
        let red     = source[at + 0] > 0 ? source[at + 0] : 0_f32
        let green   = source[at + 1] > 0 ? source[at + 1] : 0_f32
        let blue    = source[at + 2] > 0 ? source[at + 2] : 0_f32
        let maximum = Math.max(red, Math.max(green, blue))
        if maximum < 1e-32_f32
        {
            output[at + 0] = 32768
            output[at + 1] = 32768
            output[at + 2] = 32768
            continue
        }

        // The RGBE exponent is frexp(maximum).exponent + 128, capped at its byte range.
        let exponent = Math.min((cast #bit(u32, maximum) >> 23) + 2, 255_u32)
        let scale    = cast #bit(f32, (263_u32 - exponent) << 23)
        output[at + 0] = rgbeComponent(red, scale, exponent)
        output[at + 1] = rgbeComponent(green, scale, exponent)
        output[at + 2] = rgbeComponent(blue, scale, exponent)
    }

    return #move result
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
private func inputSample!{Channel}(value: Channel)->s64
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
private func readColor!{Channel}(source: [*] const Channel, blueFirst: bool)->[3]s64
{
    let red   = inputSample!{Channel}(source[blueFirst ? 2 : 0])
    let green = inputSample!{Channel}(source[1])
    let blue  = inputSample!{Channel}(source[blueFirst ? 0 : 2])
    let v     = blue - red
    let u     = green - red - ((v + 1) >> 1)
    return [green + ((-u) >> 1), u, v]
}

private func finishWriteLowpass!{Model: ColorModel}(lows: *LowMacroblock, quantizer: *const WriteQuantizer, keepLow: bool)
{
    const Color = Model != ColorModel.Gray
    for component in (Color ? 3 : 1)
    {
        let coefficients = ref lows.coefficients[component]
        let rows         = blockRows(Model, component)
        let columns      = blockColumns(Model, component)
        let count        = rows * columns
        if columns == 4
        {
            if keepLow
            {
                deref coefficients = forward4x4(coefficients)
            }
            else
            {
                (deref coefficients)[0] = forwardDc4x4(coefficients)
            }
        }
        else
        {
            forwardChromaLow(coefficients, rows)
        }

        if quantizer.step > 1
        {
            (deref coefficients)[0] = quantizeForWriting((deref coefficients)[0], quantizer, quantizer.dcBias)
            if keepLow
            {
                for index in 1 until count
                {
                    (deref coefficients)[index] = quantizeForWriting((deref coefficients)[index], quantizer, quantizer.acBias)
                }
            }
        }

        lows.dc[component] = (deref coefficients)[0]
    }
}

private func transformMacroblock!{Channel, Color: bool, High: bool}(image: *const Image, left, top: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, opacity: bool, quantizer: *const WriteQuantizer, keepLow: bool)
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
                let source  = cast([*] const Channel, data + (height - 1 - sourceY) * stride)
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
                #static if High
                {
                    (deref highs)[component][block]     = forward4x4(ref samples[component])
                    lows.coefficients[component][block] = (deref highs)[component][block][0]
                    if quantizer.step > 1
                    {
                        quantizeAcBlock(ref (deref highs)[component][block], quantizer)
                    }
                }
                else
                {
                    lows.coefficients[component][block] = forwardDc4x4(ref samples[component])
                }
            }
        }
    }

    finishWriteLowpass!{Color ? ColorModel.Yuv444 : ColorModel.Gray}(lows, quantizer, keepLow)
}

private func extendChroma(coordinate: s64, size: u64)->u64
{
    let padded    = cast(s64, (size + 15) & ~15_u64)
    let reflected = Math.abs(coordinate)
    let extended  = reflected >= padded ? 2 * (padded - 1) - reflected : reflected
    return Math.min(cast(u64, extended), size - 1)
}

#[Swag.Inline]
private func reduceChroma(samples: [*] const s64, stride: u64)->s64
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
private func separateByteChannel!{Channel: u64}(first, second, third: Math.Simd.U8x16)->Math.Simd.U8x16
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
private func writeColorVectors(luma: maybe [*]s64, first, second: [*]s64, red, green, blue: Math.Simd.U16x8)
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

private func readChromaLine!{Channel}(source: [*] const Channel, luma: maybe [*]s64, line: *[2][19]s64, columns: *const ([19]u64), blueFirst, contiguousRgb: bool)
{
    #static if Channel == u8
    {
        if contiguousRgb
        {
            using Math.Simd
            let start  = source + (deref columns)[2]
            let first  = load(start)
            let second = load(start + 16)
            let third  = load(start + 32)
            let low    = separateByteChannel!{0}(first, second, third)
            let green  = separateByteChannel!{1}(first, second, third)
            let high   = separateByteChannel!{2}(first, second, third)
            let red    = blueFirst ? high : low
            let blue   = blueFirst ? low : high
            let middle = luma ? luma + 8 : null
            writeColorVectors(luma, (deref line)[0].buffer + 2, (deref line)[1].buffer + 2, widenLow(red), widenLow(green), widenLow(blue))
            writeColorVectors(middle, (deref line)[0].buffer + 10, (deref line)[1].buffer + 10, widenHigh(red), widenHigh(green), widenHigh(blue))
            for x in [0_u64, 1, 18]
            {
                let color = readColor!{Channel}(source + (deref columns)[x], blueFirst)
                (deref line)[0][x] = color[1]
                (deref line)[1][x] = color[2]
            }

            return
        }
    }
    else
    {
        discard contiguousRgb
    }

    for x in (deref columns).count
    {
        let color = readColor!{Channel}(source + (deref columns)[x], blueFirst)
        if luma and x >= 2 and x < 18
        {
            luma[x - 2] = color[0]
        }

        (deref line)[0][x] = color[1]
        (deref line)[1][x] = color[2]
    }
}

private func sampleChromaMacroblock!{Channel, Model: ColorModel}(image: *const Image, left, top: u64, luma: [*]s64, target: [2][*]s64, lumaStride, chromaStride: u64)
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
        let source    = cast([*] const Channel, data + (height - 1 - sourceY) * stride)
        var line: [2][19]s64
        let targetRow = y >= Offset and y < Offset + 16 ? luma + (y - Offset) * lumaStride : null
        readChromaLine!{Channel}(source, targetRow, ref line, ref columns, blueFirst, contiguousRgb)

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

private func transformChromaMacroblock!{Channel, Model: ColorModel, High: bool}(image: *const Image, left, top: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, quantizer: *const WriteQuantizer, keepLow: bool)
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

                let block = row * columns + col
                #static if High
                {
                    let coefficients = ref (deref highs)[component][block]
                    deref coefficients = forward4x4(ref samples)
                    lows.coefficients[component][block] = (deref coefficients)[0]
                    if quantizer.step > 1
                    {
                        quantizeAcBlock(coefficients, quantizer)
                    }
                }
                else
                {
                    lows.coefficients[component][block] = forwardDc4x4(ref samples)
                }
            }
        }
    }

    finishWriteLowpass!{Model}(lows, quantizer, keepLow)
}

private struct PrefilteredTile
{
    coefficients, lowpass: [3]Array!{s64}
    widths: [3]u64
}

private func prepareOverlap!{Channel, Model: ColorModel}(image: *const Image, left, top, width, height: u64, overlap: u8, opacity, keepHigh: bool)->PrefilteredTile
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
            let row = cast([*] const Channel, pixels + (frameHeight - 1 - Math.min(top + y, frameHeight - 1)) * stride)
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
        prefilterRegion(tile.coefficients[component].toSlice(), planeWidth, planeHeight)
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

                if keepHigh
                {
                    let coefficients = forward4x4(ref samples)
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
                else
                {
                    target[0] = forwardDc4x4(ref samples)
                    if filterLowpass
                    {
                        low[y * lowWidth + x] = target[0]
                    }
                }
            }
        }

        if filterLowpass
        {
            if Narrow and component
            {
                filterNarrowRegion!{true}(tile.lowpass[component].toSlice(), lowWidth, lowWidth, lowHeight)
            }
            else
            {
                prefilterRegion(tile.lowpass[component].toSlice(), lowWidth, lowHeight)
            }
        }
    }

    return #move tile
}

private func loadPrefilteredMacroblock!{Model: ColorModel}(tile: *const PrefilteredTile, x, y: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, quantizer: *const WriteQuantizer, keepLow, keepHigh: bool)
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
                let col    = x * columns + column
                let line   = y * rows + row
                let source = plane + (line * width + col) * 4
                let block  = row * columns + column
                lows.coefficients[component][block] = filterLowpass ? low[line * lowWidth + col] : source[0]
                if keepHigh
                {
                    let coefficients = ref (deref highs)[component][block]
                    for blockRow in 4
                    {
                        Memory.copy((deref coefficients).buffer + blockRow * 4, source + blockRow * width, 4 * #sizeof(s64))
                    }

                    if quantizer.step > 1
                    {
                        quantizeAcBlock(coefficients, quantizer)
                    }
                }
            }
        }
    }

    finishWriteLowpass!{Model}(lows, quantizer, keepLow)
}

private func subtractHighPrediction!{Model: ColorModel}(highs: *[3][16][16]s64, prediction: HighPrediction, channels: u8)
{
    if prediction == .None
    {
        return
    }

    let horizontal = prediction == .Left
    let step       = horizontal ? 4 : 1
    for component in channels
    {
        let blocks  = ref (deref highs)[component]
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
                (deref blocks)[index][coefficient] -= (deref blocks)[index - stride][coefficient]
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

private struct TileWriter
{
    plane:                      PlaneHeader
    dc:                         DcContext
    low:                        LowContext
    high:                       HighContext
    previous:                   Array!{LowMacroblock}
    masks:                      Array!{[16]u32}
    edge:                       LowMacroblock
    diagonal:                   LowMacroblock
    prefiltered:                PrefilteredTile
    quantizer:                  WriteQuantizer
    left, top, columns:         u32
    opacity, keepLow, keepHigh: bool
    overlap, trim:              u8
}

private impl TileWriter
{
    mtd start!{Channel, Model: ColorModel}(image: *const Image, left, top, columns, rows: u32, opacity: bool, quantizer: *const WriteQuantizer, overlap, trim: u8, bands: Subbands)
    {
        const Color = Model != ColorModel.Gray
        .plane     = {model: Model, channels: Color ? 3 : 1}
        .quantizer = deref quantizer
        .left      = left
        .top       = top
        .columns   = columns
        .opacity   = opacity
        .overlap   = overlap
        .keepLow   = bands != .DcOnly
        .keepHigh  = bands == .All or bands == .WithoutFlexbits
        .trim      = bands == .WithoutFlexbits ? 15_u8 : trim
        .dc.reset()
        .low.reset()
        .high.reset()
        .previous.resize(columns)
        if .keepHigh
        {
            .masks.resize(columns)
        }

        if overlap
        {
            .prefiltered = prepareOverlap!{Channel, Model}(image, left * 16, top * 16, columns * 16, rows * 16, overlap, opacity, .keepHigh)
        }
    }

    mtd encode!{Channel, Model: ColorModel}(outputs: TileOutputs, image: *const Image, x, y: u32)
    {
        const Color  = Model != ColorModel.Gray
        const Narrow = Model == ColorModel.Yuv420 or Model == ColorModel.Yuv422
        var block: LowMacroblock
        var highs: [3][16][16]s64
        if .overlap
        {
            loadPrefilteredMacroblock!{Model}(ref .prefiltered, x, y, ref block, ref highs, ref .quantizer, .keepLow, .keepHigh)
        }
        else
        {
            #static if Narrow
            {
                if .keepHigh
                {
                    transformChromaMacroblock!{Channel, Model, true}(image, (.left + x) * 16, (.top + y) * 16, ref block, ref highs, ref .quantizer, .keepLow)
                }
                else
                {
                    transformChromaMacroblock!{Channel, Model, false}(image, (.left + x) * 16, (.top + y) * 16, ref block, ref highs, ref .quantizer, .keepLow)
                }
            }
            else
            {
                if .keepHigh
                {
                    transformMacroblock!{Channel, Color, true}(image, (.left + x) * 16, (.top + y) * 16, ref block, ref highs, .opacity, ref .quantizer, .keepLow)
                }
                else
                {
                    transformMacroblock!{Channel, Color, false}(image, (.left + x) * 16, (.top + y) * 16, ref block, ref highs, .opacity, ref .quantizer, .keepLow)
                }
            }
        }

        let left   = x ? ref .previous[x - 1] : ref .edge
        let above  = y ? ref .previous[x] : ref .edge
        let choice = dcPredictor(ref left.dc, ref above.dc, ref .diagonal.dc, .plane.model, x, y)
        var predicted: LowMacroblock
        applyDcPrediction(ref predicted.dc, ref left.dc, ref above.dc, choice, ref .plane)
        if .keepLow
        {
            predictLow(ref predicted, left, above, choice, ref .plane)
            #static if Model == ColorModel.Yuv422
            {
                if choice == .Above
                {
                    // The decoder predicts coefficient 5 from the reconstructed coefficient 1.
                    predicted.coefficients[1][5] = block.coefficients[1][1]
                    predicted.coefficients[2][5] = block.coefficients[2][1]
                }
            }
        }

        var residual = block
        for component in .plane.channels
        {
            residual.dc[component] -= predicted.dc[component]
            if .keepLow
            {
                for coefficient in 1 until 16
                {
                    residual.coefficients[component][coefficient] -= predicted.coefficients[component][coefficient]
                }
            }
        }

        let reset = (x & 15) == 0
        let adapt = reset or x + 1 == .columns
        .dc.encode(outputs.dc, ref .plane, ref residual.dc, adapt)
        if .keepLow
        {
            .low.encode!{Model}(outputs.low, ref .plane, ref residual.coefficients, reset, adapt)
        }

        if .keepHigh
        {
            let direction = highPredictor(ref block.coefficients, ref .plane)
            subtractHighPrediction!{Model}(ref highs, direction, .plane.channels)
            let leftMask  = x ? ref .masks[x - 1] : null
            let aboveMask = y ? ref .masks[x] : null
            var current: [16]u32
            .high.encode!{Model}(outputs.high, outputs.flex, ref .plane, ref highs, ref current, leftMask, aboveMask, direction, .trim, reset, adapt)
            .masks[x] = current
        }

        if y
        {
            .diagonal = deref above
        }

        .previous[x] = block
    }
}

private func writeTile!{Channel, Model: ColorModel}(outputs: TileOutputs, image: *const Image, leftEdge, topEdge, columns, rows: u32, opacity: bool, quantizer: *const WriteQuantizer, overlap, trim: u8, bands: Subbands, interleaved: bool)
{
    var color, alpha: TileWriter
    color.start!{Channel, Model}(image, leftEdge, topEdge, columns, rows, opacity, quantizer, overlap, trim, bands)
    if interleaved
    {
        let lossless = makeQuantizer(0)
        alpha.start!{Channel, ColorModel.Gray}(image, leftEdge, topEdge, columns, rows, true, ref lossless, overlap, 0, .All)
    }

    for y in rows
    {
        for x in columns
        {
            color.encode!{Channel, Model}(outputs, image, x, y)
            if interleaved
            {
                alpha.encode!{Channel, ColorModel.Gray}(outputs, image, x, y)
            }
        }
    }
}

private struct TileWriteWork
{
    image:          *const Image
    layout:         TileLayout
    opacity:        bool
    quantizer:      WriteQuantizer
    overlap:        u8
    packetsPerTile: u32
    trim:           u8
    subbands:       Subbands
    frequency:      bool
    interleaved:    bool
}

// Writes the tiles whose packets are in `packets`, from the tile `first`.
private func writeTileLane!{Channel, Model: ColorModel}(work: *const TileWriteWork, packets: [..]ConcatBuffer, first: u32)
{
    let tiles = work.layout
    for at in cast(u32, packets.count) / work.packetsPerTile
    {
        let index  = first + at
        let x      = index % tiles.across
        let y      = index / tiles.across
        let left   = tileCut(x, tiles.across, tiles.columns, tiles.commonSpan)
        let top    = tileCut(y, tiles.down, tiles.rows, tiles.commonSpan)
        let right  = tileCut(x + 1, tiles.across, tiles.columns, tiles.commonSpan)
        let bottom = tileCut(y + 1, tiles.down, tiles.rows, tiles.commonSpan)
        let packet = at * work.packetsPerTile
        if work.packetsPerTile == 1
        {
            var bits = BitOutput{ref packets[packet]}
            writeTileMarker(ref bits, index, work.frequency ? 1_u32 : 0_u32, work.trim)
            let outputs = TileOutputs{ref bits, ref bits, ref bits, ref bits}
            writeTile!{Channel, Model}(outputs, work.image, left, top, right - left, bottom - top, work.opacity, ref work.quantizer, work.overlap, work.trim, work.subbands, work.interleaved)
            bits.finish()
        }
        else
        {
            var dc   = BitOutput{ref packets[packet + 0]}
            var low  = BitOutput{ref packets[packet + 1]}
            var high = BitOutput{ref packets[packet + Math.min(2_u32, work.packetsPerTile - 1)]}
            var flex = BitOutput{ref packets[packet + work.packetsPerTile - 1]}
            writeTileMarker(ref dc, index, 1)
            writeTileMarker(ref low, index, 2)
            if work.packetsPerTile >= 3
            {
                writeTileMarker(ref high, index, 3)
            }

            if work.packetsPerTile == 4
            {
                writeTileMarker(ref flex, index, 4, work.trim)
            }

            let outputs = TileOutputs{ref dc, ref low, ref high, ref flex}
            writeTile!{Channel, Model}(outputs, work.image, left, top, right - left, bottom - top, work.opacity, ref work.quantizer, work.overlap, work.trim, work.subbands, work.interleaved)
            dc.finish()
            low.finish()
            if work.packetsPerTile >= 3
            {
                high.finish()
            }

            if work.packetsPerTile == 4
            {
                flex.finish()
            }
        }
    }
}

private func writeTilePackets!{Channel, Model: ColorModel}(work: *const TileWriteWork, packets: [..]ConcatBuffer)
{
    let allocator = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    let lanes     = Math.min(Math.min(Swag.workerCount() + 1, 4_u32), work.layout.across * work.layout.down)
    if lanes < 2 or not allocator or Swag.kindOf(allocator) != defaultAllocator
    {
        writeTileLane!{Channel, Model}(work, packets, 0)
        return
    }

    var parts = Swag.lanesOf(packets, work.packetsPerTile, lanes)
    let mine  = parts.take()
    var jobs: Swag.TaskGroup
    for lane in 1 until parts.count()
    {
        let part  = parts.take()
        let first = cast(u32, parts.firstRow(lane))
        jobs.spawn(func|work, part, first, allocator|()
        {
            Memory.withAllocator(allocator)
            {
                writeTileLane!{Channel, Model}(work, part, first)
            }
        })
    }

    writeTileLane!{Channel, Model}(work, mine, 0)
}

private func writeImageStream!{Channel, Model: ColorModel}(output: *ConcatBuffer, image: *const Image, tiles: TileLayout, depth: ComponentDepth, opacity: bool, options: EncodeOptions)
{
    var bits         = BitOutput{output}
    let quantization = makeQuantizer(options.quantizer)
    let rgbOutput    = Model != ColorModel.Gray or (not opacity and image.pixelFormat.hasAlpha())
    let associated   = image.alphaMode == .Premultiplied and (opacity or options.interleavedAlpha)
    writeStreamHeader(ref bits, cast(u32, image.width), cast(u32, image.height), Model, depth, tiles, rgbOutput, associated, options)
    let count = tiles.across * tiles.down
    if count == 1 and not options.frequency
    {
        writeProfile(ref bits)
        writeTileMarker(ref bits, 0, 0, options.trimFlexbits)
        let outputs = TileOutputs{ref bits, ref bits, ref bits, ref bits}
        writeTile!{Channel, Model}(outputs, image, 0, 0, tiles.columns, tiles.rows, opacity, ref quantization, options.overlap, options.trimFlexbits, options.subbands, options.interleavedAlpha)
        bits.finish()
        return
    }

    let bands = options.frequency ? 4 - cast(u32, options.subbands) : 1_u32
    var packets: Array!{ConcatBuffer}
    packets.resize(count * bands)
    let work = TileWriteWork{image, tiles, opacity, quantization, options.overlap, bands, options.trimFlexbits, options.subbands, options.frequency, options.interleavedAlpha}
    writeTilePackets!{Channel, Model}(ref work, packets.toSlice())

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
        writeTileOffset(ref bits, position)
    }

    writeProfile(ref bits)
    bits.finish()

    for band in bands
    {
        for tile in count
        {
            let packet = ref packets[tile * bands + band]
            for ref bucket in deref packet where bucket.count
            {
                output.addBytes(Swag.makeSlice(bucket.data, bucket.count), false)
            }

            packet.release()
        }
    }
}

private func writeStreams!{Channel}(output: *ConcatBuffer, image: *const Image, tiles: TileLayout, depth: ComponentDepth, gray, alpha: bool, options: EncodeOptions)->u64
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
    if alpha and not options.interleavedAlpha
    {
        let opacitySettings = EncodeOptions{overlap: options.overlap, frequency: options.frequency}
        writeImageStream!{Channel, ColorModel.Gray}(output, image, tiles, depth, true, opacitySettings)
    }

    return alphaStart
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"JPEG XR - Windows Media Photo", ".jxr;.wdp;.hdp"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, opt: maybe any) fail
        where ends any ConcatBuffer.firstBucket
        where ends buf.firstBucket
    {
        var settings: EncodeOptions
        if opt
        {
            if Swag.kindOf(opt) != EncodeOptions
            {
                fail BadParameterError{"JPEG XR encoder options must be Jxr.EncodeOptions"}
            }

            settings = deref cast(*const EncodeOptions, opt.buffer)
        }

        if settings.overlap > 2
        {
            fail BadParameterError{"JPEG XR overlap must be between zero and two"}
        }

        if settings.trimFlexbits > 15
        {
            fail BadParameterError{"JPEG XR flexbit trimming must be between zero and fifteen"}
        }

        if cast(u8, settings.subbands) > cast(u8, Subbands.DcOnly)
        {
            fail BadParameterError{"unsupported JPEG XR subband selection"}
        }

        if settings.subbands != .All
        {
            settings.trimFlexbits = 0
        }

        let format = img.pixelFormat
        let gray   = format.channels() <= 2
        let alpha  = format.hasAlpha()
        let wide   = format == .Gray16 or format == .GrayAlpha16 or format == .RGB16 or format == .RGBA16
        let half   = format == .GrayF16 or format == .GrayAlphaF16 or format == .RGBF16 or format == .RGBAF16
        let full   = format == .GrayF32 or format == .GrayAlphaF32 or format == .RGBF32 or format == .RGBAF32
        if not gray and
           not alpha and
           not wide and
           not half and
           not full and
           format != .RGB8 and
           format != .BGR8
        {
            fail UnsupportedFormatError{"JPEG XR writing requires 8-/16-bit integer or floating-point grayscale or RGB pixels with optional alpha"}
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
        if settings.packing == .Rgbe
        {
            if format != .RGBF32
            {
                fail BadParameterError{"JPEG XR RGBE writing requires RGBF32 pixels"}
            }

            depth = .Rgbe
        }
        else if packed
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

        let fixed = settings.fixedPoint != .Native
        if fixed
        {
            if not full or packed or settings.associatedAlpha
            {
                fail BadParameterError{"JPEG XR fixed-point writing requires floating-point pixels with straight alpha"}
            }

            switch settings.fixedPoint
            {
            case .Fixed16: depth = .SignedWord
            case .Fixed32: depth = .SignedDword
            default:       fail BadParameterError{"unsupported JPEG XR fixed-point precision"}
            }
        }

        if settings.interleavedAlpha and (not alpha or settings.subbands != .All or settings.trimFlexbits)
        {
            fail BadParameterError{"interleaved JPEG XR alpha requires an alpha channel, all frequency bands, and zero flexbit trimming"}
        }

        if settings.associatedAlpha and (not alpha or half)
        {
            fail BadParameterError{"JPEG XR associated alpha requires integer or full-float pixels with opacity"}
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

        var profile, xmp: [..] const u8 = []
        for ref record in img.metadata where record.value.count
        {
            if not profile.count and record.isTag("ICC")
            {
                profile = record.value.toSlice()
            }
            else if not xmp.count and record.isTag("XMP")
            {
                xmp = record.value.toSlice()
            }
        }

        // The metadata payloads and their padding precede the image's 32-bit file offset.
        const MaximumDirectoryEnd = 24_u32 + 2 + 10 * 12 + 4 + 2
        const MaximumPayload      = cast(u64, Swag.U32.Max - MaximumDirectoryEnd)
        if profile.count > MaximumPayload or xmp.count > MaximumPayload - profile.count
        {
            fail UnsupportedFormatError{"JPEG XR metadata exceeds the directory range"}
        }

        // Annex A defines straight half-float opacity and associated integer/full-float formats.
        let outputAlpha  = settings.associatedAlpha ? AlphaMode.Premultiplied : half or fixed ? AlphaMode.Straight : img.alphaMode
        let convertAlpha = alpha and img.alphaMode != outputAlpha
        var alphaPrepared: Image
        if convertAlpha
        {
            alphaPrepared = img.convertedAlphaTo(outputAlpha)
        }

        let samples = convertAlpha ? ref alphaPrepared : ref img
        var prepared: Image
        if fixed
        {
            prepared = depth == .SignedWord ? prepareFixedInput!{u16}(samples) : prepareFixedInput!{u32}(samples)
        }
        else if depth == .Rgbe
        {
            prepared = prepareRgbeInput(ref img)
        }
        else if packed
        {
            if depth == .Packed101010
            {
                prepared = wide ? preparePackedInput!{u16, u16}(ref img, depth) : preparePackedInput!{u8, u16}(ref img, depth)
            }
            else
            {
                prepared = wide ? preparePackedInput!{u16, u8}(ref img, depth) : preparePackedInput!{u8, u8}(ref img, depth)
            }
        }

        let source        = packed or fixed ? ref prepared : samples
        let begin         = buf.count()
        let separateAlpha = alpha and not settings.interleavedAlpha
        let fields        = writeFileHeader(buf, width, height, gray and not alpha, alpha, separateAlpha, source.alphaMode == .Premultiplied, depth, profile, xmp)
        let start         = buf.count()
        var alphaStart: u64
        switch depth
        {
        case .Bilevel:     alphaStart = writeStreams!{s8}(buf, source, tiles, depth, gray, alpha, settings)
        case .Float:       alphaStart = writeStreams!{s32}(buf, source, tiles, depth, gray, alpha, settings)
        case .Half:        alphaStart = writeStreams!{s16}(buf, source, tiles, depth, gray, alpha, settings)
        case .SignedDword: alphaStart = writeStreams!{u32}(buf, source, tiles, depth, gray, alpha, settings)
        case .Word, .SignedWord, .Packed101010, .Rgbe: alphaStart = writeStreams!{u16}(buf, source, tiles, depth, gray, alpha, settings)
        default:           alphaStart = writeStreams!{u8}(buf, source, tiles, depth, gray, alpha, settings)
        }

        if buf.count() - begin > Swag.U32.Max
        {
            fail UnsupportedFormatError{"JPEG XR stream exceeds the directory range"}
        }

        let end       = buf.position()
        let alphaSize = cast(u32, buf.count() - alphaStart)
        buf.setPosition(fields.imageLength)
        buf.addLittleEndian(cast(u32, alphaStart - start))
        if separateAlpha
        {
            buf.setPosition(fields.alphaOffset)
            buf.addLittleEndian(cast(u32, alphaStart - begin))
            buf.setPosition(fields.alphaLength)
            buf.addLittleEndian(alphaSize)
        }

        buf.setPosition(end)
    }
}
