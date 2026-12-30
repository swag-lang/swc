//! Format: OpenEXR scanline encoder.
//! Supported: Single-part, Y, YA, RGB, and RGBA scanlines in half or full float, with every
//!            compression except HTJ2K.
//! Not supported: HTJ2K, tiles, deep data, or previews. `encodeChannels` writes other channels and parts.
//! Role: This file writes fast, lossless HDR interchange from every packed Pixel image.
//
#global namespace Exr
#global #[Swag.StrictSafety]

using Core, Core.Errors, Core.Math

internal struct Encoder {}

#[Swag.Inline]
func writeU32(result: *ConcatBuffer, value: u32)
    where ends result
        => result.addLittleEndian(value)

func writeText(result: *ConcatBuffer, value: string)
    where ends result
{
    result.addBytes(value)
    result.addNative(0_u8)
}

func writeAttribute(result: *ConcatBuffer, name, type: string, payload: [..] const u8)
    where ends result
{
    writeText(result, name)
    writeText(result, type)
    writeU32(result, cast(u32, payload.count))
    result.addBytes(payload)
}

func channelEntry(result: *ConcatBuffer, name: string, pixelType: u32)
    where ends result
{
    writeText(result, name)
    writeU32(result, pixelType)
    writeU32(result, 0)
    writeU32(result, 1)
    writeU32(result, 1)
}

#[Swag.ConstExpr]
private func planeShuffle(sampleBytes, channels, channel, block: u64)->Simd.U8x16
{
    var indices: [16] u8
    for index in cast(u32, indices.count)
    {
        let pixel = index / sampleBytes
        let byte  = (pixel * channels + channel) * sampleBytes + index % sampleBytes
        indices[index] = byte / 16 == block ? cast(u8, byte % 16) : 0x80
    }

    return cast(Simd.U8x16, indices)
}

#[Swag.Inline]
private func unpackPlane!{SAMPLE_BYTES: u64, CHANNELS: u64, CHANNEL: u64}(first, second, third: Simd.U8x16)->Simd.U8x16
{
    const First  = planeShuffle(SAMPLE_BYTES, CHANNELS, CHANNEL, 0)
    const Second = planeShuffle(SAMPLE_BYTES, CHANNELS, CHANNEL, 1)
    let combined = Simd.shuffle(first, First) | Simd.shuffle(second, Second)
    #static if CHANNELS == 3
    {
        const Third = planeShuffle(SAMPLE_BYTES, CHANNELS, CHANNEL, 2)
        return combined | Simd.shuffle(third, Third)
    }
    else
    {
        return combined
    }
}

#[Swag.Inline]
private func storePlane(destination: [..] u8, offset: u64, samples: Simd.U8x16)
    => Slice.storeAt(destination[offset until offset + 16], 0, samples)

