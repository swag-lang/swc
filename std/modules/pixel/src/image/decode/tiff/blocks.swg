//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Strips and tiles, interleaved or separate planes, and raw, CCITT, LZW, PackBits, Deflate, LZMA, Zstandard, LERC, ThunderScan, NeXT, LogLuv, JPEG, JPEG 2000 and WebP blocks.
//! Role: This file locates and decompresses blocks, then writes their visible rows or a requested region.
//
#global namespace Tiff

using Core, Core.Errors

// Compression schemes
const COMPRESSION_NONE          = 1
const COMPRESSION_CCITT_RLE     = 2
const COMPRESSION_CCITT_GROUP3  = 3
const COMPRESSION_CCITT_GROUP4  = 4
const COMPRESSION_LZW           = 5
const COMPRESSION_OLD_JPEG      = 6
const COMPRESSION_JPEG          = 7
const COMPRESSION_ADOBE_DEFLATE = 8
const COMPRESSION_PACKBITS      = 32773
const COMPRESSION_DEFLATE       = 32946
const COMPRESSION_JPEG2000      = 34712
const COMPRESSION_LERC          = 34887
const COMPRESSION_LZMA          = 34925
const COMPRESSION_ZSTD          = 50000
const COMPRESSION_WEBP          = 50001

// Reports codecs whose blocks are complete images rather than sample bytes.
func isImageCompression(compression: u32)->bool
{
    switch compression
    {
    case COMPRESSION_OLD_JPEG, COMPRESSION_JPEG, COMPRESSION_JPEG2000, COMPRESSION_WEBP: return true
    default: return false
    }
}

// Conversion of uncompressed luma and subsampled chroma to RGB.
struct ChromaLayout
{
    horizontal:   u32     // luma columns sharing one chroma pair
    vertical:     u32     // luma rows sharing one chroma pair
    coefficients: [3] f32 = [0.299, 0.587, 0.114]
    levels:       [6] f32 = [0, 255, 128, 255, 128, 255]     // reference black and white of Y, Cb and Cr
}

impl ChromaLayout
{
    // Each unit stores its luma samples in rows, then one Cb and one Cr sample.
    mtd const unitBytes()->u64
        where never writes => cast(u64, .horizontal) * .vertical + 2

    mtd const rowBytes(width: u64)->u64 => ((width + .horizontal - 1) / .horizontal) * .unitBytes()

    // Converts `rows` complete lines of a block to interleaved RGB. The target can be the source when no
    // samples share their chroma.
    mtd const convert(source: [*] const u8, target: [*] u8, width, rows: u64)
    {
        #[Swag.Inline]
        func toByte(value: f32)->u8 => cast(u8, Math.clamp(value + 0.5, 0.0, 255.0))

        let unitRowBytes = .rowBytes(width)
        let lumaScale    = 255.0 / (.levels[1] - .levels[0])
        let blueScale    = 127.0 / (.levels[3] - .levels[2]) * (2 - 2 * .coefficients[2])
        let redScale     = 127.0 / (.levels[5] - .levels[4]) * (2 - 2 * .coefficients[0])
        let greenBlue    = -.coefficients[2] / .coefficients[1]
        let greenRed     = -.coefficients[0] / .coefficients[1]
        for y in rows
        {
            let unitRow = source + (y / .vertical) * unitRowBytes
            let lumaRow = (y % .vertical) * .horizontal
            for x in width
            {
                let unit  = unitRow + (x / .horizontal) * .unitBytes()
                let luma  = (cast(f32, unit[lumaRow + x % .horizontal]) - .levels[0]) * lumaScale
                let blue  = (cast(f32, unit[.unitBytes() - 2]) - .levels[2]) * blueScale
                let red   = (cast(f32, unit[.unitBytes() - 1]) - .levels[4]) * redScale
                let pixel = target + (y * width + x) * 3
                pixel[0] = toByte(luma + red)
                pixel[1] = toByte(luma + blue * greenBlue + red * greenRed)
                pixel[2] = toByte(luma + blue)
            }
        }
    }
}

