//! Format: SMPTE Digital Picture Exchange (DPX).
//! Supported: Uncompressed 8-, 10-, 12- and 16-bit grayscale, RGB and RGBA in either byte order.
//! Role: Writes a DPX header and converts Pixel rows to the selected integer packing.
//
#global #[Swag.StrictSafety]
#global namespace Dpx
#global private

using Swag, Core, Core.Errors

// Selects the sample arrangement for 10- and 12-bit DPX output.
public enum Packing: u16
{
    Packed  = 0     // Consecutive samples span 32-bit words.
    FilledA = 1     // Aligns samples toward the most significant side of each group.
    FilledB = 2     // Aligns samples toward the least significant side of each group.
}

// Controls the precision and byte order of a DPX frame.
public struct EncodeOptions
{
    public
    {
        bitDepth: u8     // Zero selects 8 or 16 bits from the source precision.
        packing:  Packing = .FilledA     // Applies to 10- and 12-bit samples.
        bigEndian         = true         // Writes SDPX; false writes XPDS.
    }
}

internal struct Encoder {}

const HeaderBytes = 1664_u64

struct WriteLayout
{
    depth:      u8
    packing:    Packing
    bigEndian:  bool
    descriptor: u8
    format:     PixelFormat
    rowSamples: u64
    payload:    u64
    pitch:      u64
    total:      u64
    swapBgr8:   bool
}

#[Swag.Inline]
func save16(target: [..] u8, offset: u64, value: u16, big: bool)
{
    Slice.storeAt(target, offset, big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value))
}

#[Swag.Inline]
internal func save32(target: [..] u8, offset: u64, value: u32, big: bool)
{
    Slice.storeAt(target, offset, big ? Math.nativeToBigEndian(value) : Math.nativeToLittleEndian(value))
}

func planWrite(source: *const Image, options: EncodeOptions)->WriteLayout fail
{
    let input = source.pixelFormat
    let depth = options.bitDepth ? options.bitDepth : (input.bitDepth() > 8 ? 16_u8 : 8_u8)
    if depth != 8 and depth != 10 and depth != 12 and depth != 16
    {
        fail BadParameterError{"DPX encoder sample depth must be 8, 10, 12 or 16"}
    }

    if cast(u16, options.packing) > cast(u16, Packing.FilledB)
    {
        fail BadParameterError{"DPX encoder packing is invalid"}
    }

    let channels   = input.hasAlpha() ? 4_u64 : (input.channels() == 1 ? 1_u64 : 3_u64)
    let format     = outputFormat(channels, depth)
    let descriptor = channels == 1 ? 6_u8 : (channels == 3 ? 50_u8 : 51_u8)
    let width      = cast(u64, source.width)
    let height     = cast(u64, source.height)
    let rowSamples = width * channels
    let packing    = depth == 10 or depth == 12 ? options.packing : Packing.Packed
    var payload: u64
    if depth == 10 and packing != .Packed
    {
        payload = (rowSamples + 2) / 3 * 4
    }
    else if (depth == 10 or depth == 12) and packing == .Packed
    {
        payload = (rowSamples * depth + 31) / 32 * 4
    }
    else
    {
        payload = rowSamples * (depth == 8 ? 1 : 2)
    }

    let pitch = (payload + 3) & ~3_u64
    if pitch > (cast(u64, Swag.U32.Max) - HeaderBytes) / height or
       rowSamples * cast(u64, depth == 8 ? 1 : 2) > Swag.S32.Max
    {
        fail UnsupportedFormatError{"DPX frame exceeds the file or row size limit"}
    }

    let swapBgr8 = depth == 8 and input == .BGR8
    return {depth, packing, options.bigEndian, descriptor, format, rowSamples, payload, pitch,
            HeaderBytes + pitch * height, swapBgr8}
}

