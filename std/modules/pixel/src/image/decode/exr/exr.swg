//! Format: OpenEXR scanline and tiled decoder.
//! Supported: Single-part and multipart scanline and tiled images with every mipmap and ripmap level.
//!            Half, float and integer channels in every compression except HTJ2K.
//!            Each layer or view with colors is one image, and every other channel is a gray image.
//!            Luminance and subsampled chroma channels become RGB.
//!            Retains both header windows and can project onto the display window.
//!            Deep parts are flattened from the nearest sample to the farthest.
//! Role: This file reconstructs high-dynamic-range channels into half/full-float Pixel images.
//
#global #[Swag.StrictSafety]
#global namespace Exr

using Core, Core.Errors, Core.Math

const Magic            = 20000630_u32
const RleCompression   = 1_u8
const ParallelZipBytes = 512_u64 * 1024
const MultipartFlag    = 0x1000_u32
const TiledFlag        = 0x200_u32
const MipmapLevels     = 1_u8
const RipmapLevels     = 2_u8

#[Swag.Inline]
func scanlinesPerChunk(compression: u8)->u64
{
    switch compression
    {
    case 3, Pxr24Compression: return 16
    case PizCompression, B44Compression, B44ACompression, DwaaCompression, Htj2k32Compression: return 32
    case DwabCompression, Htj2k256Compression, Lj2kCompression: return 256
    default: return 1
    }
}

struct Channel
{
    name:      string     // Borrows the encoded channel list.
    pixelType: u32
    pLinear:   bool
    xSampling, ySampling: u32 = 1
}

// One resolution of a part. Scanline parts and single-level tiled parts have only the first one.
struct Level
{
    x, y:           u32     // Horizontal and vertical level numbers.
    width, height:  s32
    tilesX, tilesY: u64
    firstChunk:     u64     // Position of the level's first tile in the offset table.
}

struct TileDescription
{
    width, height:  u32
    mode, rounding: u8
}

func levelTileCount(extent: u64, tileSize: u32)->u64 => (extent - 1) / tileSize + 1

func nextLevelExtent(extent: u64, rounding: u8)->u64 => Math.max(1_u64, (extent + rounding) / 2)

impl TileDescription
{
    // Lists every stored level in offset table order and returns the number of tiles they hold.
    mtd const listLevels(width, height: u64, levels: *Array!{Level})->u64
        where ends levels
    {
        let rounding  = .rounding
        var count:    u64
        var rowHeight = height
        var rowLevel: u32
        for
        {
            var levelWidth = width
            var levelX     = 0_u32
            for
            {
                let row = .mode == RipmapLevels ? rowLevel : levelX
                var level: Level = {x: levelX, y: row, width: cast(s32, levelWidth), height: cast(s32, rowHeight)}
                level.tilesX     = levelTileCount(levelWidth, .width)
                level.tilesY     = levelTileCount(rowHeight, .height)
                level.firstChunk = count
                count            += level.tilesX * level.tilesY
                levels.add(level)
                if .mode == RipmapLevels
                {
                    if levelWidth == 1
                    {
                        break
                    }
                }
                else if .mode != MipmapLevels or (levelWidth == 1 and rowHeight == 1)
                {
                    return count
                }
                else
                {
                    rowHeight = nextLevelExtent(rowHeight, rounding)
                }

                levelWidth = nextLevelExtent(levelWidth, rounding)
                levelX     += 1
            }

            if rowHeight == 1
            {
                return count
            }

            rowHeight = nextLevelExtent(rowHeight, rounding)
            rowLevel  += 1
        }
    }
}

// The image that one frame of the reader shows.
struct FrameSource
{
    part, group, level: u32
}

internal struct Decoder
{
    #[Swag.View]
    bytes:     maybe [..] const u8
    parts:     Array!{Part}
    frames:    Array!{FrameSource}
    multipart: bool
}

#[Swag.Inline]
func readF32(bytes: [..] const u8, offset: u64)->f32 => cast #bit (f32, Math.readLittleEndian!{u32}(bytes, offset))

// The inclusive bounds of an OpenEXR window in top-left file coordinates.
public struct Window
{
    public
    {
        xMin, yMin: s32     // Coordinate of the upper-left pixel.
        xMax, yMax: s32     // Coordinate of the lower-right pixel.
    }
}

// The original image windows from one OpenEXR part.
public struct Windows
{
    public
    {
        data:    Window     // Bounds of the encoded samples.
        display: Window     // Bounds of the intended display canvas, which may crop or pad the samples.
    }
}

impl Window
{
    mtd const width()->s64  => cast(s64, .xMax) - .xMin + 1
    mtd const height()->s64 => cast(s64, .yMax) - .yMin + 1
}

