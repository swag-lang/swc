//! Format: FITS primary image.
//! Supported: 8-bit and unsigned 16-bit grayscale or RGB, and binary32 grayscale or RGB.
//! Role: Writes FITS cards and stores image samples in bottom-up planar order.

#global namespace Fits
#global private

using Swag, Core, Core.Errors

const WriteBlockBytes = 2880_u64
const WriteCardBytes  = 80_u64

struct CardWriter
{
    next: [*] u8
}

impl CardWriter
{
    mtd card(key: string)->[*] u8
    {
        let start = .next
        Memory.copy(start, key.buffer, key.count)
        .next += WriteCardBytes
        return start
    }

    mtd assignment(key: string)->[*] u8
    {
        let at = .card(key)
        at[8] = '='
        return at
    }

    mtd logical(key: string, value: bool)
    {
        .assignment(key)[29] = value ? 'T'_u8 : 'F'_u8
    }

    mtd integer(key: string, value: s64)
    {
        let at        = .assignment(key)
        var magnitude = cast(u64, Math.abs(value))
        var column    = 29_u64
        at[column] = '0'
        while magnitude
        {
            at[column] = '0'_u8 + cast(u8, magnitude % 10)
            magnitude  /= 10
            if magnitude
            {
                column -= 1
            }
        }

        if value < 0
        {
            at[column - 1] = '-'
        }
    }

    mtd text(key, value: string)
    {
        let at = .assignment(key)
        at[10] = '\''
        Memory.copy(at + 11, value.buffer, value.count)
        at[11 + value.count] = '\''
    }
}

struct WriteLayout
{
    bitpix:   s32
    planes:   u64
    reversed: bool
}

func writeLayout(format: PixelFormat)->WriteLayout fail
{
    switch format
    {
    case .Gray8:   return {8, 1}
    case .Gray16:  return {16, 1}
    case .RGB8:    return {8, 3}
    case .BGR8:    return {8, 3, true}
    case .RGB16:   return {16, 3}
    case .GrayF32: return {-32, 1}
    case .RGBF32:  return {-32, 3}
    default:       fail UnsupportedFormatError{"FITS requires grayscale or RGB samples with 8-bit, 16-bit or binary32 precision"}
    }
}

func writeImageCards(writer: *CardWriter, image: const *Image, layout: WriteLayout)
{
    writer.integer("BITPIX", layout.bitpix)
    writer.integer("NAXIS", layout.planes == 3 ? 3 : 2)
    writer.integer("NAXIS1", image.width)
    writer.integer("NAXIS2", image.height)
    if layout.planes == 3
    {
        writer.integer("NAXIS3", 3)
        writer.text("CTYPE3", "RGB")
    }

    if layout.bitpix == 16
    {
        writer.integer("BSCALE", 1)
        writer.integer("BZERO", 32768)
    }
}

func writePrimary(header: [*] u8, image: const *Image, layout: WriteLayout)
{
    Memory.set(header, ' ', WriteBlockBytes)
    var writer = CardWriter{header}
    writer.logical("SIMPLE", true)
    writeImageCards(&writer, image, layout)
    discard writer.card("END")
}

#[Swag.Inline]
func(Sample) wireSample(value: Sample)->Sample
{
    #static if Sample == u16
    {
        return Math.nativeToBigEndian(value ^ 0x8000_u16)
    }
    else
    {
        return Math.nativeToBigEndian(value)
    }
}

func(Sample) writePlane(output: [*] Sample, input: const [*] Sample, count, step: u64)
{
    for sample in count
    {
        output[sample] = wireSample(input[sample * step])
    }
}

func(Bytes: u64) makePlaneMasks()->[3][3] Math.Simd.U8x16
{
    var result: #returntype
    for channel in 3_u64
    {
        var shuffle: [3][16] u8
        for input in 3_u64
        {
            for byte in 16_u64
            {
                shuffle[input][byte] = 128
            }
        }

        for byte in 16_u64
        {
            let at    = byte % Bytes
            let wire  = BIG_ENDIAN ? at : Bytes - at - 1
            let input = (byte / Bytes * 3 + channel) * Bytes + wire
            shuffle[input / 16][byte] = cast(u8, input % 16)
        }

        for input in 3_u64
        {
            result[channel][input] = cast #bit(Math.Simd.U8x16, shuffle[input])
        }
    }

    return result
}