// Buffers and codec states reused by the blocks of one worker.
struct BlockScratch
{
    decoded:       Array!{u8}     // decompressed block
    interleaved:   Array!{u8}     // samples gathered from separate planes, or converted chroma
    row:           Array!{u8}     // normalized samples of one row
    reversed:      Array!{u8}     // encoded input in the usual bit order
    bytes:         Array!{u8}     // intermediate bytes of one row
    pixels:        Array!{u8}     // one decoded pixel row of a region read
    lzwDictionary: Array!{u64}
    zlib:          Compress.ZLib
}

// Rows of one decompressed block in file order.
private struct BlockRows
{
    data:       [*] const u8
    rowBytes:   u64
    normalized: bool     // Samples need no unpacking, byte swapping or prediction.
}

// Visible part of one block in the page.
private struct BlockArea
{
    left, top:     u64
    width, height: u64     // visible pixels
    storedRows:    u64     // rows present in the block
}

// Each strip or tile has its own compression state and maps to a disjoint image area.
struct BlockReader
{
    file:         FileLayout
    offsets:      Values
    counts:       Values
    embedded:     [..] const u8  = []     // Complete stream of a page stored outside its strips.
    rebuilt:      Array!{u8}     // Storage of an old-style JPEG stream assembled from its parts.
    jpegTables:   [..] const u8  = []
    palette:      [..] const u32 = []
    samples:      SampleLayout
    chroma:       ChromaLayout
    leveled:      bool     // JPEG samples need the conversion of `chroma`.
    format:       PixelFormat
    width:        u64
    height:       u64
    blockWidth:   u64
    blockHeight:  u64
    columns:      u64
    rows:         u64
    compression:  u32
    faxOptions:   u32
    lercWrapping: u32     // Compression applied over LERC blobs.
    tiled:        bool
    planar:       bool     // Each channel has its own blocks.
    fillReversed: bool     // The first pixel is in the least significant bit.
}

impl BlockReader
{
    // Creates a reader without blocks, ready to receive the layout of a page.
    func create(file: FileLayout)->BlockReader
    {
        let empty = Values{file.bytes.buffer, 0, TYPE_LONG, file.littleEndian}
        return {file: file, offsets: empty, counts: empty}
    }

    mtd const blockCount()->u64 => .columns * .rows

    #[Swag.Inline]
    mtd const samplesPerBlockPixel()->u64 => .planar ? 1_u64 : cast(u64, .samples.samples)

    #[Swag.Inline]
    mtd const pixelBytes()->u64 => .format.bitsPerPixel() / 8

    // Uncompressed subsampled chroma stores units instead of pixel rows.
    #[Swag.Inline]
    mtd const hasChromaUnits()->bool => .samples.photometric == PHOTO_YCBCR and not isImageCompression(.compression)

    // Returns the storage of each block in the bottom-up rows of the page: the first row of tiles has the last row of blocks, whose order
    // from the left to the right stays.
    mtd const tiles(rows: [..] u8, rowStride: u64)->Swag.Tiles!{u8}
    {
        let last = .height - (.rows - 1) * .blockHeight
        return Swag.tilesOf(rows, rowStride, cast(u32, .blockWidth * .pixelBytes()), cast(u32, .blockHeight), cast(u32, last))
    }

    // Decodes the blocks of a run of [[tiles]], in the order of the file.
    mtd const decodeBlocks(run: Swag.TileRun!{u8}) fail
    {
        var scratch: BlockScratch

        // True-color PackBits strips can be written directly to the output rows.
        let directPackBits = .compression == COMPRESSION_PACKBITS and
                             not .tiled and
                             not .planar and
                             not .fillReversed and
                             .samples.isBaseline() and
                             .samples.channels >= 3 and
                             .samples.predictor == 1
        var end = run.count()
        while end != 0
        {
            let number = run.first() + end - 1
            let left   = Swag.min(number % .columns, end - 1)
            let row    = .rows - 1 - number / .columns
            for i in end - 1 - left until end
            {
                try .decodeBlock(row * .columns + (run.first() + i) % .columns, run[i], directPackBits, ref scratch)
            }

            end -= left + 1
        }
    }