#[Swag.Inline]
private func unpackRgbaVectors!{T}(destination: [..] u8, offset, planeBytes: u64, first, second, third, fourth: T)
{
    let low0  = Simd.interleaveLow(first, second)
    let high0 = Simd.interleaveHigh(first, second)
    let low1  = Simd.interleaveLow(third, fourth)
    let high1 = Simd.interleaveHigh(third, fourth)

    var rg0, ba0, rg1, ba1: Simd.U64x2
    #static if T == Simd.U16x8
    {
        rg0 = cast #bit(Simd.U64x2, Simd.interleaveLow(low0, high0))
        ba0 = cast #bit(Simd.U64x2, Simd.interleaveHigh(low0, high0))
        rg1 = cast #bit(Simd.U64x2, Simd.interleaveLow(low1, high1))
        ba1 = cast #bit(Simd.U64x2, Simd.interleaveHigh(low1, high1))
    }
    else
    {
        rg0 = cast #bit(Simd.U64x2, low0)
        ba0 = cast #bit(Simd.U64x2, high0)
        rg1 = cast #bit(Simd.U64x2, low1)
        ba1 = cast #bit(Simd.U64x2, high1)
    }

    storePlane(destination, offset, cast #bit(Simd.U8x16, Simd.interleaveHigh(ba0, ba1)))
    storePlane(destination, offset + planeBytes, cast #bit(Simd.U8x16, Simd.interleaveLow(ba0, ba1)))
    storePlane(destination, offset + 2 * planeBytes, cast #bit(Simd.U8x16, Simd.interleaveHigh(rg0, rg1)))
    storePlane(destination, offset + 3 * planeBytes, cast #bit(Simd.U8x16, Simd.interleaveLow(rg0, rg1)))
}

#[Swag.Inline]
func unpackRgba!{T}(destination: [..] u8, offset, planeBytes: u64, source: [..] const u8)
{
    let first  = cast #bit(T, Slice.loadAt!{Simd.U8x16}(source, 0))
    let second = cast #bit(T, Slice.loadAt!{Simd.U8x16}(source, 16))
    let third  = cast #bit(T, Slice.loadAt!{Simd.U8x16}(source, 32))
    let fourth = cast #bit(T, Slice.loadAt!{Simd.U8x16}(source, 48))
    unpackRgbaVectors!{T}(destination, offset, planeBytes, first, second, third, fourth)
}

// Separates the pixels of `source` into the planes of `destination`. Both have exactly one row.
#[Swag.Inline]
func writeScanlinePlanes!{T, CHANNELS: u64}(destination: [..] u8, source: [..] const u8, width: u64)
{
    const SampleBytes = #sizeof(T)
    #static if CHANNELS == 1
    {
        Slice.copy(destination, source)
    }
    else
    {
        const Block      = 16 / SampleBytes
        const PixelBytes = CHANNELS * SampleBytes
        let planeBytes = width * SampleBytes
        var x: u64
        while width - x >= Block
        {
            let input  = source[x * PixelBytes until (x + Block) * PixelBytes]
            let output = x * SampleBytes
            #static if CHANNELS == 4
            {
                #static if T == u16
                {
                    unpackRgba!{Simd.U16x8}(destination, output, planeBytes, input)
                }
                else
                {
                    unpackRgba!{Simd.U32x4}(destination, output, planeBytes, input)
                }
            }
            else if CHANNELS == 2 and T == u32
            {
                let first  = cast #bit(Simd.U32x4, Slice.loadAt!{Simd.U8x16}(input, 0))
                let second = cast #bit(Simd.U32x4, Slice.loadAt!{Simd.U8x16}(input, 16))
                storePlane(destination, output, cast #bit(Simd.U8x16, Simd.deinterleaveOdd(first, second)))
                storePlane(destination, output + planeBytes, cast #bit(Simd.U8x16, Simd.deinterleaveEven(first, second)))
            }
            else
            {
                let first  = Slice.loadAt!{Simd.U8x16}(input, 0)
                let second = Slice.loadAt!{Simd.U8x16}(input, 16)
                let third  = CHANNELS == 3 ? Slice.loadAt!{Simd.U8x16}(input, 32) : Simd.splat(0_u8)
                storePlane(destination, output, unpackPlane!{SampleBytes, CHANNELS, CHANNELS - 1}(first, second, third))
                storePlane(destination, output + planeBytes, unpackPlane!{SampleBytes, CHANNELS, CHANNELS - 2}(first, second, third))
                #static if CHANNELS == 3
                {
                    storePlane(destination, output + 2 * planeBytes, unpackPlane!{SampleBytes, CHANNELS, 0}(first, second, third))
                }
            }

            x += Block
        }

        for tail in x until width
        {
            // Planes list the components of a pixel from the last one to the first one.
            let pixel = source[tail * PixelBytes until (tail + 1) * PixelBytes]
            for plane in CHANNELS
            {
                Slice.storeAt(destination, plane * planeBytes + tail * SampleBytes, Slice.loadAt!{T}(pixel, (CHANNELS - 1 - plane) * SampleBytes))
            }
        }
    }
}

// Writes rows from the row `first` on, each after its number and size. `chunks` holds whole rows.
private func writeScanlineRange!{T, CHANNELS: u64}(chunks: [..] u8, source: *const Image, first: u64)
{
    let width      = cast(u64, source.width)
    let rows       = cast(u64, source.height)
    let rowBytes   = width * #sizeof(T) * CHANNELS
    let chunkBytes = rowBytes + 8
    let pixels     = source.pixels.toSlice()
    let stride     = cast(u64, source.rowStride)

    for index in chunks.count / chunkBytes
    {
        let y     = first + index
        let chunk = chunks[index * chunkBytes until (index + 1) * chunkBytes]
        let row   = (rows - y - 1) * stride
        Math.writeLittleEndian(chunk, 0, cast(u32, y))
        Math.writeLittleEndian(chunk, 4, cast(u32, rowBytes))
        writeScanlinePlanes!{T, CHANNELS}(chunk[8 to], pixels[row until row + rowBytes], width)
    }
}

func writeChannelLayout!{T}(destination: [..] u8, source: *const Image, fileOffset: u64)
    where lends destination
    where lends source
{
    switch source.pixelFormat.channels()
    {
    case 1:  writeScanlines!{T, 1}(destination, source, fileOffset)
    case 2:  writeScanlines!{T, 2}(destination, source, fileOffset)
    case 3:  writeScanlines!{T, 3}(destination, source, fileOffset)
    default: writeScanlines!{T, 4}(destination, source, fileOffset)
    }
}

func writeScanlines!{T, CHANNELS: u64}(destination: [..] u8, source: *const Image, fileOffset: u64)
    where lends destination
    where lends source
{
    const ParallelOutputBytes = 64_u64 * 1024 * 1024
    let rows     = cast(u64, source.height)
    let rowBytes = cast(u64, source.width) * #sizeof(T) * CHANNELS
    for y in rows
    {
        Math.writeLittleEndian(destination, y * 8, fileOffset + 8 * rows + y * (rowBytes + 8))
    }

    let chunks = destination[8 * rows until 8 * rows + rows * (rowBytes + 8)]
    if rows >= 8 and rowBytes * rows >= ParallelOutputBytes
    {
        let workers = Swag.workerCount()
        if workers > 1
        {
            let lanes = Swag.lanesOf(chunks, rowBytes + 8, workers)
            parallel for |lanes, source| lane in lanes.count()
            {
                writeScanlineRange!{T, CHANNELS}(lanes[lane], source, lanes.firstRow(lane))
            }

            return
        }
    }

    writeScanlineRange!{T, CHANNELS}(chunks, source, 0)
}

// Writes the offset table and the rows, each after its row number and size.
private func writeStoredScanlines(destination: [..] u8, source: *const Image, fileOffset: u64, fullFloat: bool)
    where lends destination
    where lends source
{
    if fullFloat
    {
        writeChannelLayout!{u32}(destination, source, fileOffset)
    }
    else
    {
        writeChannelLayout!{u16}(destination, source, fileOffset)
    }
}

struct CompressedBlock
{
    bytes: Array!{u8}
    error: Swag.Error
}

// Work that the threads compressing an image share.
private struct BlockJob
{
    stored:    [..] const u8
    planes:    [..] const ChunkPlane
    rowBytes:  u64
    height:    u64
    blockRows: u64
    options:   EncodeOptions
    channels:  [..] const Channel
    #[Swag.View]
    dwa: *const DwaPlan
}

private impl BlockJob
{
    // Gathers the rows of a block, which follow the offset table and each start with their number and
    // size, and compresses them.
    mtd const compress(block: u64, scratch: *CompressScratch)->Array!{u8} fail
        where result from nothing
        where ends scratch
    {
        let firstRow = block * .blockRows
        let rows     = Math.min(.blockRows, .height - firstRow)
        var bytes: Array!{u8}
        #[Swag.Trusted("The loop below writes each row")]
        {
            bytes.resizeUninitialized(rows * .rowBytes)
        }

        for row in rows
        {
            let start = .height * 8 + (firstRow + row) * (.rowBytes + 8) + 8
            Slice.copy(bytes.toSlice()[row * .rowBytes until (row + 1) * .rowBytes], .stored[start until start + .rowBytes])
        }

        return try compressBlock(bytes.toSlice(), .planes, rows, .options, .channels, .dwa, scratch)
    }
}

// Compresses stored rows in blocks, and writes their offset table and data in file order.
private func writeCompressedBlocks(result: *ConcatBuffer, stored: [..] const u8, rowBytes, height: u64, names: [..] const string, pixelType: u32, options: EncodeOptions) fail
    where ends result
{
    let blockRows = scanlinesPerChunk(cast(u8, options.compression))
    let count     = (height + blockRows - 1) / blockRows
    var blocks: Array!{CompressedBlock}
    blocks.resize(count)
    let sampleBytes = pixelType == HalfSamples ? 2_u64 : 4_u64
    let width       = rowBytes / names.count / sampleBytes
    var planes:   Array!{ChunkPlane}
    var channels: Array!{Channel}
    var dwa:      DwaPlan
    for name, index in names
    {
        channels.add({name: name, pixelType: pixelType})
        planes.add({pixelType: pixelType, ySampling: 1, sampleBytes: sampleBytes, width: width, rows: blockRows, firstRow: 0, offset: index * width * sampleBytes, stride: rowBytes})
    }

    if isDwa(cast(u8, options.compression))
    {
        try planDwa(ref dwa, options.dwaLevel)
    }

    const ParallelBytes = 128_u64 * 1024
    let workers        = Swag.workerCount()
    let work: BlockJob = {stored, planes.toSlice(), rowBytes, height, blockRows, options, channels.toSlice(), ref dwa}
    if workers > 1 and count >= 2 and height * rowBytes >= ParallelBytes
    {
        // Several batches per worker balance blocks of unequal cost.
        let batches = Math.min(count, cast(u64, workers) * 4)
        let job     = ref work
        let lanes   = Swag.lanesOf(blocks.toSlice(), 1, batches)
        parallel for |job, lanes| lane in lanes.count()
        {
            var scratch: CompressScratch
            for ref block, index in lanes[lane]
            {
                catch { block.bytes = try job.compress(lanes.firstRow(lane) + index, ref scratch) } into block.error
            }
        }
    }
    else
    {
        var scratch: CompressScratch
        for ref block, index in blocks
        {
            catch { block.bytes = try work.compress(index, ref scratch) } into block.error
        }
    }

    var offset = result.count() + count * 8
    for ref block in blocks
    {
        try block.error.raise()
        result.addLittleEndian(offset)
        offset += 8 + block.bytes.count
    }

    for ref block, index in blocks
    {
        writeU32(result, cast(u32, index * blockRows))
        writeU32(result, cast(u32, block.bytes.count))
        result.addBytes(block.bytes.toSlice())
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"EXR - OpenEXR", ".exr"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result
        where lends result
    {
        var userOptions: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"OpenEXR encoder options must be Exr.EncodeOptions"}
            }

            userOptions = assume cast(EncodeOptions, options)
        }

        if not image.isValid() or not image.pixelFormat.isPacked()
        {
            fail InvalidFormatError{"invalid packed image"}
        }

        let hasAlpha  = image.pixelFormat.hasAlpha()
        let grayscale = image.pixelFormat.isGrayscale()
        let fullFloat = image.pixelFormat == .GrayF32 or
                        image.pixelFormat == .GrayAlphaF32 or
                        image.pixelFormat == .RGBF32 or
                        image.pixelFormat == .RGBAF32
        var full, target: PixelFormat
        if grayscale
        {
            full   = hasAlpha ? .GrayAlphaF32 : .GrayF32
            target = hasAlpha ? .GrayAlphaF16 : .GrayF16
        }
        else
        {
            full   = hasAlpha ? .RGBAF32 : .RGBF32
            target = hasAlpha ? .RGBAF16 : .RGBF16
        }

        if fullFloat
        {
            target = full
        }

        // The file holds linear light. Integer samples are encoded, even when the image does not
        // state it, and single precision keeps the light of 16-bit samples.
        var converted: Image
        var source:    *const Image = ref image
        if image.pixelFormat.isNormalizedInteger() or image.colorEncoding == .Srgb
        {
            converted = image.convertedTo(full)
            converted.convertColorEncoding(.Linear)
            converted.convertTo(target)
            source = ref converted
        }
        else if image.pixelFormat != target
        {
            converted = image.convertedTo(target)
            source    = ref converted
        }

        let pixelType   = fullFloat ? 2_u32 : 1_u32
        let sampleBytes = pixelType == 2 ? 4_u64 : 2_u64
        const RgbNames:       [3] string = ["B", "G", "R"]
        const RgbaNames:      [4] string = ["A", "B", "G", "R"]
        const GrayNames:      [1] string = ["Y"]
        const GrayAlphaNames: [2] string = ["A", "Y"]
        var names: [..] const string
        if grayscale
        {
            names = source.pixelFormat.hasAlpha() ? GrayAlphaNames : GrayNames
        }
        else
        {
            names = source.pixelFormat.hasAlpha() ? RgbaNames : RgbNames
        }

        let rowBytes = cast(u64, source.width) * sampleBytes * names.count
        if rowBytes > Swag.U32.Max
        {
            fail InvalidFormatError{"OpenEXR scanline exceeds its packed size field"}
        }

        let scanlineBytes = cast(u64, source.height) * (rowBytes + 16)

        // Leave room for the fixed attributes and the complete scanline data in one bucket.
        if not result.count() and userOptions.compression == .None
        {
            result.grow(512 + scanlineBytes)
        }

        writeU32(result, Magic)
        writeU32(result, 2)
        var channels: ConcatBuffer
        for name in names
        {
            channelEntry(ref channels, name, pixelType)
        }

        channels.addNative(0_u8)
        writeAttribute(result, "channels", "chlist", unwrap channels.toSlice())
        let method: [1] u8 = [cast(u8, userOptions.compression)]
        writeAttribute(result, "compression", "compression", method)

        var box: ConcatBuffer
        writeU32(ref box, 0)
        writeU32(ref box, 0)
        writeU32(ref box, cast(u32, source.width) - 1)
        writeU32(ref box, cast(u32, source.height) - 1)
        writeAttribute(result, "dataWindow", "box2i", unwrap box.toSlice())
        writeAttribute(result, "displayWindow", "box2i", unwrap box.toSlice())
        const IncreasingY: [1] u8 = [0]
        writeAttribute(result, "lineOrder", "lineOrder", IncreasingY)
        const One:   [4] u8 = [0, 0, 0x80, 0x3F]
        const Zero2: [8] u8 = [0, 0, 0, 0, 0, 0, 0, 0]
        writeAttribute(result, "pixelAspectRatio", "float", One)
        writeAttribute(result, "screenWindowCenter", "v2f", Zero2)
        writeAttribute(result, "screenWindowWidth", "float", One)
        result.addNative(0_u8)

        let fileOffset = result.count()
        if userOptions.compression == .None
        {
            writeStoredScanlines(result.reserveInPlace(scanlineBytes), source, fileOffset, fullFloat)
            return
        }

        // Compressed blocks start from the same rows, which are laid out in a temporary buffer.
        var stored: Array!{u8}
        stored.resize(scanlineBytes)
        writeStoredScanlines(stored.toSlice(), source, 0, fullFloat)
        try writeCompressedBlocks(result, stored.toSlice(), rowBytes, cast(u64, source.height), names, pixelType, userOptions)
    }
}
