//! Format: Kodak Cineon 4.5 film images.
//! Supported: Unsigned grayscale and RGB at 8, 10, 12 and 16 bits in either byte order.
//! Role: Quantizes stored sample codes and writes uncompressed, pixel-interleaved rows.
#global #[Swag.StrictSafety]
#global namespace Cineon
#global private

using Swag, Core, Core.Errors

// Controls the precision and byte order of a Cineon film frame.
// Input sample codes are preserved up to quantization at the selected depth.
public struct EncodeOptions
{
    public
    {
        bitDepth: u8 = 10
        bigEndian    = true

        // Packs 10- and 12-bit samples into consecutive bits in 32-bit words.
        // By default, samples are left-justified in their packing cells.
        packed: bool
    }
}

internal struct Encoder {}

const WriteHeaderBytes = 2048_u64
const UndefinedFloat   = 0x7F80_0000_u32

struct WriteLayout
{
    depth, packing:        u8
    channels, samples:     u64
    payload, pitch, total: u64
    bigEndian:             bool
}

func planWrite(source: *const Image, options: EncodeOptions)->WriteLayout fail
{
    let depth = options.bitDepth
    if depth != 8 and depth != 10 and depth != 12 and depth != 16
    {
        fail BadParameterError{"Cineon encoder sample depth must be 8, 10, 12 or 16"}
    }

    var channels = 3_u64
    switch source.pixelFormat
    {
    case .Gray8, .Gray16:      channels = 1
    case .RGB8, .BGR8, .RGB16: break
    default: fail UnsupportedFormatError{"Cineon encoding requires an unsigned grayscale or RGB source"}
    }

    let samples = cast(u64, source.width) * channels
    let height  = cast(u64, source.height)
    var packing: u8
    var payload: u64
    switch depth
    {
    case 8:
        packing = 1
        payload = samples

    case 10:
        if options.packed
        {
            payload = (samples * 10 + 31) / 32 * 4
        }
        else
        {
            packing = 5
            payload = (samples + 2) / 3 * 4
        }

    case 12:
        if options.packed
        {
            payload = (samples * 12 + 31) / 32 * 4
        }
        else
        {
            packing = 3
            payload = samples * 2
        }

    case 16:
        packing = 3
        payload = samples * 2
    }

    // Other Cineon readers expect 8-bit lines to end on a 32-bit boundary.
    let pitch = depth == 8 ? (payload + 3) & ~3_u64 : payload
    if pitch > (cast(u64, Swag.U32.Max) - WriteHeaderBytes) / height or
       samples * cast(u64, depth == 8 ? 1 : 2) > Swag.S32.Max
    {
        fail UnsupportedFormatError{"Cineon frame exceeds the file or row size limit"}
    }

    return {depth, packing, channels, samples, payload, pitch,
            WriteHeaderBytes + pitch * height, options.bigEndian}
}

