//! Format: JPEG XR and Windows Media Photo.
//! Supported: lossless and quantized 8- and 16-bit Gray, RGB, and RGBA, spatial tile packets, and ICC profiles.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct Encoder {}

// Lossless by default. Larger JPEG XR quantizer indices reduce color precision.
// The index is shared by the DC, lowpass, and highpass bands. Opacity is lossless.
public struct EncodeOptions
{
    quantizer: u8

    // Apply reversible overlap to pixels at level 1 and to pixels and lowpass at level 2.
    overlap: u8
}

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

    // Lifting unsigned 16-bit samples bounds the dividend below 2^32.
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

private func writeFileHeader(output: *ConcatBuffer, width, height: u32, gray, wide, alpha: bool, profile: const [..]u8)->DirectoryFields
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
    if alpha and not wide
    {
        output.addBytes(RgbaGuid)
    }
    else
    {
        output.addBytes(PixelGuidPrefix)
        let pixel = gray ? (wide ? 0x0B_u8 : 0x08_u8) : alpha ? 0x16_u8 : wide ? 0x15_u8 : 0x0D_u8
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

private func writeStreamHeader(output: *BitOutput, width, height: u32, gray, wide: bool, tiles: TileLayout, options: EncodeOptions)
{
    let short = tiles.columns <= 255 and tiles.rows <= 255
    let size  = short ? 16_u32 : 32_u32
    let tiled = tiles.across > 1 or tiles.down > 1
    output.put(0x574D5048, 32)
    output.put(0x4F544F00, 32)
    output.put(options.overlap ? 0x19_u32 : 0x11_u32, 8)     // Each filtered tile has its own hard edges.
    output.put((tiled ? 0x84_u32 : 0_u32) | options.overlap, 8)
    output.put(short ? 0xC0_u32 : 0x40_u32, 8)     // Long coefficient words.
    output.put((gray ? 0_u32 : 0x70_u32) | (wide ? 2_u32 : 1_u32), 8)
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

    output.put(gray ? 0_u32 : 0x60_u32, 8)
    if not gray
    {
        output.put(0, 8)     // No chroma subsampling.
    }

    if wide
    {
        output.put(0, 8)     // Preserve all 16 sample bits.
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

#[Swag.Inline]
private func(Channel) readColor(source: const [*]Channel, blueFirst: bool)->[3]s64
{
    const Bias = 1_s64 << (#sizeof(Channel) * 8 - 1)
    let red   = cast(s64, source[blueFirst ? 2 : 0]) - Bias
    let green = cast(s64, source[1]) - Bias
    let blue  = cast(s64, source[blueFirst ? 0 : 2]) - Bias
    let v     = blue - red
    let u     = green - red - ((v + 1) >> 1)
    return [green + ((-u) >> 1), u, v]
}

private func(Color: bool) finishWriteLowpass(lows: *LowMacroblock, quantizer: const *WriteQuantizer)
{
    for component in (Color ? 3 : 1)
    {
        let coefficients = &lows.coefficients[component]
        coefficients[] = forward4x4(coefficients)
        if quantizer.step > 1
        {
            coefficients[][0] = quantizeForWriting(coefficients[][0], quantizer, quantizer.dcBias)
            quantizeAcBlock(coefficients, quantizer)
        }

        lows.dc[component] = coefficients[][0]
    }
}

private func(Channel, Color: bool) transformMacroblock(image: const *Image, left, top: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, opacity: bool, quantizer: const *WriteQuantizer)
{
    const Bias = 1_s64 << (#sizeof(Channel) * 8 - 1)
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
                        samples[0][sample] = cast(s64, source[sourceX * samplesPerPixel + grayIndex]) - Bias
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

    finishWriteLowpass!{Color}(lows, quantizer)
}

private struct PrefilteredTile
{
    coefficients, lowpass: [3]Array!{s64}
    width: u64
}

private func(Channel, Color: bool) prepareOverlap(image: const *Image, left, top, width, height: u64, overlap: u8, opacity: bool)->PrefilteredTile
{
    const Bias = 1_s64 << (#sizeof(Channel) * 8 - 1)
    let samplesPerPixel = cast(u64, image.bytesPerPixel) / #sizeof(Channel)
    let stride          = cast(u64, image.rowStride)
    let colors          = Color ? 3 : 1
    let frameWidth      = cast(u64, image.width)
    let frameHeight     = cast(u64, image.height)
    let grayIndex       = opacity ? samplesPerPixel - 1 : 0
    let blueFirst       = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    let pixels          = image.pixels.storage()
    let filterLowpass   = overlap == 2
    var tile: PrefilteredTile
    tile.width = width
    for component in colors
    {
        tile.coefficients[component].resize(width * height)
        if filterLowpass
        {
            tile.lowpass[component].resize(width * height / 16)
        }
    }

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
                tile.coefficients[0][index] = cast(s64, source[grayIndex]) - Bias
            }
        }
    }

    let lowWidth  = width / 4
    let lowHeight = height / 4
    for component in colors
    {
        let values = tile.coefficients[component].storage()
        let low    = tile.lowpass[component].storage()
        prefilterRegion(values, width, height)
        for y in lowHeight
        {
            for x in lowWidth
            {
                let target = values + (y * width + x) * 4
                var samples: [16]s64
                for blockRow in 4
                {
                    Memory.copy(samples.buffer + blockRow * 4, target + blockRow * width, 4 * #sizeof(s64))
                }

                let coefficients = forward4x4(&samples)
                if filterLowpass
                {
                    low[y * lowWidth + x] = coefficients[0]
                }

                // Reuse the prefiltered pixel grid as the highpass coefficient grid.
                for blockRow in 4
                {
                    Memory.copy(target + blockRow * width, coefficients.buffer + blockRow * 4, 4 * #sizeof(s64))
                }
            }
        }

        if filterLowpass
        {
            prefilterRegion(low, lowWidth, lowHeight)
        }
    }

    return #move tile
}

private func(Color: bool) loadPrefilteredMacroblock(tile: const *PrefilteredTile, x, y: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, quantizer: const *WriteQuantizer)
{
    let width    = tile.width
    let lowWidth = width / 4
    for component in (Color ? 3 : 1)
    {
        let plane         = tile.coefficients[component].storage()
        let low           = tile.lowpass[component].storage()
        let filterLowpass = tile.lowpass[component].count != 0
        for row in 4
        {
            for column in 4
            {
                let col          = x * 4 + column
                let line         = y * 4 + row
                let source       = plane + (line * width + col) * 4
                let block        = row * 4 + column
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

    finishWriteLowpass!{Color}(lows, quantizer)
}

private func subtractHighPrediction(highs: *[3][16][16]s64, prediction: HighPrediction, channels: u8)
{
    if prediction == .None
    {
        return
    }

    let horizontal = prediction == .Left
    let stride     = horizontal ? 1 : 4
    let step       = horizontal ? 4 : 1
    for component in channels
    {
        let blocks = &highs[][component]
        for reverse in 16 - stride
        {
            let index = 15 - reverse
            if horizontal and not (index & 3)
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

private func(Channel, Color: bool) writeTile(output: *BitOutput, image: const *Image, tileId, leftEdge, topEdge, columns, rows: u32, opacity: bool, quantizer: const *WriteQuantizer, overlap: u8)
{
    output.put(0x100 | ((tileId & 31) << 3), 32)
    let plane = PlaneHeader{model: Color ? .Yuv444 : .Gray, channels: Color ? 3 : 1}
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
        prefiltered = prepareOverlap!{Channel, Color}(image, leftEdge * 16, topEdge * 16, columns * 16, rows * 16, overlap, opacity)
    }

    for y in rows
    {
        for x in columns
        {
            var block: LowMacroblock
            var highs: [3][16][16]s64
            if overlap
            {
                loadPrefilteredMacroblock!{Color}(&prefiltered, x, y, &block, &highs, quantizer)
            }
            else
            {
                transformMacroblock!{Channel, Color}(image, (leftEdge + x) * 16, (topEdge + y) * 16, &block, &highs, opacity, quantizer)
            }

            let left   = x ? &previous[x - 1] : &edge
            let above  = y ? &previous[x] : &edge
            let choice = dcPredictor(&left.dc, &above.dc, &diagonal.dc, plane.model, x, y)
            var predicted: LowMacroblock
            applyDcPrediction(&predicted.dc, &left.dc, &above.dc, choice, &plane)
            predictLow(&predicted, left, above, choice, &plane)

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
            dc.encode(output, &plane, &residual.dc, adapt)
            low.encode(output, &plane, &residual.coefficients, reset, adapt)
            let direction = highPredictor(&block.coefficients, &plane)
            subtractHighPrediction(&highs, direction, plane.channels)
            let leftMask  = x ? &masks[x - 1] : null
            let aboveMask = y ? &masks[x] : null
            var current: [16]u32
            high.encode(output, &plane, &highs, &current, leftMask, aboveMask, direction, reset, adapt)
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
}

private func(Channel, Color: bool) writeTileLane(work: const *TileWriteWork, lane, lanes: u32)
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
        var bits   = BitOutput{output: &work.packets[index]}
        writeTile!{Channel, Color}(&bits, work.image, index, left, top, right - left, bottom - top, work.opacity, &work.quantizer, work.overlap)
        bits.finish()
        index += lanes
    }
}

private func(Channel, Color: bool) writeTilePackets(work: const *TileWriteWork)
{
    let allocator = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    let lanes     = Math.min(Math.min(Swag.workerCount() + 1, 4_u32), cast(u32, work.packets.count))
    if lanes < 2 or not allocator or Swag.kindOf(allocator) != defaultAllocator
    {
        writeTileLane!{Channel, Color}(work, 0, 1)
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
                writeTileLane!{Channel, Color}(work, index, lanes)
            }
        })
    }

    writeTileLane!{Channel, Color}(work, 0, lanes)
}

private func(Channel, Color: bool) writeImageStream(output: *ConcatBuffer, image: const *Image, tiles: TileLayout, opacity: bool, options: EncodeOptions)
{
    var bits         = BitOutput{output}
    let quantization = makeQuantizer(options.quantizer)
    writeStreamHeader(&bits, cast(u32, image.width), cast(u32, image.height), not Color, #sizeof(Channel) == 2, tiles, options)
    let count = tiles.across * tiles.down
    if count == 1
    {
        writeProfile(&bits)
        writeTile!{Channel, Color}(&bits, image, 0, 0, 0, tiles.columns, tiles.rows, opacity, &quantization, options.overlap)
        bits.finish()
        return
    }

    var packets: Array!{ConcatBuffer}
    packets.resize(count)
    let work = TileWriteWork{image, tiles, packets.toSlice(), opacity, quantization, options.overlap}
    writeTilePackets!{Channel, Color}(&work)
    bits.put(1, 16)     // Index table marker.
    var offset: u32
    for &packet in packets
    {
        writeTileOffset(&bits, offset)
        offset += cast(u32, packet.count())
    }

    writeProfile(&bits)
    bits.finish()

    for &packet in packets
    {
        for bucket in packet[] where bucket.count
        {
            output.addBytes(Swag.makeSlice(bucket.data, bucket.count), false)
        }

        packet.release()
    }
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

        let format = img.pixelFormat
        let gray   = format == .Gray8 or format == .Gray16
        let alpha  = format == .RGBA8 or format == .BGRA8 or format == .RGBA16
        let wide   = format == .Gray16 or format == .RGB16 or format == .RGBA16
        if not gray and not alpha and format != .RGB8 and format != .BGR8 and format != .RGB16
        {
            fail UnsupportedFormatError{"JPEG XR writing requires unsigned 8- or 16-bit Gray, RGB or RGBA pixels"}
        }

        let width  = cast(u32, img.width)
        let height = cast(u32, img.height)
        let tiles  = tileLayout(width, height, settings.overlap != 0)
        if not width or not height or cast(u64, tiles.columns) * tiles.rows > 524288
        {
            fail UnsupportedFormatError{"JPEG XR transform grid exceeds the pixel limit"}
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

        let begin  = buf.count()
        let fields = writeFileHeader(buf, width, height, gray, wide, alpha, profile)
        let start  = buf.count()
        if wide
        {
            if gray
            {
                writeImageStream!{u16, false}(buf, &img, tiles, false, settings)
            }
            else
            {
                writeImageStream!{u16, true}(buf, &img, tiles, false, settings)
            }
        }
        else if gray
        {
            writeImageStream!{u8, false}(buf, &img, tiles, false, settings)
        }
        else
        {
            writeImageStream!{u8, true}(buf, &img, tiles, false, settings)
        }

        let alphaStart = buf.count()
        if alpha
        {
            let opacitySettings = EncodeOptions{overlap: settings.overlap}
            if wide
            {
                writeImageStream!{u16, false}(buf, &img, tiles, true, opacitySettings)
            }
            else
            {
                writeImageStream!{u8, false}(buf, &img, tiles, true, opacitySettings)
            }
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
