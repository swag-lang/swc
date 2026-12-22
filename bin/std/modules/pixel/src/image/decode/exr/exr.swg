//! Format: OpenEXR scanline and tiled decoder.
//! Supported: Single-part and multipart RGB, RGBA, or Y scanline and level-zero tiled images,
//!            with half/float channels and no compression, RLE, ZIPS, ZIP, or PIZ lossless compression.
//!            PXR24, B44/B44A and DWAA/DWAB decode half and float channels.
//!            Single-part multiview images can read the unqualified channels of their default view.
//!            An auxiliary Z plane does not affect the default color projection.
//!            Retains both header windows and can project onto the display window.
//! Not supported: Lower mipmap/ripmap levels, deep, subsampled, UINT, HTJ2K data,
//!                or selecting named views and layers.
//! Role: This file reconstructs high-dynamic-range channels into half/full-float Pixel images.
//
#global namespace Exr

using Core, Core.Errors, Core.Math

const Magic            = 20000630_u32
const RleCompression   = 1_u8
const ParallelZipBytes = 512_u64 * 1024
const MipmapLevels     = 1_u8
const RipmapLevels     = 2_u8

#[Swag.Inline]
func scanlinesPerChunk(compression: u8)->u64
{
    switch compression
    {
    case 3, Pxr24Compression: return 16
    case PizCompression, B44Compression, B44ACompression, DwaaCompression: return 32
    case DwabCompression:     return 256
    default: return 1
    }
}

struct Channel
{
    name:      string     // Borrows the encoded channel list.
    pixelType: u32
    pLinear:   bool
}

struct TileDescription
{
    width, height:  u32
    mode, rounding: u8
}

func levelTileCount(extent: u64, tileSize: u32)->u64 => (extent - 1) / tileSize + 1

func nextLevelExtent(extent: u64, rounding: u8)->u64 => Math.max(1_u64, (extent + rounding) / 2)

func axisTileCount(extent: u64, tileSize: u32, rounding: u8)->u64
{
    var current = extent
    var count   = levelTileCount(current, tileSize)
    while current > 1
    {
        current = nextLevelExtent(current, rounding)
        count   += levelTileCount(current, tileSize)
    }

    return count
}

impl TileDescription
{
    mtd const tableChunkCount(width, height: u64)->u64
    {
        if .mode == RipmapLevels
        {
            // Ripmaps store every pair of axis levels. Each axis sum fits in 32 bits for signed 32-bit data windows.
            return axisTileCount(width, .width, .rounding) * axisTileCount(height, .height, .rounding)
        }

        var levelWidth  = width
        var levelHeight = height
        var count       = levelTileCount(width, .width) * levelTileCount(height, .height)
        if .mode == MipmapLevels
        {
            while levelWidth > 1 or levelHeight > 1
            {
                levelWidth  = nextLevelExtent(levelWidth, .rounding)
                levelHeight = nextLevelExtent(levelHeight, .rounding)
                count       += levelTileCount(levelWidth, .width) * levelTileCount(levelHeight, .height)
            }
        }

        return count
    }
}

internal struct Decoder { bytes: maybe [..] const u8; parts: Array!{Part}; multipart, tiledVersion: bool }

#[Swag.Inline]
func readF32(source: [*] const u8)->f32 => cast #bit (f32, Math.readLittleEndian!{u32}(source))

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

