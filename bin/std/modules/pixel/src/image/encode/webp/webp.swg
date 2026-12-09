//! Format: WebP still-image encoder component.
//! Supported: VP8L and VP8 from 8-bit RGB, BGR and grayscale with optional alpha.
//! Supported metadata: ICC profiles, EXIF and XMP.
//! Animations use [[Pixel.Webp.AnimationWriter]].
//! Role: This file owns shared RIFF chunk emission, VP8L payloads, and encoder dispatch.
//
#global namespace Webp

using Core, Core.Errors

const WEBP_ENCODE_MAX_DIMENSION        = 16384
const WEBP_FOURCC_ICCP                 = 0x50434349_u32
const WEBP_FOURCC_EXIF                 = 0x46495845_u32
const WEBP_FOURCC_XMP                  = 0x20504D58_u32
const WEBP_FEATURE_ICC                 = 0x20_u8
const WEBP_FEATURE_EXIF                = 0x08_u8
const WEBP_FEATURE_XMP                 = 0x04_u8
const WEBP_ENCODE_GREEN_SHORT_SYMBOLS  = 232_u32
const WEBP_ENCODE_GREEN_LONG_CODE_BASE = 464_u32

const WEBP_ENCODE_CODE_LENGTH_ORDER: [19] u8 = [
    17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]

private const WEBP_ENCODE_GREEN_CODES = #run buildGreenCodes()

private func buildGreenCodes()->[LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES] u16
{
    var codes: #returntype
    for symbol in codes.count
    {
        let literal   = cast(u32, symbol)
        let shortCode = literal < WEBP_ENCODE_GREEN_SHORT_SYMBOLS
        let count     = shortCode ? 8_u32 : 9_u32
        let code      = shortCode ? literal : WEBP_ENCODE_GREEN_LONG_CODE_BASE + literal - WEBP_ENCODE_GREEN_SHORT_SYMBOLS
        let reversed  = cast(u32, Math.reverse(cast(u16, code))) >> (16 - count)
        codes[symbol] = cast(u16, (reversed | (count << 9)))
    }

    return codes
}

private const WEBP_ENCODE_RESIDUAL_COLOR_CODES = #run buildResidualCodes!{false, LOSSLESS_LITERAL_CODES}()
private const WEBP_ENCODE_RESIDUAL_GREEN_CODES = #run buildResidualCodes!{true, LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES}()
private const WEBP_ENCODE_RESIDUAL_ALPHA_CODES = #run buildResidualCodes!{false, LOSSLESS_LITERAL_CODES, true}()
private const WEBP_ENCODE_NARROW_CHROMA_CODES  = #run buildResidualCodes!{false, LOSSLESS_LITERAL_CODES, false, true}()

private func buildResidualCodes!{GREEN: bool, Count: u32, ZeroBiased: bool = false, NarrowChroma: bool = false}()->[Count] u32
{
    // Short codes cover small signed residuals. Green also carries the run-length alphabet.
    #static if GREEN
    {
        const CodeLengths = [3_u32, 4, 5, 6, 7, 8, 10, 14, 15]
        const RankLimits  = [1_u32, 3, 7, 15, 31, 63, 127, 238, 256]
    }
    else
    {
        #static if ZeroBiased
        {
            // Many predicted literals leave opacity unchanged.
            const CodeLengths = [1_u32, 3, 5, 7, 9, 11, 13, 14, 15]
            const RankLimits  = [1_u32, 3, 7, 15, 31, 63, 127, 254, 256]
        }
        else if NarrowChroma
        {
            // Reward zero chroma without pushing a red/blue pair out of an
            // eight-bit combined decode lookup that handled that pair before.
            const CodeLengths = [1_u32, 4, 7, 9, 11, 12]
            const RankLimits  = [1_u32, 7, 15, 17, 18, 256]
        }
        else
        {
            const CodeLengths = [2_u32, 3, 4, 6, 8, 11, 12]
            const RankLimits  = [1_u32, 3, 7, 15, 31, 62, 256]
        }
    }

    var widths: [Count] u32
    for symbol in LOSSLESS_LITERAL_CODES
    {
        let rank = symbol < 128 ? 2 * symbol : 2 * (256 - symbol) - 1
        for index in RankLimits.count
        {
            if rank < RankLimits[index]
            {
                widths[symbol] = CodeLengths[index]
                break
            }
        }
    }

    #static if GREEN
    {
        const LengthWidths = [3_u32, 5, 7, 7, 9, 9, 9, 9]
        for index in LOSSLESS_LENGTH_CODES
        {
            widths[LOSSLESS_LITERAL_CODES + index] = index < LengthWidths.count ? LengthWidths[index] : 15
        }
    }

    var counts, next: [16] u32
    for width in widths
    {
        counts[width] += 1
    }

    for width in 1 until counts.count
    {
        next[width] = (next[width - 1] + counts[width - 1]) << 1
    }

    Swag.assert(next[15] + counts[15] == 1 << 15)

    var result: #returntype
    for symbol in result.count
    {
        let width = widths[symbol]
        let bits  = cast(u32, Math.reverse(cast(u16, next[width]))) >> (16 - width)
        result[symbol] = bits | (width << 16)
        next[width]    += 1
    }

    return result
}

private const WEBP_ENCODE_RESIDUAL_PAIR_BITS       = 27
private const WEBP_ENCODE_RESIDUAL_GREEN_RED_CODES = #run buildResidualGreenRedCodes!{false}()
private const WEBP_ENCODE_NARROW_GREEN_RED_CODES   = #run buildResidualGreenRedCodes!{true}()

private func buildResidualGreenRedCodes!{NarrowChroma: bool}()->[65536] u32
{
    var result: #returntype
    for green in 256
    {
        let greenCode = WEBP_ENCODE_RESIDUAL_GREEN_CODES[green]
        let greenBits = greenCode >> 16
        for red in 256
        {
            let redCode = NarrowChroma ? WEBP_ENCODE_NARROW_CHROMA_CODES[red] : WEBP_ENCODE_RESIDUAL_COLOR_CODES[red]
            let length  = greenBits + (redCode >> 16)

            // A green code uses at most 15 bits and a red code at most 12.
            Swag.assert(length <= WEBP_ENCODE_RESIDUAL_PAIR_BITS)
            result[(green << 8) | red] = (greenCode & 0xFFFF) |
                                         ((redCode & 0xFFFF) << greenBits) | (length << WEBP_ENCODE_RESIDUAL_PAIR_BITS)
        }
    }

    return result
}

enum EncodeColorStrategy
{
    Direct
    AboveMatches
    Predicted
    PredictedHorizontal
}

struct EncodePixelMatch
{
    length: u32
    above:  bool
}

struct EncodeRun
{
    symbol: u32
    extra:  u32
    width:  u32
}

struct EncodeBitWriter
{
    bytes:    Array!{u8}
    bits:     u64
    bitCount: u32
}

impl EncodeBitWriter
{
    #[Swag.Inline]
    mtd writeBits(value: u64, count: u32)
    {
        Swag.assert(count <= 51)
        .writeField(value & ((1_u64 << count) - 1), count)
    }

    // Huffman words already fit within their declared width.
    #[Swag.Inline]
    mtd writeField!{AlwaysWrite: bool = false}(value: u64, count: u32)
    {
        // The accumulator can already hold up to seven bits of an incomplete byte.
        Swag.assert(count <= 57 and value >> count == 0)
        .bits     |= value << .bitCount
        .bitCount += count

        let completeBytes = .bitCount >> 3
        if AlwaysWrite or completeBytes
        {
            // Leave room for the whole word, then expose only its complete bytes.
            let offset = .bytes.count
            if offset + 8 > .bytes.capacity
            {
                .bytes.grow(offset + 8)
            }

            cast([*] u64, (.bytes.storage() + offset))[0] = .bits
            .bytes.count = offset + completeBytes
            .bits        >>= completeBytes * 8
            .bitCount    &= 7
        }
    }

    #[Swag.Inline]
    mtd writeHuffman(code, count: u32)
    {
        Swag.assert(count <= 16)

        // Canonical codes are emitted most significant bit first in the little-endian writer.
        let reversed = cast(u32, Math.reverse(cast(u16, code))) >> (16 - count)
        .writeBits(reversed, count)
    }

    mtd appendFragment(fragment: *const EncodeBitWriter)
    {
        if not .bitCount
        {
            .bytes.add(fragment.bytes.toSlice())
        }
        else
        {
            let count = fragment.bytes.count
            let start = .bytes.count
            .bytes.grow(start + count)
            let output = .bytes.storage() + start
            let input  = fragment.bytes.storage()
            let shift  = .bitCount
            let words  = count / 8
            var carry  = .bits

            for word in words
            {
                let value = cast([*] const u64, input)[word]
                cast([*] u64, output)[word] = carry | (value << shift)
                carry = value >> (64 - shift)
            }

            for at in words * 8 until count
            {
                let value = carry | (cast(u64, input[at]) << shift)
                output[at] = cast #wrap (u8, value)
                carry      = value >> 8
            }

            .bits        = carry
            .bytes.count = start + count
        }

        .writeBits(fragment.bits, fragment.bitCount)
    }

    mtd finish()
    {
        if .bitCount
        {
            .bytes.add(cast(u8, (.bits & 0xFF)))
        }

        .bits     = 0
        .bitCount = 0
    }
}

struct EncodeChannel
{
    values: [2] u8
    count:  u8
}

impl EncodeChannel
{
    mtd add(value: u8)
    {
        if .count == 0
        {
            .values[0] = value
            .count     = 1
            return
        }

        if value == .values[0] or (.count == 2 and value == .values[1])
        {
            return
        }

        if .count == 1
        {
            // Equal-length Huffman codes follow symbol order.
            let first = .values[0]
            .values[0] = Math.min(first, value)
            .values[1] = Math.max(first, value)
            .count     = 2
            return
        }

        .count = 3
    }
}

struct EncodeChannels
{
    red:   EncodeChannel
    blue:  EncodeChannel
    alpha: EncodeChannel
}

struct EncodePalette
{
    colors: [256] u32
    slots:  [512] u16
    count:  u32
}

