//! Format: JPEG XR and Windows Media Photo.
//! Supported: lossless 8- and 16-bit Gray, RGB, and RGBA with spatial tile packets.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct Encoder {}

private struct TileLayout
{
    columns, rows, across, down: u32
}

private func tileLayout(width, height: u32)->TileLayout
{
    let columns = (width + 15) / 16
    let rows    = (height + 15) / 16
    if cast(u64, width) * height < 1_000_000
    {
        return {columns, rows, 1, 1}
    }

    return {columns, rows, Math.clamp(columns / 32, 1_u32, 4096_u32), Math.clamp(rows / 32, 1_u32, 4096_u32)}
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

private func writeFileHeader(output: *ConcatBuffer, width, height: u32, gray, wide, alpha: bool)->DirectoryFields
{
    const DirectoryOffset  = 24_u32
    const Signature: [4]u8 = [0x49, 0x49, 0xBC, 1]
    let entries      = alpha ? 8_u16 : 6_u16
    let streamOffset = DirectoryOffset + 2 + cast(u32, entries) * 12 + 4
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
    return fields
}

private func writeStreamHeader(output: *BitOutput, width, height: u32, gray, wide: bool, tiles: TileLayout)
{
    let short = tiles.columns <= 255 and tiles.rows <= 255
    let size  = short ? 16_u32 : 32_u32
    let tiled = tiles.across > 1 or tiles.down > 1
    output.put(0x574D5048, 32)
    output.put(0x4F544F00, 32)
    output.put(0x11, 8)     // Version one, soft tile boundaries.
    output.put(tiled ? 0x84_u32 : 0_u32, 8)        // Indexed spatial tiles, identity orientation, no overlap.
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
            let first = cast(u32, i - 1) * tiles.columns / tiles.across
            let last  = cast(u32, i) * tiles.columns / tiles.across
            output.put(last - first, extentBits)
        }

        for i in 1 until tiles.down
        {
            let first = cast(u32, i - 1) * tiles.rows / tiles.down
            let last  = cast(u32, i) * tiles.rows / tiles.down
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

        output.put(0, 8)     // Unit quantization.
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

private func(Channel, Color: bool) transformMacroblock(image: const *Image, left, top: u64, lows: *LowMacroblock, highs: *[3][16][16]s64, opacity: bool)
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
                        let src   = source + sourceX * samplesPerPixel
                        let red   = cast(s64, src[blueFirst ? 2 : 0]) - Bias
                        let green = cast(s64, src[1]) - Bias
                        let blue  = cast(s64, src[blueFirst ? 0 : 2]) - Bias
                        let v     = blue - red
                        let u     = green - red - ((v + 1) >> 1)
                        samples[0][sample] = green + ((-u) >> 1)
                        samples[1][sample] = u
                        samples[2][sample] = v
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
            }
        }
    }

    for component in (Color ? 3 : 1)
    {
        let coefficients = &lows.coefficients[component]
        coefficients[]     = forward4x4(coefficients)
        lows.dc[component] = coefficients[][0]
    }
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

private func(Channel, Color: bool) writeTile(output: *BitOutput, image: const *Image, tileId, leftEdge, topEdge, columns, rows: u32, opacity: bool)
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
    var diagonal: LowMacroblock
    for y in rows
    {
        for x in columns
        {
            var block: LowMacroblock
            var highs: [3][16][16]s64
            transformMacroblock!{Channel, Color}(image, (leftEdge + x) * 16, (topEdge + y) * 16, &block, &highs, opacity)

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
    image:   const *Image
    layout:  TileLayout
    packets: [..]ConcatBuffer
    opacity: bool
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
        let left   = x * tiles.columns / tiles.across
        let top    = y * tiles.rows / tiles.down
        let right  = (x + 1) * tiles.columns / tiles.across
        let bottom = (y + 1) * tiles.rows / tiles.down
        var bits   = BitOutput{output: &work.packets[index]}
        writeTile!{Channel, Color}(&bits, work.image, index, left, top, right - left, bottom - top, work.opacity)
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

private func(Channel, Color: bool) writeImageStream(output: *ConcatBuffer, image: const *Image, tiles: TileLayout, opacity: bool)
{
    var bits = BitOutput{output}
    writeStreamHeader(&bits, cast(u32, image.width), cast(u32, image.height), not Color, #sizeof(Channel) == 2, tiles)
    let count = tiles.across * tiles.down
    if count == 1
    {
        writeProfile(&bits)
        writeTile!{Channel, Color}(&bits, image, 0, 0, 0, tiles.columns, tiles.rows, opacity)
        bits.finish()
        return
    }

    var packets: Array!{ConcatBuffer}
    packets.resize(count)
    let work = TileWriteWork{image, tiles, packets.toSlice(), opacity}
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
        discard opt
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
        let tiles  = tileLayout(width, height)
        if not width or not height or cast(u64, tiles.columns) * tiles.rows > 524288
        {
            fail UnsupportedFormatError{"JPEG XR transform grid exceeds the pixel limit"}
        }

        let begin  = buf.count()
        let fields = writeFileHeader(buf, width, height, gray, wide, alpha)
        let start  = buf.count()
        if wide
        {
            if gray
            {
                writeImageStream!{u16, false}(buf, &img, tiles, false)
            }
            else
            {
                writeImageStream!{u16, true}(buf, &img, tiles, false)
            }
        }
        else if gray
        {
            writeImageStream!{u8, false}(buf, &img, tiles, false)
        }
        else
        {
            writeImageStream!{u8, true}(buf, &img, tiles, false)
        }

        let alphaStart = buf.count()
        if alpha
        {
            if wide
            {
                writeImageStream!{u16, false}(buf, &img, tiles, true)
            }
            else
            {
                writeImageStream!{u8, false}(buf, &img, tiles, true)
            }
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