    private mtd const decodeBlock(index: u64, tile: Swag.Tile!{u8}, directPackBits: bool, scratch: *BlockScratch) fail
    {
        let area = .area(index)
        let last = area.height - 1
        if directPackBits
        {
            let source = try .encodedBlock(index)
            let stride = tile.width()
            try unpackBits(tile[last].buffer, stride * area.height, source.buffer, source.buffer + source.count, stride)
            return
        }

        let pixelBytes = .pixelBytes()
        if isImageCompression(.compression) and not .planar
        {
            let image = try .decodeImageBlock(index, area)
            for y in area.height
            {
                let source = image.pixels.storage() + (cast(u64, image.height) - 1 - y) * cast(u64, image.rowStride)
                Memory.copy(tile[last - y].buffer, source, area.width * pixelBytes)
            }

            return
        }

        let rows = try .loadBlock(index, area, scratch)
        for y in area.height
        {
            try .writeRow(rows, y, 0, tile[last - y].buffer, area.width, scratch)
        }
    }

    // Decodes only the blocks that contain sampled pixels of `region`.
    mtd const decodeRegion(destination: [*] u8, rowStride: u64, region: ImageRegion) fail
    {
        var scratch: BlockScratch
        let pixelBytes  = .pixelBytes()
        let width       = region.sampleWidth()
        let height      = region.sampleHeight()
        let firstColumn = cast(u64, region.sampleX(0)) / .blockWidth
        let lastColumn  = cast(u64, region.sampleX(width - 1)) / .blockWidth
        for column in firstColumn to lastColumn
        {
            // The sampled columns of this block are consecutive in the output.
            var firstX = 0_s32
            while cast(u64, region.sampleX(firstX)) / .blockWidth < column
            {
                firstX += 1
            }

            var endX = firstX
            while endX < width and cast(u64, region.sampleX(endX)) / .blockWidth == column
            {
                endX += 1
            }

            if endX == firstX
            {
                continue
            }

            var current = Swag.U64.Max
            var area:  BlockArea
            var rows    = BlockRows{.file.bytes.buffer, 0, false}
            var image: Image
            for y in height
            {
                let sourceY = cast(u64, region.sampleY(y))
                let index   = (sourceY / .blockHeight) * .columns + column
                if index != current
                {
                    current = index
                    area    = .area(index)
                    if isImageCompression(.compression) and not .planar
                    {
                        image = try .decodeImageBlock(index, area)
                    }
                    else
                    {
                        rows = try .loadBlock(index, area, ref scratch)
                    }
                }

                let left  = cast(u64, region.sampleX(firstX)) - area.left
                let count = cast(u64, region.sampleX(endX - 1)) - area.left - left + 1
                let line  = sourceY - area.top
                var source: [*] const u8 = scratch.pixels.storage()
                if image.isValid()
                {
                    source = image.pixels.storage() + (cast(u64, image.height) - 1 - line) * cast(u64, image.rowStride) + left * pixelBytes
                }
                else
                {
                    scratch.pixels.reserve(count * pixelBytes)
                    source = scratch.pixels.storage()
                    try .writeRow(rows, line, left, scratch.pixels.storage(), count, ref scratch)
                }

                let target = destination + cast(u64, height - 1 - y) * rowStride
                if region.step == 1
                {
                    Memory.copy(target + cast(u64, firstX) * pixelBytes, source, count * pixelBytes)
                    continue
                }

                for x in firstX until endX
                {
                    let offset = cast(u64, region.sampleX(x)) - area.left - left
                    Memory.copy(target + cast(u64, x) * pixelBytes, source + offset * pixelBytes, pixelBytes)
                }
            }
        }
    }
}

