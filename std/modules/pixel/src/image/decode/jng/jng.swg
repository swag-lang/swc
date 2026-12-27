//! Format: JPEG Network Graphics.
//! Supported: Gray and color sequential or progressive 8-bit JPEG, and PNG or JPEG alpha.
//! Role: Validates and assembles the image and alpha streams for the native JPEG and PNG decoders.
//
#global #[Swag.StrictSafety]
#global namespace Jng
#global private

using Swag, Core, Core.Errors

const Magic: [8] u8     = [0x8B, 'J', 'N', 'G', 13, 10, 26, 10]
const HeaderChunk       = 0x4A48_4452_u32
const ColorChunk        = 0x4A44_4154_u32
const DeflateAlphaChunk = 0x4944_4154_u32
const JpegAlphaChunk    = 0x4A44_4141_u32
const SeparatorChunk    = 0x4A53_4550_u32
const EndChunk          = 0x4945_4E44_u32
const TextChunk         = 0x7445_5874_u32

struct Header
{
    width, height: s32
    grayscale:     bool
    dualPrecision: bool
    progressive:   bool
    alphaDepth:    u8
    jpegAlpha:     bool
}

struct Chunk
{
    kind:  u32
    start: u64     // Position of the data in the source.
    #[Swag.View]
    data: [..] const u8
    end:  u64
}

// The bytes of the chunks of one stream.
struct Payload
{
    start, count: u64            // The place of the only chunk in the source.
    joined:       Array!{u8}     // Every byte, from the second chunk on.
}

struct Datastream
{
    header:   Header
    color:    Payload
    alpha:    Payload
    metadata: Array!{ImageMetadata}
}

internal struct Decoder {}

func readChunk(bytes: [..] const u8, offset: u64)->Chunk fail
{
    if bytes.count - offset < 12
    {
        fail InvalidFormatError{"JNG chunk header is truncated"}
    }

    let source = bytes[offset to]
    let length = cast(u64, Math.readBigEndian!{u32}(source, 0))
    if length > bytes.count - offset - 12 or length > Swag.S32.Max
    {
        fail InvalidFormatError{"JNG chunk size is invalid"}
    }

    let crc = offset + length + 8
    if Hash.Crc32.compute(bytes[offset + 4 until crc]) != Math.readBigEndian!{u32}(bytes, crc)
    {
        fail InvalidFormatError{"JNG chunk checksum is invalid"}
    }

    return {Math.readBigEndian!{u32}(source, 4), offset + 8, bytes[offset + 8 until crc], crc + 4}
}

func readHeader(data: [..] const u8)->Header fail
{
    if data.count != 16
    {
        fail InvalidFormatError{"JNG header size is not 16 bytes"}
    }

    let width  = Math.readBigEndian!{u32}(data.buffer)
    let height = Math.readBigEndian!{u32}(data.buffer + 4)
    if not width or not height or width > Swag.U16.Max or height > Swag.U16.Max
    {
        fail InvalidFormatError{"JNG dimensions are invalid"}
    }

    let colorType = data[8]
    if colorType != 8 and colorType != 10 and colorType != 12 and colorType != 14
    {
        fail InvalidFormatError{"JNG color type is invalid"}
    }

    let depth = data[9]
    if depth != 8 and depth != 20
    {
        fail UnsupportedFormatError{"JNG needs an 8-bit JPEG stream"}
    }

    if data[10] != 8 or (data[11] != 0 and data[11] != 8)
    {
        fail UnsupportedFormatError{"unsupported JNG color coding"}
    }

    let hasAlpha    = colorType >= 12
    let alphaDepth  = data[12]
    let compression = data[13]
    if not hasAlpha
    {
        // ImageMagick writes an unused eight-bit alpha depth for opaque images.
        if (alphaDepth != 0 and alphaDepth != 8) or compression or data[14] or data[15]
        {
            fail InvalidFormatError{"opaque JNG declares an alpha stream"}
        }
    }
    else
    {
        if (compression != 0 and compression != 8) or data[14] or data[15]
        {
            fail UnsupportedFormatError{"unsupported JNG alpha coding"}
        }

        if (compression == 8 and alphaDepth != 8) or
           (alphaDepth != 1 and
            alphaDepth != 2 and
            alphaDepth != 4 and
            alphaDepth != 8 and
            alphaDepth != 16)
        {
            fail InvalidFormatError{"JNG alpha sample depth is invalid"}
        }
    }

    return {cast(s32, width), cast(s32, height), colorType == 8 or colorType == 12,
            depth == 20, data[11] == 8, hasAlpha ? alphaDepth : 0, compression == 8}
}

