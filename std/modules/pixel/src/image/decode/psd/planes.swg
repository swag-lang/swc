//! Format: Adobe Photoshop document decoder.
//! Supported: PSD and PSB files in bitmap, grayscale, duotone, indexed, RGB, CMYK, CIE L*a*b* and multichannel color,
//!            at 1, 8, 16 or 32 bits, with raw, PackBits, ZIP or predicted ZIP channels.
//!            The merged composite and every raster layer decode independently, with optional alpha.
//!            Layer masks, saved selections and spot inks decode as images of their own.
//!            CMYK follows an embedded lookup profile.
//! Not supported: The application of masks, layer effects and blend modes.
//! Role: This file turns the separate channel planes of a composite or a layer into decoded rows.
//
#global namespace Psd

using Core, Core.Errors, Core.Math

const ModeBitmap       = 0
const ModeGrayscale    = 1
const ModeIndexed      = 2
const ModeRgb          = 3
const ModeCmyk         = 4
const ModeMultichannel = 7
const ModeDuotone      = 8
const ModeLab          = 9

const CompressionRaw          = 0
const CompressionPackBits     = 1
const CompressionZip          = 2
const CompressionPredictedZip = 3

// Four inks and one alpha channel are the most that reach an image.
const MaxPlanes = 5_u32

// A palette stores 256 red values, then green, then blue.
const PaletteSize = 768_u64

#[Swag.Inline]
func loadBigEndianWords(source: [*] const u8)->Simd.U16x8
{
    let samples = Simd.load(cast([*] const u16, source))
    return (samples >> 8) | (samples << 8)
}

func copyBigEndianWords(target: [*] u8, source: [*] const u8, count: u64)
{
    let words = cast([*] u16, target)
    var x: u64
    while count - x >= 8
    {
        Simd.store(words + x, loadBigEndianWords(source + x * 2))
        x += 8
    }

    while x < count
    {
        words[x] = Math.readBigEndian!{u16}(source + x * 2)
        x        += 1
    }
}

private func storeWordRow!{CHANNELS: u64}(destination: [*] u8, first, second, third, fourth: [*] const u8, width: u64)
{
    var target = cast([*] u16, destination)
    var x: u64
    while width - x >= 8
    {
        let offset = x * 2
        let a      = loadBigEndianWords(first + offset)
        let b      = loadBigEndianWords(second + offset)
        #static if CHANNELS == 2
        {
            Simd.store(target, Simd.interleaveLow(a, b))
            Simd.store(target + 8, Simd.interleaveHigh(a, b))
        }
        else
        {
            let p0  = cast #bit(Simd.U8x16, a)
            let p1  = cast #bit(Simd.U8x16, b)
            let p2  = cast #bit(Simd.U8x16, loadBigEndianWords(third + offset))
            let dst = cast([*] u8, target)
            #static if CHANNELS == 3
            {
                PackedPixel.storeTriplets!{2}(Swag.makeSlice(dst, 48), p0, p1, p2)
            }
            else
            {
                let p3 = cast #bit(Simd.U8x16, loadBigEndianWords(fourth + offset))
                PackedPixel.storeQuads!{Simd.U16x8, Simd.U32x4}(Swag.makeSlice(dst, 64), p0, p1, p2, p3)
            }
        }

        target += 8 * CHANNELS
        x      += 8
    }

    for sample in x until width
    {
        let offset = sample * 2
        target[0] = Math.readBigEndian!{u16}(first + offset)
        target[1] = Math.readBigEndian!{u16}(second + offset)
        #static if CHANNELS >= 3
        {
            target[2] = Math.readBigEndian!{u16}(third + offset)
        }

        #static if CHANNELS == 4
        {
            target[3] = Math.readBigEndian!{u16}(fourth + offset)
        }

        target += CHANNELS
    }
}

private func storeByteRow!{CHANNELS: u64}(destination: [*] u8, first, second, third, fourth: [*] const u8, width: u64)
{
    var x: u64
    while width - x >= 16
    {
        let a      = Simd.load(first + x)
        let b      = Simd.load(second + x)
        let target = destination + x * CHANNELS
        #static if CHANNELS == 2
        {
            Simd.store(target, Simd.interleaveLow(a, b))
            Simd.store(target + 16, Simd.interleaveHigh(a, b))
        }
        else if CHANNELS == 3
        {
            PackedPixel.storeTriplets16(Swag.makeSlice(target, 48), a, b, Simd.load(third + x))
        }
        else
        {
            PackedPixel.storeQuads16(Swag.makeSlice(target, 64), a, b, Simd.load(third + x), Simd.load(fourth + x))
        }

        x += 16
    }

    for i in x until width
    {
        let target = destination + i * CHANNELS
        target[0] = first[i]
        target[1] = second[i]
        #static if CHANNELS >= 3
        {
            target[2] = third[i]
        }

        #static if CHANNELS == 4
        {
            target[3] = fourth[i]
        }
    }
}