func writeHeader(header: [..] u8, width, height: s32, layout: *const WriteLayout)
{
    const MagicBig    = 0x5344_5058_u32     // SDPX
    const MagicLittle = 0x5850_4453_u32     // XPDS
    const Version     = 0x5632_2E30_u32     // V2.0
    let big = layout.bigEndian
    Slice.clear(header[0 until HeaderBytes])
    save32(header, 0, big ? MagicBig : MagicLittle, true)
    save32(header, 4, cast(u32, HeaderBytes), big)
    save32(header, 8, Version, true)
    save32(header, 16, cast(u32, layout.total), big)
    save32(header, 20, 1, big)     // A new header, independent of other frames.
    save32(header, 24, cast(u32, HeaderBytes), big)     // Generic header length.
    save32(header, 660, Undefined, big)
    save16(header, 770, 1, big)
    save32(header, 772, cast(u32, width), big)
    save32(header, 776, cast(u32, height), big)

    let element = header[ElementOffset to]
    save32(element, 4, Undefined, big)
    save32(element, 8, Undefined, big)
    save32(element, 12, Undefined, big)
    save32(element, 16, Undefined, big)
    element[20] = layout.descriptor
    element[23] = layout.depth
    save16(element, 24, cast(u16, layout.packing), big)
    save32(element, 28, cast(u32, HeaderBytes), big)
    save32(element, 32, cast(u32, layout.pitch - layout.payload), big)

    save32(header, 1628, 1, big)     // Square sample aspect ratio.
    save32(header, 1632, 1, big)
}

#[Swag.Inline]
internal func quantize!{Bits: u32}(value: u16)->u32
{
    const Maximum = (1_u32 << Bits) - 1
    let scaled = cast(u32, value) * Maximum + 32767
    return (scaled + (scaled >> 16) + 1) >> 16
}

#[Swag.Inline]
internal func quantizeWords!{Bits: u32}(values: Math.Simd.U16x8)->Math.Simd.U16x8
{
    using Math.Simd
    const Maximum = cast(u16, ((1_u32 << Bits) - 1))
    let factor = splat(Maximum)
    let low    = values * factor
    let high   = mulHigh(values, factor)

    // Divide the rounded product by 65535. Its high word contributes once more
    // to the remainder; a saturated sum retains the threshold for incrementing.
    return high + (addSaturating(low, high) >> 15)
}