func readWindow(source: [*] const u8)->Window =>
{cast #bit(s32, Math.readLittleEndian!{u32}(source)),
 cast #bit(s32, Math.readLittleEndian!{u32}(source + 4)),
 cast #bit(s32, Math.readLittleEndian!{u32}(source + 8)),
 cast #bit(s32, Math.readLittleEndian!{u32}(source + 12))}

// Copies the original OpenEXR bounds from metadata produced with [[Pixel.DecodeOptions.decodeMetadata]].
// The same bounds are returned for data-window and display-window decoding. Returns false when the
// metadata is absent or malformed, leaving `output` untouched.
public func readWindows(metadata: [..] const ImageMetadata, output: *Windows)->bool
{
    for ref record in metadata
    {
        if record.signature == Magic and record.isTag("windows") and record.value.count == 32
        {
            let bytes   = record.value.storage()
            let data    = readWindow(bytes)
            let display = readWindow(bytes + 16)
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
            bytes.addNative(Math.nativeToLittleEndian(cast #bit(u32, coordinate)))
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
{
    let start = deref offset
    if start >= buffer.count
    {
        fail InvalidFormatError{"OpenEXR header string is not terminated"}
    }

    let source = buffer.buffer + start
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
    return cast(string, Swag.makeSlice(source, length))
}

func parseChannels(payload: [..] const u8)->Array!{Channel} fail
{
    var result: #returntype
    var offset = 0_u64
    while offset < payload.count and payload[offset]
    {
        let name = try readText(payload, ref offset)
        if offset + 16 > payload.count
        {
            fail InvalidFormatError{"OpenEXR channel entry is truncated"}
        }

        let pixelType = Math.readLittleEndian!{u32}(payload.buffer + offset)
        let xSampling = Math.readLittleEndian!{u32}(payload.buffer + offset + 8)
        let ySampling = Math.readLittleEndian!{u32}(payload.buffer + offset + 12)
        if pixelType != 1 and pixelType != 2
        {
            fail UnsupportedFormatError{"OpenEXR UINT channels are not supported"}
        }

        if xSampling != 1 or ySampling != 1
        {
            fail UnsupportedFormatError{"OpenEXR subsampled channels are not supported"}
        }

        for ref channel in result
        {
            if channel.name == name
            {
                fail InvalidFormatError{"OpenEXR channel name is duplicated"}
            }
        }

        var channel: Channel
        channel.name      = name
        channel.pixelType = pixelType
        channel.pLinear   = payload[offset + 4] != 0
        result.add(channel)
        offset += 16
    }

    if offset >= payload.count or payload[offset] != 0
    {
        fail InvalidFormatError{"OpenEXR channel list is not terminated"}
    }

    return result
}

func hasMultipleViews(payload: [..] const u8)->bool fail
{
    var offset, count: u64
    while offset < payload.count
    {
        if payload.count - offset < 4
        {
            fail InvalidFormatError{"OpenEXR multiview name length is truncated"}
        }

        let length = cast(u64, Math.readLittleEndian!{u32}(payload.buffer + offset))
        offset += 4
        if not length or length > payload.count - offset
        {
            fail InvalidFormatError{"OpenEXR multiview name has an invalid length"}
        }

        offset += length
        count  += 1
    }

    return count > 1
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
            let first       = zipPrefix16(Simd.load(data.buffer + offset))
            let second      = zipPrefix16(Simd.load(data.buffer + offset + 16))
            let third       = zipPrefix16(Simd.load(data.buffer + offset + 32))
            let fourth      = zipPrefix16(Simd.load(data.buffer + offset + 48))
            let carrySecond = carry + Simd.shuffle(first, Last)
            let carryThird  = carrySecond + Simd.shuffle(second, Last)
            let carryFourth = carryThird + Simd.shuffle(third, Last)
            Simd.store(data.buffer + offset, (first + carry) ^ Bias)
            Simd.store(data.buffer + offset + 16, (second + carrySecond) ^ Bias)
            Simd.store(data.buffer + offset + 32, (third + carryThird) ^ Bias)
            Simd.store(data.buffer + offset + 48, (fourth + carryFourth) ^ Bias)
            carry  = carryFourth + Simd.shuffle(fourth, Last)
            offset += 64
        }
    }

    while data.count - offset >= 32
    {
        let first  = zipPrefix16(Simd.load(data.buffer + offset))
        let second = zipPrefix16(Simd.load(data.buffer + offset + 16))
        let middle = carry + Simd.shuffle(first, Last)
        Simd.store(data.buffer + offset, (first + carry) ^ Bias)
        Simd.store(data.buffer + offset + 16, (second + middle) ^ Bias)
        carry  = middle + Simd.shuffle(second, Last)
        offset += 32
    }

    if data.count - offset >= 16
    {
        let values    = zipPrefix16(Simd.load(data.buffer + offset))
        let nextCarry = carry + Simd.shuffle(values, Last)
        Simd.store(data.buffer + offset, (values + carry) ^ Bias)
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
{
    reordered.grow(data.count)
    reordered.count = data.count
    if not data.count
    {
        return
    }

    restoreZipPlanes(data)

    // Interleave the restored byte planes without reading beyond the last complete pair.
    let pairs  = data.count / 2
    let high   = data.buffer + data.count - pairs
    var offset = 0_u64
    while pairs - offset >= 16
    {
        let lowBytes  = Simd.load(data.buffer + offset)
        let highBytes = Simd.load(high + offset)
        let target    = reordered.storage() + offset * 2
        Simd.store(target, Simd.interleaveLow(lowBytes, highBytes))
        Simd.store(target + 16, Simd.interleaveHigh(lowBytes, highBytes))
        offset += 16
    }

    while offset < pairs
    {
        reordered[offset * 2]     = data[offset]
        reordered[offset * 2 + 1] = high[offset]
        offset += 1
    }

    if data.count & 1
    {
        reordered[offset * 2] = data[offset]
    }
}

func decodeRleScanline(packed: [..] const u8, expected: u64, decoded: *Array!{u8}) fail
{
    // Complete later packets overwrite any unconsumed bytes in the scratch row.
    const VectorBytes = #sizeof(Simd.U8x16)
    decoded.grow(expected)
    let output = decoded.storage()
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
                Simd.store(output + target, Simd.load(packed.buffer + source))
            }
            else
            {
                Memory.copy(output + target, packed.buffer + source, count)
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
                Simd.store(output + target, Simd.splat(value))
            }
            else
            {
                Memory.set(output + target, value, count)
            }

            source += 1
            target += count
        }
    }

    if target != expected
    {
        fail InvalidFormatError{"OpenEXR RLE scanline has an invalid decoded size"}
    }

    decoded.count = expected
}

func channelComponent(name: string)->s32
{
    switch name
    {
    case "R": return 0
    case "G": return 1
    case "B": return 2
    case "A": return 3
    case "Y": return 4
    }

    return -1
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
func loadCanonicalHalves(source: [*] const u8)->Simd.U16x8 => canonicalHalves(cast #bit(Simd.U16x8, Simd.load(source)))

#[Swag.Inline]
func loadColorSamples!{T}(source: [*] const u8)->Simd.U8x16
{
    #static if T == u16
    {
        return cast #bit(Simd.U8x16, loadCanonicalHalves(source))
    }
    else
    {
        return Simd.load(source)
    }
}

#[Swag.Inline]
func readColorSample!{T}(source: [*] const u8)->T
{
    #static if T == u16
    {
        return canonicalHalf(Math.readLittleEndian!{u16}(source))
    }
    else
    {
        return Math.readLittleEndian!{u32}(source)
    }
}

func writePackedColorRow!{T, ALPHA: bool}(source: [*] const u8, offsets: [4] u64, target: [*] u8, width: u64)
{
    const SampleBytes = #sizeof(T)
    const BlockPixels = 16 / SampleBytes
    const Stride      = SampleBytes * (ALPHA ? 4 : 3)
    let red   = source + offsets[0]
    let green = source + offsets[1]
    let blue  = source + offsets[2]

    var x: u64
    while width - x >= BlockPixels
    {
        let dst    = target + x * Stride
        let offset = x * SampleBytes
        let r      = loadColorSamples!{T}(red + offset)
        let g      = loadColorSamples!{T}(green + offset)
        let b      = loadColorSamples!{T}(blue + offset)
        #static if ALPHA
        {
            let a = loadColorSamples!{T}(source + offsets[3] + offset)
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
        let dst    = cast([*] T, target + x * Stride)
        let offset = x * SampleBytes
        dst[0] = readColorSample!{T}(red + offset)
        dst[1] = readColorSample!{T}(green + offset)
        dst[2] = readColorSample!{T}(blue + offset)
        #static if ALPHA
        {
            dst[3] = readColorSample!{T}(source + offsets[3] + offset)
        }

        x += 1
    }
}

func writePackedColorChunk!{T}(image: *Image, offsets: [4] u64, source: [..] const u8, firstX, firstRow, sourceWidth, rowCount: s32, sourceStride: u64)
{
    let width        = cast(u64, sourceWidth)
    let targetX      = cast(u64, firstX) * cast(u64, image.bytesPerPixel)
    let targetStride = cast(u64, image.rowStride)
    let hasAlpha     = image.bytesPerPixel == 4 * #sizeof(T)
    for row in rowCount
    {
        let targetY = image.height - firstRow - row - 1
        let target  = image.pixels.storage() + cast(u64, targetY) * targetStride + targetX
        let input   = source.buffer + cast(u64, row) * sourceStride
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

#[Swag.Inline]
func widenHalfSamples(source: [*] const u8)->Simd.U8x16
{
    var values: u64
    Memory.copy(ref values, source, 8)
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

#[Swag.Inline]
func loadMixedColorSamples(source: [*] const u8, sampleBytes: u64)->Simd.U8x16
{
    if sampleBytes == 2
    {
        return widenHalfSamples(source)
    }

    return Simd.load(source)
}

#[Swag.Inline]
func readMixedColorSample(source: [*] const u8, sampleBytes: u64)->u32
{
    if sampleBytes == 2
    {
        return cast #bit(u32, halfToFloat(Math.readLittleEndian!{u16}(source)))
    }

    return Math.readLittleEndian!{u32}(source)
}

func writeMixedColorRow!{ALPHA: bool}(source: [*] const u8, offsets, sampleBytes: [4] u64, target: [*] u8, width: u64)
{
    const Stride = ALPHA ? 16_u64 : 12_u64
    let redBytes   = sampleBytes[0]
    let greenBytes = sampleBytes[1]
    let blueBytes  = sampleBytes[2]
    let alphaBytes = sampleBytes[3]
    let redStep    = redBytes * 4
    let greenStep  = greenBytes * 4
    let blueStep   = blueBytes * 4
    let alphaStep  = alphaBytes * 4
    var redInput   = source + offsets[0]
    var greenInput = source + offsets[1]
    var blueInput  = source + offsets[2]
    var alphaInput = source + offsets[3]
    var dst        = target

    var x: u64
    while width - x >= 4
    {
        let r = loadMixedColorSamples(redInput, redBytes)
        let g = loadMixedColorSamples(greenInput, greenBytes)
        let b = loadMixedColorSamples(blueInput, blueBytes)
        #static if ALPHA
        {
            let a = loadMixedColorSamples(alphaInput, alphaBytes)
            PackedPixel.storeQuads!{Simd.U32x4, Simd.U64x2}(dst, r, g, b, a)
            alphaInput += alphaStep
        }
        else
        {
            PackedPixel.storeTriplets!{4}(dst, r, g, b)
        }

        redInput   += redStep
        greenInput += greenStep
        blueInput  += blueStep
        dst        += 4 * Stride
        x          += 4
    }

    while x < width
    {
        let values = cast([*] u32, dst)
        values[0] = readMixedColorSample(redInput, redBytes)
        values[1] = readMixedColorSample(greenInput, greenBytes)
        values[2] = readMixedColorSample(blueInput, blueBytes)
        #static if ALPHA
        {
            values[3]  = readMixedColorSample(alphaInput, alphaBytes)
            alphaInput += alphaBytes
        }

        redInput   += redBytes
        greenInput += greenBytes
        blueInput  += blueBytes
        dst        += Stride
        x          += 1
    }
}

func writeMixedColorChunk(image: *Image, offsets: [4] u64, halfChannels: u8, source: [..] const u8, firstX, firstRow, sourceWidth, rowCount: s32, rowBytes: u64)
{
    let width    = cast(u64, sourceWidth)
    let targetX  = cast(u64, firstX) * cast(u64, image.bytesPerPixel)
    let hasAlpha = image.bytesPerPixel == 16
    var sampleBytes: [4] u64
    for component in 4_u64
    {
        sampleBytes[component] = halfChannels & (1_u8 << component) ? 2 : 4
    }

    for row in rowCount
    {
        let targetY = image.height - firstRow - row - 1
        let target  = image.pixels.storage() + cast(u64, targetY) * cast(u64, image.rowStride) + targetX
        let input   = source.buffer + cast(u64, row) * rowBytes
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

func writeGrayHalfRow!{ALPHA: bool}(source: [*] const u8, target: [*] u8, width: u64, alphaFirst: bool)
{
    const PixelBytes = ALPHA ? 4_u64 : 2_u64
    let planeBytes = width * 2
    let gray       = alphaFirst ? source + planeBytes : source
    let alpha      = alphaFirst ? source : source + planeBytes
    #static if not ALPHA
    {
        discard alpha
    }

    var x: u64
    while width - x >= 8
    {
        let destination = cast([*] u16, target + x * PixelBytes)
        let luminance   = loadCanonicalHalves(gray + x * 2)
        #static if ALPHA
        {
            let opacity = loadCanonicalHalves(alpha + x * 2)
            Simd.store(destination, Simd.interleaveLow(luminance, opacity))
            Simd.store(destination + 8, Simd.interleaveHigh(luminance, opacity))
        }
        else
        {
            Simd.store(destination, luminance)
        }

        x += 8
    }

    while x < width
    {
        let destination = cast([*] u16, target + x * PixelBytes)
        destination[0] = canonicalHalf(Math.readLittleEndian!{u16}(gray + x * 2))
        #static if ALPHA
        {
            destination[1] = canonicalHalf(Math.readLittleEndian!{u16}(alpha + x * 2))
        }

        x += 1
    }
}

func writeGrayZipHalfChunk(image: *Image, source: [..] u8, firstX, firstRow, sourceWidth, rows: s32)
{
    restoreZipPlanes(source)
    let width        = cast(u64, sourceWidth)
    let planeBytes   = source.count / 2
    let low          = source.buffer
    let high         = low + planeBytes
    let targetX      = cast(u64, firstX) * cast(u64, image.bytesPerPixel) / 2
    let targetStride = cast(u64, image.rowStride) / 2
    let destination  = cast([*] u16, image.pixels.storage())
    for row in rows
    {
        let targetY = image.height - firstRow - row - 1
        let target  = destination + cast(u64, targetY) * targetStride + targetX
        let src     = cast(u64, row) * width
        var x: u64
        while width - x >= 16
        {
            let lo     = Simd.load(low + src + x)
            let hi     = Simd.load(high + src + x)
            let first  = canonicalHalves(cast #bit(Simd.U16x8, Simd.interleaveLow(lo, hi)))
            let second = canonicalHalves(cast #bit(Simd.U16x8, Simd.interleaveHigh(lo, hi)))
            Simd.store(target + x, first)
            Simd.store(target + x + 8, second)
            x += 16
        }

        while x < width
        {
            target[x] = canonicalHalf(Math.make16(high[src + x], low[src + x]))
            x         += 1
        }
    }
}

func writeGrayHalfChunk(image: *Image, source: [..] const u8, firstX, firstRow, sourceWidth, rows: s32, alphaFirst: bool)
{
    let width        = cast(u64, sourceWidth)
    let pixelBytes   = cast(u64, image.bytesPerPixel)
    let sourceStride = width * pixelBytes
    let targetX      = cast(u64, firstX) * pixelBytes
    let targetStride = cast(u64, image.rowStride)
    let hasAlpha     = image.pixelFormat == .GrayAlphaF16
    for row in rows
    {
        let targetY = image.height - firstRow - row - 1
        let target  = image.pixels.storage() + cast(u64, targetY) * targetStride + targetX
        let input   = source.buffer + cast(u64, row) * sourceStride
        if hasAlpha
        {
            writeGrayHalfRow!{true}(input, target, width, alphaFirst)
        }
        else
        {
            writeGrayHalfRow!{false}(input, target, width, false)
        }
    }
}

func writeGrayFloatChunk(image: *Image, source: [..] const u8, firstX, firstRow, sourceWidth, rows: s32, grayBytes, alphaBytes: u64, alphaFirst: bool)
{
    let width       = cast(u64, sourceWidth)
    let sourceBytes = width * (grayBytes + alphaBytes)
    let targetX     = cast(u64, firstX) * cast(u64, image.bytesPerPixel)
    for row in rows
    {
        let targetY = image.height - firstRow - row - 1
        let target  = image.pixels.storage() + cast(u64, targetY) * cast(u64, image.rowStride) + targetX
        let input   = source.buffer + cast(u64, row) * sourceBytes
        if not alphaBytes
        {
            Memory.copy(target, input, sourceBytes)
            continue
        }

        let gray  = alphaFirst ? input + width * alphaBytes : input
        let alpha = alphaFirst ? input : input + width * grayBytes
        let dst   = cast([*] u32, target)
        var x: u64
        while width - x >= 4
        {
            let luminance = cast #bit(Simd.U32x4, loadMixedColorSamples(gray + x * grayBytes, grayBytes))
            let opacity   = cast #bit(Simd.U32x4, loadMixedColorSamples(alpha + x * alphaBytes, alphaBytes))
            Simd.store(dst + x * 2, Simd.interleaveLow(luminance, opacity))
            Simd.store(dst + x * 2 + 4, Simd.interleaveHigh(luminance, opacity))
            x += 4
        }

        while x < width
        {
            dst[x * 2]     = readMixedColorSample(gray + x * grayBytes, grayBytes)
            dst[x * 2 + 1] = readMixedColorSample(alpha + x * alphaBytes, alphaBytes)
            x += 1
        }
    }
}

func writeGrayscaleChunk(image: *Image, channels: [..] const Channel, source: [..] const u8, firstX, sourceWidth, firstY, rowCount, yMin: s32) fail
{
    var offset = 0_u64
    for row in rowCount
    {
        let fileY   = firstY + row
        let targetY = image.height - (fileY - yMin) - 1
        if targetY < 0 or targetY >= image.height
        {
            fail InvalidFormatError{"OpenEXR scanline lies outside the data window"}
        }

        for ref channel in channels
        {
            let bytes        = channel.pixelType == 1 ? 2_u64 : 4_u64
            let channelBytes = cast(u64, sourceWidth) * bytes
            if channelBytes > source.count - offset
            {
                fail InvalidFormatError{"OpenEXR channel pixels are truncated"}
            }

            let component = channelComponent(channel.name)
            if component >= 0
            {
                for x in sourceWidth
                {
                    let input  = source.buffer + offset + cast(u64, x) * bytes
                    let value  = channel.pixelType == 1 ? halfToFloat(Math.readLittleEndian!{u16}(input)) : readF32(input)
                    let target = image.pixels.storage() + cast(u64, targetY) * cast(u64, image.rowStride) + cast(u64, firstX + x) * image.bytesPerPixel
                    var pixel  = readPixelValue(target, image.pixelFormat)
                    switch component
                    {
                    case 0:
                        pixel.r = value

                    case 1:
                        pixel.g = value

                    case 2:
                        pixel.b = value

                    case 3:
                        pixel.a = value

                    case 4:
                        pixel.r = value
                        pixel.g = value
                        pixel.b = value
                    }

                    writePixelValue(target, image.pixelFormat, pixel)
                }
            }

            offset += channelBytes
        }
    }

    if offset != source.count
    {
        fail InvalidFormatError{"OpenEXR chunk has bytes after its channel data"}
    }
}

struct ScanlineLayout
{
    channelOffsets:        [4] u64
    toLinear:              maybe [..] const u16     // Half lookup of DWA planes and perceptually linear B44 channels.
    grayBytes, alphaBytes: u8
    grayscale, grayHalf, halfColor, floatColor, alphaFirst: bool
}

struct ScanlineChunk
{
    pixels:   [..] const u8
    firstX:   s32
    firstY, relativeY, rows: s32
    width:    s32
    expected: u64
}

struct CachedScanlines
{
    pixels:         maybe [..] const u8
    firstRow, rows: s32
}

struct ScanlineCache
{
    entries: [2] CachedScanlines
    next:    u64
}

struct ScanlineScratch
{
    zlib:      Compress.ZLib
    piz:       PizScratch
    dwa:       DwaScratch
    unpacked:  Array!{u8}
    reordered: Array!{u8}
    smallCache, largeCache: ScanlineCache
}

struct Part
{
    channels:        Array!{Channel}
    compression:     u8
    info:            ImageFrameInfo
    windows:         Windows
    rowBytes:        u64
    colorPlaneBytes: [4] u64     // Byte offsets at width one, including all preceding planes.
    halfColorMask:   u8
    chunkCount:      u64
    tableChunkCount: u64
    tableOffset:     u64
    tiled:           bool
    tile:            TileDescription
    tilesX, tilesY:  u64
}

impl Part
{
    func parse(buffer: [..] const u8, offset: *u64, multipart, tiledVersion: bool, options: DecodeOptions)->Part fail
    {
        var result: #returntype
        result.compression = 255
        var hasDataWindow, hasDisplayWindow: bool
        var declaredChunks:  u32
        var hasChunkCount      = false
        var partType           = ""
        var tileDescription: TileDescription
        var hasTileDescription = false
        var multipleViews      = false
        while deref offset < buffer.count and buffer[deref offset]
        {
            let name = try readText(buffer, offset)
            let type = try readText(buffer, offset)
            if deref offset + 4 > buffer.count
            {
                fail InvalidFormatError{"OpenEXR attribute size is truncated"}
            }

            let size = cast(u64, Math.readLittleEndian!{u32}(buffer.buffer + deref offset))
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
                    result.windows.data = readWindow(payload.buffer)
                    hasDataWindow       = true
                }
                else
                {
                    result.windows.display = readWindow(payload.buffer)
                    hasDisplayWindow       = true
                }
            }
            else if name == "chunkCount" and type == "int"
            {
                if size != 4
                {
                    fail InvalidFormatError{"OpenEXR chunk count has an invalid size"}
                }

                declaredChunks = Math.readLittleEndian!{u32}(payload.buffer)
                hasChunkCount  = true
            }
            else if name == "name" and type == "string"
            {
                result.info.name = cast(string, payload)
            }
            else if name == "type" and type == "string"
            {
                partType = cast(string, payload)
            }
            else if name == "multiView" and type == "stringvector" and not multipart
            {
                multipleViews = try hasMultipleViews(payload)
            }
            else if name == "tiles" and type == "tiledesc"
            {
                if size != 9
                {
                    fail InvalidFormatError{"OpenEXR tile description has an invalid size"}
                }

                tileDescription.width    = Math.readLittleEndian!{u32}(payload.buffer)
                tileDescription.height   = Math.readLittleEndian!{u32}(payload.buffer + 4)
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

        result.tiled = multipart ? partType == "tiledimage" : tiledVersion
        if multipart and
           (not hasChunkCount or
            not result.info.name.count or
            (partType != "scanlineimage" and partType != "tiledimage"))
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

        if result.compression > DwabCompression
        {
            fail UnsupportedFormatError{"OpenEXR compression is not NONE, RLE, ZIPS, ZIP, PIZ, PXR24, B44, B44A, DWAA, or DWAB"}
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

        var hasR, hasG, hasB, hasY, hasAlpha, hasFloat: bool
        var filePixelBytes: u64
        for channel in result.channels
        {
            let component = channelComponent(channel.name)
            switch component
            {
            case 0:
                hasR = true

            case 1:
                hasG = true

            case 2:
                hasB = true

            case 3:
                hasAlpha = true

            case 4:
                hasY = true

            default:

                // Other views and the standard depth plane still occupy file storage.
                if channel.name != "Z" and (not multipleViews or not Utf8.contains(channel.name, "."))
                {
                    fail UnsupportedFormatError{"OpenEXR layered or auxiliary channels are not supported"}
                }
            }

            if component >= 0
            {
                hasFloat = hasFloat or channel.pixelType == 2
                if component < 4
                {
                    result.colorPlaneBytes[component] = filePixelBytes
                    if channel.pixelType == 1
                    {
                        result.halfColorMask |= 1_u8 << component
                    }
                }
            }

            filePixelBytes += channel.pixelType == 1 ? 2 : 4
        }

        result.rowBytes = filePixelBytes * cast(u64, width)
        if not (hasY or (hasR and hasG and hasB))
        {
            fail UnsupportedFormatError{"OpenEXR image has neither Y nor RGB color channels"}
        }

        if hasY and hasR and hasG and hasB
        {
            fail UnsupportedFormatError{"OpenEXR images with both Y and RGB channels are not supported"}
        }

        let grayscale = hasY and not (hasR and hasG and hasB)
        var format: PixelFormat
        if hasFloat
        {
            if grayscale
            {
                format = hasAlpha ? .GrayAlphaF32 : .GrayF32
            }
            else
            {
                format = hasAlpha ? .RGBAF32 : .RGBF32
            }
        }
        else
        {
            if grayscale
            {
                format = hasAlpha ? .GrayAlphaF16 : .GrayF16
            }
            else
            {
                format = hasAlpha ? .RGBAF16 : .RGBF16
            }
        }

        result.info.kind        = multipart ? .Page : .Still
        result.info.width       = cast(s32, width)
        result.info.height      = cast(s32, height)
        result.info.x           = result.windows.data.xMin
        result.info.y           = result.windows.data.yMin
        result.info.pixelFormat = format
        try checkWindow(result.windows.data, format, options)
        if options.useExrDisplayWindow
        {
            try checkWindow(result.windows.display, format, options)
        }

        if result.tiled
        {
            result.tile            = tileDescription
            result.tilesX          = levelTileCount(cast(u64, width), tileDescription.width)
            result.tilesY          = levelTileCount(cast(u64, height), tileDescription.height)
            result.chunkCount      = result.tilesX * result.tilesY
            result.tableChunkCount = tileDescription.tableChunkCount(cast(u64, width), cast(u64, height))
        }
        else
        {
            let linesPerChunk = scanlinesPerChunk(result.compression)
            result.chunkCount      = (cast(u64, height) + linesPerChunk - 1) / linesPerChunk
            result.tableChunkCount = result.chunkCount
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
    mtd const colorOffsets(width: s32)->[4] u64
    {
        var result: #returntype
        for component in result.count
        {
            result[component] = .colorPlaneBytes[component] * cast(u64, width)
        }

        return result
    }

    #[Swag.Inline]
    mtd const readScanlineChunk(buffer: [..] const u8, chunkIndex: u64, index: u32, multipart: bool, linesPerChunk: u64, seenRows: *Array!{bool}, maxDecodedBytes: u64)->ScanlineChunk fail
    {
        var chunkOffset = Math.readLittleEndian!{u64}(buffer.buffer + .tableOffset + chunkIndex * 8)
        let headerSize  = multipart ? 12_u64 : 8_u64
        if chunkOffset > buffer.count or headerSize > buffer.count - chunkOffset
        {
            fail InvalidFormatError{"OpenEXR chunk offset points outside the file"}
        }

        if multipart
        {
            if Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset) != index
            {
                fail InvalidFormatError{"OpenEXR chunk belongs to another part"}
            }

            chunkOffset += 4
        }

        let firstY     = cast #bit(s32, Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset))
        let packedSize = cast(u64, Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset + 4))
        if packedSize > buffer.count - chunkOffset - 8
        {
            fail InvalidFormatError{"OpenEXR chunk is truncated"}
        }

        let relativeY = cast(s64, firstY) - .info.y
        if relativeY < 0 or relativeY >= .info.height or cast(u64, relativeY) & (linesPerChunk - 1)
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

        let rows     = Math.min(cast(s32, linesPerChunk), .info.height - cast(s32, relativeY))
        let expected = .rowBytes * cast(u64, rows)
        if maxDecodedBytes and expected > maxDecodedBytes
        {
            fail UnsupportedFormatError{"OpenEXR chunk exceeds the decoded byte limit"}
        }

        return {pixels: buffer[chunkOffset + 8 until chunkOffset + 8 + packedSize], firstX: 0, firstY, relativeY: cast(s32, relativeY), rows, width: .info.width, expected}
    }

    #[Swag.Inline]
    mtd const readTileChunk(buffer: [..] const u8, chunkIndex: u64, index: u32, multipart: bool, seenTiles: *Array!{bool}, maxDecodedBytes: u64)->ScanlineChunk fail
    {
        var chunkOffset = Math.readLittleEndian!{u64}(buffer.buffer + .tableOffset + chunkIndex * 8)
        let headerSize  = multipart ? 24_u64 : 20_u64
        if chunkOffset < .tableOffset + .tableChunkCount * 8 or
           chunkOffset > buffer.count or
           headerSize > buffer.count - chunkOffset
        {
            fail InvalidFormatError{"OpenEXR tile chunk offset points outside the file"}
        }

        if multipart
        {
            if Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset) != index
            {
                fail InvalidFormatError{"OpenEXR tile chunk belongs to another part"}
            }

            chunkOffset += 4
        }

        let tileX      = cast(u64, Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset))
        let tileY      = cast(u64, Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset + 4))
        let levelX     = Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset + 8)
        let levelY     = Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset + 12)
        let packedSize = cast(u64, Math.readLittleEndian!{u32}(buffer.buffer + chunkOffset + 16))
        chunkOffset += 20
        if tileX >= .tilesX or tileY >= .tilesY
        {
            fail InvalidFormatError{"OpenEXR tile coordinate is outside the tile grid"}
        }

        if levelX or levelY
        {
            fail InvalidFormatError{"OpenEXR base tile offset points to another level"}
        }

        if packedSize > buffer.count - chunkOffset
        {
            fail InvalidFormatError{"OpenEXR tile chunk is truncated"}
        }

        let slot = tileY * .tilesX + tileX
        if seenTiles.count or slot != chunkIndex
        {
            if not seenTiles.count
            {
                if slot < chunkIndex
                {
                    fail InvalidFormatError{"OpenEXR tile occurs more than once"}
                }

                seenTiles.resize(.chunkCount)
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
        let width     = Math.min(cast(u64, .tile.width), cast(u64, .info.width) - relativeX)
        let height    = Math.min(cast(u64, .tile.height), cast(u64, .info.height) - relativeY)
        let rowBytes  = .rowBytes / cast(u64, .info.width) * width
        let expected  = rowBytes * height
        if maxDecodedBytes and expected > maxDecodedBytes
        {
            fail UnsupportedFormatError{"OpenEXR tile exceeds the decoded byte limit"}
        }

        return {pixels: buffer[chunkOffset until chunkOffset + packedSize], firstX: cast(s32, relativeX), firstY: .info.y + cast(s32, relativeY), relativeY: cast(s32, relativeY), rows: cast(s32, height), width: cast(s32, width), expected}
    }

    #[Swag.Inline]
    mtd const writeScanlineChunk(image: *Image, chunk: ScanlineChunk, layout: ScanlineLayout, scratch: *ScanlineScratch) fail
    {
        var pixels = chunk.pixels

        // OpenEXR writes the original bytes when compression cannot make the block smaller.
        if .compression and pixels.count < chunk.expected
        {
            if .compression == PizCompression
            {
                try decodePizScanlines(pixels, chunk.expected, cast(u64, chunk.width), cast(u64, chunk.rows), .channels.toSlice(), ref scratch.piz, ref scratch.reordered)
            }
            else if .compression == Pxr24Compression
            {
                try decodePxr24(pixels, chunk.expected, cast(u64, chunk.width), cast(u64, chunk.rows), .channels.toSlice(), scratch)
            }
            else if isB44(.compression)
            {
                try decodeB44(pixels, chunk.expected, cast(u64, chunk.width), cast(u64, chunk.rows), .channels.toSlice(), layout.toLinear orelse [], ref scratch.reordered)
            }
            else if isDwa(.compression)
            {
                try decodeDwa(pixels, chunk.expected, cast(u64, chunk.width), cast(u64, chunk.rows), .channels.toSlice(), unwrap layout.toLinear, scratch)
            }
            else
            {
                scratch.unpacked.clear()
                if .compression == RleCompression
                {
                    try decodeRleScanline(pixels, chunk.expected, ref scratch.unpacked)
                }
                else
                {
                    try scratch.zlib.decompress(ref scratch.unpacked, pixels, chunk.expected, maxOutputSize: chunk.expected)
                    if scratch.unpacked.count != chunk.expected
                    {
                        fail InvalidFormatError{"OpenEXR ZIP chunk has an invalid decoded size"}
                    }
                }

                // RLE and ZIP share the same byte-plane predictor.
                if layout.grayHalf and image.pixelFormat == .GrayF16
                {
                    writeGrayZipHalfChunk(image, scratch.unpacked.toSlice(), chunk.firstX, chunk.relativeY, chunk.width, chunk.rows)
                    return
                }

                undoZipPredictor(scratch.unpacked.toSlice(), ref scratch.reordered)
            }

            pixels = scratch.reordered.toSlice()
        }

        if pixels.count != chunk.expected
        {
            fail InvalidFormatError{"OpenEXR scanline chunk has an invalid size"}
        }

        if layout.grayHalf
        {
            writeGrayHalfChunk(image, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, layout.alphaFirst)
        }
        else if layout.grayscale
        {
            if layout.grayBytes
            {
                writeGrayFloatChunk(image, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, layout.grayBytes, layout.alphaBytes, layout.alphaFirst)
            }
            else
            {
                try writeGrayscaleChunk(image, .channels.toSlice(), pixels, chunk.firstX, chunk.width, chunk.firstY, chunk.rows, .info.y)
            }
        }
        else
        {
            let offsets        = chunk.width == .info.width ? layout.channelOffsets : .colorOffsets(chunk.width)
            let sourceRowBytes = chunk.expected / cast(u64, chunk.rows)
            if layout.halfColor
            {
                writePackedColorChunk!{u16}(image, offsets, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, sourceRowBytes)
            }
            else if layout.floatColor
            {
                writePackedColorChunk!{u32}(image, offsets, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, sourceRowBytes)
            }
            else
            {
                writeMixedColorChunk(image, offsets, .halfColorMask, pixels, chunk.firstX, chunk.relativeY, chunk.width, chunk.rows, sourceRowBytes)
            }
        }
    }

    #[Swag.Inline]
    mtd const decodeScanlineChunk(image: *Image, chunk: ScanlineChunk, layout: ScanlineLayout, scratch: *ScanlineScratch) fail
    {
        let packedSize = chunk.pixels.count
        let smallBlock = packedSize < chunk.expected / 4

        // A larger block is worth checking when decompression does enough work.
        let largeBlock = packedSize >= 4 * 1024 and packedSize < chunk.expected
        let cacheable  = .compression and (smallBlock or largeBlock)
        let cache      = smallBlock ? ref scratch.smallCache : ref scratch.largeCache
        if cacheable
        {
            for entry in cache.entries
            {
                let packed = entry.pixels

                // Check the last word of a large block before comparing all its bytes.
                if packed and
                   entry.rows == chunk.rows and
                   packed.count == packedSize and
                   (smallBlock or
                    Math.readLittleEndian!{u32}(packed.buffer + packedSize - 4) == Math.readLittleEndian!{u32}(chunk.pixels.buffer + packedSize - 4)) and
                   Memory.compare(packed.buffer, chunk.pixels.buffer, packedSize) == 0
                {
                    let rowBytes = cast(u64, image.rowStride)
                    let first    = cast(u64, image.height - chunk.relativeY - chunk.rows) * rowBytes
                    let previous = cast(u64, image.height - entry.firstRow - chunk.rows) * rowBytes
                    let output   = image.pixels.storage()
                    Memory.copy(output + first, output + previous, cast(u64, chunk.rows) * rowBytes)
                    return
                }
            }
        }

        try .writeScanlineChunk(image, chunk, layout, scratch)
        if cacheable
        {
            cache.entries[cache.next] = {pixels: chunk.pixels, firstRow: chunk.relativeY, rows: chunk.rows}
            cache.next ^= 1
        }
    }

    mtd const parallelCompressedBytes()->u64
    {
        // ZIPS invests in a separate Deflate stream and Huffman tables for every row.
        if .compression == 2 and .chunkCount >= 128
        {
            return 192 * 1024
        }

        // DWA spends its time on transforms, so few compressed bytes already hold many samples.
        if isDwa(.compression)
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

    mtd const partitionScanlineBatches(work: [..] const ScanlineChunk, compressedBytes, batches: u64, ends: [*] u64)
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
        let total = compressedBytes + (.rowBytes * cast(u64, .info.height) >> 5)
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
    mtd const decodeScanlineBatches(buffer: [..] const u8, index: u32, multipart: bool, linesPerChunk: u64, largePacking: bool, options: DecodeOptions, image: *Image, layout: *const ScanlineLayout, seenRows: *Array!{bool}) fail
    {
        var chunks: Array!{ScanlineChunk}
        chunks.reserve(.chunkCount)
        var indexError:      Swag.Error
        var compressedBytes: u64
        for chunkIndex in .chunkCount
        {
            catch
            {
                let chunk = try .readScanlineChunk(buffer, chunkIndex, index, multipart, linesPerChunk, seenRows, options.maxDecodedBytes)
                if chunk.pixels.count < chunk.expected
                {
                    compressedBytes += chunk.pixels.count
                }

                chunks.add(chunk)
            } into indexError
            if not indexError.isEmpty()
            {
                break
            }
        }

        let workers = chunks.count >= 2 and (largePacking or compressedBytes >= .parallelCompressedBytes()) ? Swag.workerCount() : 0
        if workers <= 1
        {
            var scratch: ScanlineScratch = {}
            for chunk in chunks
            {
                try .decodeScanlineChunk(image, deref chunk, deref layout, ref scratch)
            }

            try indexError.raise()
            return
        }

        // Aligned and unique block starts make worker output rows disjoint. Each batch owns
        // its scratch and records its first error, so failures are reported in file order.
        const MaxBatches = 8_u64
        let batches = Math.min(chunks.count, Math.min(cast(u64, workers) * 2, MaxBatches))
        let part    = me
        let work:   [..] const ScanlineChunk = chunks.toSlice()
        var ends:   [MaxBatches + 1] u64
        var errors: [MaxBatches] Swag.Error
        .partitionScanlineBatches(work, compressedBytes, batches, ends.buffer)
        parallel for |part, image, layout, work, ref ends, ref errors| batch in batches
        {
            var scratch: ScanlineScratch = {}
            let first = ends[batch]
            let end   = ends[batch + 1]
            for chunkIndex in first until end
            {
                catch part.decodeScanlineChunk(image, work[chunkIndex], deref layout, ref scratch) as e
                {
                    errors[batch].capture(e)
                    break
                }
            }
        }

        for batch in batches
        {
            try errors[batch].raise()
        }

        try indexError.raise()
    }

    mtd const frameInfo(options: DecodeOptions)->ImageFrameInfo
    {
        var result = .info
        if options.useExrDisplayWindow
        {
            result.width  = cast(s32, .windows.display.width())
            result.height = cast(s32, .windows.display.height())
            result.x      = .windows.display.xMin
            result.y      = .windows.display.yMin
        }

        return result
    }

    mtd const projectDisplay(source: *const Image, frame: ImageFrameInfo)->Image
    {
        let data    = .windows.data
        let display = .windows.display
        var result  = Image.create(frame.width, frame.height, source.pixelFormat, alphaMode: source.alphaMode)
        Memory.clear(result.pixels.storage(), result.byteCount)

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
            let sourceRow = source.pixels.storage() + (srcY + row) * srcStride + srcX
            let targetRow = result.pixels.storage() + (dstY + row) * dstStride + dstX
            Memory.copy(targetRow, sourceRow, rowBytes)
        }

        return result
    }

    mtd decode(buffer: [..] const u8, index: u32, multipart: bool, options: DecodeOptions)->Image fail
    {
        var result: #returntype
        let frame = .frameInfo(options)
        if not options.decodePixels
        {
            result.init(frame.width, frame.height, frame.pixelFormat)
        }
        else
        {
            result = try .decodeData(buffer, index, multipart, options)
            if frame.x != .info.x or
               frame.y != .info.y or
               frame.width != .info.width or
               frame.height != .info.height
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

    mtd decodeData(buffer: [..] const u8, index: u32, multipart: bool, options: DecodeOptions)->Image fail
    {
        var result: #returntype
        result.init(.info.width, .info.height, .info.pixelFormat)
        result.allocPixels()
        let grayscale  = result.pixelFormat.isGrayscale()
        let halfColor  = result.pixelFormat == .RGBF16 or result.pixelFormat == .RGBAF16
        let packedGray = grayscale and .channels.count == result.pixelFormat.channels()
        let grayHalf   = packedGray and result.pixelFormat.bitDepth() == 16
        let alphaFirst = packedGray and .channels[0].name == "A"
        var grayBytes, alphaBytes: u8
        if packedGray and not grayHalf
        {
            grayBytes = .channels[alphaFirst ? 1 : 0].pixelType == 1 ? 2 : 4
            if .channels.count == 2
            {
                alphaBytes = .channels[alphaFirst ? 0 : 1].pixelType == 1 ? 2 : 4
            }
        }

        // The packed paths write all channels of each validated row.
        if grayscale and not packedGray
        {
            result.fill(Argb.Black)
        }

        var toLinear: Array!{u16}
        if isDwa(.compression)
        {
            toLinear = buildDwaLinearTable()
        }
        else if isB44(.compression)
        {
            for ref channel in .channels where channel.pLinear and not toLinear.count
            {
                toLinear = buildB44LinearTable()
            }
        }

        // Each scanline repeats every encoded plane, including those unused by this view.
        let channelOffsets = .colorOffsets(result.width)
        let floatColor     = not grayscale and not halfColor and not .halfColorMask
        let linesPerChunk  = scanlinesPerChunk(.compression)
        var seenRows: Array!{bool}
        var layout:   ScanlineLayout = {channelOffsets, toLinear.toSlice(), grayBytes, alphaBytes, grayscale, grayHalf, halfColor, floatColor, alphaFirst}

        if .tiled
        {
            #[Swag.NoInline]
            func decodeTileChunks(part: *const Part, buffer: [..] const u8, index: u32, multipart: bool, maxDecodedBytes: u64, image: *Image, layout: *const ScanlineLayout) fail
            {
                var seenTiles: Array!{bool}
                var scratch:   ScanlineScratch = {}

                // Level (0, 0) occupies the first slots in both mipmap and ripmap offset tables.
                for chunkIndex in part.chunkCount
                {
                    let chunk = try part.readTileChunk(buffer, chunkIndex, index, multipart, ref seenTiles, maxDecodedBytes)
                    try part.writeScanlineChunk(image, chunk, deref layout, ref scratch)
                }
            }

            try decodeTileChunks(me, buffer, index, multipart, options.maxDecodedBytes, ref result, ref layout)
            return result
        }

        // Wide images can spend enough time packing stored samples to benefit from workers.
        const LargeImageBytes = 64_u64 * 1024 * 1024
        let largePacking = .rowBytes >= 8 * 1024 and
                           buffer.count >= LargeImageBytes and
                           result.byteCount >= LargeImageBytes

        // A fully stored single part needs a table entry and a scanline header per block.
        let compressed = .compression and
                         buffer.count >= .parallelCompressedBytes() and
                         result.byteCount >= 1024 * 1024 and
                         (multipart or buffer.count < .tableOffset + .chunkCount * 16 + result.byteCount)

        // Only index the smaller ZIPS files when workers can split their scanlines.
        let parallelCompression = compressed and (buffer.count >= ParallelZipBytes or Swag.workerCount() > 1)
        let minimumChunks       = .compression == DwabCompression ? 2_u64 : 8_u64
        if .chunkCount >= minimumChunks and (largePacking or parallelCompression)
        {
            try .decodeScanlineBatches(buffer, index, multipart, linesPerChunk, largePacking, options, ref result, ref layout, ref seenRows)
            return result
        }

        var scratch: ScanlineScratch = {}
        for chunkIndex in .chunkCount
        {
            let chunk = try .readScanlineChunk(buffer, chunkIndex, index, multipart, linesPerChunk, ref seenRows, options.maxDecodedBytes)
            try .decodeScanlineChunk(ref result, chunk, layout, ref scratch)
        }

        return result
    }
}

func readVersion(buffer: [..] const u8)->u32 fail
{
    if buffer.count < 9 or Math.readLittleEndian!{u32}(buffer.buffer) != Magic
    {
        fail InvalidFormatError{"OpenEXR signature or header is truncated"}
    }

    let version = Math.readLittleEndian!{u32}(buffer.buffer + 4)
    if (version & 0xFF) != 2
    {
        fail UnsupportedFormatError{"OpenEXR file version is not 2"}
    }

    if version & 0x800
    {
        fail UnsupportedFormatError{"deep OpenEXR images are not supported"}
    }

    return version
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
    {
        let version = try readVersion(buffer)
        .multipart    = (version & 0x1000) != 0
        .tiledVersion = (version & 0x200) != 0
        .bytes        = buffer
        .parts.clear()
        var offset = 8_u64
        var result: #returntype
        for
        {
            try options.checkFrameCount(.parts.count + 1)
            var part = try Part.parse(buffer, ref offset, .multipart, .tiledVersion, options)
            result.frames.add(part.frameInfo(options))
            .parts.add(#move part)
            if not .multipart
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

        for ref part in .parts
        {
            offset = try part.readChunkTable(buffer.count, offset)
        }

        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .parts.count
        {
            fail InvalidFormatError{"OpenEXR part index is out of range"}
        }

        return try .parts[index].decode(unwrap .bytes, index, .multipart, options)
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"EXR - OpenEXR", ".exr"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        let version = try readVersion(buffer)
        if version & 0x1000
        {
            let multiple: IImageSetDecoder = me
            discard try multiple.open(buffer, options)
            return try multiple.readFrame(0, options)
        }

        try options.checkFrameCount(1)
        var offset = 8_u64
        var part   = try Part.parse(buffer, ref offset, false, (version & 0x200) != 0, options)
        discard try part.readChunkTable(buffer.count, offset)
        return try part.decode(buffer, 0, false, options)
    }
}
