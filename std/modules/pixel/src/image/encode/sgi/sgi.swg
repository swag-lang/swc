//! Format: Silicon Graphics RGB image encoder.
//! Supported: 8- and 16-bit Gray, RGB, and RGBA channels, stored verbatim or in RLE rows.
//! Role: Writes SGI file headers, bottom-up channel planes, and optional RLE row tables.

#global #[Swag.StrictSafety]
#global namespace Sgi

using Core, Core.Errors, Core.Math

private const HeaderBytes = 512_u64
private const FileMagic   = 474_u16
private const PacketLimit = 127_u64

// Selects how an SGI image stores its channel planes.
public enum Storage: u8
{
    Raw     // Stores each channel plane verbatim.
    Rle     // Encodes each channel scanline with run-length packets.
}

// Configures SGI storage for 8- or 16-bit grayscale, RGB, or RGBA images.
public struct EncodeOptions
{
    public storage = Storage.Rle     // Run-length storage by default.
}

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"SGI - Silicon Graphics RGB", ".sgi;.rgb;.rgba;.bw"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        var settings: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"SGI encoder options must be Sgi.EncodeOptions"}
            }

            settings = assume cast(EncodeOptions, options)
        }

        if settings.storage != .Raw and settings.storage != .Rle
        {
            fail BadParameterError{"invalid SGI storage type"}
        }

        if image.width > Swag.U16.Max or image.height > Swag.U16.Max
        {
            fail UnsupportedFormatError{"SGI image dimensions cannot exceed 65535 pixels"}
        }

        let compressed = settings.storage == .Rle
        switch image.pixelFormat
        {
        case .Gray8:         try writeImage!{u8, Simd.U8x16, 1}(result, ref image, compressed)
        case .Gray16:        try writeImage!{u16, Simd.U16x8, 1}(result, ref image, compressed)
        case .RGB8, .BGR8:   try writeImage!{u8, Simd.U8x16, 3}(result, ref image, compressed)
        case .RGB16:         try writeImage!{u16, Simd.U16x8, 3}(result, ref image, compressed)
        case .RGBA8, .BGRA8: try writeImage!{u8, Simd.U8x16, 4}(result, ref image, compressed)
        case .RGBA16:        try writeImage!{u16, Simd.U16x8, 4}(result, ref image, compressed)
        default:             fail UnsupportedFormatError{"SGI encoder supports eight- and sixteen-bit grayscale, RGB, and RGBA images"}
        }
    }
}

private func writeHeader(header: [..] u8, width, height: u16, channels, sampleBytes: u8, compressed: bool)
{
    Slice.clear(header[0 until HeaderBytes])
    Math.writeBigEndian(header, 0, FileMagic)
    header[2] = cast(u8, compressed)
    header[3] = sampleBytes

    // Grayscale remains a two-dimensional image when it contains only one row.
    let dimensions = channels > 1 ? 3_u16 : 2_u16
    Math.writeBigEndian(header, 4, dimensions)
    Math.writeBigEndian(header, 6, width)
    Math.writeBigEndian(header, 8, height)
    Math.writeBigEndian(header, 10, cast(u16, channels))
    let maximum = sampleBytes == 1 ? 255_u32 : 65535_u32
    Math.writeBigEndian(header, 16, maximum)
}

#[Swag.Inline]
private func packetWord!{Sample}(value: u8)->Sample
{
    #static if #sizeof(Sample) == 1
    {
        return value
    }
    else
    {
        return Math.nativeToBigEndian(cast(u16, value))
    }
}