// A 32-bit PSD channel stores IEEE float words in big-endian order.
private func storeFloatRow!{CHANNELS: u64}(destination: [*] u8, first, second, third, fourth: [*] const u8, width: u64)
{
    let target = cast([*] u32, destination)
    for x in width
    {
        let source = x * 4
        let pixel  = target + x * CHANNELS
        pixel[0] = Math.readBigEndian!{u32}(first + source)
        #static if CHANNELS >= 2
        {
            pixel[1] = Math.readBigEndian!{u32}(second + source)
        }

        #static if CHANNELS >= 3
        {
            pixel[2] = Math.readBigEndian!{u32}(third + source)
        }

        #static if CHANNELS == 4
        {
            pixel[3] = Math.readBigEndian!{u32}(fourth + source)
        }
    }
}

private func storePlanarRow(target: [*] u8, format: PixelFormat, width: u64, first, second, third, fourth: [*] const u8)
{
    switch format
    {
    case .Gray8:        Memory.copy(target, first, width)
    case .Gray16:       copyBigEndianWords(target, first, width)
    case .GrayF32:      storeFloatRow!{1}(target, first, second, third, fourth, width)
    case .GrayAlpha8:   storeByteRow!{2}(target, first, second, third, fourth, width)
    case .GrayAlpha16:  storeWordRow!{2}(target, first, second, third, fourth, width)
    case .GrayAlphaF32: storeFloatRow!{2}(target, first, second, third, fourth, width)
    case .RGB8:         storeByteRow!{3}(target, first, second, third, fourth, width)
    case .RGB16:        storeWordRow!{3}(target, first, second, third, fourth, width)
    case .RGBF32:       storeFloatRow!{3}(target, first, second, third, fourth, width)
    case .RGBA8:        storeByteRow!{4}(target, first, second, third, fourth, width)
    case .RGBA16:       storeWordRow!{4}(target, first, second, third, fourth, width)
    case .RGBAF32:      storeFloatRow!{4}(target, first, second, third, fourth, width)
    default:            unreachable
    }
}

// Black is a set bit.
private func storeBitmapRow(destination: [*] u8, source: [*] const u8, width: u64)
{
    for x in width
    {
        destination[x] = (source[x / 8] >> (7 - (x & 7))) & 1 ? 0 : 255
    }
}

private func storeIndexedRow(destination: [*] u8, source: [*] const u8, width: u64, palette: [..] const u8)
{
    for x in width
    {
        let index = cast(u64, source[x])
        let pixel = destination + x * 3
        pixel[0] = palette[index]
        pixel[1] = palette[256 + index]
        pixel[2] = palette[512 + index]
    }
}

// One sample of a big-endian plane, over the full scale of its integer type.
#[Swag.Inline]
func readSample!{T}(plane: [*] const u8, x: u64)->u32
{
    #static if T == u16
    {
        return Math.readBigEndian!{u16}(plane + x * 2)
    }
    else
    {
        return plane[x]
    }
}

// Converts inks with the profile of the document. Neighbors often repeat their color.
private func storeProfiledRow!{T}(destination: [*] u8, planes: [MaxPlanes] [*] const u8, width: u64, channels: u32, profile: *const Icc.Transform)
{
    const FullScale = T == u16 ? 65535_u32 : 255_u32
    let target = cast([*] T, destination)
    var last:  [4] u32
    var color: [3] T
    for x in width
    {
        let samples: [4] u32 = [readSample!{T}(planes[0], x), readSample!{T}(planes[1], x), readSample!{T}(planes[2], x), readSample!{T}(planes[3], x)]
        if x == 0 or samples != last
        {
            last = samples
            var inks: [4] f32
            for ref ink, index in inks
            {
                deref ink = cast(f32, FullScale - samples[index]) / cast(f32, FullScale)
            }

            let light = profile.toLinearSrgb(inks)
            #static if T == u16
            {
                color = [linearToSrgbWord(light.x), linearToSrgbWord(light.y), linearToSrgbWord(light.z)]
            }
            else
            {
                color = [linearToSrgbByte(light.x), linearToSrgbByte(light.y), linearToSrgbByte(light.z)]
            }
        }

        let pixel = target + x * channels
        pixel[0] = color[0]
        pixel[1] = color[1]
        pixel[2] = color[2]
        if channels == 4
        {
            pixel[3] = cast(T, readSample!{T}(planes[4], x))
        }
    }
}

