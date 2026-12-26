//! Format: Kodak Cineon 4.5 film images.
//! Supported: Unsigned grayscale and RGB at 8, 10, 12 and 16 bits in either byte order.
//! Role: Quantizes stored sample codes and writes uncompressed, pixel-interleaved rows.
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

func writeHeader(header: [*] u8, width, height: s32, layout: *const WriteLayout)
{
    let big = layout.bigEndian
    Memory.set(header, 0, WriteHeaderBytes)
    Dpx.save32(header, 0x802A_5FD7, big)
    Dpx.save32(header + 4, cast(u32, WriteHeaderBytes), big)
    Dpx.save32(header + 8, GenericHeaderSize, big)
    Dpx.save32(header + 12, GenericHeaderSize, big)
    Dpx.save32(header + 20, cast(u32, layout.total), big)
    Memory.copy(header + 24, "V4.5".buffer, 4)
    header[193] = cast(u8, layout.channels)
    let maximum = cast(f32, (1_u32 << layout.depth) - 1)
    for channel in layout.channels
    {
        let field = header + ChannelOffset + channel * ChannelSize
        field[1] = layout.channels == 1 ? 0 : cast(u8, channel + 1)
        field[2] = layout.depth
        Dpx.save32(field + 4, cast(u32, width), big)
        Dpx.save32(field + 8, cast(u32, height), big)
        Dpx.save32(field + 16, UndefinedFloat, big)
        Dpx.save32(field + 20, cast #bit(u32, maximum), big)
        Dpx.save32(field + 24, UndefinedFloat, big)
    }

    for index in 8
    {
        Dpx.save32(header + 420 + index * 4, UndefinedFloat, big)
    }

    header[681] = layout.packing
    Dpx.save32(header + 684, cast(u32, layout.pitch - layout.payload), big)
    for index in 3
    {
        Dpx.save32(header + 972 + index * 4, UndefinedFloat, big)
    }

    Dpx.save32(header + 1072, UndefinedFloat, big)
}

func expandBytes(source: [*] const u8, target: [*] u16, count: u64)
{
    using Math.Simd
    var i: u64
    while count - i >= 16
    {
        let packed = load(source + i)
        store(target + i, cast #bit(U16x8, interleaveLow(packed, packed)))
        store(target + i + 8, cast #bit(U16x8, interleaveHigh(packed, packed)))
        i += 16
    }

    for sample in i until count
    {
        target[sample] = cast(u16, source[sample]) * 257
    }
}

func narrowWords(source: [*] const u16, target: [*] u8, count: u64)
{
    using Math.Simd
    var i: u64
    while count - i >= 16
    {
        let low  = cast #bit(S16x8, Dpx.quantizeWords!{8}(load(source + i)))
        let high = cast #bit(S16x8, Dpx.quantizeWords!{8}(load(source + i + 8)))
        store(target + i, packUnsigned(low, high))
        i += 16
    }

    for sample in i until count
    {
        target[sample] = cast(u8, Dpx.quantize!{8}(source[sample]))
    }
}

func writeRows!{Big: bool}(image: *const Image, target: [*] u8, layout: *const WriteLayout)
{
    let height    = cast(u64, image.height)
    let stride    = cast(u64, image.rowStride)
    let pixels    = image.pixels.storage()
    let count     = layout.samples
    let fromBytes = image.pixelFormat.bitDepth() == 8
    let blueFirst = image.pixelFormat == .BGR8
    let pad       = layout.pitch - layout.payload
    var rgb:      Array!{u8}
    var expanded: Array!{u16}
    if blueFirst and layout.depth != 8
    {
        rgb.resize(count)
    }

    if fromBytes and (layout.depth == 10 or layout.depth == 12)
    {
        expanded.resize(count)
    }

    for y in height
    {
        var source = pixels + (height - 1 - y) * stride
        let row    = target + y * layout.pitch
        if blueFirst
        {
            let redFirst = layout.depth == 8 ? row : rgb.storage()
            discard PackedPixel.swapRedBlue24Row(Swag.makeSlice(source, count), Swag.makeSlice(redFirst, count))
            source = redFirst
        }

        if layout.depth == 8
        {
            if not fromBytes
            {
                narrowWords(cast([*] const u16, source), row, count)
            }
            else if not blueFirst
            {
                Memory.copy(row, source, count)
            }

            if pad
            {
                Memory.set(row + layout.payload, 0, pad)
            }

            continue
        }

        if layout.depth == 16
        {
            if fromBytes
            {
                expandBytes(source, cast([*] u16, row), count)
            }
            else
            {
                #static if Big != (Math.bigEndianToNative(1_u16) == 1)
                {
                    Dpx.swapSampleBytes!{16}(Swag.makeSlice(source, count * 2), Swag.makeSlice(row, count * 2), count)
                }
                else
                {
                    Memory.copy(row, source, count * 2)
                }
            }

            continue
        }

        var words = cast([*] const u16, source)
        if fromBytes
        {
            expandBytes(source, expanded.storage(), count)
            words = expanded.storage()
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
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"Cineon - Kodak Cineon", ".cin"}

    mtd impl encode(buf: *ConcatBuffer, img: Image, options: maybe any) fail
    {
        var settings: EncodeOptions
        if options
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"Cineon encoder options must be Cineon.EncodeOptions"}
            }

            settings = deref cast(*const EncodeOptions, options.buffer)
        }

        let layout = try planWrite(ref img, settings)
        let bytes  = buf.reserveInPlace(layout.total).buffer
        writeHeader(bytes, img.width, img.height, ref layout)
        if layout.bigEndian
        {
            writeRows!{true}(ref img, bytes + WriteHeaderBytes, ref layout)
        }
        else
        {
            writeRows!{false}(ref img, bytes + WriteHeaderBytes, ref layout)
        }
    }
}
