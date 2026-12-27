//! Role: Renders the embedded Kodak RGB and YCbCr samples for display.

#global #[Swag.StrictSafety]

#global namespace Raw

using Swag, Core, Core.Errors

// Kodak DCS preview conversion from calibrated camera RGB to display RGB.
private const KodakDisplayRed   = cast(Math.Simd.F32x4, [2.81761312_f32, -0.111855984, -0.0379119813, 0])
private const KodakDisplayGreen = cast(Math.Simd.F32x4, [-1.98369181_f32, 1.73688626, -0.891268849, 0])
private const KodakDisplayBlue  = cast(Math.Simd.F32x4, [0.166078627_f32, -0.625030339, 1.92918086, 0])

private const KodakBlackSlope     = 4.5_f64
private const KodakTransferOffset = 0.09929682680944303_f64
private const KodakTransferKnee   = 0.01805396851080782_f64

// Inverting the transfer function yields the linear threshold for each display byte.
private func makeKodakTransferThresholds()->[256] f64
{
    var result: #returntype
    for code in 1 until 256
    {
        let level = cast(f64, code) / 256
        result[code] = level < KodakTransferKnee * KodakBlackSlope ? level / KodakBlackSlope :
                       Math.pow((level + KodakTransferOffset) / (1 + KodakTransferOffset), 1 / 0.45_f64)
    }

    return result
}

private const KodakTransferThresholds = #run makeKodakTransferThresholds()

private struct KodakColorTransform
{
    gain:  Math.Vector3
    codes: [3][4096] Math.Simd.F32x4
}

#[Swag.Inline]
private func kodakCode(input: f32)->u16 => cast(u16, Math.clamp(input, 0.0, 65535.0))

private func prepareKodakColor(reader: *const Reader, calibration: *const KodakCalibration, layout: KodakPreviewLayout)->KodakColorTransform
{
    let source  = calibration.expansion
    let white   = source.count ? Math.max(reader.valueAt(source, source.count - 1), 1_u32) : 4095_u32
    let gain    = calibration.gain
    let minGain = cast(f64, Math.min(gain.x, Math.min(gain.y, gain.z)))
    let base    = 65_535.0 / cast(f64, white) / minGain
    var result: #returntype
    result.gain = {cast(f32, base * gain.x), cast(f32, base * gain.y), cast(f32, base * gain.z)}
    let expand = layout == .YcbcrCompressed and source.count != 0
    for code in 4096
    {
        let sample = cast(f32, expand ? reader.valueAt(source, Math.min(source.count - 1, code)) : code)
        let red    = cast(f32, kodakCode(sample * result.gain.x))
        let green  = cast(f32, kodakCode(sample * result.gain.y))
        let blue   = cast(f32, kodakCode(sample * result.gain.z))
        result.codes[0][code] = Math.Simd.splat(red) * KodakDisplayRed
        result.codes[1][code] = Math.Simd.splat(green) * KodakDisplayGreen
        result.codes[2][code] = Math.Simd.splat(blue) * KodakDisplayBlue
    }

    return result
}

private impl KodakColorTransform
{
    // Writes the 3 samples of the pixel `target`.
    #[Swag.Inline]
    mtd const write!{Compressed: bool}(target: [..] u16, red, green, blue: u32)
    {
        var converted: Math.Simd.F32x4
        #static if Compressed
        {
            converted = .codes[0][red] + .codes[1][green] + .codes[2][blue]
        }
        else
        {
            let r = cast(f32, kodakCode(cast(f32, red) * .gain.x))
            let g = cast(f32, kodakCode(cast(f32, green) * .gain.y))
            let b = cast(f32, kodakCode(cast(f32, blue) * .gain.z))
            converted = Math.Simd.splat(r) * KodakDisplayRed +
                        Math.Simd.splat(g) * KodakDisplayGreen +
                        Math.Simd.splat(b) * KodakDisplayBlue
        }

        target[0] = kodakCode(converted[0])
        target[1] = kodakCode(converted[1])
        target[2] = kodakCode(converted[2])
    }

    // Writes the pixels of `target` from the 3 values of each one.
    mtd const writeRgb(target: [..] u16, values: [..] const s16, absolute: bool) fail
    {
        var red, green, blue: s32
        if absolute
        {
            for pixel in target.count / 3
            {
                let first  = pixel * 3
                let source = values[first until first + 3]
                .write!{true}(target[first until first + 3], cast(u32, source[0]), cast(u32, source[1]), cast(u32, source[2]))
            }

            return
        }

        for pixel in target.count / 3
        {
            let first  = pixel * 3
            let source = values[first until first + 3]
            red   += source[0]
            green += source[1]
            blue  += source[2]
            if cast(u32, red | green | blue) > 4095
            {
                fail InvalidFormatError{"Kodak preview RGB predictor is out of range"}
            }

            .write!{true}(target[first until first + 3], cast(u32, red), cast(u32, green), cast(u32, blue))
        }
    }