// Photoshop stores inks inverted: full scale is bare paper.
private func storeCmykRow!{T}(destination: [*] u8, planes: [MaxPlanes] [*] const u8, width: u64, channels: u32)
{
    const FullScale = T == u16 ? 65535_u32 : 255_u32
    let target = cast([*] T, destination)
    for x in width
    {
        let pixel = target + x * channels
        let light = readSample!{T}(planes[3], x)
        for channel in 3
        {
            pixel[channel] = cast(T, (readSample!{T}(planes[channel], x) * light + FullScale / 2) / FullScale)
        }

        if channels == 4
        {
            pixel[3] = cast(T, readSample!{T}(planes[4], x))
        }
    }
}

// Lightness covers the sample range. Zero chroma sits at the middle of it.
private func storeLabRow!{T}(destination: [*] u8, planes: [MaxPlanes] [*] const u8, width: u64, channels: u32)
{
    const ChromaScale    = T == u16 ? 1.0 / 256.0 : 1.0
    const LightnessScale = 100.0 / (T == u16 ? 65535.0 : 255.0)
    let target = cast([*] T, destination)
    for x in width
    {
        let a     = cast(f32, readSample!{T}(planes[1], x)) * ChromaScale - 128
        let b     = cast(f32, readSample!{T}(planes[2], x)) * ChromaScale - 128
        let light = Icc.labToLinearSrgb(cast(f32, readSample!{T}(planes[0], x)) * LightnessScale, a, b)
        let pixel = target + x * channels
        #static if T == u16
        {
            pixel[0] = linearToSrgbWord(light.x)
            pixel[1] = linearToSrgbWord(light.y)
            pixel[2] = linearToSrgbWord(light.z)
        }
        else
        {
            pixel[0] = linearToSrgbByte(light.x)
            pixel[1] = linearToSrgbByte(light.y)
            pixel[2] = linearToSrgbByte(light.z)
        }

        if channels == 4
        {
            pixel[3] = cast(T, readSample!{T}(planes[3], x))
        }
    }
}

// Photoshop's 16-bit channel predictor uses modulo-65536 differences.
private func restorePredictedWords(row: [*] u8, width: u64)
{
    const Shift1 = cast(Simd.U8x16, [128_u8, 128, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])
    const Shift2 = cast(Simd.U8x16, [128_u8, 128, 128, 128, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11])
    const Shift4 = cast(Simd.U8x16, [128_u8, 128, 128, 128, 128, 128, 128, 128, 0, 1, 2, 3, 4, 5, 6, 7])
    let target = cast([*] u16, row)
    var carry  = Simd.splat(0_u16)
    var x: u64
    while width - x >= 8
    {
        var words = loadBigEndianWords(row + x * 2)
        words += cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, words), Shift1))
        words += cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, words), Shift2))
        words += cast #bit(Simd.U16x8, Simd.shuffle(cast #bit(Simd.U8x16, words), Shift4))
        words += carry
        carry = Simd.splat(words[7])
        Simd.store(target + x, (words >> 8) | (words << 8))
        x += 8
    }

    var previous = carry[0]
    for sample in x until width
    {
        previous       += #wrap Math.byteSwap(target[sample])
        target[sample] = Math.byteSwap(previous)
    }
}

// Predicted 32-bit rows group the bytes of all samples by significance, most significant first.
private func restorePredictedFloats(row: [*] u8, width: u64, scratch: *Array!{u8})
{
    scratch.reserve(width * 4)
    let bytes = scratch.storage()
    PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(row, width * 4), Swag.makeSlice(bytes, width * 4), 1)
    for x in width
    {
        for plane in 4_u64
        {
            row[x * 4 + plane] = bytes[plane * width + x]
        }
    }
}

