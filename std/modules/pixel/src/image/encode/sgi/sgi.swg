//! Format: Silicon Graphics RGB image encoder.
//! Supported: 8- and 16-bit Gray, RGB, and RGBA channels, stored verbatim or in RLE rows.
//! Role: Writes SGI file headers, bottom-up channel planes, and optional RLE row tables.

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
    {
        var settings: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"SGI encoder options must be Sgi.EncodeOptions"}
            }

            settings = deref cast(*const EncodeOptions, unwrap options.buffer)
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
        case .Gray8:         try writeImage!{u8, 1}(result, ref image, compressed)
        case .Gray16:        try writeImage!{u16, 1}(result, ref image, compressed)
        case .RGB8, .BGR8:   try writeImage!{u8, 3}(result, ref image, compressed)
        case .RGB16:         try writeImage!{u16, 3}(result, ref image, compressed)
        case .RGBA8, .BGRA8: try writeImage!{u8, 4}(result, ref image, compressed)
        case .RGBA16:        try writeImage!{u16, 4}(result, ref image, compressed)
        default:             fail UnsupportedFormatError{"SGI encoder supports eight- and sixteen-bit grayscale, RGB, and RGBA images"}
        }
    }
}

private func writeHeader(header: [*] u8, width, height: u16, channels, sampleBytes: u8, compressed: bool)
{
    Memory.clear(header, HeaderBytes)
    let words = cast([*] u16, header)
    words[0]  = Math.nativeToBigEndian(FileMagic)
    header[2] = cast(u8, compressed)
    header[3] = sampleBytes

    // Grayscale remains a two-dimensional image when it contains only one row.
    let dimensions = channels > 1 ? 3_u16 : 2_u16
    words[2] = Math.nativeToBigEndian(dimensions)
    words[3] = Math.nativeToBigEndian(width)
    words[4] = Math.nativeToBigEndian(height)
    words[5] = Math.nativeToBigEndian(cast(u16, channels))
    let maximum = sampleBytes == 1 ? 255_u32 : 65535_u32
    cast([*] u32, header + 16)[0] = Math.nativeToBigEndian(maximum)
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
private func literalEnd!{Sample}(source: [*] const Sample, first, stop, width: u64)->u64
{
    const Lanes = 16 / #sizeof(Sample)
    let last   = Math.min(stop, width > 2 ? width - 2 : 0)
    var cursor = first
    while cursor + Lanes <= last
    {
        let values  = Simd.load(source + cursor)
        let next    = Simd.load(source + cursor + 1)
        let third   = Simd.load(source + cursor + 2)
        let triples = Simd.bitmask(cast #bit(Simd.U8x16, (values == next) & (values == third)))
        if triples
        {
            return cursor + Math.trailingZeros(triples) / #sizeof(Sample)
        }

        cursor += Lanes
    }

    while cursor < last
    {
        if source[cursor] == source[cursor + 1] and source[cursor] == source[cursor + 2]
        {
            return cursor
        }

        cursor += 1
    }

    return stop
}

#[Swag.Inline]
private func repeatEnd!{Sample}(source: [*] const Sample, first, stop: u64, sample: Sample)->u64
{
    const Lanes = 16 / #sizeof(Sample)
    let repeated = Simd.splat(sample)
    var cursor   = first
    while cursor + Lanes <= stop
    {
        let values  = Simd.load(source + cursor)
        let changed = Simd.bitmask(cast #bit(Simd.U8x16, values != repeated))
        if changed
        {
            return cursor + Math.trailingZeros(changed) / #sizeof(Sample)
        }

        cursor += Lanes
    }

    while cursor < stop and source[cursor] == sample
    {
        cursor += 1
    }

    return cursor
}

private func encodeScanline!{Sample}(destination: [*] Sample, source: [*] const Sample, width: u64)->u64
{
    var output, cursor: u64
    while cursor < width
    {
        let first = cursor
        let stop  = Math.min(first + PacketLimit, width)
        cursor += 1
        if cursor + 1 < width and
           source[first] == source[cursor] and
           source[first] == source[cursor + 1]
        {
            cursor = repeatEnd!{Sample}(source, cursor + 2, stop, source[first])

            destination[output]     = packetWord!{Sample}(cast(u8, cursor - first))
            destination[output + 1] = source[first]
            output += 2
        }
        else
        {
            cursor = literalEnd!{Sample}(source, cursor, stop, width)

            let count = cursor - first
            destination[output] = packetWord!{Sample}(0x80 | cast(u8, count))
            Memory.copy(destination + output + 1, source + first, count * #sizeof(Sample))
            output += count + 1
        }
    }

    destination[output] = 0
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

private func gatherScanline!{Sample, Channels: u64}(destination: [*] Sample, source: [*] const Sample, width, component: u64)
{
    #static if Channels == 1 and #sizeof(Sample) == 1
    {
        Memory.copy(destination, source, width)
    }
    else
    {
        var x: u64
        #static if Channels == 1
        {
            while width - x >= 8
            {
                Simd.store(destination + x, Math.nativeToBigEndian(Simd.load(source + x)))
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
                let input  = cast([*] const u8, source + x * Channels)
                let first  = Simd.shuffle(Simd.load(input), masks[0])
                let second = Simd.shuffle(Simd.load(input + 16), masks[1])
                let third  = Simd.shuffle(Simd.load(input + 32), masks[2])
                var packed = first | second | third
                #static if Channels == 4
                {
                    packed |= Simd.shuffle(Simd.load(input + 48), masks[3])
                }

                #static if #sizeof(Sample) == 1
                {
                    Simd.store(destination + x, packed)
                }
                else
                {
                    Simd.store(destination + x, Math.nativeToBigEndian(cast #bit(Simd.U16x8, packed)))
                }

                x += Lanes
            }
        }

        for pixel in x until width
        {
            let value = source[pixel * Channels + component]
            #static if #sizeof(Sample) == 1
            {
                destination[pixel] = value
            }
            else
            {
                destination[pixel] = Math.nativeToBigEndian(value)
            }
        }
    }
}

private func writeImage!{Sample, Channels: u64}(result: *ConcatBuffer, image: *const Image, compressed: bool) fail
{
    const SampleBytes = #sizeof(Sample)
    let width    = cast(u64, image.width)
    let height   = cast(u64, image.height)
    let rowCount = height * Channels
    let initial  = result.count()
    let prefix   = HeaderBytes + (compressed ? 8 * rowCount : image.byteCount)
    let header   = result.reserveInPlace(prefix).buffer
    writeHeader(header, cast(u16, width), cast(u16, height), Channels, SampleBytes, compressed)
    let pixels    = cast([*] const Sample, image.pixels.storage())
    let blueFirst = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8

    if not compressed
    {
        let planes = cast([*] Sample, header + HeaderBytes)
        for channel in Channels
        {
            let component = blueFirst and channel < 3 ? 2 - channel : channel
            let plane     = planes + channel * width * height
            for row in height
            {
                let scanline = pixels + row * width * Channels
                gatherScanline!{Sample, Channels}(plane + row * width, scanline, width, component)
            }
        }

        return
    }

    let granularity = result.granularity
    result.granularity = Math.max(granularity, 64_u64 * 1024)
    defer { result.granularity = granularity }
    let offsets = cast([*] u32, header + HeaderBytes)
    let lengths = offsets + rowCount
    var scratch: Array!{Sample}

    // One planar row, followed by space for up to two packet words per sample and a terminator.
    scratch.grow(3 * width + 1)
    let plane  = scratch.storage()
    let packet = plane + width
    for channel in Channels
    {
        let component = blueFirst and channel < 3 ? 2 - channel : channel
        for row in height
        {
            let scanline = pixels + row * width * Channels
            gatherScanline!{Sample, Channels}(plane, scanline, width, component)
            let size  = encodeScanline!{Sample}(packet, plane, width)
            let start = result.count() - initial
            if start + size > Swag.U32.Max
            {
                fail UnsupportedFormatError{"SGI run-length data exceeds the 32-bit file offset range"}
            }

            let index = channel * height + row
            offsets[index] = Math.nativeToBigEndian(cast(u32, start))
            lengths[index] = Math.nativeToBigEndian(cast(u32, size))
            result.addBytes(Swag.makeSlice(cast([*] const u8, packet), size), contiguous: false)
        }
    }
}