    // Writes two rows of pixels from the 6 values of each pair of columns.
    mtd const writeYcbcr(top, bottom: [..] u16, values: [..] const s16) fail
    {
        var upperY, lowerY, cb, cr: s32
        for cell in top.count / 6
        {
            let first     = cell * 6
            let source    = values[first until first + 6]
            let upperLeft = upperY + source[0]
            let lowerLeft = lowerY + source[2]
            upperY = upperLeft + source[1]
            lowerY = lowerLeft + source[3]
            cb     += source[4]
            cr     += source[5]
            if cast(u32, upperLeft | upperY | lowerLeft | lowerY) > 4095
            {
                fail InvalidFormatError{"Kodak preview luma predictor is out of range"}
            }

            let green = -((cb + cr + 2) >> 2)
            let red   = green + cr
            let blue  = green + cb
            let upper = top[first until first + 6]
            let lower = bottom[first until first + 6]
            .writeChroma(upper[0 until 3], upperLeft, red, green, blue)
            .writeChroma(upper[3 until 6], upperY, red, green, blue)
            .writeChroma(lower[0 until 3], lowerLeft, red, green, blue)
            .writeChroma(lower[3 until 6], lowerY, red, green, blue)
        }
    }

    #[Swag.Inline]
    mtd const writeChroma(target: [..] u16, luma, red, green, blue: s32)
    {
        .write!{true}(target, cast(u32, Math.clamp(luma + red, 0, 4095)),
                      cast(u32, Math.clamp(luma + green, 0, 4095)), cast(u32, Math.clamp(luma + blue, 0, 4095)))
    }
}

private struct KodakRows
{
    source: [..] const u8
    index:  [..] const u8
    #[Swag.View]
    preview: *const KodakPreview
    #[Swag.View]
    color: *const KodakColorTransform
}

private impl KodakRows
{
    // `output` has the rows of the bands from `first` until `end`, the last one first.
    mtd const decode(output: [..] u16, first, end: u32, blocksPerRow, rowsPerBlock: u32) fail
    {
        let layout  = .preview.layout
        let width   = .preview.width
        var block   = cast(u64, first) * blocksPerRow
        let indexed = .index.count != 0
        var cursor  = indexed and block ? Tiff.rd32(.index, (block - 1) * 4, .preview.littleEndian) & ~KodakPackedFlag : 0_u32
        var values: [KodakBlockSamples] s16
        for band in first until end
        {
            if Swag.isCancelled()
            {
                fail InvalidFormatError{"Kodak preview decoding stopped after a cancellation request"}
            }

            let row    = band * rowsPerBlock
            let stride = cast(u64, width) * 3
            let start  = (end * rowsPerBlock - 1 - row) * stride
            let target = output[start until start + stride]
            if layout == .RgbWord
            {
                let source = .source[cast(u64, row) * stride * 2 until]
                for x in width
                {
                    let first = cast(u64, x) * 3
                    let pixel = source[first * 2 until first * 2 + 6]
                    .color.write!{false}(target[first until first + 3], Tiff.rd16(pixel, 0, .preview.littleEndian),
                                         Tiff.rd16(pixel, 2, .preview.littleEndian), Tiff.rd16(pixel, 4, .preview.littleEndian))
                }

                continue
            }

            let blockWidth = layout == .YcbcrCompressed ? 128_u32 : 256_u32
            for column in blocksPerRow
            {
                let x          = column * blockWidth
                let pixels     = Math.min(width - x, blockWidth)
                let descriptor = indexed ? Tiff.rd32(.index, block * 4, .preview.littleEndian) : 0_u32
                let limit      = indexed ? descriptor & ~KodakPackedFlag : .source.count
                if cursor >= limit or limit > .source.count
                {
                    fail InvalidFormatError{"Kodak preview block exceeds its strip"}
                }

                let bytes   = .source[cursor until limit]
                let decoded = try unpackKodakBlock(bytes,
                                                   pixels * 3,
                                                   values,
                                                   .preview.littleEndian,
                                                   indexed,
                                                   (descriptor & KodakPackedFlag) != 0)
                if indexed and decoded.bytes != bytes.count
                {
                    fail InvalidFormatError{"Kodak preview block size disagrees with its index"}
                }

                let left  = cast(u64, x) * 3
                let right = left + pixels * 3
                if layout == .YcbcrCompressed
                {
                    if decoded.absolute
                    {
                        fail UnsupportedFormatError{"Kodak absolute blocks are unsupported for YCbCr"}
                    }

                    // The rows go from the bottom to the top.
                    let below = output[start - stride until start]
                    try .color.writeYcbcr(target[left until right], below[left until right], values)
                }
                else
                {
                    try .color.writeRgb(target[left until right], values, decoded.absolute)
                }

                cursor += decoded.bytes
                block  += 1
            }
        }
    }
}