impl EncodePalette
{
    #[Swag.Inline]
    mtd indexOf(color: u32)->s32
    {
        var slot = (color * #wrap 0x9E3779B1_u32) >> 23
        while .slots[slot]
        {
            let index = .slots[slot] - 1
            if .colors[index] == color
            {
                return cast(s32, index)
            }

            slot = (slot + 1) & 511
        }

        if .count == .colors.count
        {
            return -1
        }

        let index = .count
        .colors[index] = color
        .count         += 1
        .slots[slot]   = cast(u16, .count)
        return cast(s32, index)
    }
}

private struct EncodePackRows!{Pixel}
{
    source:       [*] const u8
    destination:  [*] Pixel
    width, height, stride: s32
    format:       PixelFormat
    ordinaryRows: s32
    solidColor:   u32
}

private const WEBP_ENCODE_BGR_TO_RGBA      = cast(Math.Simd.U8x16, [2_u8, 1, 0, 0x80, 5, 4, 3, 0x80, 8, 7, 6, 0x80, 11, 10, 9, 0x80])
private const WEBP_ENCODE_RGB_TO_RGBA      = cast(Math.Simd.U8x16, [0_u8, 1, 2, 0x80, 3, 4, 5, 0x80, 6, 7, 8, 0x80, 9, 10, 11, 0x80])
private const WEBP_ENCODE_BGRA_TO_RGBA     = cast(Math.Simd.U8x16, [2_u8, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15])
private const WEBP_ENCODE_COST_WINDOWS     = 32_u32
private const WEBP_ENCODE_COST_WINDOW_SIZE = 32_u32

#[Swag.Inline]
private func readRawSample!{Bgr: bool, Alpha: bool, Gray: bool = false}(source: [*] const u8)->u32
{
    #static if Gray
    {
        let alpha = Alpha ? source[1] : 0xFF
        return cast(u32, source[0]) * 0x010101 | (cast(u32, alpha) << 24)
    }
    else
    {
        const Red  = Bgr ? 2 : 0
        const Blue = Bgr ? 0 : 2
        let alpha = Alpha ? source[3] : 0xFF
        return cast(u32, source[Red]) |
               (cast(u32, source[1]) << 8) |
               (cast(u32, source[Blue]) << 16) |
               (cast(u32, alpha) << 24)
    }
}

private struct EncodeRawSampler!{Bgr: bool, Alpha: bool, Gray: bool = false}
{
    source: [*] const u8
    width, height, stride: u64
}

impl EncodeRawSampler
{
    #[Swag.Inline]
    mtd const readPixel(index: u64)->u32
    {
        let y = index / .width
        let x = index - y * .width
        const Channels = Gray ? (Alpha ? 2 : 1) : (Alpha ? 4 : 3)
        return readRawSample!{Bgr, Alpha, Gray}(.source + (.height - y - 1) * .stride + x * Channels)
    }
}

private struct CompactColorTables
{
    red, green, blue: [256] u32
}

private func buildCompactColorCodes(histogram: *const ([256] u32), table: *[256] u32)->bool
{
    const Leaves = 256_u64
    const Nodes  = 2 * Leaves - 1
    var order: [Leaves] u32
    for symbol in Leaves
    {
        order[symbol] = (((deref histogram)[symbol] + 1) << 8) | cast(u32, symbol)
    }

    Slice.sort(cast([..] u32, order))
    var weights: [Nodes] u32
    for index in Leaves
    {
        weights[index] = order[index] >> 8
    }

    var parent: [Nodes] u16
    var leaf:   u64
    var interior = cast(u64, Leaves)
    for node in Leaves until Nodes
    {
        var total: u32
        for 2
        {
            var child: u64
            if leaf < Leaves and (interior == node or weights[leaf] <= weights[interior])
            {
                child = leaf
                leaf  += 1
            }
            else
            {
                child    = interior
                interior += 1
            }

            total         += weights[child]
            parent[child] = cast(u16, node)
        }

        weights[node] = total
    }

    var lengths: [Nodes] u32
    var counts:  [16] u32
    var at = Nodes - 1
    while at > 0
    {
        at -= 1
        let length = lengths[parent[at]] + 1
        if length > 15
        {
            return false
        }

        lengths[at] = length
        if at < Leaves
        {
            counts[length] += 1
            (deref table)[order[at] & 0xFF] = length
        }
    }

    var next: [16] u32
    for length in 1 until next.count
    {
        next[length] = (next[length - 1] + counts[length - 1]) << 1
    }

    for symbol in Leaves
    {
        let length = (deref table)[symbol]
        let code   = cast(u32, Math.reverse(cast(u16, next[length]))) >> (16 - length)
        (deref table)[symbol] = code | (length << 16)
        next[length] += 1
    }

    return true
}

#[Swag.Inline]
private func compactResidual!{Bgr: bool}(source, previous: [*] const u8, first: bool)->u32
{
    const Red  = Bgr ? 2 : 0
    const Blue = Bgr ? 0 : 2
    var red, green, blue: u8
    if first
    {
        red   = source[Red]
        green = source[1]
        blue  = source[Blue]
    }
    else
    {
        red   = source[Red] - #wrap previous[Red]
        green = source[1] - #wrap previous[1]
        blue  = source[Blue] - #wrap previous[Blue]
    }

    return cast(u32, red - #wrap green) | (cast(u32, green) << 8) | (cast(u32, blue) << 16)
}

#[Swag.Inline]
private func writeCompactColor(writer: *EncodeBitWriter, sample: u32, codes: *const CompactColorTables)
{
    let green  = codes.green[(sample >> 8) & 0xFF]
    let red    = codes.red[sample & 0xFF]
    let blue   = codes.blue[sample >> 16]
    let redAt  = green >> 16
    let blueAt = redAt + (red >> 16)
    let value  = cast(u64, green & 0xFFFF) |
                 (cast(u64, red & 0xFFFF) << redAt) |
                 (cast(u64, blue & 0xFFFF) << blueAt)
    writer.writeField!{true}(value, blueAt + (blue >> 16))
}

// Chooses the bitstream written by the WebP encoder.
public enum Compression
{
    Lossless     // VP8L with exact pixels.
    Lossy        // Intra-only VP8 with 4:2:0 chroma and exact alpha.
}

// Configures WebP compression.
//
// These options apply to [[Pixel.Image.encodeToBytes]] and [[Pixel.Image.save]]
// when the filename extension is `.webp`. RGB8, BGR8, RGBA8, BGRA8, Gray8 and
// GrayAlpha8 are supported. VP8 supports images up to 16383 pixels per dimension.
// VP8L supports images up to 16384 pixels per dimension.
public struct EncodeOptions
{
    public compression             = Compression.Lossless     // Bitstream selection.
    public quality                 = 75_u8     // Lossy quality in `[0, 100]`. Higher values preserve more detail.
    public compactLossless         = false     // Try smaller RGB8/BGR8 VP8L output at additional encode and decode cost.
    public compactLossy            = false     // Try smaller VP8 output at extra encode time; decoded pixels stay the same.
    public adaptiveLossyPrediction = false     // Try all ten VP8 4x4 luma predictors; keep smaller output. Slower; decoded pixels may differ from default.
}

// Encodes WebP images in a RIFF container.
internal struct Encoder {}

impl Encoder
{
    func writeU32(destination: [*] u8, value: u32)
    {
        destination[0] = cast(u8, (value & 0xFF))
        destination[1] = cast(u8, ((value >> 8) & 0xFF))
        destination[2] = cast(u8, ((value >> 16) & 0xFF))
        destination[3] = cast(u8, (value >> 24))
    }

    func writeU24(destination: [*] u8, value: u32)
    {
        destination[0] = cast(u8, value & 0xFF)
        destination[1] = cast(u8, (value >> 8) & 0xFF)
        destination[2] = cast(u8, value >> 16)
    }

    func findMetadata(image: *const Image, tag: string, signature: u32)->maybe *const ImageMetadata
    {
        for index in image.metadata.count
        {
            let record = ref image.metadata[index]
            if record.signature == signature and record.isTag(tag) and record.value.count
            {
                return cast(*const ImageMetadata, record)
            }
        }

        return null
    }

    func metadataChunkSize(metadata: maybe *const ImageMetadata)->u64
    {
        if metadata
        {
            return riffChunkSize(metadata.value.count)
        }

        return 0
    }

    func writeMetadataChunk(destination: [*] u8, chunk: u32, metadata: *const ImageMetadata)->u64
    {
        let data = writeRiffChunkHeader(destination, chunk, metadata.value.count)
        Memory.copy(data, metadata.value.storage(), metadata.value.count)
        return riffChunkSize(metadata.value.count)
    }

    func writeVp8xChunk(destination: [*] u8, image: *const Image, flags: u8)
    {
        let header = writeRiffChunkHeader(destination, WEBP_FOURCC_VP8X, 10)
        header[0] = flags
        header[1] = 0
        header[2] = 0
        header[3] = 0
        let widthMinusOne  = cast(u32, image.width - 1)
        let heightMinusOne = cast(u32, image.height - 1)
        writeU24(header + 4, widthMinusOne)
        writeU24(header + 7, heightMinusOne)
    }

    func writeMetadataChunks(result: *ConcatBuffer, encoded: *ConcatBuffer, image: *const Image, icc, exif, xmp: maybe *const ImageMetadata) fail
    {
        let bytes = unwrap encoded.toSlice()
        Swag.assert(bytes.count >= 20 and
                    readU32(bytes.buffer) == WEBP_FOURCC_RIFF and
                    readU32(bytes.buffer + 8) == WEBP_FOURCC_WEBP)

        let hasVp8x        = readU32(bytes.buffer + 12) == WEBP_FOURCC_VP8X
        let firstChunkSize = hasVp8x ? riffChunkSize(readU32(bytes.buffer + 16)) : 0_u64
        if firstChunkSize > bytes.count - 12
        {
            fail InvalidFormatError{"WebP encoder produced a truncated extended header"}
        }

        if icc and icc.value.count > Swag.U32.Max - 4
        {
            fail UnsupportedFormatError{"WebP ICC profile does not fit in RIFF"}
        }

        let iccChunkSize   = metadataChunkSize(icc)
        let exifChunkSize  = metadataChunkSize(exif)
        let xmpChunkSize   = metadataChunkSize(xmp)
        let imageChunkSize = bytes.count - 12 - firstChunkSize
        var chunkBytes     = firstChunkSize + imageChunkSize + iccChunkSize + exifChunkSize + xmpChunkSize
        if not hasVp8x
        {
            chunkBytes += riffChunkSize(10)
        }

        let output = try reserveRiff(result, chunkBytes)
        var featureFlags: u8
        if icc
        {
            featureFlags |= WEBP_FEATURE_ICC
        }

        if exif
        {
            featureFlags |= WEBP_FEATURE_EXIF
        }

        if xmp
        {
            featureFlags |= WEBP_FEATURE_XMP
        }

        var cursor: [*] u8
        if hasVp8x
        {
            Memory.copy(output, bytes.buffer + 12, firstChunkSize)
            output[8] |= featureFlags
            cursor    = output + firstChunkSize
        }
        else
        {
            var flags = featureFlags
            if readU32(bytes.buffer + 12) == WEBP_FOURCC_VP8L and
               bytes.count > 24 and
               (bytes[24] & WEBP_FEATURE_ALPHA) != 0
            {
                flags |= WEBP_FEATURE_ALPHA
            }

            writeVp8xChunk(output, image, flags)
            cursor = output + riffChunkSize(10)
        }

        if icc
        {
            cursor += writeMetadataChunk(cursor, WEBP_FOURCC_ICCP, icc)
        }

        let imageChunks = hasVp8x ? bytes.buffer + 12 + firstChunkSize : bytes.buffer + 12
        Memory.copy(cursor, imageChunks, imageChunkSize)
        cursor += imageChunkSize

        if exif
        {
            cursor += writeMetadataChunk(cursor, WEBP_FOURCC_EXIF, exif)
        }

        if xmp
        {
            cursor += writeMetadataChunk(cursor, WEBP_FOURCC_XMP, xmp)
        }
    }

    func riffChunkSize(payloadSize: u64)->u64 => 8 + payloadSize + (payloadSize & 1)

    func reserveRiff(result: *ConcatBuffer, chunkBytes: u64)->[*] u8 fail
    {
        if chunkBytes > Swag.U32.Max - 4
        {
            fail UnsupportedFormatError{"WebP encoded data does not fit in RIFF"}
        }

        // Write one bucket so encodeToBytes can transfer its storage.
        let destination = result.reserveInPlace(12 + chunkBytes)
        writeU32(destination, WEBP_FOURCC_RIFF)
        writeU32(destination + 4, cast(u32, (4 + chunkBytes)))
        writeU32(destination + 8, WEBP_FOURCC_WEBP)
        return destination + 12
    }

    func writeRiffChunkHeader(destination: [*] u8, chunk: u32, payloadSize: u64)->[*] u8
    {
        writeU32(destination, chunk)
        writeU32(destination + 4, cast(u32, payloadSize))
        if payloadSize & 1
        {
            destination[8 + payloadSize] = 0
        }

        return destination + 8
    }

    func reserveRiffChunk(result: *ConcatBuffer, chunk: u32, payloadSize: u64)->[*] u8 fail
    {
        let destination = try reserveRiff(result, riffChunkSize(payloadSize))
        return writeRiffChunkHeader(destination, chunk, payloadSize)
    }

    func packRow!{BGR: bool, ALPHA: bool}(destination: [*] u32, source: [*] const u8, width: s32)
    {
        using Math.Simd

        #static if ALPHA and not BGR
        {
            Memory.copy(destination, source, cast(u64, width) * 4)
        }
        else
        {
            const Channels    = ALPHA ? 4 : 3
            const VectorWidth = ALPHA ? 4 : 6
            const R           = BGR ? 2 : 0
            const B           = BGR ? 0 : 2

            // Three-byte pixels need six input pixels before a sixteen-byte load.
            const Reorder = ALPHA ? WEBP_ENCODE_BGRA_TO_RGBA : (BGR ? WEBP_ENCODE_BGR_TO_RGBA : WEBP_ENCODE_RGB_TO_RGBA)
            var x: s32
            while width - x >= VectorWidth
            {
                var rgba = cast #bit(U32x4, shuffle(load(source + x * Channels), Reorder))
                #static if not ALPHA
                {
                    rgba |= splat(0xFF000000_u32)
                }

                store(destination + x, rgba)
                x += 4
            }

            for i in x until width
            {
                let pixel = source + i * Channels
                let alpha = ALPHA ? pixel[3] : 0xFF
                destination[i] = cast(u32, pixel[R]) | (cast(u32, pixel[1]) << 8) |
                                 (cast(u32, pixel[B]) << 16) | (cast(u32, alpha) << 24)
            }
        }
    }

    func packGrayRow!{Alpha: bool}(destination: [*] u32, source: [*] const u8, width: s32)
    {
        using Math.Simd

        const PixelBytes      = Alpha ? 2 : 1
        const VectorWidth     = Alpha ? 8 : 16
        const GrayAlphaToRgba = cast(U8x16, [0_u8, 0, 0, 1, 2, 2, 2, 3, 4, 4, 4, 5, 6, 6, 6, 7])
        const GrayToRgba      = cast(U8x16, [0_u8, 0, 0, 0x80, 1, 1, 1, 0x80, 2, 2, 2, 0x80, 3, 3, 3, 0x80])
        var x: s32
        while width - x >= VectorWidth
        {
            let values = load(source + x * PixelBytes)
            #static if Alpha
            {
                store(destination + x, cast #bit(U32x4, shuffle(values, GrayAlphaToRgba)))
                store(destination + x + 4, cast #bit(U32x4, shuffle(values, GrayAlphaToRgba + splat(8_u8))))
            }
            else
            {
                let opaque = splat(0xFF000000_u32)
                store(destination + x, cast #bit(U32x4, shuffle(values, GrayToRgba)) | opaque)
                store(destination + x + 4, cast #bit(U32x4, shuffle(values, GrayToRgba + splat(4_u8))) | opaque)
                store(destination + x + 8, cast #bit(U32x4, shuffle(values, GrayToRgba + splat(8_u8))) | opaque)
                store(destination + x + 12, cast #bit(U32x4, shuffle(values, GrayToRgba + splat(12_u8))) | opaque)
            }

            x += VectorWidth
        }

        for column in x until width
        {
            let input = source + column * PixelBytes
            let alpha = Alpha ? input[1] : 0xFF
            destination[column] = cast(u32, input[0]) * 0x010101 | (cast(u32, alpha) << 24)
        }
    }

    func packPredictedGrayRow!{Alpha: bool}(destination: [*] u32, source, top: [*] const u8, width: s32)
    {
        using Math.Simd

        const PixelBytes  = Alpha ? 2 : 1
        const VectorWidth = Alpha ? 8 : 16
        const GrayGreen   = cast(U8x16, [0x80_u8, 0, 0x80, 0x80, 0x80, 1, 0x80, 0x80,
                                         0x80, 2, 0x80, 0x80, 0x80, 3, 0x80, 0x80])
        const GrayAlpha = cast(U8x16, [0x80_u8, 0, 0x80, 1, 0x80, 2, 0x80, 3,
                                       0x80, 4, 0x80, 5, 0x80, 6, 0x80, 7])
        var x: s32
        while width - x >= VectorWidth
        {
            let offset   = x * PixelBytes
            let residual = load(source + offset) - load(top + offset)
            #static if Alpha
            {
                store(destination + x, cast #bit(U32x4, shuffle(residual, GrayAlpha)))
                store(destination + x + 4, cast #bit(U32x4, shuffle(residual, GrayAlpha + splat(8_u8))))
            }
            else
            {
                store(destination + x, cast #bit(U32x4, shuffle(residual, GrayGreen)))
                store(destination + x + 4, cast #bit(U32x4, shuffle(residual, GrayGreen + splat(4_u8))))
                store(destination + x + 8, cast #bit(U32x4, shuffle(residual, GrayGreen + splat(8_u8))))
                store(destination + x + 12, cast #bit(U32x4, shuffle(residual, GrayGreen + splat(12_u8))))
            }

            x += VectorWidth
        }

        for column in x until width
        {
            let offset = column * PixelBytes
            let green  = source[offset] - #wrap top[offset]
            let alpha  = Alpha ? (source[offset + 1] - #wrap top[offset + 1]) : 0
            destination[column] = (cast(u32, green) << 8) | (cast(u32, alpha) << 24)
        }
    }

    func packCompactGrayRows(rows: *const EncodePackRows!{u8}, first, last: s32)
    {
        using Math.Simd

        let width = cast(u64, rows.width)
        for y in first until last
        {
            let input  = rows.source + cast(u64, (rows.height - y - 1)) * cast(u64, rows.stride)
            let top    = input + rows.stride
            let output = cast([*] u8, rows.destination) + cast(u64, y) * width
            var byteIndex: u64
            while byteIndex + 16 <= width
            {
                store(output + byteIndex, load(input + byteIndex) - load(top + byteIndex))
                byteIndex += 16
            }

            for at in byteIndex until width
            {
                output[at] = input[at] - #wrap top[at]
            }
        }
    }

    func predictFirstCompactGrayRow(rows: *const EncodePackRows!{u8})
    {
        let input  = rows.source + cast(u64, (rows.height - 1)) * cast(u64, rows.stride)
        let output = rows.destination
        output[0] = input[0]
        for at in 1 until rows.width
        {
            output[at] = input[at] - #wrap input[at - 1]
        }
    }

    func packPixelRows!{Predict: bool, Pixel}(rows: *const EncodePackRows!{Pixel}, first, last: s32)
    {
        #static if Pixel == u8
        {
            packCompactGrayRows(rows, first, last)
        }
        else
        {
            #static if Predict
            {
                let ordinaryEnd = last
            }
            else
            {
                let ordinaryEnd = Math.max(first, Math.min(last, rows.ordinaryRows))
            }

            for y in first until ordinaryEnd
            {
                let input  = rows.source + cast(u64, (rows.height - y - 1)) * cast(u64, rows.stride)
                let output = rows.destination + cast(u64, y) * cast(u64, rows.width)
                #static if Predict
                {
                    let top = input + rows.stride
                    switch rows.format
                    {
                    case .RGB8:       packPredictedRow!{false, false}(output, input, top, rows.width)
                    case .BGR8:       packPredictedRow!{true, false}(output, input, top, rows.width)
                    case .RGBA8:      packPredictedRow!{false, true}(output, input, top, rows.width)
                    case .BGRA8:      packPredictedRow!{true, true}(output, input, top, rows.width)
                    case .Gray8:      packPredictedGrayRow!{false}(output, input, top, rows.width)
                    case .GrayAlpha8: packPredictedGrayRow!{true}(output, input, top, rows.width)
                    default:          unreachable
                    }
                }
                else
                {
                    switch rows.format
                    {
                    case .RGB8:       packRow!{false, false}(output, input, rows.width)
                    case .BGR8:       packRow!{true, false}(output, input, rows.width)
                    case .RGBA8:      packRow!{false, true}(output, input, rows.width)
                    case .BGRA8:      packRow!{true, true}(output, input, rows.width)
                    case .Gray8:      packGrayRow!{false}(output, input, rows.width)
                    case .GrayAlpha8: packGrayRow!{true}(output, input, rows.width)
                    default:          unreachable
                    }
                }
            }

            #static if not Predict
            {
                if ordinaryEnd < last
                {
                    using Math.Simd

                    let rowWidth = cast(u64, rows.width)
                    let output   = rows.destination + cast(u64, ordinaryEnd) * rowWidth
                    let count    = cast(u64, (last - ordinaryEnd)) * rowWidth
                    let color    = splat(rows.solidColor)
                    var x: u64
                    while count - x >= 4
                    {
                        store(output + x, color)
                        x += 4
                    }

                    for at in x until count
                    {
                        output[at] = rows.solidColor
                    }
                }
            }
        }
    }

    func packPixels!{Pixel, Predict: bool = false}(image: Image, pixels: *Array!{Pixel}, solidRows: s32 = 0, solidColor: u32 = 0)
    {
        let count = cast(u64, image.width) * cast(u64, image.height)
        pixels.grow(count)
        pixels.count = count
        let rows = EncodePackRows!{Pixel}{cast([*] const u8, image.pixels.storage()), cast([*] Pixel, pixels.storage()),
                                          image.width, image.height, image.rowStride, image.pixelFormat, image.height - solidRows, solidColor}
        #static if Pixel == u8
        {
            const FirstRow = 1
            predictFirstCompactGrayRow(ref rows)
        }
        else if Predict
        {
            const FirstRow = 1
            packPixelRows!{false, Pixel}(ref rows, 0, FirstRow)
            predictFirstRow(rows.destination, rows.width)
        }
        else
        {
            const FirstRow = 0
        }

        var partitions = 1_u32
        if count >= 6_000_000
        {
            let allocator = Swag.getContext().allocator
            let allocatorType: typeinfo = Swag.Allocator
            if allocator and Swag.kindOf(allocator) == allocatorType
            {
                partitions = Math.min(4_u32, Swag.workerCount())
            }
        }

        if partitions < 3
        {
            packPixelRows!{Predict, Pixel}(ref rows, FirstRow, image.height)
            return
        }

        let rowCount = cast(u32, rows.height - FirstRow)
        var tasks: Swag.TaskGroup
        for partition in partitions
        {
            let first = FirstRow + cast(s32, rowCount * partition / partitions)
            let last  = FirstRow + cast(s32, rowCount * (partition + 1) / partitions)
            let pack  = func|rows, first, last|()
            {
                packPixelRows!{Predict, Pixel}(ref rows, first, last)
            }

            if partition + 1 == partitions
            {
                pack()
            }
            else
            {
                tasks.spawn(pack)
            }
        }

        tasks.wait()
    }

    func collectChannels(pixels: [..] const u32, hasAlphaChannel: bool, channels: *EncodeChannels)->bool
    {
        using Math.Simd

        if not hasAlphaChannel
        {
            channels.alpha.values[0] = 0xFF
            channels.alpha.count     = 1
        }

        var previous: u32
        var index:    u64
        while index < pixels.count
        {
            let pixel = pixels[index]
            index += 1
            if index > 1 and pixel == previous
            {
                continue
            }

            previous = pixel

            if channels.red.count < 3
            {
                channels.red.add(cast(u8, (pixel & 0xFF)))
            }

            if channels.blue.count < 3
            {
                channels.blue.add(cast(u8, ((pixel >> 16) & 0xFF)))
            }

            if hasAlphaChannel and channels.alpha.count < 3
            {
                channels.alpha.add(cast(u8, (pixel >> 24)))
            }

            if channels.red.count == 3 and channels.blue.count == 3
            {
                if not hasAlphaChannel or channels.alpha.count == 3
                {
                    break
                }

                // Once RGB use full trees, only new alpha values can change the result.
                let mask   = splat(0xFF000000_u32)
                let first  = splat(cast(u32, channels.alpha.values[0]) << 24)
                let second = channels.alpha.count == 2 ? splat(cast(u32, channels.alpha.values[1]) << 24) : first
                while pixels.count - index >= 4
                {
                    let values = load(pixels.buffer + index) & mask
                    if not allTrue((values == first) | (values == second))
                    {
                        break
                    }

                    index += 4
                }
            }
        }

        return channels.alpha.count > 1 or channels.alpha.values[0] != 0xFF
    }

    func writeComplexTreeHeader(writer: *EncodeBitWriter, includeNine: bool)
    {
        writer.writeBits(0, 1)
        let codeCount = includeNine ? 13_u32 : 12_u32
        writer.writeBits(codeCount - 4, 4)
        for i in codeCount
        {
            let symbol = WEBP_ENCODE_CODE_LENGTH_ORDER[i]
            let length = symbol == 8 or (includeNine and symbol == 9) ? 1_u32 : 0_u32
            writer.writeBits(length, 3)
        }

        writer.writeBits(0, 1)
    }

    func writeGreenTree(writer: *EncodeBitWriter)
    {
        writeComplexTreeHeader(writer, true)
        for WEBP_ENCODE_GREEN_SHORT_SYMBOLS
        {
            writer.writeHuffman(0, 1)
        }

        var symbol = WEBP_ENCODE_GREEN_SHORT_SYMBOLS
        while symbol < LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES
        {
            writer.writeHuffman(1, 1)
            symbol += 1
        }
    }

    func writeSimpleTree(writer: *EncodeBitWriter, channel: EncodeChannel)
    {
        writer.writeBits(1, 1)
        writer.writeBits(channel.count - 1, 1)
        let firstIsLong = channel.values[0] > 1
        writer.writeBits(firstIsLong ? 1 : 0, 1)
        writer.writeBits(channel.values[0], firstIsLong ? 8 : 1)
        if channel.count == 2
        {
            writer.writeBits(channel.values[1], 8)
        }
    }

    func writeByteTree(writer: *EncodeBitWriter, channel: EncodeChannel)
    {
        if channel.count <= 2
        {
            writeSimpleTree(writer, channel)
            return
        }

        writeComplexTreeHeader(writer, false)
    }

    func writeDistanceTree(writer: *EncodeBitWriter)
    {
        var channel: EncodeChannel
        channel.values[0] = 1
        channel.count     = 1
        writeSimpleTree(writer, channel)
    }

    func writeGreenSymbol(writer: *EncodeBitWriter, symbol: u32)
    {
        let code = WEBP_ENCODE_GREEN_CODES[symbol]
        writer.writeBits(code & 0x1FF, cast(u32, code >> 9))
    }

    func prepareChannel(codes: *[256] u32, channel: EncodeChannel, shift: u32)->u32
    {
        if channel.count == 1
        {
            return shift
        }

        if channel.count == 2
        {
            (deref codes)[channel.values[1]] = 1_u32 << shift
            return shift + 1
        }

        for symbol in 256
        {
            (deref codes)[symbol] = cast(u32, Math.reverse(cast(u8, symbol))) << shift
        }

        return shift + 8
    }

    #[Swag.Inline]
    func encodeRun(length: u32)->EncodeRun
    {
        Swag.assert(length >= 1 and length <= 4096)
        let value = length - 1
        if length <= 4
        {
            return {LOSSLESS_LITERAL_CODES + value, 0, 0}
        }

        let high   = 31 - Math.leadingZeros(value)
        let width  = high - 1
        let symbol = 2 * high + ((value >> width) & 1)
        return {LOSSLESS_LITERAL_CODES + symbol, value & ((1_u32 << width) - 1), width}
    }

    #[Swag.Inline]
    func writeLength!{Residual: bool, RowMatch: bool = false, AlwaysWrite: bool = false}(writer: *EncodeBitWriter, length: u32, above: bool = false)
    {
        let run = encodeRun(length)
        #static if Residual
        {
            let code      = WEBP_ENCODE_RESIDUAL_GREEN_CODES[run.symbol]
            let bits      = code & 0xFFFF
            let codeWidth = code >> 16
        }
        else
        {
            let code      = cast(u32, WEBP_ENCODE_GREEN_CODES[run.symbol])
            let bits      = code & 0x1FF
            let codeWidth = code >> 9
        }

        let width  = codeWidth + run.width
        let prefix = bits | (run.extra << codeWidth)
        #static if RowMatch
        {
            writer.writeField(prefix | (cast(u32, not above) << width), width + 1)
        }
        else
        {
            discard above
            writer.writeField!{AlwaysWrite}(prefix, width)
        }
    }

    #[Swag.Inline]
    func repeatedPixelCount!{Pixel}(data: [*] const Pixel, color: Pixel, limit: u32)->u32
    {
        using Math.Simd

        var length = 1_u32
        #static if Pixel == u8
        {
            if limit >= 5
            {
                // Most runs stop in the first few samples. Check four packed
                // bytes before broadcasting to the full SIMD register.
                let different = cast([*] const u32, data + 1)[0] ^ (cast(u32, color) * 0x01010101)
                if different
                {
                    return 1 + (Math.trailingZeros(different) >> 3)
                }

                length = 5
            }
        }

        const Lanes = 16_u32 / #sizeof(Pixel)
        let repeated = splat(color)
        while limit - length >= Lanes
        {
            let different = bitmask(load(data + length) == repeated) ^ ((1_u32 << Lanes) - 1)
            if different
            {
                return length + Math.trailingZeros(different)
            }

            length += Lanes
        }

        while length < limit and data[length] == color
        {
            length += 1
        }

        return length
    }

    #[Swag.Inline]
    func repeatedPixelMatch(data: [*] const u32, index: u64, limit: u32, width: u64)->EncodePixelMatch
    {
        using Math.Simd

        let runStart = data + index
        var candidate: EncodePixelMatch
        if index and runStart[0] == data[index - 1]
        {
            candidate.length = repeatedPixelCount!{u32}(runStart, runStart[0], limit)
        }

        if index < width or limit < 2 or candidate.length == limit
        {
            return candidate
        }

        let aboveStart = runStart - width
        if runStart[0] != aboveStart[0] or runStart[1] != aboveStart[1]
        {
            return candidate
        }

        var length = 2_u32
        while limit - length >= 4
        {
            let different = bitmask(load(runStart + length) == load(aboveStart + length)) ^ 0xF
            if different
            {
                length += Math.trailingZeros(different)
                return length > candidate.length ? EncodePixelMatch{length, true} : candidate
            }

            length += 4
        }

        while length < limit and runStart[length] == aboveStart[length]
        {
            length += 1
        }

        return length > candidate.length ? EncodePixelMatch{length, true} : candidate
    }

    #[Swag.Inline]
    func writeRawColorQuad!{Channels: u32}(writer: *EncodeBitWriter, samples: [*] const u32)->bool
    {
        using Math.Simd

        let pixels = load(samples)
        if not allTrue((pixels & splat(0xFF00_u32)) < splat(WEBP_ENCODE_GREEN_SHORT_SYMBOLS << 8)) or
           bitmask(pixels == load(samples - 1))
        {
            return false
        }

        // The short green code and each stored color channel use eight bits.
        const RGBOrder  = cast(U8x16, [1_u8, 0, 2, 5, 4, 6, 9, 8, 10, 13, 12, 14, 0x80, 0x80, 0x80, 0x80])
        const RGBAOrder = cast(U8x16, [1_u8, 0, 2, 3, 5, 4, 6, 7, 9, 8, 10, 11, 13, 12, 14, 15])
        const Order     = Channels == 3 ? RGBOrder : RGBAOrder
        let bytes = Math.reverse(cast #bit(U8x16, pixels))
        let words = cast #bit(U64x2, shuffle(bytes, Order))

        let offset = writer.bytes.count
        if offset + 16 > writer.bytes.capacity
        {
            writer.bytes.grow(offset + 16)
        }

        // Whole bytes preserve the bit offset. Carry the remaining bits to the next write.
        let destination = cast([*] u64, writer.bytes.storage() + offset)
        let shift       = writer.bitCount
        if shift
        {
            destination[0] = writer.bits | (words[0] << shift)
            destination[1] = (words[0] >> (64 - shift)) | (words[1] << shift)
            writer.bits    = words[1] >> ((4 * Channels - 8) * 8 - shift)
        }
        else
        {
            store(destination, words)
        }

        writer.bytes.count = offset + 4 * Channels
        return true
    }

    func writePixels!{RESIDUAL: bool, ROWS: bool, Pixel, ALPHA: bool = false, GRAY: bool = false, NarrowChroma: bool = false, DirectChannels: u32 = 0}(writer: *EncodeBitWriter, pixels: [..] const Pixel, channels: EncodeChannels, rowWidth: u32 = 0, predictedAlphaCodes: maybe [*] const u32 = null)
    {
        #static if not RESIDUAL
        {
            var redCodes, blueCodes, alphaCodes: [256] u32
            let blueShift  = prepareChannel(ref redCodes, channels.red, 0)
            let alphaShift = prepareChannel(ref blueCodes, channels.blue, blueShift)
            let colorWidth = prepareChannel(ref alphaCodes, channels.alpha, alphaShift)
        }

        #static if ALPHA
        {
            let alphaTable = unwrap predictedAlphaCodes
        }
        else
        {
            discard predictedAlphaCodes
        }

        let data = pixels.buffer
        #static if not ROWS
        {
            // The first pixel has no previous pixel to match.
            var previous = ~data[0]
        }

        var index: u64
        while index < pixels.count
        {
            #static if DirectChannels
            {
                if index and
                   pixels.count - index >= 4 and
                   writeRawColorQuad!{DirectChannels}(writer, data + index)
                {
                    previous = data[index + 3]
                    index    += 4
                    continue
                }
            }

            let value = data[index]
            let pixel = cast(u32, value)
            #static if ROWS
            {
                let limit = cast(u32, Math.min(4096_u64, pixels.count - index))
                let match = repeatedPixelMatch(data, index, limit, rowWidth)
                if match.length
                {
                    writeLength!{false, true}(writer, match.length, match.above)
                    index += match.length
                    continue
                }
            }
            else
            {
                if value == previous
                {
                    let limit  = cast(u32, Math.min(4096_u64, pixels.count - index))
                    let length = repeatedPixelCount!{Pixel}(data + index, previous, limit)
                    writeLength!{RESIDUAL, false, GRAY or NarrowChroma}(writer, length)
                    index += length
                    continue
                }

                previous = value
            }

            let red = cast(u8, (pixel & 0xFF))
            const GreenShift = Pixel == u32 ? 8 : 0
            let green = cast(u8, ((pixel >> GreenShift) & 0xFF))
            let blue  = cast(u8, ((pixel >> 16) & 0xFF))
            let alpha = cast(u8, (pixel >> 24))
            #static if RESIDUAL
            {
                discard red
                #static if GRAY
                {
                    discard blue
                    let greenCode = WEBP_ENCODE_RESIDUAL_GREEN_CODES[green]
                    let greenRed  = (greenCode & 0xFFFF) | ((greenCode >> 16) << WEBP_ENCODE_RESIDUAL_PAIR_BITS)
                    const blueCode = 0_u32
                }
                else if NarrowChroma
                {
                    discard green
                    let greenRed = WEBP_ENCODE_NARROW_GREEN_RED_CODES[pixel & 0xFFFF]
                    let blueCode = WEBP_ENCODE_NARROW_CHROMA_CODES[blue]
                }
                else
                {
                    discard green
                    let greenRed = WEBP_ENCODE_RESIDUAL_GREEN_RED_CODES[pixel & 0xFFFF]
                    let blueCode = WEBP_ENCODE_RESIDUAL_COLOR_CODES[blue]
                }

                #static if ALPHA
                {
                    let alphaCode = alphaTable[alpha]
                }
                else
                {
                    discard alpha
                    const alphaCode = 0_u32
                }

                let blueShift  = greenRed >> WEBP_ENCODE_RESIDUAL_PAIR_BITS
                let alphaShift = blueShift + (blueCode >> 16)
                let bits       = cast(u64, greenRed & ((1 << WEBP_ENCODE_RESIDUAL_PAIR_BITS) - 1)) |
                                 (cast(u64, blueCode & 0xFFFF) << blueShift) |
                                 (cast(u64, alphaCode & 0xFFFF) << alphaShift)
                writer.writeField!{GRAY or NarrowChroma}(bits, alphaShift + (alphaCode >> 16))
            }
            else
            {
                let greenCode  = WEBP_ENCODE_GREEN_CODES[green]
                let greenWidth = cast(u32, greenCode >> 9)
                let colorCode  = redCodes[red] | blueCodes[blue] | alphaCodes[alpha]
                let bits       = cast(u64, greenCode & 0x1FF) | (cast(u64, colorCode) << greenWidth)
                writer.writeField(bits, greenWidth + colorWidth)
            }

            index += 1
        }
    }

    func collectPalette!{Gray: bool = false}(palette: *EncodePalette, pixels: [..] const u32)->bool
    {
        using Math.Simd

        let firstColor = pixels[0]
        let first      = splat(firstColor)
        discard palette.indexOf(firstColor)
        var cursor: u64
        while pixels.count - cursor >= 4 and allTrue(load(pixels.buffer + cursor) == first)
        {
            cursor += 4
        }

        while cursor < pixels.count and pixels[cursor] == firstColor
        {
            cursor += 1
        }

        if cursor == pixels.count
        {
            return true
        }

        var previous = pixels[cursor]
        discard palette.indexOf(previous)
        let second = splat(previous)
        cursor += 1
        while pixels.count - cursor >= 4
        {
            let next = load(pixels.buffer + cursor)
            if not allTrue((next == first) | (next == second))
            {
                break
            }

            cursor += 4
        }

        let firstRed  = firstColor & 0xFF
        let secondRed = previous & 0xFF
        if firstRed != secondRed
        {
            // The extra bit distinguishes an absent entry from a transparent black pixel.
            const Present = 1_u64 << 32
            var byRed: [256] u64
            byRed[firstRed]  = Present | firstColor
            byRed[secondRed] = Present | previous
            while cursor < pixels.count
            {
                let color = pixels[cursor]
                let red   = color & 0xFF
                let key   = Present | color
                let entry = byRed[red]
                if key != entry
                {
                    if entry
                    {
                        break
                    }

                    if palette.indexOf(color) < 0
                    {
                        return false
                    }

                    // Native Gray8 has no possible color outside a full palette.
                    if Gray and palette.count == palette.colors.count
                    {
                        return true
                    }

                    byRed[red] = key
                }

                cursor += 1
            }
        }

        for i in cursor until pixels.count
        {
            let color = pixels[i]
            if color == previous
            {
                continue
            }

            if palette.indexOf(color) < 0
            {
                return false
            }

            previous = color
        }

        return true
    }

    func writeConstantTrees(writer: *EncodeBitWriter, color: u32)
    {
        var channel = EncodeChannel{count: 1}
        for lane in [1, 0, 2, 3]
        {
            channel.values[0] = cast(u8, ((color >> (8 * lane)) & 0xFF))
            writeSimpleTree(writer, channel)
        }

        writeDistanceTree(writer)

        // Single-symbol trees can fill the image without any literal bits.
    }

    func writeColorImage(writer: *EncodeBitWriter, pixels: Array!{u32}, channels: EncodeChannels, topLevel: bool, rowWidth: u32 = 0)
    {
        writer.writeBits(0, 1)     // Color cache.
        if topLevel
        {
            writer.writeBits(0, 1)     // Huffman group map.
        }

        writeGreenTree(writer)
        writeByteTree(writer, channels.red)
        writeByteTree(writer, channels.blue)
        writeByteTree(writer, channels.alpha)
        if rowWidth
        {
            // The two plane codes refer to the pixels above and to the left.
            writeSimpleTree(writer, EncodeChannel{values: [0, 1], count: 2})
            writePixels!{false, true, u32}(writer, pixels.toSlice(), channels, rowWidth)
        }
        else
        {
            writeDistanceTree(writer)
            if topLevel and pixels.count >= 4096 and channels.red.count > 2 and channels.blue.count > 2
            {
                if channels.alpha.count == 1
                {
                    writePixels!{false, false, u32, false, false, false, 3}(writer, pixels.toSlice(), channels)
                    return
                }

                if channels.alpha.count > 2
                {
                    writePixels!{false, false, u32, false, false, false, 4}(writer, pixels.toSlice(), channels)
                    return
                }
            }

            writePixels!{false, false, u32}(writer, pixels.toSlice(), channels)
        }
    }

    #[Swag.Inline]
    func predictedResidual(pixel, prediction: Math.Simd.U8x16)->Math.Simd.U8x16
    {
        using Math.Simd

        const Green = cast(U8x16, [1_u8, 0x80, 1, 0x80, 5, 0x80, 5, 0x80, 9, 0x80, 9, 0x80, 13, 0x80, 13, 0x80])
        let difference = pixel - prediction
        return difference - shuffle(difference, Green)
    }

    #[Swag.Inline]
    func predictedPixel(pixel, prediction: u32)->u32
    {
        using Math.Simd

        let residual = predictedResidual(cast #bit(U8x16, splat(pixel)), cast #bit(U8x16, splat(prediction)))
        return cast #bit(U32x4, residual)[0]
    }

    func applyVerticalPrediction(pixels: [*] u32, width, height: s32)
    {
        using Math.Simd

        // Work upwards so that the previous row still holds original pixels.
        var y = height - 1
        while y > 0
        {
            let row = pixels + cast(u64, y) * cast(u64, width)
            let top = row - width
            var x: s32
            while width - x >= 4
            {
                let pixel      = cast #bit(U8x16, load(row + x))
                let prediction = cast #bit(U8x16, load(top + x))
                store(row + x, cast #bit(U32x4, predictedResidual(pixel, prediction)))
                x += 4
            }

            for column in x until width
            {
                row[column] = predictedPixel(row[column], top[column])
            }

            y -= 1
        }

        predictFirstRow(pixels, width)
    }

    func predictFirstRow(pixels: [*] u32, width: s32)
    {
        // VP8L predicts the very first pixel from opaque black and the
        // remainder of the first row from the pixel to the left.
        var x = width - 1
        while x > 0
        {
            pixels[x] = predictedPixel(pixels[x], pixels[x - 1])
            x         -= 1
        }

        pixels[0] = predictedPixel(pixels[0], 0xFF000000)
    }

    func applyHorizontalPrediction(pixels: [*] u32, width, height: s32)
    {
        using Math.Simd

        // Process each row from the right so its left neighbor is unchanged.
        // The first column still uses the original row above.
        var y = height - 1
        while y > 0
        {
            let row = pixels + cast(u64, y) * cast(u64, width)
            let top = row - width
            var x   = width
            while x >= 5
            {
                x -= 4
                let pixel = cast #bit(U8x16, load(row + x))
                let left  = cast #bit(U8x16, load(row + x - 1))
                store(row + x, cast #bit(U32x4, predictedResidual(pixel, left)))
            }

            while x > 1
            {
                x      -= 1
                row[x] = predictedPixel(row[x], row[x - 1])
            }

            row[0] = predictedPixel(row[0], top[0])
            y      -= 1
        }

        predictFirstRow(pixels, width)
    }

    #[Swag.Inline]
    func channelWidth(channel: EncodeChannel)->u32
    {
        return channel.count < 3 ? channel.count - 1 : 8
    }

    #[Swag.Inline]
    func repeatCost!{RESIDUAL: bool}(length: u32)->u32
    {
        if length == 0
        {
            return 0
        }

        let run = encodeRun(length)
        #static if RESIDUAL
        {
            return (WEBP_ENCODE_RESIDUAL_GREEN_CODES[run.symbol] >> 16) + run.width
        }
        else
        {
            return cast(u32, WEBP_ENCODE_GREEN_CODES[run.symbol] >> 9) + run.width
        }
    }

    // Use the ordinary predictor's sample positions and bit costs directly on byte rows.
    #[Swag.Inline]
    func estimateColorCosts!{Sampler}(source: Sampler, count, stride: u64, rawColors: u32, hasAlpha: bool)->{raw: u32, predicted: u32}
    {
        let step = (count - stride - WEBP_ENCODE_COST_WINDOW_SIZE - 1) / WEBP_ENCODE_COST_WINDOWS
        var rawCost, predictedCost: u32
        for window in WEBP_ENCODE_COST_WINDOWS
        {
            let offset        = stride + 1 + window * step
            var previous      = source.readPixel(offset - 1)
            var priorResidual = predictedPixel(previous, source.readPixel(offset - 1 - stride))
            var rawRun, predictedRun: u32
            for index in offset until offset + WEBP_ENCODE_COST_WINDOW_SIZE
            {
                let pixel    = source.readPixel(index)
                let residual = predictedPixel(pixel, source.readPixel(index - stride))
                if pixel == previous
                {
                    rawRun += 1
                }
                else
                {
                    let green = (pixel >> 8) & 0xFF
                    rawCost += repeatCost!{false}(rawRun) + rawColors + (WEBP_ENCODE_GREEN_CODES[green] >> 9)
                    rawRun  = 0
                }

                if residual == priorResidual
                {
                    predictedRun += 1
                }
                else
                {
                    predictedCost += repeatCost!{true}(predictedRun)
                    predictedCost += WEBP_ENCODE_RESIDUAL_GREEN_CODES[(residual >> 8) & 0xFF] >> 16
                    predictedCost += WEBP_ENCODE_RESIDUAL_COLOR_CODES[residual & 0xFF] >> 16
                    predictedCost += WEBP_ENCODE_RESIDUAL_COLOR_CODES[(residual >> 16) & 0xFF] >> 16
                    if hasAlpha
                    {
                        predictedCost += WEBP_ENCODE_RESIDUAL_COLOR_CODES[residual >> 24] >> 16
                    }

                    predictedRun = 0
                }

                previous      = pixel
                priorResidual = residual
            }

            rawCost       += repeatCost!{false}(rawRun)
            predictedCost += repeatCost!{true}(predictedRun)
        }

        return {raw: rawCost, predicted: predictedCost}
    }

    func chooseColorStrategy(pixels: [..] const u32, channels: EncodeChannels, width: s32, hasAlpha: bool)->EncodeColorStrategy
    {
        const Windows    = 32_u32
        const WindowSize = 32_u32
        if pixels.count < 65536
        {
            return .Direct
        }

        let stride    = cast(u64, width)
        let data      = pixels.buffer
        let step      = (pixels.count - stride - WindowSize - 1) / Windows
        let rawColors = channelWidth(channels.red) + channelWidth(channels.blue) + channelWidth(channels.alpha)
        var rawCost, predictedCost: u32
        for window in Windows
        {
            let offset        = stride + 1 + window * step
            var previous      = data[offset - 1]
            var priorResidual = predictedPixel(previous, data[offset - 1 - stride])
            var rawRun, predictedRun: u32
            for index in offset until offset + WindowSize
            {
                let pixel    = data[index]
                let residual = predictedPixel(pixel, data[index - stride])
                if pixel == previous
                {
                    rawRun += 1
                }
                else
                {
                    let green = (pixel >> 8) & 0xFF
                    rawCost += repeatCost!{false}(rawRun) + rawColors + (WEBP_ENCODE_GREEN_CODES[green] >> 9)
                    rawRun  = 0
                }

                if residual == priorResidual
                {
                    predictedRun += 1
                }
                else
                {
                    predictedCost += repeatCost!{true}(predictedRun)
                    predictedCost += WEBP_ENCODE_RESIDUAL_GREEN_CODES[(residual >> 8) & 0xFF] >> 16
                    predictedCost += WEBP_ENCODE_RESIDUAL_COLOR_CODES[residual & 0xFF] >> 16
                    predictedCost += WEBP_ENCODE_RESIDUAL_COLOR_CODES[(residual >> 16) & 0xFF] >> 16
                    if hasAlpha
                    {
                        predictedCost += WEBP_ENCODE_RESIDUAL_COLOR_CODES[residual >> 24] >> 16
                    }

                    predictedRun = 0
                }

                previous      = pixel
                priorResidual = residual
            }

            rawCost       += repeatCost!{false}(rawRun)
            predictedCost += repeatCost!{true}(predictedRun)
        }

        if not hasAlpha and rawCost < 8 * Windows * WindowSize
        {
            // Images dominated by runs can reduce both size and decoding work
            // by copying the preceding row, without changing their literal codes.
            var aboveCost: u32
            for window in Windows
            {
                var index = stride + 1 + window * step
                let end   = index + WindowSize
                while index < end
                {
                    let match = repeatedPixelMatch(data, index, cast(u32, (end - index)), stride)
                    if match.length
                    {
                        aboveCost += repeatCost!{false}(match.length) + 1
                        index     += match.length
                    }
                    else
                    {
                        let green = (data[index] >> 8) & 0xFF
                        aboveCost += rawColors + (WEBP_ENCODE_GREEN_CODES[green] >> 9)
                        index     += 1
                    }
                }
            }

            if aboveCost * 8 < rawCost * 7
            {
                return .AboveMatches
            }
        }

        // The sampled reduction must cover the larger tree headers and
        // short-scale variation between sampled rows.
        if predictedCost * 8 >= rawCost * 7
        {
            return .Direct
        }

        // Require a two percent reduction in the sampled bit cost.
        if not hasAlpha and
           pixels.count <= 1_000_000 and
           preferHorizontal(pixels, stride, step, (predictedCost * 49 + 49) / 50)
        {
            return .PredictedHorizontal
        }

        return .Predicted
    }

    #[Swag.Inline]
    func residualLiteralCost(pixel: u32)->u32
    {
        let green = WEBP_ENCODE_RESIDUAL_GREEN_CODES[(pixel >> 8) & 0xFF] >> 16
        let red   = WEBP_ENCODE_RESIDUAL_COLOR_CODES[pixel & 0xFF] >> 16
        let blue  = WEBP_ENCODE_RESIDUAL_COLOR_CODES[(pixel >> 16) & 0xFF] >> 16
        return green + red + blue
    }

    #[Swag.Inline]
    func sampledLeft(pixel: [*] const u32, index, stride: u64)->u32
    {
        if index % stride == 0
        {
            return predictedPixel(pixel[index], pixel[index - stride])
        }

        return predictedPixel(pixel[index], pixel[index - 1])
    }

    func preferHorizontal(data: [..] const u32, stride: u64, step: u64, limit: u32)->bool
    {
        const Windows    = 32_u32
        const WindowSize = 32_u32
        let pixels = data.buffer
        var cost: u32
        for window in Windows
        {
            let start   = stride + 1 + window * step
            let col     = start % stride
            var nextRow = col ? start + stride - col : start
            var prior   = sampledLeft(pixels, start - 1, stride)
            var run: u32
            for index in start until start + WindowSize
            {
                var prediction: u32
                if index == nextRow
                {
                    prediction = pixels[index - stride]
                    nextRow    += stride
                }
                else
                {
                    prediction = pixels[index - 1]
                }

                let residual = predictedPixel(pixels[index], prediction)
                if residual == prior
                {
                    run += 1
                }
                else
                {
                    cost += repeatCost!{true}(run) + residualLiteralCost(residual)
                    run  = 0
                }

                prior = residual
            }

            cost += repeatCost!{true}(run)
            if cost >= limit
            {
                return false
            }
        }

        return true
    }

    func writeResidualTree(writer: *EncodeBitWriter, codes: [..] const u32)
    {
        writer.writeBits(0, 1)
        writer.writeBits(WEBP_ENCODE_CODE_LENGTH_ORDER.count - 4, 4)
        for symbol in WEBP_ENCODE_CODE_LENGTH_ORDER
        {
            writer.writeBits(symbol < 16 ? 4 : 0, 3)
        }

        writer.writeBits(0, 1)
        for code in codes
        {
            writer.writeHuffman(code >> 16, 4)
        }
    }

    func preferAlphaResidualCodes(residuals: [..] const u32)->bool
    {
        const Windows    = 16_u64
        const WindowSize = 64_u64
        let step = (residuals.count - WindowSize - 1) / Windows

        // Repeat tokens carry no alpha literal, so sample just the changed pixels.
        var regularBits, zeroBiasedBits: u32
        for window in Windows
        {
            let start    = 1 + window * step
            var previous = residuals[start - 1]
            for index in start until start + WindowSize
            {
                let residual = residuals[index]
                if residual != previous
                {
                    let alpha = residual >> 24
                    regularBits    += WEBP_ENCODE_RESIDUAL_COLOR_CODES[alpha] >> 16
                    zeroBiasedBits += WEBP_ENCODE_RESIDUAL_ALPHA_CODES[alpha] >> 16
                }

                previous = residual
            }
        }

        return zeroBiasedBits * 10 < regularBits * 9
    }

    func preferNarrowChroma(residuals: [..] const u32)->bool
    {
        const Samples = 512_u64
        let step = (residuals.count - 1) / Samples

        // Repeat tokens carry no chroma symbols, so sample only literal starts.
        var regularBits, narrowBits: u32
        for sample in Samples
        {
            let at    = 1 + sample * step
            let pixel = residuals[at]
            if pixel != residuals[at - 1]
            {
                let red  = pixel & 0xFF
                let blue = (pixel >> 16) & 0xFF
                regularBits += (WEBP_ENCODE_RESIDUAL_COLOR_CODES[red] >> 16) + (WEBP_ENCODE_RESIDUAL_COLOR_CODES[blue] >> 16)
                narrowBits  += (WEBP_ENCODE_NARROW_CHROMA_CODES[red] >> 16) + (WEBP_ENCODE_NARROW_CHROMA_CODES[blue] >> 16)
            }
        }

        // Require a margin before switching the codebook on this estimate.
        return narrowBits * 8 < regularBits * 7
    }

    func preferParallelPayload!{Alpha: bool, Gray: bool, Pixel, NarrowChroma: bool}(pixels: [..] const Pixel, alphaCodes: maybe [*] const u32)->bool
    {
        const Samples         = 256_u64
        const MinimumLiterals = 1_000_000_u64
        const LargePayload    = 12_u64 * 1024 * 1024
        #static if Alpha
        {
            let alphaTable = unwrap alphaCodes
        }
        else
        {
            discard alphaCodes
        }

        // Runs write little data. Sample literal starts to judge both the
        // entropy work and the cost of the temporary segment buffers.
        let step = (pixels.count - 1) / Samples
        var literals, bits: u64
        for sample in Samples
        {
            let at = 1 + sample * step
            if pixels[at] != pixels[at - 1]
            {
                const GreenShift = Pixel == u32 ? 8 : 0
                let residual = cast(u32, pixels[at])
                literals += 1
                bits     += WEBP_ENCODE_RESIDUAL_GREEN_CODES[(residual >> GreenShift) & 0xFF] >> 16
                #static if not Gray
                {
                    const ChromaCodes = NarrowChroma ? WEBP_ENCODE_NARROW_CHROMA_CODES : WEBP_ENCODE_RESIDUAL_COLOR_CODES
                    bits += ChromaCodes[residual & 0xFF] >> 16
                    bits += ChromaCodes[(residual >> 16) & 0xFF] >> 16
                }

                #static if Alpha
                {
                    bits += alphaTable[residual >> 24] >> 16
                }
            }
        }

        let estimatedBytes = bits * pixels.count / (8 * Samples)
        return literals * pixels.count >= MinimumLiterals * Samples and estimatedBytes <= LargePayload
    }

    func writePredictedPixels!{Alpha: bool, Gray: bool, Pixel, NarrowChroma: bool = false}(writer: *EncodeBitWriter, pixels: [..] const Pixel, channels: EncodeChannels, alphaCodes: maybe [*] const u32 = null)
    {
        const MaxPartitions      = 4
        const PixelsPerPartition = 2_000_000_u64
        const ScratchLimit       = 160_u64 * 1024 * 1024

        // An RGB literal uses up to 39 bits, a gray literal up to 15, and
        // alpha can add 15. Array growth may double the fragment capacity.
        const MaxLiteralBytes = Gray ? (Alpha ? 4_u64 : 2_u64) : (Alpha ? 7_u64 : 5_u64)

        let estimated  = Math.min(cast(u64, MaxPartitions), pixels.count / PixelsPerPartition)
        let canSplit   = estimated >= 3 and pixels.count <= ScratchLimit / (2 * MaxLiteralBytes)
        let partitions = canSplit ? Math.min(estimated, cast(u64, Swag.workerCount())) : 1
        let allocator  = Swag.getContext().allocator
        let allocatorType: typeinfo = Swag.Allocator
        if partitions < 3 or
           not allocator or
           Swag.kindOf(allocator) != allocatorType or
           not preferParallelPayload!{Alpha, Gray, Pixel, NarrowChroma}(pixels, alphaCodes)
        {
            writePixels!{true, false, Pixel, Alpha, Gray, NarrowChroma}(writer, pixels, channels, predictedAlphaCodes: alphaCodes)
            return
        }

        // Cut between unequal pixels. The run before each cut ends in that partition,
        // and the first pixel after the cut has the same literal as the serial stream.
        var cuts: [MaxPartitions + 1] u64
        cuts[partitions] = pixels.count
        for partition in 1 until partitions
        {
            var end = Math.max(cuts[partition - 1], pixels.count * partition / partitions)
            if end < pixels.count and pixels[end] == pixels[end - 1]
            {
                end += repeatedPixelCount!{Pixel}(pixels.buffer + end, pixels[end], cast(u32, pixels.count - end))
            }

            cuts[partition] = end
        }

        var fragments: [MaxPartitions] EncodeBitWriter
        var tasks:     Swag.TaskGroup
        for partition in partitions
        {
            let start = cuts[partition]
            let end   = cuts[partition + 1]
            if start == end
            {
                continue
            }

            let segment = pixels[start until end]
            let output  = ref fragments[partition]
            let encode  = func|segment, output, channels, alphaCodes, allocator|()
            {
                Memory.withAllocator(allocator)
                {
                    var fragment: EncodeBitWriter
                    fragment.bytes.reserve(segment.count * (Alpha ? 2 : 1))
                    writePixels!{true, false, #typeof(segment[0]), Alpha, Gray, NarrowChroma}(ref fragment, segment, channels, predictedAlphaCodes: alphaCodes)
                    deref output = #move fragment
                }
            }

            if partition + 1 == partitions
            {
                encode()
            }
            else
            {
                tasks.spawn(encode)
            }
        }

        tasks.wait()

        var size = writer.bytes.count + 8
        for partition in partitions
        {
            size += fragments[partition].bytes.count + 1
        }

        writer.bytes.reserve(size)
        for partition in partitions
        {
            writer.appendFragment(ref fragments[partition])
            fragments[partition].bytes.free()
        }
    }

    func packPredictedRow!{Bgr: bool, Alpha: bool}(destination: [*] u32, source, top: [*] const u8, width: s32)
    {
        using Math.Simd

        const Channels    = Alpha ? 4 : 3
        const VectorWidth = Alpha ? 4 : 6
        const Reorder     = Alpha ? WEBP_ENCODE_BGRA_TO_RGBA : (Bgr ? WEBP_ENCODE_BGR_TO_RGBA : WEBP_ENCODE_RGB_TO_RGBA)
        var x: s32
        while width - x >= VectorWidth
        {
            var pixel      = load(source + x * Channels)
            var prediction = load(top + x * Channels)
            #static if Bgr or not Alpha
            {
                pixel      = shuffle(pixel, Reorder)
                prediction = shuffle(prediction, Reorder)
            }

            store(destination + x, cast #bit(U32x4, predictedResidual(pixel, prediction)))
            x += 4
        }

        for column in x until width
        {
            let pixel      = readRawSample!{Bgr, Alpha}(source + column * Channels)
            let prediction = readRawSample!{Bgr, Alpha}(top + column * Channels)
            destination[column] = predictedPixel(pixel, prediction)
        }
    }

    func tryPackPredicted!{Bgr: bool, Alpha: bool, Gray: bool = false}(image: Image, pixels: *Array!{u32})->bool
    {
        let source  = cast([*] const u8, image.pixels.storage())
        let width   = cast(u64, image.width)
        let height  = cast(u64, image.height)
        let stride  = cast(u64, image.rowStride)
        let sampler = EncodeRawSampler!{Bgr, Alpha, Gray}{source, width, height, stride}
        let count   = width * height

        // Prove the existing palette path would reject the image and prove the
        // channel widths consumed by the ordinary predictor selection.
        var palette:  EncodePalette
        var channels: EncodeChannels
        var tooManyColors = false
        #static if not Alpha
        {
            channels.alpha.count = 1
        }

        let step = count / 2048
        for index in 2048
        {
            let color = sampler.readPixel(index * step)
            if not tooManyColors and palette.indexOf(color) < 0
            {
                tooManyColors = true
            }

            if channels.red.count < 3
            {
                channels.red.add(cast(u8, (color & 0xFF)))
            }

            if channels.blue.count < 3
            {
                channels.blue.add(cast(u8, ((color >> 16) & 0xFF)))
            }

            #static if Alpha
            {
                if channels.alpha.count < 3
                {
                    channels.alpha.add(cast(u8, (color >> 24)))
                }
            }

            if tooManyColors and
               channels.red.count == 3 and
               channels.blue.count == 3 and
               (not Alpha or channels.alpha.count == 3)
            {
                break
            }
        }

        if not tooManyColors or
           channels.red.count != 3 or
           channels.blue.count != 3 or
           (Alpha and channels.alpha.count != 3)
        {
            return false
        }

        let rawColors = channelWidth(channels.red) + channelWidth(channels.blue) + channelWidth(channels.alpha)
        let costs     = estimateColorCosts(sampler, count, width, rawColors, Alpha)
        if (not Alpha and costs.raw < 8 * WEBP_ENCODE_COST_WINDOWS * WEBP_ENCODE_COST_WINDOW_SIZE) or costs.predicted * 8 >= costs.raw * 7
        {
            return false
        }

        packPixels!{u32, true}(image, pixels)
        return true
    }

    func writePredictorTransform(writer: *EncodeBitWriter, horizontal: bool)
    {
        writer.writeBits(1, 1)
        writer.writeBits(LOSSLESS_TRANSFORM_PREDICTOR, 2)
        writer.writeBits(7, 3)     // All 512-pixel tiles use the same predictor.
        writer.writeBits(0, 1)     // No color cache in the predictor map.
        writeConstantTrees(writer, (horizontal ? 1 : 2) << 8)
    }

    func writePredictorHeaders(writer: *EncodeBitWriter, horizontal: bool)
    {
        writePredictorTransform(writer, horizontal)
        writer.writeBits(1, 1)
        writer.writeBits(LOSSLESS_TRANSFORM_SUBTRACT_GREEN, 2)
        writer.writeBits(0, 3)     // End transforms, no color cache or Huffman group map.
    }

    func writePredictedImage!{Gray: bool = false}(writer: *EncodeBitWriter, pixels: *Array!{u32}, width, height: s32, hasAlpha: bool, alreadyPredicted: bool = false, horizontal: bool = false)
    {
        if not alreadyPredicted
        {
            let data = cast([*] u32, pixels.storage())
            if horizontal
            {
                applyHorizontalPrediction(data, width, height)
            }
            else
            {
                applyVerticalPrediction(data, width, height)
            }
        }

        writePredictorHeaders(writer, horizontal)
        writeResidualTree(writer, WEBP_ENCODE_RESIDUAL_GREEN_CODES)
        #static if Gray
        {
            const useNarrowChroma = false
            let zero = EncodeChannel{count: 1}
            writeSimpleTree(writer, zero)
            writeSimpleTree(writer, zero)
        }
        else
        {
            let useNarrowChroma = pixels.count >= 1_000_000 and preferNarrowChroma(pixels.toSlice())
            let chromaCodes: [..] const u32 = useNarrowChroma ? WEBP_ENCODE_NARROW_CHROMA_CODES : WEBP_ENCODE_RESIDUAL_COLOR_CODES
            writeResidualTree(writer, chromaCodes)
            writeResidualTree(writer, chromaCodes)
        }

        var channels: EncodeChannels
        if hasAlpha
        {
            let alphaCodes: [..] const u32 = preferAlphaResidualCodes(pixels.toSlice()) ? WEBP_ENCODE_RESIDUAL_ALPHA_CODES : WEBP_ENCODE_RESIDUAL_COLOR_CODES
            writeResidualTree(writer, alphaCodes)
            writeDistanceTree(writer)
            if useNarrowChroma
            {
                writePredictedPixels!{true, false, u32, true}(writer, pixels.toSlice(), channels, alphaCodes.buffer)
            }
            else
            {
                writePredictedPixels!{true, Gray, u32}(writer, pixels.toSlice(), channels, alphaCodes.buffer)
            }
        }
        else
        {
            channels.alpha.count = 1
            writeSimpleTree(writer, channels.alpha)
            writeDistanceTree(writer)
            if useNarrowChroma
            {
                writePredictedPixels!{false, false, u32, true}(writer, pixels.toSlice(), channels)
            }
            else
            {
                writePredictedPixels!{false, Gray, u32}(writer, pixels.toSlice(), channels)
            }
        }
    }

    func writePalette(writer: *EncodeBitWriter, palette: *EncodePalette)
    {
        writer.writeBits(1, 1)
        writer.writeBits(LOSSLESS_TRANSFORM_COLOR_INDEXING, 2)
        writer.writeBits(palette.count - 1, 8)

        var deltas:   Array!{u32}
        var channels: EncodeChannels
        var previous: u32
        for i in palette.count
        {
            let color = palette.colors[i]
            var delta: u32
            for lane in 4
            {
                let shift  = 8 * lane
                let sample = ((color >> shift) - #wrap (previous >> shift)) & 0xFF
                delta |= sample << shift
            }

            deltas.add(delta)
            channels.red.add(cast(u8, (delta & 0xFF)))
            channels.blue.add(cast(u8, ((delta >> 16) & 0xFF)))
            channels.alpha.add(cast(u8, (delta >> 24)))
            previous = color
        }

        writeColorImage(writer, deltas, channels, false)
    }

    func paletteIndexChannel(palette: *EncodePalette, indices: *[256] u8)->s32
    {
        // A channel that distinguishes every color can index a byte table directly.
        for lane in 4
        {
            var used: [256] bool
            let shift  = 8 * lane
            var unique = true
            for index in palette.count
            {
                let value = (palette.colors[index] >> shift) & 0xFF
                if used[value]
                {
                    unique = false
                    break
                }

                used[value] = true
                (deref indices)[value] = cast(u8, index)
            }

            if unique
            {
                return cast(s32, shift)
            }
        }

        return -1
    }

    func packPaletteChannelRow!{GroupSize: s32}(output: [*] u8, input: [*] const u32, width, shift: s32, indices: *const ([256] u8))
    {
        const IndexBits = 8 / GroupSize
        let fullGroups     = width / GroupSize
        let trailingPixels = width % GroupSize
        for group in fullGroups
        {
            let at     = cast(s32, group) * GroupSize
            var packed = cast(u32, (deref indices)[(input[at] >> shift) & 0xFF])
            #static if GroupSize >= 2
            {
                packed |= cast(u32, (deref indices)[(input[at + 1] >> shift) & 0xFF]) << IndexBits
            }

            #static if GroupSize == 4
            {
                packed |= cast(u32, (deref indices)[(input[at + 2] >> shift) & 0xFF]) << (2 * IndexBits)
                packed |= cast(u32, (deref indices)[(input[at + 3] >> shift) & 0xFF]) << (3 * IndexBits)
            }

            output[group] = cast(u8, packed)
        }

        if trailingPixels
        {
            let inputTail = input + fullGroups * GroupSize
            var packed: u32
            for i in trailingPixels
            {
                let index = (deref indices)[(inputTail[i] >> shift) & 0xFF]
                packed |= cast(u32, index) << (i * IndexBits)
            }

            output[fullGroups] = cast(u8, packed)
        }
    }

    func packPalette(palette: *EncodePalette, pixels: [..] const u32, width, height, packedWidth: s32, bits: u32)->Array!{u8}
    {
        using Math.Simd

        var packed: Array!{u8}
        let count = cast(u64, packedWidth) * cast(u64, height)
        packed.grow(count)
        packed.count = count
        let output    = cast([*] u8, packed.storage())
        let groupSize = 1_s32 << bits
        let indexBits = 8_u32 >> bits
        var previous  = pixels[0]
        var paletteIndex: u32

        let binaryColor = splat(palette.colors[1])

        var indices: [256] u8
        let channel = bits == 3 ? -1 : paletteIndexChannel(palette, ref indices)

        let reuseRows = bits != 3 and width >= 32
        let rowBytes  = cast(u64, width) * 4
        for y in height
        {
            let inputRow  = pixels.buffer + cast(u64, y) * cast(u64, width)
            let outputRow = output + cast(u64, y) * cast(u64, packedWidth)
            if reuseRows and y
            {
                let above = inputRow - width
                if inputRow[0] == above[0] and
                   inputRow[width - 1] == above[width - 1] and
                   Memory.compare(inputRow, above, rowBytes) == 0
                {
                    Memory.copy(outputRow, outputRow - packedWidth, packedWidth)
                    continue
                }
            }

            if bits == 3
            {
                var x:     s32
                var index: s32
                while width - x >= 8
                {
                    let low  = bitmask(load(inputRow + x) == binaryColor)
                    let high = bitmask(load(inputRow + x + 4) == binaryColor)
                    outputRow[index] = cast(u8, (low | (high << 4)))
                    x     += 8
                    index += 1
                }

                if x < width
                {
                    let second = palette.colors[1]
                    var bitsRemaining: u32
                    for i in x until width
                    {
                        bitsRemaining |= cast(u32, inputRow[i] == second) << (i - x)
                    }

                    outputRow[index] = cast(u8, bitsRemaining)
                }

                continue
            }

            if channel >= 0
            {
                switch bits
                {
                case 0:  packPaletteChannelRow!{1}(outputRow, inputRow, width, channel, ref indices)
                case 1:  packPaletteChannelRow!{2}(outputRow, inputRow, width, channel, ref indices)
                case 2:  packPaletteChannelRow!{4}(outputRow, inputRow, width, channel, ref indices)
                default: unreachable
                }

                continue
            }

            for group in packedWidth
            {
                let x    = cast(s32, group) * groupSize
                let span = Math.min(groupSize, width - x)
                var value: u32
                for i in span
                {
                    let color = inputRow[x + i]
                    if color != previous
                    {
                        paletteIndex = cast(u32, palette.indexOf(color))
                        previous     = color
                    }

                    value |= paletteIndex << (i * indexBits)
                }

                outputRow[group] = cast(u8, value)
            }
        }

        return packed
    }

    func writeMatchDistanceTree(writer: *EncodeBitWriter)
    {
        // Forty canonical codes use 24 five-bit codes and 16 six-bit codes.
        const CodeCount = 10
        writer.writeBits(0, 1)
        writer.writeBits(CodeCount - 4, 4)
        for i in CodeCount
        {
            let symbol = WEBP_ENCODE_CODE_LENGTH_ORDER[i]
            writer.writeBits(symbol == 5 or symbol == 6 ? 1 : 0, 3)
        }

        writer.writeBits(0, 1)
        for i in LOSSLESS_DISTANCE_CODES
        {
            writer.writeBits(i < 24 ? 0 : 1, 1)
        }
    }

    func writeMatchDistance(writer: *EncodeBitWriter, distance, width: u32)
    {
        // Use the plane distance for the pixel immediately above or to the left.
        let parameter = distance == 1 ? 2_u32 : (distance == width ? 1_u32 : distance + cast(u32, LOSSLESS_DISTANCE_MAP.count))
        let value     = parameter - 1
        if parameter <= 4
        {
            writer.writeHuffman(value, 5)
            return
        }

        let high      = 31 - Math.leadingZeros(value)
        let extraBits = high - 1
        let symbol    = 2 * high + ((value >> extraBits) & 1)
        if symbol < 24
        {
            writer.writeHuffman(symbol, 5)
        }
        else
        {
            writer.writeHuffman(symbol + 24, 6)
        }

        writer.writeBits(value & ((1_u32 << extraBits) - 1), extraBits)
    }

    #[Swag.Inline]
    func extendMatch(input, previous: [*] const u8, limit: u64)->u64
    {
        using Math.Simd

        var length = 4_u64
        while limit - length >= 16 and allTrue(load(input + length) == load(previous + length))
        {
            length += 16
        }

        while length < limit and input[length] == previous[length]
        {
            length += 1
        }

        return length
    }

    func findRowRepeat(packed: [..] const u8, width: s32, maxDistance: u64)->u64
    {
        let stride = cast(u64, width)
        let prefix = Math.min(4096_u64, 3 * stride)
        if prefix < 4 or packed.count < prefix + stride
        {
            return 0
        }

        let first = packed.buffer
        let key   = cast([*] const u32, first)[0]
        let rows  = Math.min(maxDistance, packed.count - prefix) / stride
        for step in 1 until rows + 1
        {
            let offset = step * stride
            let probe  = first + offset
            if cast([*] const u32, probe)[0] == key and extendMatch(probe, first, prefix) == prefix
            {
                return offset
            }
        }

        return 0
    }

    func writePackedMatches(writer: *EncodeBitWriter, packed: [..] const u8, width: s32)
    {
        const HashBits        = 12
        const MaximumDistance = (1_u64 << 20) - LOSSLESS_DISTANCE_MAP.count
        var lastPosition: [1 << HashBits] u32
        let data      = packed.buffer
        let rowRepeat = findRowRepeat(packed, width, MaximumDistance)
        var index:        u64
        while index < packed.count
        {
            let remaining = packed.count - index
            if remaining >= 4
            {
                let input    = data + index
                let key      = cast([*] const u32, input)[0]
                let hash     = (key * #wrap 0x9E3779B1_u32) >> (32 - HashBits)
                let previous = lastPosition[hash]
                lastPosition[hash] = cast(u32, index + 1)
                let limit = Math.min(4096_u64, remaining)
                var length, distance: u64
                if rowRepeat and
                   index >= rowRepeat and
                   cast([*] const u32, input - rowRepeat)[0] == key
                {
                    length   = extendMatch(input, input - rowRepeat, limit)
                    distance = rowRepeat
                }

                if length < limit and previous
                {
                    let probe = cast(u64, previous - 1)
                    let delta = index - probe
                    if delta <= MaximumDistance and cast([*] const u32, data + probe)[0] == key
                    {
                        let amount = extendMatch(input, data + probe, limit)
                        if amount >= length
                        {
                            length   = amount
                            distance = delta
                        }
                    }
                }

                if length
                {
                    writeLength!{false}(writer, cast(u32, length))
                    writeMatchDistance(writer, cast(u32, distance), cast(u32, width))
                    index += length
                    continue
                }
            }

            writeGreenSymbol(writer, data[index])
            index += 1
        }
    }

    func writeIndexedImage(writer: *EncodeBitWriter, palette: *EncodePalette, pixels: Array!{u32}, width, height: s32)
    {
        writePalette(writer, palette)
        writer.writeBits(0, 1)     // End transforms.
        writer.writeBits(0, 1)     // Color cache.
        writer.writeBits(0, 1)     // Huffman group map.
        writeGreenTree(writer)
        let constant = EncodeChannel{count: 1}
        writeByteTree(writer, constant)
        writeByteTree(writer, constant)
        writeByteTree(writer, constant)
        writeMatchDistanceTree(writer)

        let bits        = palette.count <= 2 ? 3_u32 : (palette.count <= 4 ? 2_u32 : (palette.count <= 16 ? 1_u32 : 0_u32))
        let packedWidth = losslessTileCount(width, bits)
        let packed      = packPalette(palette, pixels.toSlice(), width, height, packedWidth, bits)
        writePackedMatches(writer, packed.toSlice(), packedWidth)
    }

    func preferRawGrayPrediction(image: Image)->bool
    {
        let source = cast([*] const u8, image.pixels.storage())
        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        let count  = width * height
        const Samples = 256_u64
        let step = (count - width) / Samples
        var bits, same: u32
        for index in Samples
        {
            let at       = width + index * step
            let row      = at / width
            let column   = at - row * width
            let from     = source + (height - row - 1) * width + column
            let residual = from[0] - #wrap from[width]
            same += cast(u32, residual == 0)
            bits += WEBP_ENCODE_RESIDUAL_GREEN_CODES[residual] >> 16
        }

        if same * 4 >= 3 * Samples or bits >= 6 * Samples
        {
            return false
        }

        // The palette fallback wins for images with few shades. Prove there are
        // enough distinct values directly in the original luminance bytes.
        const PaletteSamples = 2048_u64
        let sampleStep = count / PaletteSamples
        var seen:   [256] bool
        var shades: u32
        for sample in PaletteSamples
        {
            let gray = source[sample * sampleStep]
            if not seen[gray]
            {
                seen[gray] = true
                shades     += 1
                if shades > 128
                {
                    return true
                }
            }
        }

        return false
    }

    func writeImageHeader(writer: *EncodeBitWriter, width, height: s32, hasAlpha: bool)
    {
        writer.writeBits(0x2F, 8)
        writer.writeBits(cast(u32, width) - 1, 14)
        writer.writeBits(cast(u32, height) - 1, 14)
        writer.writeBits(hasAlpha ? 1 : 0, 1)
        writer.writeBits(0, 3)
    }

    func tryEncodeRawGray8(image: Image, encoded: *Array!{u8})->bool
    {
        if not preferRawGrayPrediction(image)
        {
            return false
        }

        var pixels: Array!{u8}
        var writer: EncodeBitWriter
        packPixels!{u8, true}(image, ref pixels)
        writeImageHeader(ref writer, image.width, image.height, false)
        writePredictorHeaders(ref writer, false)
        writeResidualTree(ref writer, WEBP_ENCODE_RESIDUAL_GREEN_CODES)
        let zero = EncodeChannel{count: 1}
        writeSimpleTree(ref writer, zero)
        writeSimpleTree(ref writer, zero)
        writeSimpleTree(ref writer, zero)
        writeDistanceTree(ref writer)
        writePredictedPixels!{false, true, u8}(ref writer, pixels.toSlice(), {})
        writer.finish()
        deref encoded = #move writer.bytes
        return true
    }

    #[Swag.NoInline]
    func tryEncodeRawImage(image: Image, encoded: *Array!{u8})->bool
    {
        var pixels:    Array!{u32}
        var predicted: bool
        switch image.pixelFormat
        {
        case .RGB8:       predicted = tryPackPredicted!{false, false}(image, ref pixels)
        case .BGR8:       predicted = tryPackPredicted!{true, false}(image, ref pixels)
        case .RGBA8:      predicted = tryPackPredicted!{false, true}(image, ref pixels)
        case .BGRA8:      predicted = tryPackPredicted!{true, true}(image, ref pixels)
        case .Gray8:      return tryEncodeRawGray8(image, encoded)
        case .GrayAlpha8: predicted = tryPackPredicted!{false, true, true}(image, ref pixels)
        default:          unreachable
        }

        if not predicted
        {
            return false
        }

        let hasAlpha = image.pixelFormat.hasAlpha()
        var writer: EncodeBitWriter
        writeImageHeader(ref writer, image.width, image.height, hasAlpha)
        if image.pixelFormat == .GrayAlpha8
        {
            writePredictedImage!{true}(ref writer, ref pixels, image.width, image.height, hasAlpha, true)
        }
        else
        {
            writePredictedImage(ref writer, ref pixels, image.width, image.height, hasAlpha, true)
        }

        writer.finish()
        deref encoded = #move writer.bytes
        return true
    }

    func solidBottomRows(image: Image)->{rows: s32, color: u32}
    {
        let source     = image.pixels.storage()
        let pixelBytes = cast(u64, image.bytesPerPixel)
        if Memory.compare(source, source + pixelBytes, 64) != 0
        {
            return {rows: 0_s32, color: 0_u32}
        }

        const BlockBytes = 64_u64 * 1024
        let stride  = cast(u64, image.rowStride)
        let maxRows = Math.max(1_u64, BlockBytes / stride)
        let height  = cast(u64, image.height)
        var rows: u64
        while rows < height
        {
            let count = Math.min(maxRows, height - rows)

            // Include the pixel preceding each block when comparing its first pixel.
            let prefix = rows ? pixelBytes : 0
            let start  = source + rows * stride - prefix
            if Memory.compare(start, start + pixelBytes, count * stride - pixelBytes + prefix) != 0
            {
                break
            }

            rows += count
        }

        if pixelBytes <= 2
        {
            let alpha = pixelBytes == 2 ? source[1] : 0xFF
            let color = cast(u32, source[0]) * 0x010101 | (cast(u32, alpha) << 24)
            return {rows: cast(s32, rows), color: color}
        }

        let bgr   = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
        let red   = source[bgr ? 2 : 0]
        let blue  = source[bgr ? 0 : 2]
        let alpha = pixelBytes == 4 ? source[3] : 0xFF
        let color = cast(u32, red) |
                    (cast(u32, source[1]) << 8) |
                    (cast(u32, blue) << 16) |
                    (cast(u32, alpha) << 24)
        return {rows: cast(s32, rows), color: color}
    }

    func preferGrayscalePrediction(pixels: [..] const u32, width: s32)->bool
    {
        const Samples = 256_u64
        let stride = cast(u64, width)
        let step   = (pixels.count - stride) / Samples
        var bits, same: u32
        for index in Samples
        {
            let at       = stride + index * step
            let green    = (pixels[at] >> 8) & 0xFF
            let above    = (pixels[at - stride] >> 8) & 0xFF
            let residual = (green - #wrap above) & 0xFF
            same += cast(u32, residual == 0)
            bits += WEBP_ENCODE_RESIDUAL_GREEN_CODES[residual] >> 16
        }

        // The palette can cheaply repeat whole rows. Require enough genuine
        // residuals and a clear per-sample advantage over literal palette indices.
        return same * 4 < 3 * Samples and bits < 6 * Samples
    }

    func tryEncodeCompactLossless!{Bgr: bool}(image: Image, limit: u64, payload: *Array!{u8})
    {
        const Samples = 8192_u64
        let width  = cast(u64, image.width)
        let height = cast(u64, image.height)
        let stride = cast(u64, image.rowStride)
        let count  = width * height
        let top    = image.pixels.storage() + (height - 1) * stride
        var counts, tables: CompactColorTables
        var sampleOffset:   u32
        for i in Samples
        {
            // Vary the position within each stratum to avoid sampling the same columns.
            sampleOffset += #wrap 0x9E3779B9_u32
            let begin    = i * count / Samples
            let end      = (i + 1) * count / Samples
            let index    = begin + ((cast(u64, sampleOffset) * (end - begin)) >> 32)
            let x        = index % width
            let y        = index / width
            let source   = top - y * stride + x * 3
            let previous = index == 0 ? source : x ? source - 3 : source + stride
            let color    = compactResidual!{Bgr}(source, previous, index == 0)
            counts.red[color & 0xFF] += 1
            counts.green[(color >> 8) & 0xFF] += 1
            counts.blue[color >> 16] += 1
        }

        if not buildCompactColorCodes(ref counts.red, ref tables.red) or
           not buildCompactColorCodes(ref counts.green, ref tables.green) or
           not buildCompactColorCodes(ref counts.blue, ref tables.blue)
        {
            return
        }

        var bits: u64
        for symbol in 256
        {
            bits += counts.red[symbol] * (tables.red[symbol] >> 16) +
                    counts.green[symbol] * (tables.green[symbol] >> 16) +
                    counts.blue[symbol] * (tables.blue[symbol] >> 16)
        }

        // The estimate avoids a second full encode where the compact stream is unlikely to win.
        if bits * count / (8 * Samples) + 512 >= limit
        {
            return
        }

        var writer: EncodeBitWriter

        // Each RGB literal uses up to 45 bits. Permit one row beyond the size check.
        writer.bytes.reserve(limit + 6 * width + 8)
        writeImageHeader(ref writer, image.width, image.height, false)
        writePredictorTransform(ref writer, true)
        writer.writeBits(1, 1)
        writer.writeBits(LOSSLESS_TRANSFORM_CROSS_COLOR, 2)
        writer.writeBits(7, 3)     // A single color transform throughout 512-pixel tiles.
        writer.writeBits(0, 1)     // No color cache in the transform image.
        writeConstantTrees(ref writer, 0x00200000_u32)     // Add green residual to red on decode.
        writer.writeBits(0, 3)     // End transforms, no color cache or Huffman group map.

        var green: [LOSSLESS_LITERAL_CODES + LOSSLESS_LENGTH_CODES] u32
        Memory.copy(ref green[0], ref tables.green[0], #sizeof(tables.green))
        writeResidualTree(ref writer, green)
        writeResidualTree(ref writer, tables.red)
        writeResidualTree(ref writer, tables.blue)
        writeSimpleTree(ref writer, EncodeChannel{count: 1})
        writeDistanceTree(ref writer)

        for y in height
        {
            let start    = top - y * stride
            let previous = y ? start + stride : start
            writeCompactColor(ref writer, compactResidual!{Bgr}(start, previous, not y), ref tables)
            for x in 1 until width
            {
                let source = start + x * 3
                writeCompactColor(ref writer, compactResidual!{Bgr}(source, source - 3, false), ref tables)
            }

            if writer.bytes.count >= limit
            {
                return
            }
        }

        writer.finish()
        if riffChunkSize(writer.bytes.count) < riffChunkSize(limit)
        {
            deref payload = #move writer.bytes
        }
    }

    func encodeLossless(image: Image, alphaPlane = false)->Array!{u8}
    {
        // Alpha gradients can fill a palette at small sizes, even when their residuals are cheap.
        let predictionSize = alphaPlane ? 16_384_u64 : 262_144
        let grayInput      = image.bytesPerPixel <= 2
        let solid          = image.width * image.height >= 1_000_000 ? solidBottomRows(image) : {rows: 0_s32, color: 0_u32}
        if solid.rows == image.height
        {
            var writer: EncodeBitWriter
            writer.writeBits(0x2F, 8)
            writer.writeBits(cast(u32, image.width) - 1, 14)
            writer.writeBits(cast(u32, image.height) - 1, 14)
            writer.writeBits(solid.color >> 24 == 0xFF ? 0 : 1, 1)
            writer.writeBits(0, 6)
            writeConstantTrees(ref writer, solid.color)
            writer.finish()
            return writer.bytes
        }

        if not solid.rows and image.width * image.height >= 4_000_000
        {
            var encoded: Array!{u8}
            if tryEncodeRawImage(image, ref encoded)
            {
                return encoded
            }
        }

        var pixels:   Array!{u32}
        var channels: EncodeChannels
        packPixels!{u32}(image, ref pixels, solid.rows, solid.color)

        var palette: EncodePalette
        let indexed = pixels.count >= 1024 and
                      (image.pixelFormat == .Gray8 ? collectPalette!{true}(ref palette, pixels.toSlice()) : collectPalette(ref palette, pixels.toSlice()))
        var hasAlpha = false
        if indexed
        {
            for i in palette.count
            {
                hasAlpha = hasAlpha or (palette.colors[i] >> 24) != 0xFF
            }
        }
        else
        {
            hasAlpha = collectChannels(pixels.toSlice(), image.pixelFormat.hasAlpha(), ref channels)
        }

        var writer: EncodeBitWriter
        writer.writeBits(0x2F, 8)
        writer.writeBits(cast(u32, image.width) - 1, 14)
        writer.writeBits(cast(u32, image.height) - 1, 14)
        writer.writeBits(hasAlpha ? 1 : 0, 1)
        writer.writeBits(0, 3)

        if indexed and
           not hasAlpha and
           palette.count > 128 and
           pixels.count >= predictionSize and
           grayInput and
           preferGrayscalePrediction(pixels.toSlice(), image.width)
        {
            writePredictedImage!{true}(ref writer, ref pixels, image.width, image.height, false)
        }
        else if indexed
        {
            if palette.count == 1
            {
                writer.writeBits(0, 3)     // End transforms, no color cache or Huffman group map.
                writeConstantTrees(ref writer, palette.colors[0])
            }
            else
            {
                writeIndexedImage(ref writer, ref palette, pixels, image.width, image.height)
            }
        }
        else
        {
            let strategy = chooseColorStrategy(pixels.toSlice(), channels, image.width, hasAlpha)
            if strategy == .Predicted or strategy == .PredictedHorizontal
            {
                let horizontal = strategy == .PredictedHorizontal
                if grayInput
                {
                    writePredictedImage!{true}(ref writer, ref pixels, image.width, image.height, hasAlpha, horizontal: horizontal)
                }
                else
                {
                    writePredictedImage(ref writer, ref pixels, image.width, image.height, hasAlpha, horizontal: horizontal)
                }
            }
            else
            {
                if grayInput
                {
                    writer.writeBits(1, 1)
                    writer.writeBits(LOSSLESS_TRANSFORM_SUBTRACT_GREEN, 2)
                    channels.red, channels.blue = EncodeChannel{count: 1}
                }

                writer.writeBits(0, 1)     // End transforms.
                let rowWidth = strategy == .AboveMatches ? cast(u32, image.width) : 0
                writeColorImage(ref writer, pixels, channels, true, rowWidth)
            }
        }

        writer.finish()
        return writer.bytes
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"WebP - Google WebP", ".webp"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
    {
        if image.width <= 0 or
           image.height <= 0 or
           not image.isValid() or
           image.pixels.count != image.byteCount
        {
            fail InvalidFormatError{"WebP encoder needs a non-empty image"}
        }

        var settings: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"WebP encoder options must be Webp.EncodeOptions"}
            }

            settings = deref cast(*const EncodeOptions, unwrap options.buffer)
        }

        let icc         = Encoder.findMetadata(ref image, "ICC", 0)
        let exif        = Encoder.findMetadata(ref image, "Exif", 1)
        let xmp         = Encoder.findMetadata(ref image, "XMP", 0)
        let hasMetadata = icc != null or exif != null or xmp != null
        var encoded: ConcatBuffer
        let output:  *ConcatBuffer = hasMetadata ? ref encoded : result
        if settings.compression == .Lossy
        {
            if settings.adaptiveLossyPrediction
            {
                if settings.compactLossy
                {
                    try encodeLossyVp8AdaptiveCompact!{true}(output, ref image, settings.quality)
                }
                else
                {
                    try encodeLossyVp8AdaptivePrediction!{true}(output, ref image, settings.quality)
                }
            }
            else if settings.compactLossy
            {
                try encodeLossyVp8Compact!{true, false}(output, ref image, settings.quality)
            }
            else
            {
                try encodeLossyVp8!{true}(output, ref image, settings.quality)
            }
        }
        else
        {
            if image.width > WEBP_ENCODE_MAX_DIMENSION or image.height > WEBP_ENCODE_MAX_DIMENSION
            {
                fail UnsupportedFormatError{"WebP lossless dimensions cannot exceed 16384 pixels"}
            }

            if image.pixelFormat != .RGB8 and
               image.pixelFormat != .BGR8 and
               image.pixelFormat != .RGBA8 and
               image.pixelFormat != .BGRA8 and
               image.pixelFormat != .Gray8 and
               image.pixelFormat != .GrayAlpha8
            {
                fail UnsupportedFormatError{"unsupported pixel format"}
            }

            let expectedBytes = cast(u64, image.width) * cast(u64, image.height) * image.bytesPerPixel
            if image.pixels.count < expectedBytes
            {
                fail InvalidFormatError{"WebP image pixel buffer ends before its declared dimensions"}
            }

            var payload = Encoder.encodeLossless(image)
            if settings.compactLossless and image.width * image.height >= 262_144
            {
                if image.pixelFormat == .RGB8
                {
                    Encoder.tryEncodeCompactLossless!{false}(image, payload.count, ref payload)
                }
                else if image.pixelFormat == .BGR8
                {
                    Encoder.tryEncodeCompactLossless!{true}(image, payload.count, ref payload)
                }
            }

            let destination = try Encoder.reserveRiffChunk(output, WEBP_FOURCC_VP8L, payload.count)
            Memory.copy(destination, payload.storage(), payload.count)
        }

        if hasMetadata
        {
            try Encoder.writeMetadataChunks(result, ref encoded, ref image, icc, exif, xmp)
        }
    }
}
