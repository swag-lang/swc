//! Format: ZSoft Paintbrush PCX encoder.
//! Supported: RLE-compressed RGB8, BGR8, Gray8, and one-bit monochrome images.
//! Role: Writes the version-5 header, top-down channel planes, and grayscale palette.

#global #[Swag.StrictSafety]
#global namespace Pcx

using Core, Core.Errors, Core.Math

private const HeaderBytes = 128_u64
private const RunMarker   = 0xC0_u8
private const RunLimit    = 63_u64

// Configures the PCX sample layout.
public struct EncodeOptions
{
    // Writes one bit per pixel. The input must be Gray8 containing only 0 and 255.
    public monochrome: bool
}

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"PCX - ZSoft Paintbrush", ".pcx"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        var settings: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"PCX encoder options must be Pcx.EncodeOptions"}
            }

            settings = assume cast(EncodeOptions, options)
        }

        let grayscale = image.pixelFormat == .Gray8
        if not grayscale and image.pixelFormat != .RGB8 and image.pixelFormat != .BGR8
        {
            fail UnsupportedFormatError{"PCX encoder supports Gray8, RGB8, and BGR8 images"}
        }

        if settings.monochrome and not grayscale
        {
            fail UnsupportedFormatError{"monochrome PCX requires Gray8 input"}
        }

        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        let row    = settings.monochrome ? (width + 7) / 8 : width
        let stride = (row + 1) & ~1_u64
        if width > 65536 or height > 65536 or stride > Swag.U16.Max
        {
            fail UnsupportedFormatError{"PCX dimensions or even plane stride exceed the 16-bit header fields"}
        }

        if settings.monochrome and not binarySamples(image.pixels.toSlice())
        {
            fail InvalidFormatError{"monochrome PCX requires only black and white samples"}
        }

        let planes = grayscale ? 1_u8 : 3_u8
        let bits   = settings.monochrome ? 1_u8 : 8_u8
        let header = result.reserveInPlace(HeaderBytes)
        writeHeader(header, width, height, planes, bits, stride)
        let granularity = result.granularity
        result.setBucketSize(Math.max(granularity, 64_u64 * 1024))
        defer { result.setBucketSize(granularity) }

        let scanBytes = stride * planes
        var scratch: Array!{u8}
        scratch.resizeUninitialized(3 * scanBytes)
        let planar = scratch[0 until scanBytes]
        let packet = scratch[scanBytes to]
        let pixels = image.pixels.toSlice()
        for y in height
        {
            let source = pixels[(height - y - 1) * cast(u64, image.rowStride) until (height - y) * cast(u64, image.rowStride)]
            if settings.monochrome
            {
                writeBinaryScanline(planar, source, width, stride)
            }
            else if grayscale
            {
                Slice.copy(planar[0 until width], source[0 until width])
                if stride != width
                {
                    planar[width] = 0
                }
            }
            else
            {
                writeColorScanline(planar, source, width, stride, image.pixelFormat == .BGR8)
            }

            var length: u64
            for plane in planes
            {
                length += encodePlane(packet[length to], planar[plane * stride until cast(u64, plane + 1) * stride], stride)
            }

            result.addBytes(packet[0 until length], contiguous: false)
        }

        if grayscale and not settings.monochrome
        {
            writeGrayPalette(result)
        }
    }
}

private func writeHeader(header: [..] u8, width, height: u64, planes, bits: u8, stride: u64)
{
    Slice.clear(header)
    header[0] = 10
    header[1] = 5
    header[2] = 1
    header[3] = bits
    Math.writeLittleEndian(header, 8, cast(u16, width - 1))
    Math.writeLittleEndian(header, 10, cast(u16, height - 1))
    Math.writeLittleEndian(header, 12, 72_u16)
    Math.writeLittleEndian(header, 14, 72_u16)
    header[65] = planes
    Math.writeLittleEndian(header, 66, cast(u16, stride))
    Math.writeLittleEndian(header, 68, planes == 1 and bits == 8 ? 2_u16 : 1_u16)
    if bits == 1
    {
        header[19] = 255
        header[20] = 255
        header[21] = 255
    }
}

private func writeGrayPalette(result: *ConcatBuffer)
{
    let palette = result.reserveInPlace(769)
    palette[0] = 12
    for value in 256
    {
        let sample = cast(u8, value)
        let rgb    = palette[1 + value * 3 until 4 + value * 3]
        rgb[0] = sample
        rgb[1] = sample
        rgb[2] = sample
    }
}