impl Header
{
    mtd const pixelFormat()->PixelFormat
    {
        if .alphaDepth == 16
        {
            return .grayscale ? .GrayAlpha16 : .RGBA16
        }

        if .alphaDepth
        {
            return .grayscale ? .GrayAlpha8 : .RGBA8
        }

        return .grayscale ? .Gray8 : .BGR8
    }
}

impl Payload
{
    // Returns the bytes. `source` is what [[add]] received.
    mtd const bytes(source: [..] const u8)->[..] const u8
        where result from .joined or source
    {
        return .joined.count ? .joined.toSlice() : source[.start to][until .count]
    }

    // Adds the `count` bytes at `start` of `source`.
    mtd add(source: [..] const u8, start, count: u64)
        where ends .joined
    {
        if not count
        {
            return
        }

        if not .count
        {
            .start = start
            .count = count
            return
        }

        if not .joined.count
        {
            .joined.add(source[.start to][until .count])
        }

        .joined.add(source[start to][until count])
        .count += count
    }
}

func readDatastream(bytes: [..] const u8, options: DecodeOptions)->Datastream fail
{
    let first = try readChunk(bytes, 0)
    if first.kind != HeaderChunk
    {
        fail InvalidFormatError{"JNG does not start with a header chunk"}
    }

    var result: Datastream
    result.header = try readHeader(first.data)
    try options.checkImage(result.header.width, result.header.height, result.header.pixelFormat())
    let decodedBytes = cast(u64, result.header.width) * cast(u64, result.header.height) * cast(u64, result.header.pixelFormat().bitsPerPixel() / 8)
    if decodedBytes > Swag.S32.Max
    {
        fail UnsupportedFormatError{"JNG image needs more than 2 GiB of decoded pixel memory"}
    }

    var cursor = first.end
    var started:              bool
    var finished:             bool
    var separated:            bool
    var hasHighPrecisionData: bool
    var hasAlphaData:         bool
    while true
    {
        let chunk = try readChunk(bytes, cursor)
        cursor = chunk.end
        switch chunk.kind
        {
        case ColorChunk:
            if finished
            {
                fail InvalidFormatError{"JNG color chunks are interrupted"}
            }

            started = true
            if separated
            {
                hasHighPrecisionData = hasHighPrecisionData or chunk.data.count != 0
            }
            else
            {
                result.color.add(bytes, chunk.start, chunk.data.count)
            }

        case DeflateAlphaChunk, JpegAlphaChunk:
            if finished or
               separated or
               not result.header.alphaDepth or
               result.header.jpegAlpha != (chunk.kind == JpegAlphaChunk)
            {
                fail InvalidFormatError{"unexpected JNG alpha chunk"}
            }

            started      = true
            hasAlphaData = hasAlphaData or chunk.data.count != 0
            if options.decodePixels or result.header.jpegAlpha
            {
                result.alpha.add(bytes, chunk.start, chunk.data.count)
            }

        case SeparatorChunk:
            if finished or
               separated or
               not result.header.dualPrecision or
               chunk.data.count or
               not result.color.count
            {
                fail InvalidFormatError{"invalid JNG precision separator"}
            }

            separated = true

        case EndChunk:
            if chunk.data.count or
               cursor != bytes.count or
               not result.color.count or
               (result.header.alphaDepth and not hasAlphaData) or
               (result.header.dualPrecision and not hasHighPrecisionData)
            {
                fail InvalidFormatError{"JNG end chunk or image streams are incomplete"}
            }

            return #move result

        default:
            if not (chunk.kind & 0x2000_0000)
            {
                fail UnsupportedFormatError{"unsupported JNG critical chunk"}
            }

            finished = started
            if chunk.kind == TextChunk and options.decodeMetadata
            {
                let separator = Slice.findLinear(chunk.data, 0_u8)
                if separator > 0 and separator <= 79
                {
                    var metadata: ImageMetadata
                    metadata.tag.add(chunk.data[until separator])
                    metadata.value.add(chunk.data[separator + 1 to])
                    result.metadata.add(#move metadata)
                }
            }
        }
    }
}

func combineAlpha(output: *Image, color, alpha: *const Image, grayscale, highDepth: bool)
{
    let count   = cast(u64, color.width) * cast(u64, color.height)
    let samples = color.pixels.toSlice()
    let mask    = alpha.pixels.toSlice()
    let target  = output.pixels.toSlice()
    if highDepth
    {
        if grayscale
        {
            for i in count
            {
                Slice.storeAt(target, 2 * (2 * i), cast(u16, samples[i]) * 257)
                Slice.storeAt(target, 2 * (2 * i + 1), Slice.loadAt!{u16}(mask, 2 * i))
            }
        }
        else
        {
            for i in count
            {
                Slice.storeAt(target, 2 * (4 * i), cast(u16, samples[3 * i + 2]) * 257)
                Slice.storeAt(target, 2 * (4 * i + 1), cast(u16, samples[3 * i + 1]) * 257)
                Slice.storeAt(target, 2 * (4 * i + 2), cast(u16, samples[3 * i]) * 257)
                Slice.storeAt(target, 2 * (4 * i + 3), Slice.loadAt!{u16}(mask, 2 * i))
            }
        }
    }
    else if grayscale
    {
        using Math.Simd
        var x = 0_u64
        while count - x >= 16
        {
            let gray    = Slice.loadAt!{U8x16}(samples, x)
            let opacity = Slice.loadAt!{U8x16}(mask, x)
            Slice.storeAt(target, x * 2, interleaveLow(gray, opacity))
            Slice.storeAt(target, x * 2 + 16, interleaveHigh(gray, opacity))
            x += 16
        }

        for i in x until count
        {
            target[2 * i]     = samples[i]
            target[2 * i + 1] = mask[i]
        }
    }
    else
    {
        using Math.Simd
        const Color = cast(U8x16, [2_u8, 1, 0, 0x80, 5, 4, 3, 0x80, 8, 7, 6, 0x80, 11, 10, 9, 0x80])
        const Alpha = cast(U8x16, [0x80_u8, 0x80, 0x80, 0, 0x80, 0x80, 0x80, 1, 0x80, 0x80, 0x80, 2, 0x80, 0x80, 0x80, 3])
        var x = 0_u64
        while count - x >= 6
        {
            let bgr     = Slice.loadAt!{U8x16}(samples, x * 3)
            let opacity = cast #bit(U8x16, splat(Slice.loadAt!{u32}(mask, x)))
            Slice.storeAt(target, x * 4, shuffle(bgr, Color) | shuffle(opacity, Alpha))
            x += 4
        }

        for i in x until count
        {
            target[4 * i]     = samples[3 * i + 2]
            target[4 * i + 1] = samples[3 * i + 1]
            target[4 * i + 2] = samples[3 * i]
            target[4 * i + 3] = mask[i]
        }
    }
}

internal func decodeDatastream(bytes: [..] const u8, options: DecodeOptions)->Image fail
    where waits
{
    let stream = try readDatastream(bytes, options)
    let header = stream.header
    var color  = try Jpg.decodeJng(stream.color.bytes(bytes), header.width, header.height, header.grayscale, header.progressive, options)
    color.metadata.add(stream.metadata.toSlice())
    if not header.alphaDepth
    {
        return #move color
    }

    var alpha: Image
    if header.jpegAlpha
    {
        var alphaOptions = options
        alphaOptions.decodeMetadata = false

        // Some ImageMagick JNGs use progressive grayscale JPEG for alpha.
        alpha = try Jpg.decodeJng(stream.alpha.bytes(bytes), header.width, header.height, true, false, alphaOptions, checkInterlace: false)
    }
    else if options.decodePixels
    {
        alpha = try Png.decodeGrayscalePayload(stream.alpha.bytes(bytes), header.width, header.height, header.alphaDepth)
    }

    var result: Image
    result.init(header.width, header.height, header.pixelFormat())
    result.metadata = #move color.metadata
    if options.decodePixels
    {
        result.allocPixels()
        combineAlpha(ref result, ref color, ref alpha, header.grayscale, header.alphaDepth == 16)
    }

    return #move result
}

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"JNG - JPEG Network Graphics", ".jng"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        if buffer.count < Magic.count or not Slice.equals(buffer[until Magic.count], Magic)
        {
            fail InvalidFormatError{"JNG signature is invalid"}
        }

        return try decodeDatastream(buffer[Magic.count to], options)
    }
}