private func renderKodakDisplay(source: [..] const u16, target: [..] u8)
{
    var histogram: [3][8192] u32
    let pixels = source.count / 3
    for pixel in pixels
    {
        let first = pixel * 3
        histogram[0][source[first] >> 3]     += 1
        histogram[1][source[first + 1] >> 3] += 1
        histogram[2][source[first + 2] >> 3] += 1
    }

    // Use the brightest of the three 99th percentiles as the white point.
    let clipped = pixels / 100
    var white   = 256_u32
    for channel in 3
    {
        var remain = clipped
        for index in 8192
        {
            let bin = 8191_u32 - index
            if histogram[channel][bin] > remain
            {
                white = Math.max(white, bin * 8)
                break
            }

            remain -= histogram[channel][bin]
        }
    }

    var transfer: [65536] u8
    var first:    u64
    for code in 1 until 256
    {
        let end = cast(u64, Math.ceil(KodakTransferThresholds[code] * cast(f64, white)))
        Slice.fill(transfer[first until end], cast(u8, code - 1))
        first = end
    }

    Slice.fill(transfer[first until transfer.count], 255)
    for value, index in source
    {
        target[index] = transfer[value]
    }
}

internal func decodeKodakPreview(bytes: [..] const u8, preview: *const KodakPreview, calibration: *const KodakCalibration, options: DecodeOptions)->Image fail
{
    let width  = cast(s32, preview.width)
    let height = cast(s32, preview.height)
    try options.checkImage(width, height, .RGB8)
    var result: #returntype
    result.init(width, height, .RGB8)
    if not options.decodePixels
    {
        return result
    }

    try options.checkImage(width, height, .RGB16)
    let pixels = cast(u64, preview.width) * preview.height
    if pixels > Swag.U32.Max
    {
        fail UnsupportedFormatError{"Kodak preview exceeds the color histogram limit"}
    }

    var linear: Array!{u16}
    linear.resizeUninitialized(pixels * 3)
    let reader       = Reader{bytes, littleEndian: preview.littleEndian}
    let color        = prepareKodakColor(ref reader, calibration, preview.layout)
    let source       = try reader.checkedRange(preview.data.offset, preview.data.length)
    let index        = try reader.checkedRange(preview.blockEnds.offset, cast(u64, preview.blockEnds.count) * 4)
    var rows         = KodakRows{source, index, preview, ref color}
    let ycbcr        = preview.layout == .YcbcrCompressed
    let rowsPerBlock = ycbcr ? 2_u32 : 1_u32
    let blockWidth   = ycbcr ? 128_u32 : 256_u32
    let blocksPerRow = (preview.width + blockWidth - 1) / blockWidth
    let bandCount    = preview.height / rowsPerBlock
    let workers      = Swag.workerCount()
    let stride       = cast(u64, preview.width) * 3

    // The rows go from the bottom to the top, and what is left below the last band stays as it is.
    let left    = cast(u64, preview.height - bandCount * rowsPerBlock) * stride
    let samples = linear.toSlice()[left to]
    if pixels >= 256_000 and workers > 1 and (index.count or preview.layout == .RgbWord)
    {
        const MaxBatches = 8_u32
        let batches = Math.min(Math.min(cast(u32, workers), MaxBatches), bandCount)
        let bands   = (bandCount + batches - 1) / batches
        let parts   = Swag.partsOf(samples, stride * rowsPerBlock * bands)
        var errors: [MaxBatches] Swag.Error
        parallel for |const rows, parts, bandCount, bands, blocksPerRow, rowsPerBlock, ref errors| batch in parts.count()
        {
            let end   = bandCount - cast(u32, batch) * bands
            let start = end - Math.min(end, bands)
            catch rows.decode(parts[batch], start, end, blocksPerRow, rowsPerBlock) as e
            {
                errors[batch].capture(e)
            }
        }

        // The first band is in the last part.
        for batch in parts.count()
        {
            try errors[parts.count() - 1 - batch].raise()
        }
    }
    else
    {
        try rows.decode(samples, 0, bandCount, blocksPerRow, rowsPerBlock)
    }

    result.allocPixels()
    renderKodakDisplay(linear.toSlice(), result.pixels.toSlice())
    return result
}