#[Swag.Inline]
private func sampleAt!{Sample}(source: [..] const u8, index: u64)->Sample => Slice.loadAt!{Sample}(source, index * #sizeof(Sample))

#[Swag.Inline]
private func literalEnd!{Sample, Vector}(source: [..] const u8, first, stop, width: u64)->u64
{
    const Lanes = 16 / #sizeof(Sample)
    let last   = Math.min(stop, width > 2 ? width - 2 : 0)
    var cursor = first
    while cursor + Lanes <= last
    {
        let values  = Slice.loadAt!{Vector}(source, cursor * #sizeof(Sample))
        let next    = Slice.loadAt!{Vector}(source, (cursor + 1) * #sizeof(Sample))
        let third   = Slice.loadAt!{Vector}(source, (cursor + 2) * #sizeof(Sample))
        let triples = Simd.bitmask(cast #bit(Simd.U8x16, (values == next) & (values == third)))
        if triples
        {
            return cursor + Math.trailingZeros(triples) / #sizeof(Sample)
        }

        cursor += Lanes
    }

    while cursor < last
    {
        if sampleAt!{Sample}(source, cursor) == sampleAt!{Sample}(source, cursor + 1) and sampleAt!{Sample}(source, cursor) == sampleAt!{Sample}(source, cursor + 2)
        {
            return cursor
        }

        cursor += 1
    }

    return stop
}

#[Swag.Inline]
private func repeatEnd!{Sample, Vector}(source: [..] const u8, first, stop: u64, sample: Sample)->u64
{
    const Lanes = 16 / #sizeof(Sample)
    let repeated = Simd.splat(sample)
    var cursor   = first
    while cursor + Lanes <= stop
    {
        let values  = Slice.loadAt!{Vector}(source, cursor * #sizeof(Sample))
        let changed = Simd.bitmask(cast #bit(Simd.U8x16, values != repeated))
        if changed
        {
            return cursor + Math.trailingZeros(changed) / #sizeof(Sample)
        }

        cursor += Lanes
    }

    while cursor < stop and sampleAt!{Sample}(source, cursor) == sample
    {
        cursor += 1
    }

    return cursor
}

private func encodeScanline!{Sample, Vector}(destination: [..] u8, source: [..] const u8, width: u64)->u64
{
    var output, cursor: u64
    while cursor < width
    {
        let first = cursor
        let stop  = Math.min(first + PacketLimit, width)
        cursor += 1
        if cursor + 1 < width and
           sampleAt!{Sample}(source, first) == sampleAt!{Sample}(source, cursor) and
           sampleAt!{Sample}(source, first) == sampleAt!{Sample}(source, cursor + 1)
        {
            cursor = repeatEnd!{Sample, Vector}(source, cursor + 2, stop, sampleAt!{Sample}(source, first))

            Slice.storeAt(destination, (output) * #sizeof(Sample), packetWord!{Sample}(cast(u8, cursor - first)))
            Slice.storeAt(destination, (output + 1) * #sizeof(Sample), sampleAt!{Sample}(source, first))
            output += 2
        }
        else
        {
            cursor = literalEnd!{Sample, Vector}(source, cursor, stop, width)

            let count = cursor - first
            Slice.storeAt(destination, (output) * #sizeof(Sample), packetWord!{Sample}(0x80 | cast(u8, count)))
            let bytes = count * #sizeof(Sample)
            let at    = (output + 1) * #sizeof(Sample)
            let from  = first * #sizeof(Sample)
            Slice.copy(destination[at until at + bytes], source[from until from + bytes])
            output += count + 1
        }
    }

    Slice.storeAt(destination, output * #sizeof(Sample), cast(Sample, 0))
    return (output + 1) * #sizeof(Sample)
}

// A packed input block contributes only the bytes of this channel to the planar block.
private func gatherMasks!{Channels: u64, SampleBytes: u64}()->[Channels][Channels] Simd.U8x16
{
    var result: #returntype
    for channel in Channels
    {
        for block in Channels
        {
            var bytes: [16] u8
            for lane in 16
            {
                let offset = (cast(u64, lane) / SampleBytes * Channels + channel) * SampleBytes + lane % SampleBytes
                bytes[lane] = offset / 16 == block ? cast(u8, offset % 16) : 0x80
            }

            result[channel][block] = cast(Simd.U8x16, bytes)
        }
    }

    return result
}

private func gatherScanline!{Sample, Vector, Channels: u64}(destination: [..] u8, source: [..] const u8, width, component: u64)
{
    #static if Channels == 1 and #sizeof(Sample) == 1
    {
        Slice.copy(destination[0 until width], source[0 until width])
    }
    else
    {
        var x: u64
        #static if Channels == 1
        {
            while width - x >= 8
            {
                Slice.storeAt(destination, x * 2, Math.nativeToBigEndian(Slice.loadAt!{Vector}(source, x * 2)))
                x += 8
            }
        }
        else
        {
            const Masks = #run gatherMasks!{Channels, #sizeof(Sample)}()
            const Lanes = 16 / #sizeof(Sample)
            let masks = Masks[component]
            while width - x >= Lanes
            {
                let input  = x * Channels * #sizeof(Sample)
                let first  = Simd.shuffle(Slice.loadAt!{Simd.U8x16}(source, input), masks[0])
                let second = Simd.shuffle(Slice.loadAt!{Simd.U8x16}(source, input + 16), masks[1])
                let third  = Simd.shuffle(Slice.loadAt!{Simd.U8x16}(source, input + 32), masks[2])
                var packed = first | second | third
                #static if Channels == 4
                {
                    packed |= Simd.shuffle(Slice.loadAt!{Simd.U8x16}(source, input + 48), masks[3])
                }

                #static if #sizeof(Sample) == 1
                {
                    Slice.storeAt(destination, x, packed)
                }
                else
                {
                    Slice.storeAt(destination, x * 2, Math.nativeToBigEndian(cast #bit(Simd.U16x8, packed)))
                }

                x += Lanes
            }
        }

        for pixel in x until width
        {
            let value = sampleAt!{Sample}(source, pixel * Channels + component)
            #static if #sizeof(Sample) == 1
            {
                Slice.storeAt(destination, (pixel) * #sizeof(Sample), value)
            }
            else
            {
                Slice.storeAt(destination, (pixel) * #sizeof(Sample), Math.nativeToBigEndian(value))
            }
        }
    }
}

private func writeImage!{Sample, Vector, Channels: u64}(result: *ConcatBuffer, image: *const Image, compressed: bool) fail
{
    const SampleBytes = #sizeof(Sample)
    let width    = cast(u64, image.width)
    let height   = cast(u64, image.height)
    let rowCount = height * Channels
    let initial  = result.count()
    let prefix   = HeaderBytes + (compressed ? 8 * rowCount : image.byteCount)
    let table    = result.count() + HeaderBytes
    let header   = result.reserveInPlace(prefix)
    writeHeader(header, cast(u16, width), cast(u16, height), Channels, SampleBytes, compressed)
    let pixels    = image.pixels.toSlice()
    let rowBytes  = width * SampleBytes
    let blueFirst = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8

    if not compressed
    {
        let planes = header[HeaderBytes to]
        for channel in Channels
        {
            let component = blueFirst and channel < 3 ? 2 - channel : channel
            for row in height
            {
                let scanline = pixels[row * rowBytes * Channels until (row + 1) * rowBytes * Channels]
                let at       = (channel * height + row) * rowBytes
                gatherScanline!{Sample, Vector, Channels}(planes[at until at + rowBytes], scanline, width, component)
            }
        }

        return
    }

    let granularity = result.granularity
    result.setBucketSize(Math.max(granularity, 64_u64 * 1024))
    defer { result.setBucketSize(granularity) }

    // The table of offsets, then the table of lengths, known once every row is written.
    var tables: Array!{u8}
    tables.resize(8 * rowCount)
    var scratch: Array!{u8}

    // One planar row, followed by space for up to two packet words per sample and a terminator.
    scratch.resizeUninitialized((3 * width + 1) * SampleBytes)
    let plane  = scratch[0 until rowBytes]
    let packet = scratch[rowBytes to]
    for channel in Channels
    {
        let component = blueFirst and channel < 3 ? 2 - channel : channel
        for row in height
        {
            let scanline = pixels[row * rowBytes * Channels until (row + 1) * rowBytes * Channels]
            gatherScanline!{Sample, Vector, Channels}(plane, scanline, width, component)
            let size  = encodeScanline!{Sample, Vector}(packet, plane, width)
            let start = result.count() - initial
            if start + size > Swag.U32.Max
            {
                fail UnsupportedFormatError{"SGI run-length data exceeds the 32-bit file offset range"}
            }

            let index = channel * height + row
            Math.writeBigEndian(tables.toSlice(), index * 4, cast(u32, start))
            Math.writeBigEndian(tables.toSlice(), (rowCount + index) * 4, cast(u32, size))
            result.addBytes(packet[0 until size], contiguous: false)
        }
    }

    result.overwrite(table, tables.toSlice())
}