func readWindow(bytes: [..] const u8, offset: u64)->Window =>
{cast #bit(s32, Math.readLittleEndian!{u32}(bytes, offset)),
 cast #bit(s32, Math.readLittleEndian!{u32}(bytes, offset + 4)),
 cast #bit(s32, Math.readLittleEndian!{u32}(bytes, offset + 8)),
 cast #bit(s32, Math.readLittleEndian!{u32}(bytes, offset + 12))}

// Copies the original OpenEXR bounds from metadata produced with [[Pixel.DecodeOptions.decodeMetadata]].
// The same bounds are returned for data-window and display-window decoding. Returns false when the
// metadata is absent or malformed, leaving `output` untouched.
public func readWindows(metadata: [..] const ImageMetadata, output: *Windows)->bool
{
    for ref record in metadata
    {
        if record.signature == Magic and record.isTag("windows") and record.value.count == 32
        {
            let bytes   = record.value.toSlice()
            let data    = readWindow(bytes, 0)
            let display = readWindow(bytes, 16)
            if data.width() > 0 and data.height() > 0 and display.width() > 0 and display.height() > 0
            {
                deref output = {data, display}
                return true
            }
        }
    }

    return false
}

func windowMetadata(windows: Windows)->ImageMetadata
{
    var bytes: ConcatBuffer
    for window in [windows.data, windows.display]
    {
        for coordinate in [window.xMin, window.yMin, window.xMax, window.yMax]
        {
            bytes.addLittleEndian(cast #bit(u32, coordinate))
        }
    }

    var result: #returntype
    result.signature = Magic
    result.tag       = "windows"
    result.value     = bytes.moveToArray()
    return result
}

func checkWindow(window: Window, format: PixelFormat, options: DecodeOptions) fail
{
    let width  = window.width()
    let height = window.height()
    if width <= 0 or height <= 0 or height > Swag.S32.Max
    {
        fail InvalidFormatError{"OpenEXR window dimensions are invalid"}
    }

    if width > Swag.S32.Max / (format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"OpenEXR window row is too large"}
    }

    try options.checkImage(cast(s32, width), cast(s32, height), format)
}

func readText(buffer: [..] const u8, offset: *u64)->string fail
    where result from buffer
{
    let start = deref offset
    if start >= buffer.count
    {
        fail InvalidFormatError{"OpenEXR header string is not terminated"}
    }

    let source = buffer[start to]
    let limit  = Math.min(buffer.count - start, 256_u64)
    var length: u64
    while length < limit and source[length]
    {
        length += 1
    }

    if length == limit
    {
        fail InvalidFormatError{"OpenEXR header string is not terminated"}
    }

    deref offset = start + length + 1
    return cast(string, source[until length])
}

func parseChannels(payload: [..] const u8)->Array!{Channel} fail
{
    var result: #returntype
    var names:  HashSet!{string}
    var offset = 0_u64
    while offset < payload.count and payload[offset]
    {
        let name = try readText(payload, ref offset)
        if offset + 16 > payload.count
        {
            fail InvalidFormatError{"OpenEXR channel entry is truncated"}
        }

        let pixelType = Math.readLittleEndian!{u32}(payload, offset)
        let xSampling = Math.readLittleEndian!{u32}(payload, offset + 8)
        let ySampling = Math.readLittleEndian!{u32}(payload, offset + 12)
        if pixelType > FloatSamples
        {
            fail InvalidFormatError{"OpenEXR channel type is invalid"}
        }

        if not xSampling or not ySampling
        {
            fail InvalidFormatError{"OpenEXR channel sampling is zero"}
        }

        if names.contains(name)
        {
            fail InvalidFormatError{"OpenEXR channel name is duplicated"}
        }

        names.add(name)

        var channel: Channel
        channel.name      = name
        channel.pixelType = pixelType
        channel.pLinear   = payload[offset + 4] != 0
        channel.xSampling = xSampling
        channel.ySampling = ySampling
        result.add(channel)
        offset += 16
    }

    if offset >= payload.count or payload[offset] != 0
    {
        fail InvalidFormatError{"OpenEXR channel list is not terminated"}
    }

    return result
}

#[Swag.Inline]
func zipPrefix16(input: Simd.U8x16)->Simd.U8x16
{
    const Zero = Simd.splat(0_u8)
    var sums = input
    sums += Simd.align(Zero, sums, 15)
    sums += Simd.align(Zero, sums, 14)
    sums += Simd.align(Zero, sums, 12)
    sums += Simd.align(Zero, sums, 8)
    return sums
}

func restoreZipPlanes(data: [..] u8)
{
    // The predictor runs across the two byte planes in file order. Removing 128 from
    // each difference after the first is equivalent to flipping the sign bit at odd offsets.
    const Zero = Simd.splat(0_u8)
    const Bias = cast(Simd.U8x16, [0_u8, 128, 0, 128, 0, 128, 0, 128, 0, 128, 0, 128, 0, 128, 0, 128])
    const Last = Simd.splat(15_u8)
    var carry  = Zero
    var offset = 0_u64

    // Larger blocks can amortize the extra setup for four independent prefixes.
    if data.count >= 96 * 1024
    {
        while data.count - offset >= 64
        {
            let block       = data[offset until offset + 64]
            let first       = zipPrefix16(Slice.loadAt!{Simd.U8x16}(block, 0))
            let second      = zipPrefix16(Slice.loadAt!{Simd.U8x16}(block, 16))
            let third       = zipPrefix16(Slice.loadAt!{Simd.U8x16}(block, 32))
            let fourth      = zipPrefix16(Slice.loadAt!{Simd.U8x16}(block, 48))
            let carrySecond = carry + Simd.shuffle(first, Last)
            let carryThird  = carrySecond + Simd.shuffle(second, Last)
            let carryFourth = carryThird + Simd.shuffle(third, Last)
            Slice.storeAt(block, 0, (first + carry) ^ Bias)
            Slice.storeAt(block, 16, (second + carrySecond) ^ Bias)
            Slice.storeAt(block, 32, (third + carryThird) ^ Bias)
            Slice.storeAt(block, 48, (fourth + carryFourth) ^ Bias)
            carry  = carryFourth + Simd.shuffle(fourth, Last)
            offset += 64
        }
    }

    while data.count - offset >= 32
    {
        let block  = data[offset until offset + 32]
        let first  = zipPrefix16(Slice.loadAt!{Simd.U8x16}(block, 0))
        let second = zipPrefix16(Slice.loadAt!{Simd.U8x16}(block, 16))
        let middle = carry + Simd.shuffle(first, Last)
        Slice.storeAt(block, 0, (first + carry) ^ Bias)
        Slice.storeAt(block, 16, (second + middle) ^ Bias)
        carry  = middle + Simd.shuffle(second, Last)
        offset += 32
    }

    if data.count - offset >= 16
    {
        let values    = zipPrefix16(Slice.loadAt!{Simd.U8x16}(data, offset))
        let nextCarry = carry + Simd.shuffle(values, Last)
        Slice.storeAt(data, offset, (values + carry) ^ Bias)
        carry  = nextCarry
        offset += 16
    }

    var tail = carry[0]
    while offset < data.count
    {
        tail         += #wrap data[offset]
        data[offset] = tail ^ (offset & 1 ? 128 : 0)
        offset       += 1
    }
}

func undoZipPredictor(data: [..] u8, reordered: *Array!{u8})
    where ends reordered
{
    reordered.resizeUninitialized(data.count)
    if not data.count
    {
        return
    }

    restoreZipPlanes(data)

    // Interleave the restored byte planes without reading beyond the last complete pair.
    let pairs  = data.count / 2
    let high   = data[data.count - pairs to]
    let output = reordered.toSlice()
    var offset = 0_u64
    while pairs - offset >= 16
    {
        let lowBytes  = Slice.loadAt!{Simd.U8x16}(data[offset until offset + 16])
        let highBytes = Slice.loadAt!{Simd.U8x16}(high[offset until offset + 16])
        let target    = output[offset * 2 until offset * 2 + 32]
        Slice.storeAt(target, 0, Simd.interleaveLow(lowBytes, highBytes))
        Slice.storeAt(target, 16, Simd.interleaveHigh(lowBytes, highBytes))
        offset += 16
    }

    while offset < pairs
    {
        output[offset * 2]     = data[offset]
        output[offset * 2 + 1] = high[offset]
        offset += 1
    }

    if data.count & 1
    {
        output[offset * 2] = data[offset]
    }
}

func decodeRleScanline(packed: [..] const u8, expected: u64, decoded: *Array!{u8}) fail
    where ends decoded
{
    // Complete later packets overwrite any unconsumed bytes in the scratch row.
    const VectorBytes = #sizeof(Simd.U8x16)
    decoded.resizeUninitialized(expected)
    let output = decoded.toSlice()
    var source, target: u64
    while source < packed.count
    {
        let tag = cast(u64, packed[source])
        source += 1
        if tag >= 128
        {
            let count        = 256 - tag
            let remainingIn  = packed.count - source
            let remainingOut = expected - target
            if count > remainingIn or count > remainingOut
            {
                fail InvalidFormatError{"OpenEXR RLE literal exceeds the scanline"}
            }

            if count == 1
            {
                output[target] = packed[source]
            }
            else if count <= VectorBytes and remainingIn >= VectorBytes and remainingOut >= VectorBytes
            {
                Slice.storeAt(output[target until target + VectorBytes], 0, Slice.loadAt!{Simd.U8x16}(packed[source until source + VectorBytes]))
            }
            else
            {
                Slice.copy(output[target until target + count], packed[source until source + count])
            }

            source += count
            target += count
        }
        else
        {
            let count        = tag + 1
            let remainingOut = expected - target
            if source == packed.count or count > remainingOut
            {
                fail InvalidFormatError{"OpenEXR RLE repeat exceeds the scanline"}
            }

            let value = packed[source]
            if count <= VectorBytes and remainingOut >= VectorBytes
            {
                Slice.storeAt(output[target until target + VectorBytes], 0, Simd.splat(value))
            }
            else
            {
                Slice.fill(output[target until target + count], value)
            }

            source += 1
            target += count
        }
    }

    if target != expected
    {
        fail InvalidFormatError{"OpenEXR RLE scanline has an invalid decoded size"}
    }
}

#[Swag.Inline]
func canonicalHalf(value: u16)->u16 => (value & 0x7FFF) > 0x7C00 ? (value & 0x8000) | 0x7E00 : value

#[Swag.Inline]
func canonicalHalves(values: Simd.U16x8)->Simd.U16x8
{
    const Infinity = Simd.splat(0x7C00_s16)
    let magnitude = cast #bit(Simd.S16x8, values & 0x7FFF_u16)
    return Simd.select(magnitude > Infinity, (values & 0x8000_u16) | 0x7E00_u16, values)
}

#[Swag.Inline]
func loadCanonicalHalves(bytes: [..] const u8, offset: u64)->Simd.U16x8
    => canonicalHalves(Slice.loadAt!{Simd.U16x8}(bytes[offset until offset + 16]))

#[Swag.Inline]
func loadColorSamples!{T}(bytes: [..] const u8, offset: u64)->Simd.U8x16
{
    #static if T == u16
    {
        return cast #bit(Simd.U8x16, loadCanonicalHalves(bytes, offset))
    }
    else
    {
        return Slice.loadAt!{Simd.U8x16}(bytes[offset until offset + 16])
    }
}

#[Swag.Inline]
func readColorSample!{T}(bytes: [..] const u8, offset: u64)->T
{
    #static if T == u16
    {
        return canonicalHalf(Math.readLittleEndian!{u16}(bytes, offset))
    }
    else
    {
        return Math.readLittleEndian!{u32}(bytes, offset)
    }
}

// Writes the pixels of `target` from the planes of one source row, which start at `offsets`.
func writePackedColorRow!{T, ALPHA: bool}(source: [..] const u8, offsets: [4] u64, target: [..] u8, width: u64)
{
    const SampleBytes = #sizeof(T)
    const BlockPixels = 16 / SampleBytes
    const Stride      = SampleBytes * (ALPHA ? 4 : 3)
    let planeBytes = width * SampleBytes
    let red        = source[offsets[0] until offsets[0] + planeBytes]
    let green      = source[offsets[1] until offsets[1] + planeBytes]
    let blue       = source[offsets[2] until offsets[2] + planeBytes]
    #static if ALPHA
    {
        let alpha = source[offsets[3] until offsets[3] + planeBytes]
    }

    var x: u64
    while width - x >= BlockPixels
    {
        let dst    = target[x * Stride until (x + BlockPixels) * Stride]
        let offset = x * SampleBytes
        let r      = loadColorSamples!{T}(red, offset)
        let g      = loadColorSamples!{T}(green, offset)
        let b      = loadColorSamples!{T}(blue, offset)
        #static if ALPHA
        {
            let a = loadColorSamples!{T}(alpha, offset)
            #static if T == u16
            {
                PackedPixel.storeQuads!{Simd.U16x8, Simd.U32x4}(dst, r, g, b, a)
            }
            else
            {
                PackedPixel.storeQuads!{Simd.U32x4, Simd.U64x2}(dst, r, g, b, a)
            }
        }
        else
        {
            PackedPixel.storeTriplets!{SampleBytes}(dst, r, g, b)
        }

        x += BlockPixels
    }

    while x < width
    {
        let dst    = target[x * Stride until (x + 1) * Stride]
        let offset = x * SampleBytes
        Slice.storeAt(dst, 0, readColorSample!{T}(red, offset))
        Slice.storeAt(dst, SampleBytes, readColorSample!{T}(green, offset))
        Slice.storeAt(dst, 2 * SampleBytes, readColorSample!{T}(blue, offset))
        #static if ALPHA
        {
            Slice.storeAt(dst, 3 * SampleBytes, readColorSample!{T}(alpha, offset))
        }

        x += 1
    }
}

// Returns `width` pixels of an image, from the column `x` of a row counted from the top.
private func imageRow(image: *Image, x, row: s32, width: u64)->[..] u8
    where result from image
{
    let pixelBytes = cast(u64, image.bytesPerPixel)
    let start      = cast(u64, image.height - row - 1) * cast(u64, image.rowStride) + cast(u64, x) * pixelBytes
    return image.pixels.toSlice()[start until start + width * pixelBytes]
}

func writePackedColorChunk!{T}(image: *Image, offsets: [4] u64, source: [..] const u8, firstX, firstRow, sourceWidth, rowCount: s32, sourceStride: u64)
{
    let width    = cast(u64, sourceWidth)
    let hasAlpha = image.bytesPerPixel == 4 * #sizeof(T)
    for row in rowCount
    {
        let target = imageRow(image, firstX, firstRow + row, width)
        let input  = source[cast(u64, row) * sourceStride until cast(u64, row + 1) * sourceStride]
        if hasAlpha
        {
            writePackedColorRow!{T, true}(input, offsets, target, width)
        }
        else
        {
            writePackedColorRow!{T, false}(input, offsets, target, width)
        }
    }
}

// Converts the first four half samples of `source` to the bits of single precision.
#[Swag.Inline]
func widenHalfSamples(source: [..] const u8)->Simd.U8x16
{
    let values    = Slice.loadAt!{u64}(source)
    let half      = Simd.widenLow(cast #bit(Simd.U16x8, Simd.splat(values)))
    let exponent  = half & 0x7C00_u32
    let mantissa  = (half & 0x03FF_u32) << 13
    let normal    = ((exponent << 13) + 0x3800_0000_u32) | mantissa
    let nonfinite = 0x7F80_0000_u32 | mantissa

    // Subtract 2^-14 from the biased significand to reconstruct subnormals exactly.
    let biased    = cast #bit(Simd.F32x4, 0x3880_0000_u32 | mantissa)
    let subnormal = cast #bit(Simd.U32x4, biased - Simd.splat(1_f32 / 16384.0))
    let finite    = Simd.select(exponent == Simd.splat(0_u32), subnormal, normal)
    let bits      = Simd.select(exponent == Simd.splat(0x7C00_u32), nonfinite, finite)
    return cast #bit(Simd.U8x16, bits | ((half & 0x8000_u32) << 16))
}

// Loads four samples of two or four bytes from the column `x` of a plane.
#[Swag.Inline]
func loadMixedColorSamples(plane: [..] const u8, x, sampleBytes: u64)->Simd.U8x16
{
    let offset = x * sampleBytes
    if sampleBytes == 2
    {
        return widenHalfSamples(plane[offset until offset + 8])
    }

    return Slice.loadAt!{Simd.U8x16}(plane[offset until offset + 16])
}

#[Swag.Inline]
func readMixedColorSample(plane: [..] const u8, x, sampleBytes: u64)->u32
{
    let offset = x * sampleBytes
    if sampleBytes == 2
    {
        return cast #bit(u32, halfToFloat(Math.readLittleEndian!{u16}(plane, offset)))
    }

    return Math.readLittleEndian!{u32}(plane, offset)
}

func writeMixedColorRow!{ALPHA: bool}(source: [..] const u8, offsets, sampleBytes: [4] u64, target: [..] u8, width: u64)
{
    const Stride = ALPHA ? 16_u64 : 12_u64
    let redBytes   = sampleBytes[0]
    let greenBytes = sampleBytes[1]
    let blueBytes  = sampleBytes[2]
    let red        = source[offsets[0] until offsets[0] + width * redBytes]
    let green      = source[offsets[1] until offsets[1] + width * greenBytes]
    let blue       = source[offsets[2] until offsets[2] + width * blueBytes]
    #static if ALPHA
    {
        let alphaBytes = sampleBytes[3]
        let alpha      = source[offsets[3] until offsets[3] + width * alphaBytes]
    }

    var x: u64
    while width - x >= 4
    {
        let dst = target[x * Stride until (x + 4) * Stride]
        let r   = loadMixedColorSamples(red, x, redBytes)
        let g   = loadMixedColorSamples(green, x, greenBytes)
        let b   = loadMixedColorSamples(blue, x, blueBytes)
        #static if ALPHA
        {
            let a = loadMixedColorSamples(alpha, x, alphaBytes)
            PackedPixel.storeQuads!{Simd.U32x4, Simd.U64x2}(dst, r, g, b, a)
        }
        else
        {
            PackedPixel.storeTriplets!{4}(dst, r, g, b)
        }

        x += 4
    }

    while x < width
    {
        let dst = target[x * Stride until (x + 1) * Stride]
        Slice.storeAt(dst, 0, readMixedColorSample(red, x, redBytes))
        Slice.storeAt(dst, 4, readMixedColorSample(green, x, greenBytes))
        Slice.storeAt(dst, 8, readMixedColorSample(blue, x, blueBytes))
        #static if ALPHA
        {
            Slice.storeAt(dst, 12, readMixedColorSample(alpha, x, alphaBytes))
        }

        x += 1
    }
}

func writeMixedColorChunk(image: *Image, offsets: [4] u64, halfChannels: u8, source: [..] const u8, firstX, firstRow, sourceWidth, rowCount: s32, rowBytes: u64)
{
    let width    = cast(u64, sourceWidth)
    let hasAlpha = image.bytesPerPixel == 16
    var sampleBytes: [4] u64
    for component in 4_u64
    {
        sampleBytes[component] = halfChannels & (1_u8 << component) ? 2 : 4
    }

    for row in rowCount
    {
        let target = imageRow(image, firstX, firstRow + row, width)
        let input  = source[cast(u64, row) * rowBytes until cast(u64, row + 1) * rowBytes]
        if hasAlpha
        {
            writeMixedColorRow!{true}(input, offsets, sampleBytes, target, width)
        }
        else
        {
            writeMixedColorRow!{false}(input, offsets, sampleBytes, target, width)
        }
    }
}

// `alpha` is only read for pixels with an alpha component.
func writeGrayHalfRow!{ALPHA: bool}(gray, alpha: [..] const u8, target: [..] u8, width: u64)
{
    const PixelBytes = ALPHA ? 4_u64 : 2_u64
    #static if not ALPHA
    {
        discard alpha
    }

    var x: u64
    while width - x >= 8
    {
        let destination = target[x * PixelBytes until (x + 8) * PixelBytes]
        let luminance   = loadCanonicalHalves(gray, x * 2)
        #static if ALPHA
        {
            let opacity = loadCanonicalHalves(alpha, x * 2)
            Slice.storeAt(destination, 0, Simd.interleaveLow(luminance, opacity))
            Slice.storeAt(destination, 16, Simd.interleaveHigh(luminance, opacity))
        }
        else
        {
            Slice.storeAt(destination, 0, luminance)
        }

        x += 8
    }

    while x < width
    {
        Slice.storeAt(target, x * PixelBytes, canonicalHalf(Math.readLittleEndian!{u16}(gray, x * 2)))
        #static if ALPHA
        {
            Slice.storeAt(target, x * PixelBytes + 2, canonicalHalf(Math.readLittleEndian!{u16}(alpha, x * 2)))
        }

        x += 1
    }
}

func writeGrayZipHalfChunk(image: *Image, source: [..] u8, firstX, firstRow, sourceWidth, rows: s32)
{
    restoreZipPlanes(source)
    let width      = cast(u64, sourceWidth)
    let planeBytes = source.count / 2
    for row in rows
    {
        let target = imageRow(image, firstX, firstRow + row, width)
        let start  = cast(u64, row) * width
        let low    = source[start until start + width]
        let high   = source[planeBytes + start until planeBytes + start + width]
        var x: u64
        while width - x >= 16
        {
            let lo     = Slice.loadAt!{Simd.U8x16}(low[x until x + 16])
            let hi     = Slice.loadAt!{Simd.U8x16}(high[x until x + 16])
            let output = target[x * 2 until x * 2 + 32]
            Slice.storeAt(output, 0, canonicalHalves(cast #bit(Simd.U16x8, Simd.interleaveLow(lo, hi))))
            Slice.storeAt(output, 16, canonicalHalves(cast #bit(Simd.U16x8, Simd.interleaveHigh(lo, hi))))
            x += 16
        }

        while x < width
        {
            Slice.storeAt(target, x * 2, canonicalHalf(Math.make16(high[x], low[x])))
            x += 1
        }
    }
}

func writeGrayHalfChunk(image: *Image, source: [..] const u8, firstX, firstRow, sourceWidth, rows: s32, grayOffset, alphaOffset, sourceStride: u64)
{
    let width    = cast(u64, sourceWidth)
    let hasAlpha = image.pixelFormat == .GrayAlphaF16
    for row in rows
    {
        let target = imageRow(image, firstX, firstRow + row, width)
        let input  = source[cast(u64, row) * sourceStride until cast(u64, row + 1) * sourceStride]
        let gray   = input[grayOffset until grayOffset + width * 2]
        if hasAlpha
        {
            writeGrayHalfRow!{true}(gray, input[alphaOffset until alphaOffset + width * 2], target, width)
        }
        else
        {
            writeGrayHalfRow!{false}(gray, [], target, width)
        }
    }
}

func writeGrayFloatChunk(image: *Image, source: [..] const u8, firstX, firstRow, sourceWidth, rows: s32, grayOffset, grayBytes, alphaOffset, alphaBytes, sourceStride: u64)
{
    let width    = cast(u64, sourceWidth)
    let hasAlpha = image.pixelFormat == .GrayAlphaF32
    for row in rows
    {
        let target = imageRow(image, firstX, firstRow + row, width)
        let input  = source[cast(u64, row) * sourceStride until cast(u64, row + 1) * sourceStride]
        let gray   = input[grayOffset until grayOffset + width * grayBytes]
        if not hasAlpha
        {
            Slice.copy(target, gray)
            continue
        }

        let alpha = input[alphaOffset until alphaOffset + width * alphaBytes]
        var x: u64
        while width - x >= 4
        {
            let luminance = cast #bit(Simd.U32x4, loadMixedColorSamples(gray, x, grayBytes))
            let opacity   = cast #bit(Simd.U32x4, loadMixedColorSamples(alpha, x, alphaBytes))
            let output    = target[x * 8 until x * 8 + 32]
            Slice.storeAt(output, 0, Simd.interleaveLow(luminance, opacity))
            Slice.storeAt(output, 16, Simd.interleaveHigh(luminance, opacity))
            x += 4
        }

        while x < width
        {
            Slice.storeAt(target, x * 8, readMixedColorSample(gray, x, grayBytes))
            Slice.storeAt(target, x * 8 + 4, readMixedColorSample(alpha, x, alphaBytes))
            x += 1
        }
    }
}

struct ScanlineLayout
{
    #[Swag.View]
    group:   *const ChannelGroup
    offsets: [GroupMembers] u64     // Row offsets of the group's planes at the complete image width.
    width:   s32
    #[Swag.View]
    chroma: maybe *ChromaPlanes
    packed: bool     // Unit-sampled half and float channels use the packed row writers.
}

// The pixels of the image that a chunk covers, and the size of the samples that they need.
struct ChunkRegion
{
    firstX:          s32
    relativeY, rows: s32
    width:           s32
    expected:        u64
}

struct ScanlineChunk
{
    pixels:       [..] const u8     // Packed bytes in the file.
    using region: ChunkRegion
}

impl ScanlineChunk
{
    #[Swag.Inline]
    mtd const isSmall()->bool => .pixels.count < .expected / 4

    // A larger block is worth checking when decompression does enough work.
    #[Swag.Inline]
    mtd const isLarge()->bool => .pixels.count >= 4 * 1024 and .pixels.count < .expected
}

struct CachedScanlines
{
    #[Swag.View]
    pixels:         maybe [..] const u8
    firstRow, rows: s32
}

struct ScanlineCache
{
    entries: [2] CachedScanlines
    next:    u64
}

// The last blocks that a batch decoded, which show the bytes of the file.
struct ScanlineCaches
{
    small, large: ScanlineCache
}

impl ScanlineCaches
{
    // Copies the rows of an equal chunk that the image already has, and returns whether there is one.
    mtd const copyRepeated(image: *Image, chunk: ScanlineChunk)->bool
    {
        let packed = chunk.pixels
        let small  = chunk.isSmall()
        let cache  = small ? ref .small : ref .large
        for entry in cache.entries
        {
            let previous = entry.pixels

            // Check the last word of a large block before comparing all its bytes.
            if previous and
               entry.rows == chunk.rows and
               previous.count == packed.count and
               (small or Math.readLittleEndian!{u32}(previous, packed.count - 4) == Math.readLittleEndian!{u32}(packed, packed.count - 4)) and
               Slice.equals(previous, packed)
            {
                let rowBytes = cast(u64, image.rowStride)
                let first    = cast(u64, image.height - chunk.relativeY - chunk.rows) * rowBytes
                let source   = cast(u64, image.height - entry.firstRow - chunk.rows) * rowBytes
                let bytes    = cast(u64, chunk.rows) * rowBytes
                let output   = image.pixels.toSlice()
                Slice.copy(output[first until first + bytes], output[source until source + bytes])
                return true
            }
        }

        return false
    }

    mtd remember(chunk: ScanlineChunk)
        where me keeps chunk.pixels
    {
        let cache = chunk.isSmall() ? ref .small : ref .large
        cache.entries[cache.next] = {pixels: chunk.pixels, firstRow: chunk.relativeY, rows: chunk.rows}
        cache.next ^= 1
    }
}

struct ScanlineScratch
{
    piz:       PizScratch
    dwa:       DwaScratch
    planes:    Array!{ChunkPlane}
    runs:      Array!{SampleRun}
    unpacked:  Array!{u8}
    reordered: Array!{u8}
    separated: Array!{u8}
}

struct Part
{
    channels:         Array!{Channel}
    groups:           Array!{ChannelGroup}
    levels:           Array!{Level}
    compression:      u8
    name:             string = ""
    windows:          Windows
    luminanceWeights: [3] f32
    width, height:    s32
    pixelBytes:       u64      // Bytes of one pixel in every channel, for unit-sampled parts.
    unitSampling:     bool     // Every channel has one sample per pixel.
    chunkCount:       u64
    tableChunkCount:  u64
    tableOffset:      u64
    foundOffsets:     Array!{u64}     // Positions of the chunks when the stored table is incomplete.
    deep:             bool            // Pixels hold any number of samples.
    tiled:            bool
    tile:             TileDescription
}

impl Part
{
    func parse(buffer: [..] const u8, offset: *u64, multipart, tiledVersion: bool, options: DecodeOptions)->Part fail
        where result from buffer
    {
        var result: #returntype
        result.compression = 255
        var hasDataWindow, hasDisplayWindow: bool
        var declaredChunks:  u32
        var hasChunkCount      = false
        var partType           = ""
        var tileDescription: TileDescription
        var hasTileDescription = false
        const DefaultPrimaries: [8] f32 = [0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290]
        result.luminanceWeights = computeLuminanceWeights(DefaultPrimaries)
        while deref offset < buffer.count and buffer[deref offset]
        {
            let name = try readText(buffer, offset)
            let type = try readText(buffer, offset)
            if deref offset + 4 > buffer.count
            {
                fail InvalidFormatError{"OpenEXR attribute size is truncated"}
            }

            let size = cast(u64, Math.readLittleEndian!{u32}(buffer, deref offset))
            deref offset += 4
            if size > buffer.count - deref offset
            {
                fail InvalidFormatError{"OpenEXR attribute exceeds the file"}
            }

            let payload = buffer[deref offset until deref offset + size]
            if name == "channels" and type == "chlist"
            {
                result.channels = try parseChannels(payload)
            }
            else if name == "compression" and type == "compression"
            {
                if size != 1
                {
                    fail InvalidFormatError{"OpenEXR compression attribute has an invalid size"}
                }

                result.compression = payload[0]
            }
            else if (name == "dataWindow" or name == "displayWindow") and type == "box2i"
            {
                if size != 16
                {
                    fail InvalidFormatError{"OpenEXR window has an invalid size"}
                }

                if name == "dataWindow"
                {
                    result.windows.data = readWindow(payload, 0)
                    hasDataWindow       = true
                }
                else
                {
                    result.windows.display = readWindow(payload, 0)
                    hasDisplayWindow       = true
                }
            }
            else if name == "chunkCount" and type == "int"
            {
                if size != 4
                {
                    fail InvalidFormatError{"OpenEXR chunk count has an invalid size"}
                }

                declaredChunks = Math.readLittleEndian!{u32}(payload, 0)
                hasChunkCount  = true
            }
            else if name == "name" and type == "string"
            {
                result.name = cast(string, payload)
            }
            else if name == "type" and type == "string"
            {
                partType = cast(string, payload)
            }
            else if name == "chromaticities" and type == "chromaticities"
            {
                if size != 32
                {
                    fail InvalidFormatError{"OpenEXR chromaticities have an invalid size"}
                }

                var primaries: [8] f32
                for index in primaries.count
                {
                    primaries[index] = readF32(payload, index * 4)
                }

                result.luminanceWeights = computeLuminanceWeights(primaries)
            }
            else if name == "tiles" and type == "tiledesc"
            {
                if size != 9
                {
                    fail InvalidFormatError{"OpenEXR tile description has an invalid size"}
                }

                tileDescription.width    = Math.readLittleEndian!{u32}(payload, 0)
                tileDescription.height   = Math.readLittleEndian!{u32}(payload, 4)
                tileDescription.mode     = payload[8] & 0x0F
                tileDescription.rounding = payload[8] >> 4
                if not tileDescription.width or
                   not tileDescription.height or
                   tileDescription.mode > RipmapLevels or
                   tileDescription.rounding > 1
                {
                    fail InvalidFormatError{"OpenEXR tile description is invalid"}
                }

                hasTileDescription = true
            }

            deref offset += size
        }

        if deref offset >= buffer.count
        {
            fail InvalidFormatError{"OpenEXR header is not terminated"}
        }

        deref offset += 1
        if not result.channels.count or not hasDataWindow or result.compression == 255
        {
            fail InvalidFormatError{"OpenEXR required attributes are missing"}
        }

        result.deep  = partType == "deepscanline" or partType == "deeptile"
        result.tiled = multipart or result.deep ? partType == "tiledimage" or partType == "deeptile" : tiledVersion
        if multipart and
           (not hasChunkCount or
            not result.name.count or
            (partType != "scanlineimage" and partType != "tiledimage" and not result.deep))
        {
            fail UnsupportedFormatError{"OpenEXR parts require a name, chunk count, and supported image type"}
        }

        if result.tiled and not hasTileDescription
        {
            fail InvalidFormatError{"OpenEXR tiled image has no tile description"}
        }

        if not result.tiled and hasTileDescription
        {
            fail InvalidFormatError{"OpenEXR scanline image has a tile description"}
        }

        if result.compression > ZstdCompression
        {
            fail UnsupportedFormatError{"OpenEXR compression is not NONE, RLE, ZIPS, ZIP, PIZ, PXR24, B44, B44A, DWAA, DWAB, HTJ2K, LJ2K, or ZSTD"}
        }

        if result.deep and result.compression > 3 and result.compression != ZstdCompression
        {
            fail UnsupportedFormatError{"OpenEXR deep compression is not NONE, RLE, ZIPS, ZIP, or ZSTD"}
        }

        let width  = result.windows.data.width()
        let height = result.windows.data.height()
        if width <= 0 or height <= 0 or width > Swag.S32.Max or height > Swag.S32.Max
        {
            fail InvalidFormatError{"OpenEXR data window dimensions are invalid"}
        }

        if not hasDisplayWindow
        {
            result.windows.display = result.windows.data
        }
        else if result.windows.display.width() <= 0 or result.windows.display.height() <= 0
        {
            fail InvalidFormatError{"OpenEXR display window dimensions are invalid"}
        }

        result.width        = cast(s32, width)
        result.height       = cast(s32, height)
        result.unitSampling = true
        for ref channel in result.channels
        {
            result.pixelBytes += channel.pixelType == HalfSamples ? 2 : 4
            if channel.xSampling == 1 and channel.ySampling == 1
            {
                continue
            }

            result.unitSampling = false
            if result.tiled or result.deep
            {
                fail InvalidFormatError{"OpenEXR tiled or deep image has a subsampled channel"}
            }

            let xSampling = cast(s64, channel.xSampling)
            let ySampling = cast(s64, channel.ySampling)
            if result.windows.data.xMin % xSampling or
               result.windows.data.yMin % ySampling or
               width % xSampling or
               height % ySampling
            {
                fail InvalidFormatError{"OpenEXR data window is not aligned with a subsampled channel"}
            }
        }

        result.groups = groupChannels(result.channels.toSlice())
        for ref group in result.groups
        {
            try options.checkImage(result.width / cast(s32, group.xSampling), result.height / cast(s32, group.ySampling), group.pixelFormat)
        }

        try checkWindow(result.windows.data, result.groups[0].pixelFormat, options)
        if options.useExrDisplayWindow
        {
            try checkWindow(result.windows.display, result.groups[0].pixelFormat, options)
        }

        if result.tiled
        {
            result.tile            = tileDescription
            result.tableChunkCount = tileDescription.listLevels(cast(u64, width), cast(u64, height), ref result.levels)
            result.chunkCount      = result.levels[0].tilesX * result.levels[0].tilesY
        }
        else
        {
            let linesPerChunk = scanlinesPerChunk(result.compression)
            result.chunkCount      = (cast(u64, height) + linesPerChunk - 1) / linesPerChunk
            result.tableChunkCount = result.chunkCount
            result.levels.add({0, 0, result.width, result.height, 0, 0, 0})
        }

        if hasChunkCount and declaredChunks != result.tableChunkCount
        {
            fail InvalidFormatError{"OpenEXR chunk count disagrees with the image data"}
        }

        return result
    }

    mtd readChunkTable(fileSize, offset: u64)->u64 fail
    {
        if offset > fileSize or .tableChunkCount > (fileSize - offset) / 8
        {
            fail InvalidFormatError{"OpenEXR chunk offset table is truncated"}
        }

        .tableOffset = offset
        return offset + .tableChunkCount * 8
    }

    #[Swag.Inline]
    mtd const chunkOffset(buffer: [..] const u8, index: u64)->u64 =>
        .foundOffsets.count ? .foundOffsets[index] : Math.readLittleEndian!{u64}(buffer, .tableOffset + index * 8)

    // An interrupted writer leaves zeros in the table, whose offsets come from the chunks instead.
    mtd prepareFoundOffsets(buffer: [..] const u8)->bool
        where ends .foundOffsets
    {
        for index in .tableChunkCount
        {
            if not .chunkOffset(buffer, index)
            {
                .foundOffsets.resize(.tableChunkCount)
                for ref found in .foundOffsets
                {
                    deref found = Swag.U64.Max
                }

                return true
            }
        }

        return false
    }

    // Records the chunk whose coordinates start at `offset`, and returns the position after it.
    // Returns 0 when the chunk does not fit in the file.
    mtd findChunk(buffer: [..] const u8, chunkOffset, offset: u64)->u64
    {
        let coordinates = .tiled ? 16_u64 : 4_u64
        let headerSize  = coordinates + (.deep ? 24_u64 : 4_u64)
        if offset > buffer.count or headerSize > buffer.count - offset
        {
            return 0
        }

        let header    = buffer[offset to]
        let remaining = buffer.count - offset - headerSize
        var packed: u64
        if .deep
        {
            let counts  = Math.readLittleEndian!{u64}(header, coordinates)
            let samples = Math.readLittleEndian!{u64}(header, coordinates + 8)
            if counts > remaining or samples > remaining - counts
            {
                return 0
            }

            packed = counts + samples
        }
        else
        {
            packed = Math.readLittleEndian!{u32}(header, coordinates)
            if packed > remaining
            {
                return 0
            }
        }

        var slot = Swag.U64.Max
        if .tiled
        {
            let tileX  = cast(u64, Math.readLittleEndian!{u32}(header, 0))
            let tileY  = cast(u64, Math.readLittleEndian!{u32}(header, 4))
            let levelX = Math.readLittleEndian!{u32}(header, 8)
            let levelY = Math.readLittleEndian!{u32}(header, 12)
            for ref level in .levels
            {
                if level.x == levelX and
                   level.y == levelY and
                   tileX < level.tilesX and
                   tileY < level.tilesY
                {
                    slot = level.firstChunk + tileY * level.tilesX + tileX
                    break
                }
            }
        }
        else
        {
            let row = cast(s64, cast #bit(s32, Math.readLittleEndian!{u32}(header, 0))) - .windows.data.yMin
            if row >= 0
            {
                slot = cast(u64, row) / scanlinesPerChunk(.compression)
            }
        }

        if slot < .foundOffsets.count
        {
            .foundOffsets[slot] = chunkOffset
        }

        return offset + headerSize + packed
    }

    #[Swag.Inline]
    func memberOffsets(group: ChannelGroup, width: s32)->[GroupMembers] u64
    {
        var result: #returntype
        for slot in result.count
        {
            result[slot] = group.planeBytes[slot] * cast(u64, width)
        }

        return result
    }

    // Size of the samples a chunk stores for every channel.
    #[Swag.Inline]
    mtd const chunkBytes(width, firstRow, rows: u64)->u64
    {
        if .unitSampling
        {
            return .pixelBytes * width * rows
        }

        var result: u64
        for ref channel in .channels
        {
            let sampling = cast(u64, channel.ySampling)
            let count    = (firstRow + rows + sampling - 1) / sampling - (firstRow + sampling - 1) / sampling
            result += width / channel.xSampling * count * (channel.pixelType == HalfSamples ? 2 : 4)
        }

        return result
    }

    #[Swag.Inline]
    mtd const readScanlineChunk(buffer: [..] const u8, chunkIndex: u64, index: u32, multipart: bool, linesPerChunk: u64, seenRows: *Array!{bool}, maxDecodedBytes: u64)->ScanlineChunk fail
        where result from buffer
        where ends seenRows
    {
        var chunkOffset = .chunkOffset(buffer, chunkIndex)
        let headerSize  = multipart ? 12_u64 : 8_u64
        if chunkOffset > buffer.count or headerSize > buffer.count - chunkOffset
        {
            fail InvalidFormatError{"OpenEXR chunk offset points outside the file"}
        }

        if multipart
        {
            if Math.readLittleEndian!{u32}(buffer, chunkOffset) != index
            {
                fail InvalidFormatError{"OpenEXR chunk belongs to another part"}
            }

            chunkOffset += 4
        }

        let firstY     = cast #bit(s32, Math.readLittleEndian!{u32}(buffer, chunkOffset))
        let packedSize = cast(u64, Math.readLittleEndian!{u32}(buffer, chunkOffset + 4))
        if packedSize > buffer.count - chunkOffset - 8
        {
            fail InvalidFormatError{"OpenEXR chunk is truncated"}
        }

        let relativeY = cast(s64, firstY) - .windows.data.yMin
        if relativeY < 0 or relativeY >= .height or cast(u64, relativeY) & (linesPerChunk - 1)
        {
            fail InvalidFormatError{"OpenEXR chunk starts outside its scanline block"}
        }

        let start = cast(u64, relativeY)

        // Offset tables normally visit each block in scanline order. Allocate
        // duplicate tracking only if a caller supplies a differently ordered table.
        if seenRows.count or start != chunkIndex * linesPerChunk
        {
            let slot = start / linesPerChunk
            if not seenRows.count
            {
                if slot < chunkIndex
                {
                    fail InvalidFormatError{"OpenEXR scanline occurs more than once"}
                }

                seenRows.resize(.chunkCount)
                for previous in chunkIndex
                {
                    (deref seenRows)[previous] = true
                }
            }

            if (deref seenRows)[slot]
            {
                fail InvalidFormatError{"OpenEXR scanline occurs more than once"}
            }

            (deref seenRows)[slot] = true
        }

        let rows     = Math.min(cast(s32, linesPerChunk), .height - cast(s32, relativeY))
        let expected = .chunkBytes(cast(u64, .width), start, cast(u64, rows))
        if maxDecodedBytes and expected > maxDecodedBytes
        {
            fail UnsupportedFormatError{"OpenEXR chunk exceeds the decoded byte limit"}
        }

        return {pixels: buffer[chunkOffset + 8 until chunkOffset + 8 + packedSize], region: {firstX: 0, relativeY: cast(s32, relativeY), rows, width: .width, expected}}
    }

    #[Swag.Inline]
    mtd const readTileChunk(buffer: [..] const u8, level: Level, chunkIndex: u64, index: u32, multipart: bool, seenTiles: *Array!{bool}, maxDecodedBytes: u64)->ScanlineChunk fail
        where result from buffer
        where ends seenTiles
    {
        var chunkOffset = .chunkOffset(buffer, level.firstChunk + chunkIndex)
        let headerSize  = multipart ? 24_u64 : 20_u64
        if chunkOffset < .tableOffset + .tableChunkCount * 8 or
           chunkOffset > buffer.count or
           headerSize > buffer.count - chunkOffset
        {
            fail InvalidFormatError{"OpenEXR tile chunk offset points outside the file"}
        }

        if multipart
        {
            if Math.readLittleEndian!{u32}(buffer, chunkOffset) != index
            {
                fail InvalidFormatError{"OpenEXR tile chunk belongs to another part"}
            }

            chunkOffset += 4
        }

        let tileX      = cast(u64, Math.readLittleEndian!{u32}(buffer, chunkOffset))
        let tileY      = cast(u64, Math.readLittleEndian!{u32}(buffer, chunkOffset + 4))
        let levelX     = Math.readLittleEndian!{u32}(buffer, chunkOffset + 8)
        let levelY     = Math.readLittleEndian!{u32}(buffer, chunkOffset + 12)
        let packedSize = cast(u64, Math.readLittleEndian!{u32}(buffer, chunkOffset + 16))
        chunkOffset += 20
        if tileX >= level.tilesX or tileY >= level.tilesY
        {
            fail InvalidFormatError{"OpenEXR tile coordinate is outside the tile grid"}
        }

        if levelX != level.x or levelY != level.y
        {
            fail InvalidFormatError{"OpenEXR tile offset points to another level"}
        }

        if packedSize > buffer.count - chunkOffset
        {
            fail InvalidFormatError{"OpenEXR tile chunk is truncated"}
        }

        let slot = tileY * level.tilesX + tileX
        if seenTiles.count or slot != chunkIndex
        {
            if not seenTiles.count
            {
                if slot < chunkIndex
                {
                    fail InvalidFormatError{"OpenEXR tile occurs more than once"}
                }

                seenTiles.resize(level.tilesX * level.tilesY)
                for previous in chunkIndex
                {
                    (deref seenTiles)[previous] = true
                }
            }

            if (deref seenTiles)[slot]
            {
                fail InvalidFormatError{"OpenEXR tile occurs more than once"}
            }

            (deref seenTiles)[slot] = true
        }

        let relativeX = tileX * .tile.width
        let relativeY = tileY * .tile.height
        let width     = Math.min(cast(u64, .tile.width), cast(u64, level.width) - relativeX)
        let height    = Math.min(cast(u64, .tile.height), cast(u64, level.height) - relativeY)
        let expected  = .pixelBytes * width * height
        if maxDecodedBytes and expected > maxDecodedBytes
        {
            fail UnsupportedFormatError{"OpenEXR tile exceeds the decoded byte limit"}
        }

        return {pixels: buffer[chunkOffset until chunkOffset + packedSize], region: {firstX: cast(s32, relativeX), relativeY: cast(s32, relativeY), rows: cast(s32, height), width: cast(s32, width), expected}}
    }

    // Restores the bytes of a RLE, ZIPS or ZIP chunk, whose byte planes are still predicted.
    #[Swag.Inline]
    mtd const unpackBytes(packed: [..] const u8, chunk: ChunkRegion, scratch: *ScanlineScratch) fail
        where ends scratch.unpacked
    {
        scratch.unpacked.clear()
        if .compression == RleCompression
        {
            try decodeRleScanline(packed, chunk.expected, ref scratch.unpacked)
            return
        }

        var zlib: Compress.ZLib
        try zlib.decompress(ref scratch.unpacked, packed, chunk.expected, maxOutputSize: chunk.expected)
        if scratch.unpacked.count != chunk.expected
        {
            fail InvalidFormatError{"OpenEXR ZIP chunk has an invalid decoded size"}
        }
    }

    // Returns the decoded samples of a chunk, whose channels lie where `scratch.planes` describes.
    #[Swag.Inline]
    mtd const unpackChunk(packed: [..] const u8, chunk: ChunkRegion, toLinear: [..] const u16, scratch: *ScanlineScratch)->[..] const u8 fail
        where result from packed or scratch
        where ends scratch
    {
        let firstRow = cast(u64, chunk.relativeY)
        let rows     = cast(u64, chunk.rows)
        discard layoutPlanes(.channels.toSlice(), cast(u64, chunk.width), firstRow, rows, .unitSampling, ref scratch.planes)

        // OpenEXR writes the original bytes when compression cannot make the block smaller.
        if .compression and packed.count < chunk.expected
        {
            let planes = scratch.planes.toSlice()
            if .compression == PizCompression
            {
                try decodePizScanlines(packed, chunk.expected, planes, ref scratch.piz, ref scratch.reordered)
                return scratch.reordered.toSlice()
            }

            if .compression == Pxr24Compression
            {
                try decodePxr24(packed, chunk.expected, firstRow, rows, planes, ref scratch.unpacked, ref scratch.reordered)
                return scratch.reordered.toSlice()
            }

            if isB44(.compression)
            {
                try decodeB44(packed, chunk.expected, planes, .channels.toSlice(), toLinear, ref scratch.reordered)
                return scratch.reordered.toSlice()
            }

            if isDwa(.compression)
            {
                try decodeDwa(packed, chunk.expected, planes, .channels.toSlice(), toLinear, ref scratch.dwa, ref scratch.piz, ref scratch.unpacked, ref scratch.reordered)
                return scratch.reordered.toSlice()
            }

            if isJ2k(.compression)
            {
                try decodeJ2k(packed, chunk.expected, .compression, chunk.width, chunk.rows, planes, ref scratch.reordered)
                return scratch.reordered.toSlice()
            }

            if .compression == ZstdCompression
            {
                listSampleRuns(planes, firstRow, rows, ref scratch.runs)
                try decodeZstdSamples(packed, chunk.expected, scratch.runs.toSlice(), ref scratch.reordered)
            }
            else
            {
                // RLE and ZIP share the same byte-plane predictor.
                try .unpackBytes(packed, chunk, scratch)
                undoZipPredictor(scratch.unpacked.toSlice(), ref scratch.reordered)
            }

            return try .arrangeSamples(scratch.reordered.toSlice(), chunk, scratch.planes.toSlice(), ref scratch.separated)
        }

        return try .arrangeSamples(packed, chunk, scratch.planes.toSlice(), ref scratch.separated)
    }

    // Checks the size of the unpacked samples of a chunk, and separates the planes of subsampled channels.
    #[Swag.Inline]
    private mtd const arrangeSamples(pixels: [..] const u8, chunk: ChunkRegion, planes: [..] const ChunkPlane, separated: *Array!{u8})->[..] const u8 fail
        where result from pixels or separated
        where ends separated
    {
        if pixels.count != chunk.expected
        {
            fail InvalidFormatError{"OpenEXR scanline chunk has an invalid size"}
        }

        if .unitSampling
        {
            return pixels
        }

        separatePlanes(pixels, planes, cast(u64, chunk.relativeY), cast(u64, chunk.rows), separated)
        return separated.toSlice()
    }

    #[Swag.Inline]
    mtd const writeScanlineChunk(image: *Image, packed: [..] const u8, chunk: ChunkRegion, layout: ScanlineLayout, toLinear: [..] const u16, scratch: *ScanlineScratch) fail
        where ends scratch
    {
        let group = layout.group

        // A lone half channel goes from its byte planes straight to the image.
        if layout.packed and
           .channels.count == 1 and
           image.pixelFormat == .GrayF16 and
           .compression and
           .compression < PizCompression and
           packed.count < chunk.expected
        {
            try .unpackBytes(packed, chunk, scratch)
            writeGrayZipHalfChunk(image, scratch.unpacked.toSlice(), chunk.firstX, chunk.relativeY, chunk.width, chunk.rows)
            return
        }

        let pixels = try .unpackChunk(packed, chunk, toLinear, scratch)
        if not layout.packed
        {
            writeGroupPlanes(image, group, pixels, scratch.planes.toSlice(), cast(u64, chunk.firstX), layout.chroma)
            return
        }

        let offsets        = chunk.width == layout.width ? layout.offsets : memberOffsets(deref group, chunk.width)
        let sourceRowBytes = chunk.expected / cast(u64, chunk.rows)
        if group.kind == .Gray
        {
            let gray  = offsets[LumaMember]
            let alpha = offsets[AlphaMember]
            if image.pixelFormat.bitDepth() == 16
            {
                writeGrayHalfChunk(image, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, gray, alpha, sourceRowBytes)
                return
            }

            let grayBytes  = group.halfMask & (1_u8 << LumaMember) ? 2_u64 : 4_u64
            let alphaBytes = group.halfMask & (1_u8 << AlphaMember) ? 2_u64 : 4_u64
            writeGrayFloatChunk(image, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, gray, grayBytes, alpha, alphaBytes, sourceRowBytes)
            return
        }

        let colors: [4] u64 = [offsets[RedMember], offsets[GreenMember], offsets[BlueMember], offsets[AlphaMember]]
        if image.pixelFormat.bitDepth() == 16
        {
            writePackedColorChunk!{u16}(image, colors, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, sourceRowBytes)
        }
        else if not group.halfMask
        {
            writePackedColorChunk!{u32}(image, colors, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, sourceRowBytes)
        }
        else
        {
            writeMixedColorChunk(image, colors, group.halfMask, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, sourceRowBytes)
        }
    }

    // Returns whether a chunk takes enough work for a look at the last ones.
    #[Swag.Inline]
    mtd const isCacheable(chunk: ScanlineChunk, layout: ScanlineLayout)->bool
        => .compression and not .tiled and layout.packed and (chunk.isSmall() or chunk.isLarge())

    mtd const parallelCompressedBytes()->u64
    {
        // ZIPS invests in a separate Deflate stream and Huffman tables for every row.
        if .compression == 2 and .chunkCount >= 128
        {
            return 192 * 1024
        }

        // Transform coding takes more time per byte than ZIP, so fewer bytes are worth distributing.
        if isDwa(.compression) or isJ2k(.compression)
        {
            return 128 * 1024
        }

        return ParallelZipBytes
    }

    #[Swag.Inline]
    func scanlineWork(chunk: ScanlineChunk)->u64
    {
        // Inflating bytes costs considerably more than copying stored scanlines.
        let inflateBytes = chunk.pixels.count < chunk.expected ? chunk.pixels.count : 0
        return inflateBytes + (chunk.expected >> 5)
    }

    func unequalScanlineWork(work: [..] const ScanlineChunk)->bool
    {
        var lightest = Swag.U64.Max
        var heaviest: u64
        for quarter in 4_u64
        {
            var weight: u64
            let first = quarter * work.count / 4
            let end   = (quarter + 1) * work.count / 4
            for chunkIndex in first until end
            {
                weight += scanlineWork(work[chunkIndex])
            }

            lightest = Math.min(lightest, weight)
            heaviest = Math.max(heaviest, weight)
        }

        // Equal-sized ranges preserve locality for the common, uniformly packed case.
        return heaviest > 2 * lightest
    }

    mtd const partitionScanlineBatches(work: [..] const ScanlineChunk, compressedBytes, batches: u64, ends: [..] u64)
    {
        ends[0]       = 0
        ends[batches] = work.count
        if not compressedBytes or work.count < batches * 4 or not unequalScanlineWork(work)
        {
            for batch in 1 until batches
            {
                ends[batch] = batch * work.count / batches
            }

            return
        }

        // Keep neighboring chunks together so each batch can reuse its decoder.
        let total = compressedBytes + ((.pixelBytes * cast(u64, .width) * cast(u64, .height)) >> 5)
        var accumulated: u64
        var next:        u64
        for batch in 1 until batches
        {
            let target = batch * total / batches
            let limit  = work.count - (batches - batch)
            while next < limit and (next == ends[batch - 1] or accumulated < target)
            {
                accumulated += scanlineWork(work[next])
                next        += 1
            }

            ends[batch] = next
        }
    }

    #[Swag.NoInline]
    mtd const levelChunkCount(level: Level)->u64 => .tiled ? level.tilesX * level.tilesY : .chunkCount

    // Locates one chunk of a level and rejects a chunk that `seenChunks` already holds.
    mtd const readChunk(buffer: [..] const u8, level: Level, chunkIndex: u64, index: u32, multipart: bool, linesPerChunk: u64, seenChunks: *Array!{bool}, maxDecodedBytes: u64)->ScanlineChunk fail
        where result from buffer
        where ends seenChunks
    {
        if .tiled
        {
            return try .readTileChunk(buffer, level, chunkIndex, index, multipart, seenChunks, maxDecodedBytes)
        }

        return try .readScanlineChunk(buffer, chunkIndex, index, multipart, linesPerChunk, seenChunks, maxDecodedBytes)
    }

    // The display window applies to complete images at the original resolution.
    mtd const showsDisplayWindow(frame: FrameSource, options: DecodeOptions)->bool
    {
        let group = ref .groups[frame.group]
        return options.useExrDisplayWindow and
               not frame.level and
               group.xSampling == 1 and
               group.ySampling == 1
    }

    mtd const frameInfo(frame: FrameSource, multipart: bool, options: DecodeOptions)->ImageFrameInfo
    {
        let group = ref .groups[frame.group]
        let level = .levels[frame.level]
        var result: #returntype
        result.pixelFormat = group.pixelFormat
        if .showsDisplayWindow(frame, options)
        {
            result.width  = cast(s32, .windows.display.width())
            result.height = cast(s32, .windows.display.height())
            result.x      = .windows.display.xMin
            result.y      = .windows.display.yMin
        }
        else
        {
            result.width  = level.width / cast(s32, group.xSampling)
            result.height = level.height / cast(s32, group.ySampling)
            result.x      = .windows.data.xMin / cast(s32, group.xSampling)
            result.y      = .windows.data.yMin / cast(s32, group.ySampling)
        }

        result.level = level.x
        result.layer = frame.group
        if .levels.count > 1
        {
            result.kind = .Texture
        }
        else if frame.group
        {
            result.kind = .Layer
        }
        else
        {
            result.kind = multipart ? .Page : .Still
        }

        if .name.count and group.name.count
        {
            result.name = Format.toString("%.%", .name, group.name)
        }
        else
        {
            result.name = .name.count ? .name : group.name
        }

        return result
    }

    mtd const projectDisplay(source: *const Image, frame: ImageFrameInfo)->Image
    {
        let data    = .windows.data
        let display = .windows.display
        var result  = source.createSimilar(frame.width, frame.height)
        Slice.clear(result.pixels.toSlice())

        let left   = Math.max(data.xMin, display.xMin)
        let top    = Math.max(data.yMin, display.yMin)
        let right  = Math.min(data.xMax, display.xMax)
        let bottom = Math.min(data.yMax, display.yMax)
        if right < left or bottom < top
        {
            return result
        }

        // File coordinates are top-down while both owned buffers store their bottom row first.
        let bytesPerPixel = cast(u64, result.bytesPerPixel)
        let srcStride     = cast(u64, source.rowStride)
        let dstStride     = cast(u64, result.rowStride)
        let srcX          = cast(u64, cast(s64, left) - data.xMin) * bytesPerPixel
        let dstX          = cast(u64, cast(s64, left) - display.xMin) * bytesPerPixel
        let srcY          = cast(u64, cast(s64, data.yMax) - bottom)
        let dstY          = cast(u64, cast(s64, display.yMax) - bottom)
        let rowBytes      = cast(u64, cast(s64, right) - left + 1) * bytesPerPixel
        let rows          = cast(u64, cast(s64, bottom) - top + 1)
        for row in rows
        {
            let sourceStart = (srcY + row) * srcStride + srcX
            let targetStart = (dstY + row) * dstStride + dstX
            Slice.copy(result.pixels.toSlice()[targetStart until targetStart + rowBytes], source.pixels.toSlice()[sourceStart until sourceStart + rowBytes])
        }

        return result
    }

    mtd const decode(buffer: [..] const u8, source: FrameSource, multipart: bool, options: DecodeOptions)->Image fail
    {
        var result: #returntype
        let frame = .frameInfo(source, multipart, options)
        if not options.decodePixels
        {
            result.init(frame.width, frame.height, frame.pixelFormat)
            result.setColorEncoding(.Linear)
        }
        else
        {
            result = try .decodeData(buffer, source, multipart, options)
            if .showsDisplayWindow(source, options) and
               (frame.x != .windows.data.xMin or
                frame.y != .windows.data.yMin or
                frame.width != .width or
                frame.height != .height)
            {
                result = .projectDisplay(ref result, frame)
            }
        }

        if options.decodeMetadata
        {
            result.metadata.add(windowMetadata(.windows))
        }

        return result
    }

    // Half lookup that DWA planes and perceptually linear B44 channels need.
    mtd const linearTable()->Array!{u16}
    {
        if isDwa(.compression)
        {
            return buildDwaLinearTable()
        }

        if isB44(.compression)
        {
            for ref channel in .channels where channel.pLinear
            {
                return buildB44LinearTable()
            }
        }

        return {}
    }

    mtd const decodeData(buffer: [..] const u8, source: FrameSource, multipart: bool, options: DecodeOptions)->Image fail
    {
        let index  = source.part
        let group  = ref .groups[source.group]
        let level  = .levels[source.level]
        let width  = level.width / cast(s32, group.xSampling)
        let height = level.height / cast(s32, group.ySampling)
        var result: #returntype
        result.init(width, height, group.pixelFormat)
        result.setColorEncoding(.Linear)
        result.allocPixels()

        if .deep
        {
            try .decodeDeep(buffer, deref group, level, index, multipart, options, ref result)
            return result
        }

        let linesPerChunk = scanlinesPerChunk(.compression)
        let toLinear      = .linearTable()
        var seenRows: Array!{bool}
        var chroma:   ChromaPlanes
        var layout:   ScanlineLayout = {group: group, offsets: memberOffsets(deref group, level.width), width: level.width}
        layout.packed = .unitSampling and group.kind != .Chroma and not group.hasIntegers
        if group.kind == .Chroma
        {
            let sampling = .channels[group.members[RedChromaMember]].xSampling
            chroma.init(cast(u64, width), cast(u64, height), sampling)
            chroma.weights = .luminanceWeights
            layout.chroma  = ref chroma
        }

        try .decodeChunks(buffer, level, index, multipart, linesPerChunk, options, ref result, ref layout, toLinear.toSlice(), ref seenRows)
        if group.kind == .Chroma
        {
            chroma.reconstruct(ref result)
        }

        return result
    }

    private mtd const decodeChunks(buffer: [..] const u8, level: Level, index: u32, multipart: bool, linesPerChunk: u64, options: DecodeOptions, image: *Image, layout: *const ScanlineLayout, toLinear: [..] const u16, seenRows: *Array!{bool}) fail
    {
        if .tiled
        {
            // Tiles own disjoint pixels, so workers can decode them in any order.
            let tiles         = level.tilesX * level.tilesY
            let parallelTiles = .compression and
                                tiles >= 2 and
                                buffer.count >= .parallelCompressedBytes() and
                                Swag.workerCount() > 1
            if parallelTiles
            {
                try .decodeBatches(buffer, level, index, multipart, linesPerChunk, false, options, image, layout, toLinear, seenRows)
                return
            }

            #[Swag.NoInline]
            func decodeTiles(part: *const Part, buffer: [..] const u8, level: Level, index: u32, multipart: bool, maxDecodedBytes: u64, image: *Image, layout: *const ScanlineLayout, toLinear: [..] const u16) fail
            {
                var seenTiles: Array!{bool}
                var scratch:   ScanlineScratch = {}
                for chunkIndex in level.tilesX * level.tilesY
                {
                    let chunk = try part.readTileChunk(buffer, level, chunkIndex, index, multipart, ref seenTiles, maxDecodedBytes)
                    try part.writeScanlineChunk(image, chunk.pixels, chunk.region, deref layout, toLinear, ref scratch)
                }
            }

            try decodeTiles(me, buffer, level, index, multipart, options.maxDecodedBytes, image, layout, toLinear)
            return
        }

        // Wide images can spend enough time packing stored samples to benefit from workers.
        const LargeImageBytes = 64_u64 * 1024 * 1024
        let largePacking = .pixelBytes * cast(u64, .width) >= 8 * 1024 and
                           buffer.count >= LargeImageBytes and
                           image.byteCount >= LargeImageBytes

        // A fully stored single part needs a table entry and a scanline header per block.
        let compressed = .compression and
                         buffer.count >= .parallelCompressedBytes() and
                         image.byteCount >= 1024 * 1024 and
                         (multipart or buffer.count < .tableOffset + .chunkCount * 16 + image.byteCount)

        // Only index the smaller ZIPS files when workers can split their scanlines.
        let parallelCompression = compressed and (buffer.count >= ParallelZipBytes or Swag.workerCount() > 1)
        let minimumChunks       = scanlinesPerChunk(.compression) == 256 ? 2_u64 : 8_u64
        if .chunkCount >= minimumChunks and (largePacking or parallelCompression)
        {
            try .decodeBatches(buffer, level, index, multipart, linesPerChunk, largePacking, options, image, layout, toLinear, seenRows)
            return
        }

        var scratch: ScanlineScratch = {}
        var caches:  ScanlineCaches
        for chunkIndex in .chunkCount
        {
            let chunk     = try .readScanlineChunk(buffer, chunkIndex, index, multipart, linesPerChunk, seenRows, options.maxDecodedBytes)
            let cacheable = .isCacheable(chunk, deref layout)
            if cacheable and caches.copyRepeated(image, chunk)
            {
                continue
            }

            try .writeScanlineChunk(image, chunk.pixels, chunk.region, deref layout, toLinear, ref scratch)
            if cacheable
            {
                caches.remember(chunk)
            }
        }
    }
}

func readVersion(buffer: [..] const u8)->u32 fail
{
    if buffer.count < 9 or Math.readLittleEndian!{u32}(buffer, 0) != Magic
    {
        fail InvalidFormatError{"OpenEXR signature or header is truncated"}
    }

    let version = Math.readLittleEndian!{u32}(buffer, 4)
    if (version & 0xFF) != 2
    {
        fail UnsupportedFormatError{"OpenEXR file version is not 2"}
    }

    return version
}

// Parses the header and offset table of every part.
func readParts(buffer: [..] const u8, version: u32, options: DecodeOptions)->Array!{Part} fail
    where result from buffer
{
    let multipart = (version & MultipartFlag) != 0
    var offset    = 8_u64
    var parts: #returntype
    for
    {
        try options.checkFrameCount(parts.count + 1)
        var part = try Part.parse(buffer, ref offset, multipart, (version & TiledFlag) != 0, options)
        parts.add(#move part)
        if not multipart
        {
            break
        }

        if offset >= buffer.count
        {
            fail InvalidFormatError{"OpenEXR part headers are not terminated"}
        }

        if not buffer[offset]
        {
            offset += 1
            break
        }
    }

    for ref part in parts
    {
        offset = try part.readChunkTable(buffer.count, offset)
    }

    var isIncomplete = false
    for ref part in parts
    {
        isIncomplete = part.prepareFoundOffsets(buffer) or isIncomplete
    }

    // The chunks of every part follow the last table.
    while isIncomplete and offset
    {
        let start = offset
        var index = 0_u64
        if version & MultipartFlag
        {
            if buffer.count - offset < 4
            {
                break
            }

            index  = Math.readLittleEndian!{u32}(buffer, offset)
            offset += 4
            if index >= parts.count
            {
                break
            }
        }

        offset = parts[index].findChunk(buffer, start, offset)
    }

    return parts
}

// Describes every image of the file, and lists what each one shows in `frames`.
private func listFrames(parts: [..] const Part, multipart: bool, options: DecodeOptions, frames: *Array!{FrameSource})->ImageSetInfo fail
    where ends frames
{
    var result: #returntype
    for ref part, index in parts
    {
        try options.checkFrameCount(frames.count + part.groups.count * part.levels.count)
        for group in cast(u32, part.groups.count)
        {
            for level in cast(u32, part.levels.count)
            {
                let frame: FrameSource = {cast(u32, index), group, level}
                result.frames.add(part.frameInfo(frame, multipart, options))
                frames.add(frame)
            }
        }
    }

    return result
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .bytes keeps buffer
        where .parts keeps buffer
        where ends .frames
        where ends .parts
    {
        let version   = try readVersion(buffer)
        let multipart = (version & MultipartFlag) != 0
        var parts     = try readParts(buffer, version, options)
        var frames: Array!{FrameSource}
        let result    = try listFrames(parts.toSlice(), multipart, options, ref frames)
        .frames    = #move frames
        .parts     = #move parts
        .multipart = multipart
        .bytes     = buffer
        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .frames.count
        {
            fail InvalidFormatError{"OpenEXR image index is out of range"}
        }

        let frame = .frames[index]
        return try .parts[frame.part].decode(unwrap .bytes, frame, .multipart, options)
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"EXR - OpenEXR", ".exr"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let version = try readVersion(buffer)
        if version & MultipartFlag
        {
            let parts = try readParts(buffer, version, options)
            var frames: Array!{FrameSource}
            discard try listFrames(parts.toSlice(), true, options, ref frames)
            return try parts[0].decode(buffer, frames[0], true, options)
        }

        try options.checkFrameCount(1)
        var offset = 8_u64
        var part   = try Part.parse(buffer, ref offset, false, (version & TiledFlag) != 0, options)
        offset = try part.readChunkTable(buffer.count, offset)
        if part.prepareFoundOffsets(buffer)
        {
            while offset
            {
                offset = part.findChunk(buffer, offset, offset)
            }
        }

        return try part.decode(buffer, {}, false, options)
    }
}