private impl BlockReader
{
    mtd const area(index: u64)->BlockArea
    {
        let left    = (index % .columns) * .blockWidth
        let top     = (index / .columns) * .blockHeight
        let visible = Math.min(.blockHeight, .height - top)
        return {left, top, Math.min(.blockWidth, .width - left), visible, .tiled ? .blockHeight : visible}
    }

    mtd const encodedBlock(index: u64)->[..] const u8 fail
    {
        if .embedded.count
        {
            return .embedded
        }

        let offset = .offsets.read(index)
        var count  = .counts.read(index)
        if .compression == COMPRESSION_NONE
        {
            // Uncompressed rows have a known size, so a byte count can pass the end of the file.
            count = Math.min(count, .file.bytes.count - Math.min(offset, .file.bytes.count))
        }

        return try .file.view(offset, count)
    }

    // Decodes a block that is a complete image and checks that it covers the visible area.
    mtd const decodeImageBlock(index: u64, area: BlockArea)->Image fail
    {
        let source  = try .encodedBlock(index)
        var options = DecodeOptions{decodeMetadata: false}
        var result: #returntype
        switch .compression
        {
        case COMPRESSION_WEBP:
            result = try Image.decodeWith!{Webp.Decoder}(source, options)

        case COMPRESSION_JPEG2000:
            result = try Image.decodeWith!{Jp2.Decoder}(source, options)

        default:

            // The shared tables replace the start marker of an abbreviated stream.
            var complete: Array!{u8}
            let stream = .completeJpeg(source, ref complete)
            if .samples.photometric == PHOTO_CMYK
            {
                if let inks = .samples.inks
                {
                    result = try Jpg.decodeCmykProfiled(stream, inks)
                }
                else
                {
                    result = try Jpg.decodeCmyk(stream, [{0, 1}, {0, 1}, {0, 1}, {0, 1}])
                }
            }
            else
            {
                options.keepJpegRgbSamples = .samples.photometric == PHOTO_RGB or .leveled
                result = try Image.decodeWith!{Jpg.Decoder}(stream, options)
                if .leveled
                {
                    result.convertTo(.RGB8)
                    for y in cast(u64, result.height)
                    {
                        let row = result.pixels.storage() + y * cast(u64, result.rowStride)
                        .chroma.convert(row, row, cast(u64, result.width), 1)
                    }
                }
            }
        }

        if cast(u64, result.width) < area.width or cast(u64, result.height) < area.height
        {
            fail InvalidFormatError{"TIFF compressed image is smaller than its block"}
        }

        if result.pixelFormat != .format
        {
            result.convertTo(.format)
        }

        if .samples.photometric == PHOTO_WHITE_IS_ZERO
        {
            let pixels = result.pixels.storage()
            for i in result.byteCount
            {
                pixels[i] = ~pixels[i]
            }
        }

        return result
    }

    mtd const completeJpeg(source: [..] const u8, complete: *Array!{u8})->[..] const u8
    {
        const StartBytes = 2_u64
        if not .jpegTables.count or source.count < StartBytes
        {
            return source
        }

        complete.reserve(.jpegTables.count + source.count)
        complete.add(.jpegTables)
        complete.add(source[StartBytes until])
        return complete.toSlice()
    }

