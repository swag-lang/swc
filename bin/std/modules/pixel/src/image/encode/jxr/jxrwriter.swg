//! Format: JPEG XR and Windows Media Photo.
//! Supported: lossless Gray8, RGB8 and BGR8 images in one spatial tile.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct Encoder {}

private func putDirectoryEntry(output: *ConcatBuffer, tag, typeId: u16, count, value: u32)
{
    output.addNative(Math.nativeToLittleEndian(tag))
    output.addNative(Math.nativeToLittleEndian(typeId))
    output.addNative(Math.nativeToLittleEndian(count))
    output.addNative(Math.nativeToLittleEndian(value))
}

private func writeFileHeader(output: *ConcatBuffer, width, height: u32, gray: bool)->ConcatBufferPosition
{
    const DirectoryOffset    = 24_u32
    const EntryCount         = 6_u16
    const StreamOffset       = DirectoryOffset + 2 + cast(u32, EntryCount) * 12 + 4
    const Signature:  [4]u8  = [0x49, 0x49, 0xBC, 1]
    const GuidPrefix: [15]u8 = [0x24, 0xC3, 0xDD, 0x6F, 0x03, 0x4E, 0xFE, 0x4B, 0xB1, 0x85, 0x3D, 0x77, 0x76, 0x8D, 0xC9]
    output.addBytes(Signature)
    output.addNative(Math.nativeToLittleEndian(DirectoryOffset))
    output.addBytes(GuidPrefix)
    output.addNative(gray ? 0x08_u8 : 0x0D_u8)
    output.addNative(Math.nativeToLittleEndian(EntryCount))

    putDirectoryEntry(output, 0xBC01, 1, 16, 8)     // Pixel-format GUID
    putDirectoryEntry(output, 0xBC02, 4, 1, 0)      // Identity orientation
    putDirectoryEntry(output, 0xBC80, 4, 1, width)
    putDirectoryEntry(output, 0xBC81, 4, 1, height)
    putDirectoryEntry(output, 0xBCC0, 4, 1, StreamOffset)
    output.addNative(Math.nativeToLittleEndian(0xBCC1_u16))
    output.addNative(Math.nativeToLittleEndian(4_u16))
    output.addNative(Math.nativeToLittleEndian(1_u32))
    let length = output.position()
    output.addNative(0_u32)     // Filled with the final codestream length.
    output.addNative(0_u32)     // No subsequent directory.
    return length
}

private func writeStreamHeader(output: *BitOutput, width, height: u32, gray: bool)
{
    let short = width <= 65536 and height <= 65536
    let size  = short ? 16_u32 : 32_u32
    output.put(0x574D5048, 32)
    output.put(0x4F544F00, 32)
    output.put(0x11, 8)     // Version one, soft tile boundaries.
    output.put(0, 8)        // One spatial tile, identity orientation, no overlap.
    output.put(short ? 0xC0_u32 : 0x40_u32, 8)     // Long coefficient words.
    output.put(gray ? 0x01_u32 : 0x71_u32, 8)
    output.put(width - 1, size)
    output.put(height - 1, size)
    output.put(gray ? 0_u32 : 0x60_u32, 8)
    if not gray
    {
        output.put(0, 8)     // No chroma subsampling.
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
    output.put(4, 16)         // Profile record size.
    output.put(111, 8)        // Advanced profile.
    output.put(255, 8)        // Unrestricted level.
    output.put(1, 16)         // Last profile record.
    output.put(0x100, 32)     // Start of the spatial tile packet.
}

private func(Color: bool) transformMacroblock(image: const *Image, left, top: u64, lows: *LowMacroblock, highs: *[3][16][16]s64)
{
    let width     = cast(u64, image.width)
    let height    = cast(u64, image.height)
    let stride    = cast(u64, image.rowStride)
    let data      = image.pixels.storage()
    let blueFirst = image.pixelFormat == .BGR8
    for row in 4
    {
        for column in 4
        {
            var samples: [3][16]s64
            for y in 4
            {
                let sourceY = Math.min(top + row * 4 + y, height - 1)
                let source  = data + (height - 1 - sourceY) * stride
                for x in 4
                {
                    let sourceX = Math.min(left + column * 4 + x, width - 1)
                    let sample  = y * 4 + x
                    #static if Color
                    {
                        let src   = source + sourceX * 3
                        let red   = cast(s64, src[blueFirst ? 2 : 0]) - 128
                        let green = cast(s64, src[1]) - 128
                        let blue  = cast(s64, src[blueFirst ? 0 : 2]) - 128
                        let v     = blue - red
                        let u     = green - red - ((v + 1) >> 1)
                        samples[0][sample] = green + ((-u) >> 1)
                        samples[1][sample] = u
                        samples[2][sample] = v
                    }
                    else
                    {
                        samples[0][sample] = cast(s64, source[sourceX]) - 128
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

private func(Color: bool) writeTile(output: *BitOutput, image: const *Image, columns, rows: u32)
{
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
            transformMacroblock!{Color}(image, x * 16, y * 16, &block, &highs)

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

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"JPEG XR - Windows Media Photo", ".jxr;.wdp;.hdp"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, opt: any?) fail
    {
        discard opt
        let gray = img.pixelFormat == .Gray8
        if not gray and img.pixelFormat != .RGB8 and img.pixelFormat != .BGR8
        {
            fail UnsupportedFormatError{"JPEG XR writing requires Gray8, RGB8 or BGR8 pixels"}
        }

        let width   = cast(u32, img.width)
        let height  = cast(u32, img.height)
        let columns = (width + 15) / 16
        let rows    = (height + 15) / 16
        if not width or not height or cast(u64, columns) * rows > 524288
        {
            fail UnsupportedFormatError{"JPEG XR transform grid exceeds the pixel limit"}
        }

        let length = writeFileHeader(buf, width, height, gray)
        let start  = buf.count()
        var bits   = BitOutput{output: buf}
        writeStreamHeader(&bits, width, height, gray)
        if gray
        {
            writeTile!{false}(&bits, &img, columns, rows)
        }
        else
        {
            writeTile!{true}(&bits, &img, columns, rows)
        }

        bits.finish()
        let end  = buf.position()
        let size = cast(u32, buf.count() - start)
        buf.setPosition(length)
        buf.addNative(Math.nativeToLittleEndian(size))
        buf.setPosition(end)
    }
}
