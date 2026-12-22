//! Format: OpenEXR scanline encoder.
//! Supported: Single-part, Y, YA, RGB, and RGBA scanlines in half or full float, with every
//!            compression except HTJ2K.
//! Not supported: HTJ2K, tiles, deep data, or previews. `encodeChannels` writes other channels and parts.
//! Role: This file writes fast, lossless HDR interchange from every packed Pixel image.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

internal struct Encoder {}

#[Swag.Inline]
func writeU32(result: *ConcatBuffer, value: u32)
{
    result.addNative(cast(u8, (value & 0xFF)))
    result.addNative(cast(u8, ((value >> 8) & 0xFF)))
    result.addNative(cast(u8, ((value >> 16) & 0xFF)))
    result.addNative(cast(u8, ((value >> 24) & 0xFF)))
}

func writeText(result: *ConcatBuffer, value: string)
{
    result.addBytes(value)
    result.addNative(0_u8)
}

func writeAttribute(result: *ConcatBuffer, name, type: string, payload: [..] const u8)
{
    writeText(result, name)
    writeText(result, type)
    writeU32(result, cast(u32, payload.count))
    result.addBytes(payload)
}

func channelEntry(result: *ConcatBuffer, name: string, pixelType: u32)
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
    for index in indices.count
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
private func unpackRgbaVectors!{T, BLUE_FIRST: bool}(destination: [*] u8, planeBytes: u64, first, second, third, fourth: T)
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

    const ThirdChannelPlane = BLUE_FIRST ? 3_u64 : 1_u64
    const FirstChannelPlane = BLUE_FIRST ? 1_u64 : 3_u64
    Simd.store(destination, cast #bit(Simd.U8x16, Simd.interleaveHigh(ba0, ba1)))
    Simd.store(destination + ThirdChannelPlane * planeBytes, cast #bit(Simd.U8x16, Simd.interleaveLow(ba0, ba1)))
    Simd.store(destination + 2 * planeBytes, cast #bit(Simd.U8x16, Simd.interleaveHigh(rg0, rg1)))
    Simd.store(destination + FirstChannelPlane * planeBytes, cast #bit(Simd.U8x16, Simd.interleaveLow(rg0, rg1)))
}

#[Swag.Inline]
func unpackRgba!{T}(destination: [*] u8, planeBytes: u64, source: [*] const u8)
{
    let first  = cast #bit(T, Simd.load(source))
    let second = cast #bit(T, Simd.load(source + 16))
    let third  = cast #bit(T, Simd.load(source + 32))
    let fourth = cast #bit(T, Simd.load(source + 48))
    unpackRgbaVectors!{T, false}(destination, planeBytes, first, second, third, fourth)
}

#[Swag.Inline]
func writeScanlinePlanes!{T, CHANNELS: u64}(destination: [*] u8, source: [*] const u8, width: u64)
{
    const SampleBytes = #sizeof(T)
    #static if CHANNELS == 1
    {
        Memory.copy(destination, source, width * SampleBytes)
    }
    else
    {
        const Block = 16 / SampleBytes
        let planeBytes = width * SampleBytes
        var x: u64
        while width - x >= Block
        {
            let input  = source + x * CHANNELS * SampleBytes
            let output = destination + x * SampleBytes
            #static if CHANNELS == 4
            {
                #static if T == u16
                {
                    unpackRgba!{Simd.U16x8}(output, planeBytes, input)
                }
                else
                {
                    unpackRgba!{Simd.U32x4}(output, planeBytes, input)
                }
            }
            else if CHANNELS == 2 and T == u32
            {
                let first  = cast #bit(Simd.U32x4, Simd.load(input))
                let second = cast #bit(Simd.U32x4, Simd.load(input + 16))
                Simd.store(output, cast #bit(Simd.U8x16, Simd.deinterleaveOdd(first, second)))
                Simd.store(output + planeBytes, cast #bit(Simd.U8x16, Simd.deinterleaveEven(first, second)))
            }
            else
            {
                let first  = Simd.load(input)
                let second = Simd.load(input + 16)
                let third  = CHANNELS == 3 ? Simd.load(input + 32) : Simd.splat(0_u8)
                Simd.store(output, unpackPlane!{SampleBytes, CHANNELS, CHANNELS - 1}(first, second, third))
                Simd.store(output + planeBytes, unpackPlane!{SampleBytes, CHANNELS, CHANNELS - 2}(first, second, third))
                #static if CHANNELS == 3
                {
                    Simd.store(output + 2 * planeBytes, unpackPlane!{SampleBytes, CHANNELS, 0}(first, second, third))
                }
            }

            x += Block
        }

        let packed = cast([*] const T, source)
        let planes = cast([*] T, destination)
        for tail in x until width
        {
            let pixel = packed + tail * CHANNELS
            planes[tail]         = pixel[CHANNELS - 1]
            planes[width + tail] = pixel[CHANNELS - 2]
            #static if CHANNELS >= 3
            {
                planes[2 * width + tail] = pixel[CHANNELS - 3]
            }

            #static if CHANNELS == 4
            {
                planes[3 * width + tail] = pixel[0]
            }
        }
    }
}

#[Swag.ConstExpr]
private func makeByteToHalfTable()->[256] u16
{
    var samples: #returntype
    for value in samples.count
    {
        samples[value] = floatToHalf(cast(f32, value) / 255.0)
    }

    return samples
}

private const ByteToHalf = makeByteToHalfTable()

#[Swag.Inline]
private func integerToHalf!{INPUT, GRAY: bool}(value: INPUT)->u16
{
    #static if INPUT == u8
    {
        return ByteToHalf[value]
    }
    else
    {
        // The first three positive 16-bit samples round to these exact HALF subnormals.
        if value < 4
        {
            return value << 8
        }

        let unit = cast(f32, value) * Gray16Scale
        let bits = cast #bit(u32, unit)
        #static if GRAY
        {
            let fraction = bits & 0x1FFF
            if fraction >= GrayMidpointStart and fraction <= GrayMidpointStart + GrayMidpointSpan
            {
                return cast(u16, GrayMidpoints[(value >> 5) & 127])
            }
        }

        let rounded = (bits + 0x0FFF + ((bits >> 13) & 1)) >> 13
        return cast(u16, rounded - 0x1C000)
    }
}

#[Swag.NoInline]
private func encodeGray16Sample(value: u16)->u16
{
    var source = value
    var target: u16
    let color  = readPixelValue(cast([*] const u8, ref source), .Gray16)
    writePixelValue(cast([*] u8, ref target), .GrayF16, color)
    return target
}

private const Gray16Scale       = 1.0_f32 / 65535_f32
private const GrayMidpointStart = 0x0FF8_u32
private const GrayMidpointSpan  = 16_u32

#[Swag.ConstExpr]
private func makeGrayMidpointTable()->[128] u32
{
    // Near-halfway words have distinct slots, so their exact values fit in 512 bytes.
    var samples: #returntype
    for word in 65536_u64
    {
        let unit     = cast(f32, word) * Gray16Scale
        let fraction = cast #bit(u32, unit) & 0x1FFF
        if fraction >= GrayMidpointStart and fraction <= GrayMidpointStart + GrayMidpointSpan
        {
            let slot = (word >> 5) & 127
            Swag.require(samples[slot] == 0)
            samples[slot] = encodeGray16Sample(cast(u16, word))
        }
    }

    return samples
}

private const GrayMidpoints = makeGrayMidpointTable()

#[Swag.Inline]
private func unsignedSamplesToHalf!{INPUT, GRAY: bool}(values: Simd.U32x4)->Simd.S32x4
{
    // Adding the bits of 2^23 converts these unsigned words to exact floats.
    let integral = cast #bit(Simd.F32x4, values | Simd.splat(0x4B00_0000_u32)) - Simd.splat(8388608_f32)
    const Scale = INPUT == u8 ? 1.0_f32 / 255_f32 : Gray16Scale
    let unitVector = integral * Simd.splat(Scale)
    let vectorBits = cast #bit(Simd.U32x4, unitVector)
    let rounded    = (vectorBits + Simd.splat(0x0FFF_u32) + ((vectorBits >> 13) & Simd.splat(1_u32))) >> 13
    let normal     = rounded - Simd.splat(0x1C000_u32)
    #static if INPUT == u8
    {
        return cast #bit(Simd.S32x4, normal)
    }
    else
    {
        let tiny = values < Simd.splat(4_u32)
        let half = Simd.select(tiny, values << 8, normal)
        #static if GRAY
        {
            // Grayscale luminance can affect HALF rounding within eight binary32 ULPs of a midpoint.
            let fraction = vectorBits & 0x1FFF_u32
            let nearTie  = (fraction - GrayMidpointStart) <= Simd.splat(GrayMidpointSpan)
            if Simd.anyTrue(nearTie)
            {
                let table   = cast([*] const s32, GrayMidpoints.buffer)
                let slots   = (values >> 5) & 127_u32
                let samples = cast #bit(Simd.U32x4, Simd.gather(table, slots))
                return cast #bit(Simd.S32x4, Simd.select(nearTie, samples, half))
            }
        }

        return cast #bit(Simd.S32x4, half)
    }
}

#[Swag.Inline]
private func packIntegerHalf!{INPUT, GRAY: bool}(words: Simd.U16x8)->Simd.U16x8
{
    let low  = unsignedSamplesToHalf!{INPUT, GRAY}(Simd.widenLow(words))
    let high = unsignedSamplesToHalf!{INPUT, GRAY}(Simd.widenHigh(words))
    return Simd.packUnsigned(low, high)
}

#[Swag.Inline]
private func integerHalfVector!{INPUT}(source: [*] const u8)->Simd.U16x8
{
    var words: Simd.U16x8
    #static if INPUT == u8
    {
        var packedBytes: u64
        Memory.copy(ref packedBytes, source, 8)
        words = Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(packedBytes)))
    }
    else
    {
        words = Simd.load(cast([*] const u16, source))
    }

    return packIntegerHalf!{INPUT, false}(words)
}

#[Swag.Inline]
private func writeIntegerBlock!{INPUT, CHANNELS: u64, BLUE_FIRST: bool}(destination: [*] u8, source: [*] const u8, planeBytes: u64)
{
    #static if INPUT == u16 and CHANNELS < 3
    {
        let firstWords = Simd.load(cast([*] const u16, source))
        #static if CHANNELS == 1
        {
            Simd.store(cast([*] u16, destination), packIntegerHalf!{u16, true}(firstWords))
        }
        else
        {
            let secondWords = Simd.load(cast([*] const u16, source + 16))
            let gray        = Simd.deinterleaveEven(firstWords, secondWords)
            let alpha       = Simd.deinterleaveOdd(firstWords, secondWords)
            Simd.store(cast([*] u16, destination), packIntegerHalf!{u16, false}(alpha))
            Simd.store(cast([*] u16, destination + planeBytes), packIntegerHalf!{u16, true}(gray))
        }
    }
    else
    {
        const GroupBytes = 8 * #sizeof(INPUT)
        let first = integerHalfVector!{INPUT}(source)

        #static if CHANNELS == 1
        {
            Simd.store(cast([*] u16, destination), first)
        }
        else if CHANNELS == 2
        {
            const Zero = Simd.splat(0_u8)
            let second = integerHalfVector!{INPUT}(source + GroupBytes)
            let x0     = cast #bit(Simd.U8x16, first)
            let x1     = cast #bit(Simd.U8x16, second)
            Simd.store(destination, unpackPlane!{2, 2, 1}(x0, x1, Zero))
            Simd.store(destination + planeBytes, unpackPlane!{2, 2, 0}(x0, x1, Zero))
        }
        else
        {
            let second = integerHalfVector!{INPUT}(source + GroupBytes)
            let third  = integerHalfVector!{INPUT}(source + 2 * GroupBytes)
            #static if CHANNELS == 4
            {
                let fourth = integerHalfVector!{INPUT}(source + 3 * GroupBytes)
                unpackRgbaVectors!{Simd.U16x8, BLUE_FIRST}(destination, planeBytes, first, second, third, fourth)
            }
            else
            {
                const BluePlane = BLUE_FIRST ? 0_u64 : 2_u64
                const RedPlane  = 2 - BluePlane
                let x0 = cast #bit(Simd.U8x16, first)
                let x1 = cast #bit(Simd.U8x16, second)
                let x2 = cast #bit(Simd.U8x16, third)
                Simd.store(destination, unpackPlane!{2, 3, BluePlane}(x0, x1, x2))
                Simd.store(destination + planeBytes, unpackPlane!{2, 3, 1}(x0, x1, x2))
                Simd.store(destination + 2 * planeBytes, unpackPlane!{2, 3, RedPlane}(x0, x1, x2))
            }
        }
    }
}

#[Swag.Inline]
private func writeIntegerPlanes!{INPUT, CHANNELS: u64, BLUE_FIRST: bool}(destination: [*] u8, source: [*] const u8, width: u64)
{
    const FirstColor = CHANNELS == 4 ? 1_u64 : 0_u64
    const Blue       = BLUE_FIRST ? 0_u64 : 2_u64
    const Red        = 2 - Blue
    let planes = cast([*] u16, destination)
    let colors = planes + FirstColor * width
    let packed = cast([*] const INPUT, source)
    var start: u64
    while width - start >= 8
    {
        writeIntegerBlock!{INPUT, CHANNELS, BLUE_FIRST}(destination + start * 2, source + start * CHANNELS * #sizeof(INPUT), width * 2)
        start += 8
    }

    for x in start until width
    {
        let pixel = packed + x * CHANNELS
        #static if CHANNELS >= 3
        {
            #static if CHANNELS == 4
            {
                planes[x] = integerToHalf!{INPUT, false}(pixel[3])
            }

            colors[x]             = integerToHalf!{INPUT, false}(pixel[Blue])
            colors[width + x]     = integerToHalf!{INPUT, false}(pixel[1])
            colors[2 * width + x] = integerToHalf!{INPUT, false}(pixel[Red])
        }
        else
        {
            #static if CHANNELS == 2
            {
                planes[x]         = integerToHalf!{INPUT, false}(pixel[1])
                planes[width + x] = integerToHalf!{INPUT, true}(pixel[0])
            }
            else
            {
                planes[x] = integerToHalf!{INPUT, true}(pixel[0])
            }
        }
    }
}

private func writeScanlineRange!{T, INPUT, CHANNELS: u64, BLUE_FIRST: bool}(destination: [*] u8, source: *const Image, fileOffset, first, end: u64)
{
    let width      = cast(u64, source.width)
    let rows       = cast(u64, source.height)
    let rowBytes   = width * #sizeof(T) * CHANNELS
    let chunkBytes = rowBytes + 8
    let offsets    = cast([*] u64, destination)
    let tableBytes = 8 * rows
    let chunks     = destination + tableBytes
    let pixels     = source.pixels.storage()
    let stride     = cast(u64, source.rowStride)

    for y in first until end
    {
        let chunkOffset = y * chunkBytes
        offsets[y] = Math.nativeToLittleEndian(fileOffset + tableBytes + chunkOffset)
        let chunk  = chunks + chunkOffset
        let header = cast([*] u32, chunk)
        header[0] = Math.nativeToLittleEndian(cast(u32, y))
        header[1] = Math.nativeToLittleEndian(cast(u32, rowBytes))
        let row = pixels + (rows - y - 1) * stride
        #static if INPUT != void
        {
            writeIntegerPlanes!{INPUT, CHANNELS, BLUE_FIRST}(chunk + 8, row, width)
        }
        else
        {
            writeScanlinePlanes!{T, CHANNELS}(chunk + 8, row, width)
        }
    }
}

func writeChannelLayout!{T}(destination: [*] u8, source: *const Image, fileOffset: u64)
{
    switch source.pixelFormat.channels()
    {
    case 1:  writeScanlines!{T, void, 1, false}(destination, source, fileOffset)
    case 2:  writeScanlines!{T, void, 2, false}(destination, source, fileOffset)
    case 3:  writeScanlines!{T, void, 3, false}(destination, source, fileOffset)
    default: writeScanlines!{T, void, 4, false}(destination, source, fileOffset)
    }
}

func writeScanlines!{T, INPUT, CHANNELS: u64, BLUE_FIRST: bool}(destination: [*] u8, source: *const Image, fileOffset: u64)
{
    const ParallelOutputBytes = 64_u64 * 1024 * 1024
    let rows     = cast(u64, source.height)
    let rowBytes = cast(u64, source.width) * #sizeof(T) * CHANNELS
    if rows >= 8 and rowBytes * rows >= ParallelOutputBytes
    {
        let workers = Swag.workerCount()
        if workers > 1
        {
            // Each worker owns the table entries and output bytes for its rows.
            let rowsPerBlock = (rows + workers - 1) / workers
            let blocks       = (rows + rowsPerBlock - 1) / rowsPerBlock
            parallel for |destination, source, fileOffset, rowsPerBlock, rows| block in blocks
            {
                let first = block * rowsPerBlock
                let end   = Math.min(first + rowsPerBlock, rows)
                writeScanlineRange!{T, INPUT, CHANNELS, BLUE_FIRST}(destination, source, fileOffset, first, end)
            }

            return
        }
    }

    writeScanlineRange!{T, INPUT, CHANNELS, BLUE_FIRST}(destination, source, fileOffset, 0, rows)
}

private func writeIntegerScanlines(destination: [*] u8, source: *const Image, fileOffset: u64) fail
{
    switch source.pixelFormat
    {
    case .Gray8:       writeScanlines!{u16, u8, 1, false}(destination, source, fileOffset)
    case .GrayAlpha8:  writeScanlines!{u16, u8, 2, false}(destination, source, fileOffset)
    case .RGB8:        writeScanlines!{u16, u8, 3, false}(destination, source, fileOffset)
    case .BGR8:        writeScanlines!{u16, u8, 3, true}(destination, source, fileOffset)
    case .RGBA8:       writeScanlines!{u16, u8, 4, false}(destination, source, fileOffset)
    case .BGRA8:       writeScanlines!{u16, u8, 4, true}(destination, source, fileOffset)
    case .Gray16:      writeScanlines!{u16, u16, 1, false}(destination, source, fileOffset)
    case .GrayAlpha16: writeScanlines!{u16, u16, 2, false}(destination, source, fileOffset)
    case .RGB16:       writeScanlines!{u16, u16, 3, false}(destination, source, fileOffset)
    case .RGBA16:      writeScanlines!{u16, u16, 4, false}(destination, source, fileOffset)
    default:           fail InvalidFormatError{"invalid OpenEXR integer source layout"}
    }
}

// Writes the offset table and the rows, each after its row number and size.
private func writeStoredScanlines(destination: [*] u8, source: *const Image, fileOffset: u64, integerInput, fullFloat: bool) fail
{
    if integerInput
    {
        try writeIntegerScanlines(destination, source, fileOffset)
    }
    else if fullFloat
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
    blocks:    [..] CompressedBlock
    stored:    [..] const u8
    planes:    [..] const ChunkPlane
    rowBytes:  u64
    height:    u64
    blockRows: u64
    options:   EncodeOptions
    dwa:       *const DwaPlan
}

private impl BlockJob
{
    mtd const compress(first, end: u64)
    {
        var scratch: CompressScratch
        for block in first until end
        {
            // Rows follow the offset table, and each one starts with its number and size.
            let firstRow = block * .blockRows
            let rows     = Math.min(.blockRows, .height - firstRow)
            scratch.block.grow(rows * .rowBytes)
            scratch.block.count = rows * .rowBytes
            for row in rows
            {
                let input = .stored.buffer + .height * 8 + (firstRow + row) * (.rowBytes + 8) + 8
                Memory.copy(scratch.block.storage() + row * .rowBytes, input, .rowBytes)
            }

            catch
            {
                let packed = try compressBlock(ref scratch, .planes, rows, .options, .dwa)
                .blocks[block].bytes.add(packed)
            } into .blocks[block].error
        }
    }
}

// Compresses stored rows in blocks, and writes their offset table and data in file order.
private func writeCompressedBlocks(result: *ConcatBuffer, stored: [..] const u8, rowBytes, height: u64, names: [..] const string, pixelType: u32, options: EncodeOptions) fail
{
    let blockRows = scanlinesPerChunk(cast(u8, options.compression))
    let count     = (height + blockRows - 1) / blockRows
    var blocks: Array!{CompressedBlock}
    blocks.resize(count)
    let sampleBytes = pixelType == HalfSamples ? 2_u64 : 4_u64
    let width       = rowBytes / names.count / sampleBytes
    var planes: Array!{ChunkPlane}
    var dwa:    DwaPlan
    for name, index in names
    {
        dwa.channels.add({name: name, pixelType: pixelType})
        planes.add({pixelType: pixelType, ySampling: 1, sampleBytes: sampleBytes, width: width, rows: blockRows, firstRow: 0, offset: index * width * sampleBytes, stride: rowBytes})
    }

    if isDwa(cast(u8, options.compression))
    {
        try planDwa(ref dwa, options.dwaLevel)
    }

    const ParallelBytes = 128_u64 * 1024
    let workers        = Swag.workerCount()
    let work: BlockJob = {blocks.toSlice(), stored, planes.toSlice(), rowBytes, height, blockRows, options, ref dwa}
    if workers > 1 and count >= 2 and height * rowBytes >= ParallelBytes
    {
        // Several batches per worker balance blocks of unequal cost.
        let batches = Math.min(count, cast(u64, workers) * 4)
        let job     = ref work
        parallel for |job, batches| batch in batches
        {
            job.compress(job.blocks.count * batch / batches, job.blocks.count * (batch + 1) / batches)
        }
    }
    else
    {
        work.compress(0, count)
    }

    var offset = result.count() + count * 8
    for ref block in blocks
    {
        try block.error.raise()
        result.addNative(Math.nativeToLittleEndian(offset))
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
    {
        var userOptions: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"OpenEXR encoder options must be Exr.EncodeOptions"}
            }

            userOptions = deref cast(*const EncodeOptions, unwrap options.buffer)
        }

        if not image.isValid() or not image.pixelFormat.isPacked()
        {
            fail InvalidFormatError{"invalid packed image"}
        }

        let grayscale = image.pixelFormat.isGrayscale()
        let fullFloat = image.pixelFormat == .GrayF32 or
                        image.pixelFormat == .GrayAlphaF32 or
                        image.pixelFormat == .RGBF32 or
                        image.pixelFormat == .RGBAF32
        var target: PixelFormat
        if fullFloat
        {
            if grayscale
            {
                target = image.pixelFormat.hasAlpha() ? PixelFormat.GrayAlphaF32 : PixelFormat.GrayF32
            }
            else
            {
                target = image.pixelFormat.hasAlpha() ? PixelFormat.RGBAF32 : PixelFormat.RGBF32
            }
        }
        else
        {
            if grayscale
            {
                target = image.pixelFormat.hasAlpha() ? PixelFormat.GrayAlphaF16 : PixelFormat.GrayF16
            }
            else
            {
                target = image.pixelFormat.hasAlpha() ? PixelFormat.RGBAF16 : PixelFormat.RGBF16
            }
        }

        let integerInput = image.pixelFormat == .Gray8 or
                           image.pixelFormat == .GrayAlpha8 or
                           image.pixelFormat == .RGB8 or
                           image.pixelFormat == .BGR8 or
                           image.pixelFormat == .RGBA8 or
                           image.pixelFormat == .BGRA8 or
                           image.pixelFormat == .Gray16 or
                           image.pixelFormat == .GrayAlpha16 or
                           image.pixelFormat == .RGB16 or
                           image.pixelFormat == .RGBA16
        var converted: Image
        var source:    *const Image = ref image
        if image.pixelFormat != target and not integerInput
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
            try writeStoredScanlines(result.reserveInPlace(scanlineBytes), source, fileOffset, integerInput, fullFloat)
            return
        }

        // Compressed blocks start from the same rows, which are laid out in a temporary buffer.
        var stored: Array!{u8}
        stored.grow(scanlineBytes)
        stored.count = scanlineBytes
        try writeStoredScanlines(stored.storage(), source, 0, integerInput, fullFloat)
        try writeCompressedBlocks(result, stored.toSlice(), rowBytes, cast(u64, source.height), names, pixelType, userOptions)
    }
}