private func binarySamples(pixels: [..] const u8)->bool
{
    var i: u64
    while pixels.count - i >= 16
    {
        let samples = Slice.loadAt!{Simd.U8x16}(pixels, i)
        if Simd.anyTrue((samples != Simd.splat(0_u8)) & (samples != Simd.splat(255_u8)))
        {
            return false
        }

        i += 16
    }

    for index in i until pixels.count
    {
        if pixels[index] != 0 and pixels[index] != 255
        {
            return false
        }
    }

    return true
}

private func writeBinaryScanline(target: [..] u8, source: [..] const u8, width, stride: u64)
{
    Slice.clear(target[0 until stride])
    var x: u64
    while width - x >= 16
    {
        let bits = Simd.bitmask(Slice.loadAt!{Simd.U8x16}(source, x))
        target[x >> 3]       = Math.reverse(cast(u8, bits & 255))
        target[(x >> 3) + 1] = Math.reverse(cast(u8, bits >> 8))
        x += 16
    }

    for pixel in x until width
    {
        target[pixel >> 3] |= (source[pixel] & 1) << (7 - (pixel & 7))
    }
}

private func makeMasks()->[3][3] Simd.U8x16
{
    var result: #returntype
    for channel in 3
    {
        for block in 3
        {
            var bytes: [16] u8
            for lane in 16
            {
                let offset = lane * 3 + channel
                bytes[lane] = offset / 16 == block ? cast(u8, offset & 15) : 0x80
            }

            result[channel][block] = cast(Simd.U8x16, bytes)
        }
    }

    return result
}

private const ColorMasks = #run makeMasks()

#[Swag.Inline]
private func packPlane!{Channel: u64}(first, second, third: Simd.U8x16)->Simd.U8x16
{
    return Simd.shuffle(first, ColorMasks[Channel][0]) |
           Simd.shuffle(second, ColorMasks[Channel][1]) |
           Simd.shuffle(third, ColorMasks[Channel][2])
}

private func writeColorScanline(target: [..] u8, source: [..] const u8, width, stride: u64, blueFirst: bool)
{
    let first = target[(blueFirst ? 2 * stride : 0) to]
    let green = target[stride to]
    let third = target[(blueFirst ? 0 : 2 * stride) to]
    var x: u64
    while width - x >= 16
    {
        let pixels = x * 3
        let a      = Slice.loadAt!{Simd.U8x16}(source, pixels)
        let b      = Slice.loadAt!{Simd.U8x16}(source, pixels + 16)
        let c      = Slice.loadAt!{Simd.U8x16}(source, pixels + 32)
        Slice.storeAt(first, x, packPlane!{0}(a, b, c))
        Slice.storeAt(green, x, packPlane!{1}(a, b, c))
        Slice.storeAt(third, x, packPlane!{2}(a, b, c))
        x += 16
    }

    for pixel in x until width
    {
        let pixels = source[pixel * 3 until pixel * 3 + 3]
        first[pixel] = pixels[0]
        green[pixel] = pixels[1]
        third[pixel] = pixels[2]
    }

    if stride != width
    {
        first[width] = 0
        green[width] = 0
        third[width] = 0
    }
}

private func encodePlane(target: [..] u8, source: [..] const u8, count: u64)->u64
{
    var input, output: u64
    let marker = Simd.splat(RunMarker)
    while input < count
    {
        if count - input > 16
        {
            let values   = Slice.loadAt!{Simd.U8x16}(source, input)
            let next     = Slice.loadAt!{Simd.U8x16}(source, input + 1)
            let coded    = Simd.bitmask((values >= marker) | (values == next))
            let literals = Math.min(16_u32, Math.trailingZeros(coded))
            if literals
            {
                // The packet buffer reserves two bytes per remaining sample, so the
                // whole-vector store also fits when only its literal prefix is used.
                Slice.storeAt(target, output, values)
                input  += literals
                output += literals
                if literals == 16
                {
                    continue
                }
            }
        }

        let value = source[input]
        let limit = Math.min(input + RunLimit, count)
        var next  = input + 1
        if limit - next >= 16 and source[next] == value
        {
            let repeatValue = Simd.splat(value)
            while limit - next >= 16
            {
                let differences = Simd.bitmask(Slice.loadAt!{Simd.U8x16}(source, next) != repeatValue)
                let found       = Math.min(16_u32, Math.trailingZeros(differences))
                next += found
                if differences
                {
                    break
                }
            }
        }

        while next < limit and source[next] == value
        {
            next += 1
        }

        let run = next - input
        if run > 1 or value >= RunMarker
        {
            target[output] = RunMarker | cast(u8, run)
            output         += 1
        }

        target[output] = value
        output         += 1
        input          = next
    }

    return output
}