internal func writeFilled10!{Big: bool, Pad: u32, Gray: bool}(source: [..] const u8, target: [..] u8, count: u64)
{
    const FirstShift = Gray ? Pad : Pad + 20
    const LastShift  = Gray ? Pad + 20 : Pad
    using Math.Simd
    #static if Gray
    {
        const Paired = cast(U16x8, [2_u16, 1, 5, 4, 8, 7, 11, 10])
        const Single = cast(U16x8, [0_u16, 3, 6, 9, 0, 0, 0, 0])
    }
    else
    {
        const Paired = cast(U16x8, [0_u16, 1, 3, 4, 6, 7, 9, 10])
        const Single = cast(U16x8, [2_u16, 5, 8, 11, 0, 0, 0, 0])
    }

    const Weights = cast(S16x8, [1024_s16, 1, 1024, 1, 1024, 1, 1024, 1])
    const Swap    = cast(U8x16, [3_u8, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12])
    let groups = count / 3
    var x: u64
    while groups - x >= 4
    {
        let input = source[x * 6 until x * 6 + 24]
        let lo    = quantizeWords!{10}(Slice.loadAt!{U16x8}(input, 0))
        let hi    = quantizeWords!{10}(cast #bit(U16x8, splat(Slice.loadAt!{u64}(input, 16))))
        let pairs = cast #bit(S16x8, permute2(lo, hi, Paired))
        let upper = cast #bit(U32x4, mulAddPairs(pairs, Weights))
        let lower = widenLow(permute2(lo, hi, Single))
        var words = cast #bit(U8x16, ((upper << (Pad + 10)) | (lower << Pad)))
        #static if Big != (Math.bigEndianToNative(1_u16) == 1)
        {
            words = shuffle(words, Swap)
        }

        Slice.storeAt(target, x * 4, words)
        x += 4
    }

    for i in x until groups
    {
        let first  = quantize!{10}(Slice.loadAt!{u16}(source, i * 6))
        let second = quantize!{10}(Slice.loadAt!{u16}(source, i * 6 + 2))
        let third  = quantize!{10}(Slice.loadAt!{u16}(source, i * 6 + 4))
        save32(target, i * 4, (first << FirstShift) | (second << (Pad + 10)) | (third << LastShift), Big)
    }

    let tail = count % 3
    if tail
    {
        var word = quantize!{10}(Slice.loadAt!{u16}(source, groups * 6)) << FirstShift
        if tail == 2
        {
            word |= quantize!{10}(Slice.loadAt!{u16}(source, groups * 6 + 2)) << (Pad + 10)
        }

        save32(target, groups * 4, word, Big)
    }
}

internal func writePacked!{Big: bool, Bits: u32}(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    var x:      u64
    var offset: u64

    // Complete blocks end on a 32-bit boundary, so only the tail needs a bit accumulator.
    #static if Bits == 10
    {
        while count - x >= 16
        {
            let low  = quantizeWords!{10}(Slice.loadAt!{U16x8}(source, x * 2))
            let high = quantizeWords!{10}(Slice.loadAt!{U16x8}(source, x * 2 + 16))
            let out  = target[offset until offset + 20]
            save32(out,
                   0,
                   cast(u32, low[0]) |
                   cast(u32, low[1]) << 10 |
                   cast(u32, low[2]) << 20 |
                   cast(u32, low[3]) << 30,
                   Big)
            save32(out,
                   4,
                   cast(u32, low[3]) >> 2 |
                   cast(u32, low[4]) << 8 |
                   cast(u32, low[5]) << 18 |
                   cast(u32, low[6]) << 28,
                   Big)
            save32(out,
                   8,
                   cast(u32, low[6]) >> 4 |
                   cast(u32, low[7]) << 6 |
                   cast(u32, high[0]) << 16 |
                   cast(u32, high[1]) << 26,
                   Big)
            save32(out,
                   12,
                   cast(u32, high[1]) >> 6 |
                   cast(u32, high[2]) << 4 |
                   cast(u32, high[3]) << 14 |
                   cast(u32, high[4]) << 24,
                   Big)
            save32(out,
                   16,
                   cast(u32, high[4]) >> 8 |
                   cast(u32, high[5]) << 2 |
                   cast(u32, high[6]) << 12 |
                   cast(u32, high[7]) << 22,
                   Big)
            x      += 16
            offset += 20
        }
    }
    else
    {
        while count - x >= 8
        {
            let value = quantizeWords!{12}(Slice.loadAt!{U16x8}(source, x * 2))
            let out   = target[offset until offset + 12]
            save32(out, 0, cast(u32, value[0]) | cast(u32, value[1]) << 12 | cast(u32, value[2]) << 24, Big)
            save32(out,
                   4,
                   cast(u32, value[2]) >> 8 |
                   cast(u32, value[3]) << 4 |
                   cast(u32, value[4]) << 16 |
                   cast(u32, value[5]) << 28,
                   Big)
            save32(out, 8, cast(u32, value[5]) >> 4 | cast(u32, value[6]) << 8 | cast(u32, value[7]) << 20, Big)
            x      += 8
            offset += 12
        }
    }

    var word: u64
    var bits: u32
    for i in x until count
    {
        word |= cast(u64, quantize!{Bits}(Slice.loadAt!{u16}(source, i * 2))) << bits
        bits += Bits
        if bits >= 32
        {
            save32(target, offset, cast #wrap(u32, word), Big)
            offset += 4
            bits   -= 32
            word   >>= 32
        }
    }

    if bits
    {
        save32(target, offset, cast(u32, word), Big)
    }
}

internal func writeFilled12!{Big: bool, Shift: u32}(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    const Swap = cast(U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
    var x: u64
    while count - x >= 8
    {
        var words = cast #bit(U8x16, ((quantizeWords!{12}(Slice.loadAt!{U16x8}(source, x * 2))) << Shift))
        #static if Big != (Math.bigEndianToNative(1_u16) == 1)
        {
            words = shuffle(words, Swap)
        }

        Slice.storeAt(target, x * 2, words)
        x += 8
    }

    for i in x until count
    {
        save16(target, i * 2, cast(u16, (quantize!{12}(Slice.loadAt!{u16}(source, i * 2)) << Shift)), Big)
    }
}

func writeRow!{Big: bool}(source: [..] const u8, target: [..] u8, layout: *const WriteLayout)
{
    let count = layout.rowSamples
    switch layout.depth
    {
    case 8:
        if layout.swapBgr8
        {
            discard PackedPixel.swapRedBlue24Row(source[0 until count], target[0 until count])
        }
        else
        {
            Slice.copy(target[0 until count], source[0 until count])
        }

    case 10:
        if layout.packing == .Packed
        {
            writePacked!{Big, 10}(source, target, count)
        }
        else if layout.packing == .FilledA
        {
            if layout.descriptor == 6
            {
                writeFilled10!{Big, 2, true}(source, target, count)
            }
            else
            {
                writeFilled10!{Big, 2, false}(source, target, count)
            }
        }
        else if layout.descriptor == 6
        {
            writeFilled10!{Big, 0, true}(source, target, count)
        }
        else
        {
            writeFilled10!{Big, 0, false}(source, target, count)
        }

    case 12:
        if layout.packing == .Packed
        {
            writePacked!{Big, 12}(source, target, count)
        }
        else if layout.packing == .FilledA
        {
            writeFilled12!{Big, 4}(source, target, count)
        }
        else
        {
            writeFilled12!{Big, 0}(source, target, count)
        }

    case 16:
        if Big != (Math.bigEndianToNative(1_u16) == 1)
        {
            swapSampleBytes!{16}(source[0 until count * 2], target[0 until count * 2], count)
        }
        else
        {
            Slice.copy(target[0 until count * 2], source[0 until count * 2])
        }
    }
}

func writeRows!{Big: bool}(image: *const Image, target: [..] u8, layout: *const WriteLayout)
{
    let height  = cast(u64, image.height)
    let stride  = cast(u64, image.rowStride)
    let pixels  = image.pixels.toSlice()
    let padding = layout.pitch - layout.payload
    for y in height
    {
        let source = pixels[(height - 1 - y) * stride to]
        let row    = target[y * layout.pitch until (y + 1) * layout.pitch]
        writeRow!{Big}(source, row, layout)
        if padding
        {
            Slice.clear(row[layout.payload to])
        }
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"DPX - Digital Picture Exchange", ".dpx"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: maybe any) fail
        where ends buf.firstBucket
    {
        var settings: EncodeOptions
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"DPX encoder options must be Dpx.EncodeOptions"}
            }

            settings = assume cast(EncodeOptions, options)
        }

        let layout = try planWrite(ref img, settings)
        var converted: Image
        var source:    *const Image = ref img
        if img.pixelFormat != layout.format and not layout.swapBgr8
        {
            converted = img.convertedTo(layout.format)
            source    = ref converted
        }

        let bytes = buf.reserveInPlace(layout.total)
        writeHeader(bytes, source.width, source.height, ref layout)
        if layout.bigEndian
        {
            writeRows!{true}(source, bytes[HeaderBytes to], ref layout)
        }
        else
        {
            writeRows!{false}(source, bytes[HeaderBytes to], ref layout)
        }
    }
}