// Undoes the row prediction of ZIP planes in place. Samples stay big-endian.
func restorePredictedRows(data: [*] u8, rowBytes, rows: u64, depth: u16) fail
{
    var scratch: Array!{u8}
    for y in rows
    {
        let row = data + y * rowBytes
        switch depth
        {
        case 8:  PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(row, rowBytes), Swag.makeSlice(row, rowBytes), 1)
        case 16: restorePredictedWords(row, rowBytes / 2)
        case 32: restorePredictedFloats(row, rowBytes / 4, ref scratch)
        default: fail InvalidFormatError{"PSD bitmap planes cannot use prediction"}
        }
    }
}

// Reads the rows of one channel, from stored rows or from PackBits bytes.
struct Plane
{
    stored:     maybe [*] const u8     // First stored row, or null for PackBits data.
    stride:     u64                    // Distance between stored rows; zero repeats one row.
    packed:     [..] const u8 = []     // PackBits bytes that remain to be read.
    lengths:    [..] const u8 = []     // Big-endian packed size of each row.
    lengthSize: u64                    // Bytes in one packed size.
}

impl Plane
{
    // Starts PackBits rows whose `rows` sizes come first in `source`.
    mtd openPacked(source: [..] const u8, rows: u64, big: bool) fail
        where .lengths keeps source
        where .packed keeps source
    {
        .lengthSize = big ? 4 : 2
        let table = rows * .lengthSize
        if table > source.count
        {
            fail InvalidFormatError{"PSD PackBits row table is truncated"}
        }

        .lengths = source[0 until table]
        .packed  = source[table to]
    }

    // Returns the packed size of `row`.
    mtd const packedSize(row: u64)->u64
    {
        let entry = .lengths.buffer + row * .lengthSize
        return .lengthSize == 4 ? Math.readBigEndian!{u32}(entry) : Math.readBigEndian!{u16}(entry)
    }

    // Moves over `count` packed rows from `first`. Rows past the data fail when they are read.
    mtd skipRows(first, count: u64)
    {
        if .stored
        {
            return
        }

        var size: u64
        for row in first until first + count
        {
            size += .packedSize(row)
        }

        .packed = .packed[Math.min(size, .packed.count) to]
    }

    // Returns row `y`, unpacking into `target` when needed. Packed rows are read in order.
    mtd readRow(y: u64, target: [*] u8, rowBytes: u64)->[*] const u8 fail
        where result from me or target
    {
        if .stored
        {
            return .stored + y * .stride
        }

        let size = .packedSize(y)
        if size > .packed.count
        {
            fail InvalidFormatError{"PSD PackBits row is truncated"}
        }

        try PackedPixel.decodePackBits(Swag.makeSlice(target, rowBytes), .packed[0 until size])
        .packed = .packed[size to]
        return target
    }
}

// Describes how the planes of a document become pixels.
struct ColorLayout
{
    mode:    u16                            // Photoshop color mode.
    depth:   u16                            // Bits per stored sample.
    palette: [..] const u8 = []             // Colors of an indexed document.
    inks:    maybe *const Icc.Transform     // Colors of the inks of a CMYK document that names them.
}

impl ColorLayout
{
    // Returns the number of planes that carry color.
    mtd const colors()->u32
    {
        switch .mode
        {
        case ModeRgb, ModeLab:
            return 3

        case ModeCmyk:
            return 4

        case ModeMultichannel:
            return 0     // Every channel is an ink of its own.

        default:
            return 1
        }
    }

    // Tells whether the first plane after the colors can be the transparency of the picture.
    mtd const acceptsAlpha()->bool => .mode != ModeBitmap and .mode != ModeIndexed and .mode != ModeMultichannel

    mtd const rowBytes(width: u64)->u64 => .depth == 1 ? (width + 7) / 8 : width * (.depth / 8)

    // Returns the decoded pixel format, or fails when the mode does not store this depth.
    mtd const pixelFormat(hasAlpha: bool)->PixelFormat fail
    {
        let gray = .mode == ModeGrayscale or .mode == ModeDuotone
        switch .depth
        {
        case 1 where .mode == ModeBitmap:  return .Gray8
        case 8 where .mode == ModeIndexed: return .RGB8
        case 8 where gray:                 return hasAlpha ? .GrayAlpha8 : .Gray8
        case 16 where gray:                return hasAlpha ? .GrayAlpha16 : .Gray16
        case 32 where gray:                return hasAlpha ? .GrayAlphaF32 : .GrayF32
        case 32 where .mode == ModeRgb:    return hasAlpha ? .RGBAF32 : .RGBF32
        }

        if .mode == ModeMultichannel and .depth <= 16
        {
            return .depth == 8 ? .RGB8 : .RGB16
        }

        if .mode == ModeRgb or .mode == ModeCmyk or .mode == ModeLab
        {
            switch .depth
            {
            case 8:  return hasAlpha ? .RGBA8 : .RGB8
            case 16: return hasAlpha ? .RGBA16 : .RGB16
            }
        }

        fail UnsupportedFormatError{"PSD color mode and depth are not supported"}
    }