#[Swag.Inline]
func gatherPlane(first, middle, last: Math.Simd.U8x16, masks: [3] Math.Simd.U8x16)->Math.Simd.U8x16
{
    using Math.Simd
    return shuffle(first, masks[0]) | shuffle(middle, masks[1]) | shuffle(last, masks[2])
}

func writeGrayWords(output: [*] u8, input: const [*] u16, count: u64)
{
    using Math.Simd
    const Reverse = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    let bias = splat(0x8000_u16)
    var index: u64
    while count - index >= 8
    {
        let value = cast #bit(U8x16, load(input + index) ^ bias)
        store(output + index * 2, BIG_ENDIAN ? value : shuffle(value, Reverse))
        index += 8
    }

    writePlane(cast([*] u16, output) + index, input + index, count - index, 1)
}

func(Sample) writePlanar(output: [*] u8, input: const [*] u8, count: u64, reversed: bool)
{
    using Math.Simd

    const Bytes = #sizeof(Sample)
    const PixelsPerVector = 16 / Bytes
    const Masks = #run makePlaneMasks!{Bytes}()
    let planeBytes = count * Bytes
    let first      = reversed ? output + planeBytes * 2 : output
    let third      = reversed ? output : output + planeBytes * 2
    let middle     = output + planeBytes
    let bias       = cast(U8x16, [0x80_u8, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0])
    var pixel: u64
    while count - pixel >= PixelsPerVector
    {
        let src = input + pixel * 3 * Bytes
        let a   = load(src)
        let b   = load(src + 16)
        let c   = load(src + 32)
        var r   = gatherPlane(a, b, c, Masks[0])
        var g   = gatherPlane(a, b, c, Masks[1])
        var b0  = gatherPlane(a, b, c, Masks[2])
        #static if Bytes == 2
        {
            r  ^= bias
            g  ^= bias
            b0 ^= bias
        }

        let offset = pixel * Bytes
        store(first + offset, r)
        store(middle + offset, g)
        store(third + offset, b0)
        pixel += PixelsPerVector
    }

    let tail   = count - pixel
    let source = cast(const [*] Sample, input) + pixel * 3
    writePlane(cast([*] Sample, first) + pixel, source, tail, 3)
    writePlane(cast([*] Sample, middle) + pixel, source + 1, tail, 3)
    writePlane(cast([*] Sample, third) + pixel, source + 2, tail, 3)
}

func writeRaster(output: [*] u8, image: const *Image, layout: WriteLayout)
{
    let input = image.pixels.storage()
    let count = cast(u64, image.width) * cast(u64, image.height)
    if layout.planes == 1
    {
        switch layout.bitpix
        {
        case 8:
            Memory.copy(output, input, count)

        case 16:
            writeGrayWords(output, cast(const [*] u16, input), count)

        case -32:
            if BIG_ENDIAN
            {
                Memory.copy(output, input, count * 4)
            }
            else
            {
                Dpx.swapSampleBytes!{32}(input, output, count)
            }
        }

        return
    }

    switch layout.bitpix
    {
    case 8:   writePlanar!{u8}(output, input, count, layout.reversed)
    case 16:  writePlanar!{u16}(output, input, count, false)
    case -32: writePlanar!{u32}(output, input, count, false)
    }
}

func writePadding(bytes: u64)->u64
{
    let remaining = bytes % WriteBlockBytes
    return remaining ? WriteBlockBytes - remaining : 0_u64
}

internal struct Encoder {}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"FITS - Flexible Image Transport System", ".fits;.fit;.fts"}

    mtd impl encode(buffer: *ConcatBuffer, image: Image, options: any?) fail
    {
        if options
        {
            fail BadParameterError{"FITS primary image encoding uses default options"}
        }

        let layout  = try writeLayout(image.pixelFormat)
        let padding = writePadding(image.byteCount)
        if image.byteCount > U64.Max - WriteBlockBytes - padding
        {
            fail UnsupportedFormatError{"FITS image exceeds the file size range"}
        }

        let target = buffer.reserveInPlace(WriteBlockBytes + image.byteCount + padding)
        writePrimary(target, &image, layout)
        let pixels = target + WriteBlockBytes
        writeRaster(pixels, &image, layout)
        if padding
        {
            Memory.set(pixels + image.byteCount, 0, padding)
        }
    }
}