func writeHeader(header: [..] u8, width, height: s32, layout: *const WriteLayout)
{
    let big = layout.bigEndian
    Slice.clear(header[0 until WriteHeaderBytes])
    Dpx.save32(header, 0, 0x802A_5FD7, big)
    Dpx.save32(header, 4, cast(u32, WriteHeaderBytes), big)
    Dpx.save32(header, 8, GenericHeaderSize, big)
    Dpx.save32(header, 12, GenericHeaderSize, big)
    Dpx.save32(header, 20, cast(u32, layout.total), big)
    Slice.copy(header[24 until 28], "V4.5")
    header[193] = cast(u8, layout.channels)
    let maximum = cast(f32, (1_u32 << layout.depth) - 1)
    for channel in layout.channels
    {
        let field = header[ChannelOffset + channel * ChannelSize to]
        field[1] = layout.channels == 1 ? 0 : cast(u8, channel + 1)
        field[2] = layout.depth
        Dpx.save32(field, 4, cast(u32, width), big)
        Dpx.save32(field, 8, cast(u32, height), big)
        Dpx.save32(field, 16, UndefinedFloat, big)
        Dpx.save32(field, 20, cast #bit(u32, maximum), big)
        Dpx.save32(field, 24, UndefinedFloat, big)
    }

    for index in 8
    {
        Dpx.save32(header, 420 + index * 4, UndefinedFloat, big)
    }

    header[681] = layout.packing
    Dpx.save32(header, 684, cast(u32, layout.pitch - layout.payload), big)
    for index in 3
    {
        Dpx.save32(header, 972 + index * 4, UndefinedFloat, big)
    }

    Dpx.save32(header, 1072, UndefinedFloat, big)
}

func expandBytes(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    var i: u64
    while count - i >= 16
    {
        let packed = Slice.loadAt!{U8x16}(source, i)
        let output = target[i * 2 until i * 2 + 32]
        Slice.storeAt(output, 0, interleaveLow(packed, packed))
        Slice.storeAt(output, 16, interleaveHigh(packed, packed))
        i += 16
    }

    for sample in i until count
    {
        Slice.storeAt(target, sample * 2, cast(u16, source[sample]) * 257)
    }
}

func narrowWords(source: [..] const u8, target: [..] u8, count: u64)
{
    using Math.Simd
    var i: u64
    while count - i >= 16
    {
        let low  = cast #bit(S16x8, Dpx.quantizeWords!{8}(Slice.loadAt!{U16x8}(source, i * 2)))
        let high = cast #bit(S16x8, Dpx.quantizeWords!{8}(Slice.loadAt!{U16x8}(source, i * 2 + 16)))
        Slice.storeAt(target, i, packUnsigned(low, high))
        i += 16
    }

    for sample in i until count
    {
        target[sample] = cast(u8, Dpx.quantize!{8}(Slice.loadAt!{u16}(source, sample * 2)))
    }
}

func writeRow!{Big: bool}(source: [..] const u8, row: [..] u8, layout: *const WriteLayout, fromBytes: bool, expanded: [..] u8)
{
    let count = layout.samples
    if layout.depth == 8
    {
        if fromBytes
        {
            Slice.copy(row[0 until count], source[0 until count])
        }
        else
        {
            narrowWords(source, row, count)
        }

        return
    }

    if layout.depth == 16
    {
        if fromBytes
        {
            expandBytes(source, row, count)
        }
        else
        {
            #static if Big != (Math.bigEndianToNative(1_u16) == 1)
            {
                Dpx.swapSampleBytes!{16}(source[0 until count * 2], row[0 until count * 2], count)
            }
            else
            {
                Slice.copy(row[0 until count * 2], source[0 until count * 2])
            }
        }

        return
    }

    var words = source
    if fromBytes
    {
        expandBytes(source, expanded, count)
        words = expanded
    }

    if layout.depth == 10
    {
        if layout.packing
        {
            // In Cineon the first field occupies the high slot, including gray.
            Dpx.writeFilled10!{Big, 2, false}(words, row, count)
        }
        else
        {
            Dpx.writePacked!{Big, 10}(words, row, count)
        }
    }
    else if layout.packing
    {
        Dpx.writeFilled12!{Big, 4}(words, row, count)
    }
    else
    {
        Dpx.writePacked!{Big, 12}(words, row, count)
    }
}

func writeRows!{Big: bool}(image: *const Image, target: [..] u8, layout: *const WriteLayout)
{
    let height    = cast(u64, image.height)
    let stride    = cast(u64, image.rowStride)
    let count     = layout.samples
    let fromBytes = image.pixelFormat.bitDepth() == 8
    let blueFirst = image.pixelFormat == .BGR8
    var rgb:      Array!{u8}
    var expanded: Array!{u8}
    if blueFirst and layout.depth != 8
    {
        rgb.resize(count)
    }

    if fromBytes and (layout.depth == 10 or layout.depth == 12)
    {
        expanded.resize(count * 2)
    }

    let pixels = image.pixels.toSlice()
    for y in height
    {
        let source = pixels[(height - 1 - y) * stride to]
        let row    = target[y * layout.pitch until (y + 1) * layout.pitch]
        if not blueFirst
        {
            writeRow!{Big}(source, row, layout, fromBytes, expanded.toSlice())
        }
        else if layout.depth == 8
        {
            discard PackedPixel.swapRedBlue24Row(source[0 until count], row[0 until count])
        }
        else
        {
            discard PackedPixel.swapRedBlue24Row(source[0 until count], rgb.toSlice())
            writeRow!{Big}(rgb.toSlice(), row, layout, fromBytes, expanded.toSlice())
        }

        if layout.depth == 8
        {
            Slice.clear(row[layout.payload to])
        }
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"Cineon - Kodak Cineon", ".cin"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: maybe any) fail
        where ends buf.firstBucket
    {
        var settings: EncodeOptions
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"Cineon encoder options must be Cineon.EncodeOptions"}
            }

            settings = assume cast(EncodeOptions, options)
        }

        let layout = try planWrite(ref img, settings)
        let bytes  = buf.reserveInPlace(layout.total)
        writeHeader(bytes, img.width, img.height, ref layout)
        if layout.bigEndian
        {
            writeRows!{true}(ref img, bytes[WriteHeaderBytes to], ref layout)
        }
        else
        {
            writeRows!{false}(ref img, bytes[WriteHeaderBytes to], ref layout)
        }
    }
}