    // Expands a LERC blob to the sample layout of the page. The mask of the blob replaces an alpha
    // channel it leaves out, and marks missing floating-point samples as not a number.
    mtd const unpackLerc(source: [..] const u8, limit, rows: u64, target: *Array!{u8}, scratch: *BlockScratch) fail
    {
        const WrapNone    = 0
        const WrapDeflate = 1
        const WrapZstd    = 2
        var blob = source
        var unwrapped: Array!{u8}
        switch .lercWrapping
        {
        case WrapNone:
            break

        case WrapDeflate:
            const HeaderMargin = 1024_u64
            try scratch.zlib.decompress(ref unwrapped, source, maxOutputSize: limit * 2 + HeaderMargin)
            blob = unwrapped.toSlice()

        case WrapZstd:
            const HeaderMargin = 1024_u64
            unwrapped = try Compress.Zstd.decompress(source, limit * 2 + HeaderMargin)
            blob      = unwrapped.toSlice()

        default:
            fail UnsupportedFormatError{"TIFF LERC blocks use an unknown compression"}
        }

        let samples  = ref .samples
        let stored   = .samplesPerBlockPixel()
        let floating = not samples.integers and samples.storage == .F32
        var type     = Lerc.SampleType.U8
        switch samples.bits
        {
        case 8:  type = samples.signed ? .S8 : .U8
        case 16: type = samples.signed ? .S16 : .U16
        case 32: type = floating ? .F32 : (samples.signed ? .S32 : .U32)
        case 64: type = .F64
        }

        var raster      = try Lerc.decode(blob, .blockWidth, rows, stored, type)
        let missing     = raster.valid.count != 0
        let sampleBytes = cast(u64, samples.bits) / 8
        if raster.depth == stored
        {
            if missing and floating
            {
                let quiet32 = Swag.F32.NaN
                let quiet64 = Swag.F64.NaN
                let nan     = samples.bits == 32 ? cast(*const void, ref quiet32) : cast(*const void, ref quiet64)
                for i in raster.samples.count / sampleBytes where not raster.valid[i / stored]
                {
                    Memory.copy(raster.samples.storage() + i * sampleBytes, nan, sampleBytes)
                }
            }

            deref target = #move raster.samples
            return
        }

        if raster.depth + 1 != stored or
           samples.channels != samples.samples or
           samples.photometric > PHOTO_RGB
        {
            fail InvalidFormatError{"TIFF LERC block does not match its samples"}
        }

        // Signed and floating-point samples have their own largest value.
        let ones   = Swag.U32.Max
        let one32  = 1.0_f32
        let one64  = 1.0_f64
        var opaque = cast(*const void, ref ones)
        if floating
        {
            opaque = samples.bits == 32 ? cast(*const void, ref one32) : cast(*const void, ref one64)
        }
        else if samples.signed
        {
            fail UnsupportedFormatError{"TIFF LERC mask cannot be signed samples"}
        }

        let colorBytes = raster.depth * sampleBytes
        let pixelBytes = stored * sampleBytes
        target.resize(.blockWidth * rows * pixelBytes)
        for i in .blockWidth * rows
        {
            let pixel = target.storage() + i * pixelBytes
            Memory.copy(pixel, raster.samples.storage() + i * colorBytes, colorBytes)
            if not missing or raster.valid[i]
            {
                Memory.copy(pixel + colorBytes, opaque, sampleBytes)
            }
        }
    }