    // Converts every row of `planes` into `image`. Alpha follows the colors.
    mtd const storeRows(image: *Image, planes: [..] Plane) fail
        where lends image
        where lends planes
    {
        // A batch has to repay its dispatch. Several batches for each worker balance rows that
        // do not pack equally well. Stored rows only need a conversion.
        const MaxBatches = 64
        let minBatchBytes = planes[0].stored ? 256 * 1024_u64 : 64 * 1024
        let height        = cast(u64, image.height)
        let shape         = image.layout()
        var batches       = Math.min(image.byteCount / minBatchBytes, height, MaxBatches)
        if batches >= 4
        {
            batches = Math.min(batches, cast(u64, Swag.workerCount()) * 4)
        }

        if batches < 4 or Swag.workerCount() < 2
        {
            try .storeRowRange(image.pixels.toSlice(), ref shape, planes, 0)
            return
        }

        // Each packed row starts where the previous one ends.
        var planeParts: [MaxBatches * MaxPlanes] Plane
        var errors:     [MaxBatches] Swag.Error
        let lanes = Swag.lanesOf(image.pixels.toSlice(), cast(u64, image.rowStride), batches)
        for batch in batches
        {
            let first = height - lanes.firstRow(batches - batch)
            let end   = height - lanes.firstRow(batches - batch - 1)
            for ref plane, index in planes
            {
                planeParts[(batches - 1 - batch) * MaxPlanes + index] = deref plane
                plane.skipRows(first, end - first)
            }
        }

        let layout: *const ColorLayout = me
        let count = planes.count
        let parts = Swag.partsOf(planeParts, MaxPlanes)
        parallel for |layout, const shape, const lanes, const parts, count, ref errors| lane in lanes.count()
        {
            // The image stores its rows from the bottom.
            catch layout.storeRowRange(lanes[lane], ref shape, parts[lane][until count], lanes.firstRow(lane)) as e { errors[lane].capture(e) }
        }

        for batch in batches
        {
            try errors[batches - 1 - batch].raise()
        }
    }

    // Fills whole rows of an image, stored from the bottom one, above its `below` last rows. The planes are positioned on the top one.
    private mtd const storeRowRange(output: [..] u8, image: *const ImageLayout, planes: [..] Plane, below: u64) fail
    {
        let width    = cast(u64, image.width)
        let stride   = cast(u64, image.rowStride)
        let end      = cast(u64, image.height) - below
        let rowBytes = .rowBytes(width)
        let channels = cast(u32, image.pixelFormat.channels())
        let count    = .colors() + cast(u32, image.pixelFormat.hasAlpha())
        var scratch: Array!{u8}
        scratch.reserve(rowBytes * count)
        let unused = cast([*] const u8, scratch.storage())
        var rows   = [unused, unused, unused, unused, unused]
        for y in end - output.count / stride until end
        {
            for i in count
            {
                rows[i] = try planes[i].readRow(y, scratch.storage() + i * rowBytes, rowBytes)
            }

            let target = output.buffer + (end - y - 1) * stride
            switch .mode
            {
            case ModeBitmap:
                storeBitmapRow(target, rows[0], width)

            case ModeIndexed:
                storeIndexedRow(target, rows[0], width, .palette)

            case ModeCmyk:
                if let inks = .inks
                {
                    if .depth == 8
                    {
                        storeProfiledRow!{u8}(target, rows, width, channels, inks)
                    }
                    else
                    {
                        storeProfiledRow!{u16}(target, rows, width, channels, inks)
                    }
                }
                else if .depth == 8
                {
                    storeCmykRow!{u8}(target, rows, width, channels)
                }
                else
                {
                    storeCmykRow!{u16}(target, rows, width, channels)
                }

            case ModeLab:
                if .depth == 8
                {
                    storeLabRow!{u8}(target, rows, width, channels)
                }
                else
                {
                    storeLabRow!{u16}(target, rows, width, channels)
                }

            default:
                storePlanarRow(target, image.pixelFormat, width, rows[0], rows[1], rows[2], rows[3])
            }
        }
    }
}