    // Decompresses `expected` bytes. The result borrows raw input or `target`.
    mtd const unpackBlock(index, expected, limit: u64, area: BlockArea, target: *Array!{u8}, scratch: *BlockScratch)->[*] const u8 fail
    {
        var source = try .encodedBlock(index)
        if source.count > Swag.U32.Max
        {
            fail UnsupportedFormatError{"TIFF block exceeds the supported size"}
        }

        if .fillReversed
        {
            scratch.reversed.reserve(source.count)
            let reversed = scratch.reversed.storage()
            for i in source.count
            {
                reversed[i] = Math.reverse(source[i])
            }

            source = Swag.makeSlice(reversed, source.count)
        }

        target.clear()
        switch .compression
        {
        case COMPRESSION_NONE:
            if source.count < expected
            {
                fail InvalidFormatError{"invalid source buffer"}
            }

            return source.buffer

        case COMPRESSION_LZW:
            target.reserve(expected)
            try unpackLzw(target.storage(), expected, source.buffer, cast(u32, source.count), ref scratch.lzwDictionary)
            return target.storage()

        case COMPRESSION_PACKBITS:
            target.reserve(expected)
            try unpackBits(target.storage(), expected, source.buffer, source.buffer + source.count)
            return target.storage()

        case COMPRESSION_ADOBE_DEFLATE, COMPRESSION_DEFLATE:
            try scratch.zlib.decompress(target, source, hintSize: expected, maxOutputSize: limit)

        case COMPRESSION_ZSTD:
            deref target = try Compress.Zstd.decompress(source, limit)

        case COMPRESSION_LZMA:
            deref target = try Compress.Xz.decompress(source, limit)

        case COMPRESSION_LERC:
            try .unpackLerc(source, limit, area.storedRows, target, scratch)

        case COMPRESSION_THUNDERSCAN:
            target.reserve(expected)
            try unpackThunderScan(target.storage(), source, .blockWidth, area.storedRows)
            return target.storage()

        case COMPRESSION_NEXT:
            target.reserve(expected)
            try unpackNext(target.storage(), source, .blockWidth, area.storedRows)
            return target.storage()

        case COMPRESSION_LOG_RLE, COMPRESSION_LOG_LUV:
            let packed = .compression == COMPRESSION_LOG_LUV
            try unpackLogBlock(source, .blockWidth, area.storedRows, .samples.samples, packed, target)
            return target.storage()

        case COMPRESSION_CCITT_RLE, COMPRESSION_CCITT_GROUP3, COMPRESSION_CCITT_GROUP4:
            var fax: Ccitt.Parameters
            fax.columns   = cast(s64, .blockWidth)
            fax.rows      = cast(s64, area.storedRows)
            fax.blackIs1  = true
            fax.byteAlign = .compression == COMPRESSION_CCITT_RLE
            fax.k         = .compression == COMPRESSION_CCITT_GROUP4 ? -1 : cast(s64, .faxOptions & 1)
            deref target  = try Ccitt.decodeFax(source, fax)

        default:

            // Separate JPEG planes hold one grayscale image each.
            var complete: Array!{u8}
            let options = DecodeOptions{decodeMetadata: false, keepJpegGrayscale: true}
            let plane   = try Image.decodeWith!{Jpg.Decoder}(.completeJpeg(source, ref complete), options)
            if plane.pixelFormat != .Gray8 or
               cast(u64, plane.width) != .blockWidth or
               cast(u64, plane.height) < area.storedRows
            {
                fail InvalidFormatError{"TIFF JPEG plane does not match its block"}
            }

            target.reserve(expected)
            for y in area.storedRows
            {
                let row = plane.pixels.storage() + (cast(u64, plane.height) - 1 - y) * .blockWidth
                Memory.copy(target.storage() + y * .blockWidth, row, .blockWidth)
            }

            return target.storage()
        }

        if target.count < expected
        {
            fail InvalidFormatError{"TIFF block ends before its last row"}
        }

        return target.storage()
    }

    mtd const loadBlock(index: u64, area: BlockArea, scratch: *BlockScratch)->BlockRows fail
    {
        if .hasChromaUnits()
        {
            let rowBytes = .chroma.rowBytes(.blockWidth)
            let unitRows = (area.storedRows + .chroma.vertical - 1) / .chroma.vertical
            let allRows  = (.blockHeight + .chroma.vertical - 1) / .chroma.vertical
            let units    = try .unpackBlock(index, rowBytes * unitRows, rowBytes * allRows, area, ref scratch.decoded, scratch)
            var source   = units
            if .samples.predictor == 2
            {
                scratch.row.reserve(rowBytes * unitRows)
                source = scratch.row.storage()
                for y in unitRows
                {
                    let offset = y * rowBytes
                    PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(units + offset, rowBytes), Swag.makeSlice(scratch.row.storage() + offset, rowBytes), 3)
                }
            }

            scratch.interleaved.reserve(.blockWidth * area.height * 3)
            .chroma.convert(source, scratch.interleaved.storage(), .blockWidth, area.height)
            return {scratch.interleaved.storage(), .blockWidth * 3, true}
        }

        let samples  = .blockWidth * .samplesPerBlockPixel()
        let rowBytes = (samples * .samples.bits + 7) / 8
        if not .planar
        {
            let data = try .unpackBlock(index, rowBytes * area.storedRows, rowBytes * .blockHeight, area, ref scratch.decoded, scratch)
            return {data, rowBytes, false}
        }

        // Gather the used planes as normalized interleaved samples.
        let storedBytes = .samples.storage.byteCount()
        let channels    = cast(u64, .samples.samples)
        let pixelBytes  = storedBytes * channels
        scratch.interleaved.reserve(.blockWidth * area.height * pixelBytes)
        scratch.row.reserve(.blockWidth * storedBytes)

        // The planes of ignored extra samples can be missing.
        let used = .samples.photometric == PHOTO_CMYK ? 4_u64 : cast(u64, .samples.channels)
        for plane in used
        {
            let source = try .unpackBlock(index + plane * .blockCount(), rowBytes * area.storedRows, rowBytes * .blockHeight, area, ref scratch.decoded, scratch)
            for y in area.height
            {
                let row = scratch.row.storage()
                .samples.normalizeRow(source + y * rowBytes, row, .blockWidth, 1, ref scratch.bytes)

                var target = scratch.interleaved.storage() + y * .blockWidth * pixelBytes + plane * storedBytes
                for x in .blockWidth
                {
                    Memory.copy(target, row + x * storedBytes, storedBytes)
                    target += pixelBytes
                }
            }
        }

        return {scratch.interleaved.storage(), .blockWidth * pixelBytes, true}
    }

    // Writes `count` pixels of block row `y`, starting at column `left`.
    mtd const writeRow(rows: BlockRows, y, left: u64, target: [*] u8, count: u64, scratch: *BlockScratch) fail
    {
        let source = rows.data + y * rows.rowBytes
        if .hasChromaUnits()
        {
            Memory.copy(target, source + left * 3, count * 3)
            return
        }

        let samples     = cast(u64, .samples.samples)
        let sampleBytes = .samples.storage.byteCount()
        if rows.normalized
        {
            try .samples.convertRow(source + left * samples * sampleBytes, target, count, .palette, ref scratch.bytes)
            return
        }

        let predicted = .samples.predictor != 1
        if .samples.isBaseline() and (not predicted or not left)
        {
            try .writeBaselineRow(source + left * samples, target, count, scratch)
            return
        }

        // Prediction and packing start at the first column of the block. The floating-point
        // predictor also groups the bytes of the whole row.
        let fromStart = predicted or .samples.bits % 8 != 0
        let first     = fromStart ? left : 0_u64
        let end       = .samples.predictor == 3 ? .blockWidth : first + count
        let at        = fromStart ? 0_u64 : left * samples * .samples.bits / 8
        scratch.row.reserve(end * samples * sampleBytes)
        let row = scratch.row.storage()
        .samples.normalizeRow(source + at, row, end * samples, samples, ref scratch.bytes)
        try .samples.convertRow(row + first * samples * sampleBytes, target, count, .palette, ref scratch.bytes)
    }

    #[Swag.Inline]
    mtd const writeBaselineRow(source: [*] const u8, target: [*] u8, count: u64, scratch: *BlockScratch) fail
    {
        let samples   = cast(u64, .samples.samples)
        let palette   = .samples.photometric == PHOTO_PALETTE
        let grayMask  = .samples.photometric == PHOTO_WHITE_IS_ZERO ? 255_u8 : 0_u8
        let predicted = .samples.predictor == 2
        var samplesAt = source
        if predicted and (palette or samples == 2)
        {
            scratch.row.reserve(count * samples)
            PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(source, count * samples), Swag.makeSlice(scratch.row.storage(), count * samples), samples)
            samplesAt = scratch.row.storage()
        }

        if samples == 2
        {
            expandGrayAlphaRow(samplesAt, target, count, grayMask)
        }
        else if samples != 1
        {
            if predicted
            {
                PackedPixel.restoreHorizontalDeltas(Swag.makeSlice(samplesAt, count * samples), Swag.makeSlice(target, count * samples), samples)
            }
            else
            {
                Memory.copy(target, samplesAt, count * samples)
            }
        }
        else if palette
        {
            try expandPaletteRow(samplesAt, target, count, .palette)
        }
        else
        {
            expandGrayRow(samplesAt, target, count, grayMask, predicted)
        }
    }
}
