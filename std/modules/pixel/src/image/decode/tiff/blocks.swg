//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Strips and tiles, interleaved or separate planes, and raw, CCITT, LZW, PackBits, Deflate, LZMA, Zstandard, LERC, ThunderScan, NeXT, LogLuv, JPEG, JPEG 2000 and WebP blocks.
//! Role: This file locates and decompresses blocks, then writes their visible rows or a requested region.
//
#global namespace Tiff
#global #[Swag.StrictSafety]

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
    mtd const convert(source: [..] const u8, target: [..] u8, width, rows: u64)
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
            let unitRow = source[(y / .vertical) * unitRowBytes until]
            let lumaRow = (y % .vertical) * .horizontal
            for x in width
            {
                let first         = (x / .horizontal) * .unitBytes()
                let unit          = unitRow[first until first + .unitBytes()]
                let luma          = (cast(f32, unit[lumaRow + x % .horizontal]) - .levels[0]) * lumaScale
                let blue          = (cast(f32, unit[.unitBytes() - 2]) - .levels[2]) * blueScale
                let red           = (cast(f32, unit[.unitBytes() - 1]) - .levels[4]) * redScale
                let pixel: [3] u8 = [toByte(luma + red), toByte(luma + blue * greenBlue + red * greenRed), toByte(luma + blue)]
                Slice.storeAt(target, (y * width + x) * 3, pixel)
            }
        }
    }
}

// Buffers that decompress the blocks of one worker.
struct BlockScratch
{
    decoded:       Array!{u8}     // decompressed block
    lzwDictionary: Array!{u64}
}

// Buffers that convert the rows of one worker.
struct RowScratch
{
    row:   Array!{u8}     // normalized samples of one row
    bytes: Array!{u8}     // intermediate bytes of one row
}

// Rows of one decompressed block in file order.
private struct BlockRows
{
    bytes:      [..] const u8 = []
    rowBytes:   u64
    normalized: bool     // Samples need no unpacking, byte swapping or prediction.
}

// Returns a row of an image, counted from the top.
private func imageRow(image: *const Image, y: u64)->[..] const u8
    where result from image
{
    let stride = cast(u64, image.rowStride)
    let first  = (cast(u64, image.height) - 1 - y) * stride
    return image.pixels.toSlice()[first until first + stride]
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
        let empty = Values{type: TYPE_LONG, littleEndian: file.littleEndian}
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
        where waits
    {
        var blocks:      BlockScratch
        var interleaved: Array!{u8}
        var scratch:     RowScratch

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
                try .decodeBlock(row * .columns + (run.first() + i) % .columns, run[i], directPackBits, ref blocks, ref interleaved, ref scratch)
            }

            end -= left + 1
        }
    }

    private mtd const decodeBlock(index: u64, tile: Swag.Tile!{u8}, directPackBits: bool, blocks: *BlockScratch, interleaved: *Array!{u8}, scratch: *RowScratch) fail
        where ends blocks
        where ends interleaved
        where ends scratch
        where waits
        where blocks apart from me, tile
        where interleaved apart from me, tile, blocks
        where scratch apart from me, tile, blocks, interleaved
    {
        let area = .area(index)
        let last = area.height - 1
        if directPackBits
        {
            try unpackBitsBottomUp(tile, try .encodedBlock(index))
            return
        }

        let pixelBytes = .pixelBytes()
        if isImageCompression(.compression) and not .planar
        {
            let image = try .decodeImageBlock(index, area)
            for y in area.height
            {
                let bytes = area.width * pixelBytes
                Slice.copy(tile[last - y][until bytes], imageRow(ref image, y)[until bytes])
            }

            return
        }

        let rows = try .loadBlock(index, area, blocks, interleaved, scratch)
        for y in area.height
        {
            try .writeRow(rows, y, 0, tile[last - y], area.width, scratch)
        }
    }

    // Decodes only the blocks that contain sampled pixels of `region`.
    mtd const decodeRegion(destination: [..] u8, rowStride: u64, region: ImageRegion) fail
        where waits
    {
        var blocks:      BlockScratch
        var interleaved: Array!{u8}
        var scratch:     RowScratch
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
            var area:   BlockArea
            var rows:   BlockRows
            var image:  Image
            var pixels: Array!{u8}     // One row of the sampled columns.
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
                        rows = try .loadBlock(index, area, ref blocks, ref interleaved, ref scratch)
                    }
                }

                let left  = cast(u64, region.sampleX(firstX)) - area.left
                let count = cast(u64, region.sampleX(endX - 1)) - area.left - left + 1
                let line  = sourceY - area.top
                let bytes = count * pixelBytes
                let row   = blockBytes(ref pixels, bytes)
                if image.isValid()
                {
                    Slice.copy(row, imageRow(ref image, line)[left * pixelBytes until left * pixelBytes + bytes])
                }
                else
                {
                    try .writeRow(rows, line, left, row, count, ref scratch)
                }

                let target = destination[cast(u64, height - 1 - y) * rowStride until]
                let first  = cast(u64, firstX) * pixelBytes
                if region.step == 1
                {
                    Slice.copy(target[first until first + bytes], row)
                    continue
                }

                for x in firstX until endX
                {
                    let offset = (cast(u64, region.sampleX(x)) - area.left - left) * pixelBytes
                    let place  = cast(u64, x) * pixelBytes
                    Slice.copy(target[place until place + pixelBytes], row[offset until offset + pixelBytes])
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
        where result from me
    {
        if .rebuilt.count
        {
            return .rebuilt.toSlice()
        }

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
                        let row = result.pixels.toSlice()[y * cast(u64, result.rowStride) until]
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
            for ref sample in result.pixels.toSlice()
            {
                deref sample = ~deref sample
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
    mtd const unpackLerc(source: [..] const u8, limit, rows: u64, target: *Array!{u8}) fail
        where ends target
    {
        const WrapNone    = 0
        const WrapDeflate = 1
        const WrapZstd    = 2
        var unwrapped: Array!{u8}
        switch .lercWrapping
        {
        case WrapNone:
            break

        case WrapDeflate:
            const HeaderMargin = 1024_u64
            var zlib: Compress.ZLib
            try zlib.decompress(ref unwrapped, source, maxOutputSize: limit * 2 + HeaderMargin)

        case WrapZstd:
            const HeaderMargin = 1024_u64
            unwrapped = try Compress.Zstd.decompress(source, limit * 2 + HeaderMargin)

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

        let isWrapped = .lercWrapping != WrapNone
        var raster    = isWrapped ? try Lerc.decode(unwrapped.toSlice(), .blockWidth, rows, stored, type) :
                        try Lerc.decode(source, .blockWidth, rows, stored, type)
        let missing     = raster.valid.count != 0
        let sampleBytes = cast(u64, samples.bits) / 8
        if raster.depth == stored
        {
            if missing and floating
            {
                for i in raster.samples.count / sampleBytes where not raster.valid[i / stored]
                {
                    if samples.bits == 32
                    {
                        Slice.storeAt(raster.samples.toSlice(), i * 4, Swag.F32.NaN)
                    }
                    else
                    {
                        Slice.storeAt(raster.samples.toSlice(), i * 8, Swag.F64.NaN)
                    }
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
        var opaque: [8] u8
        Slice.fill(opaque, 0xFF)
        if floating and samples.bits == 32
        {
            Slice.storeAt(opaque, 0, 1.0_f32)
        }
        else if floating
        {
            Slice.storeAt(opaque, 0, 1.0_f64)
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
            let pixel = target.toSlice()[i * pixelBytes until (i + 1) * pixelBytes]
            Slice.copy(pixel[until colorBytes], raster.samples.toSlice()[i * colorBytes until (i + 1) * colorBytes])
            if not missing or raster.valid[i]
            {
                Slice.copy(pixel[colorBytes until], opaque[until sampleBytes])
            }
        }
    }

    // Decompresses `expected` bytes. The result borrows raw input or `scratch`.
    mtd const unpackBlock(index, expected, limit: u64, area: BlockArea, scratch: *BlockScratch)->[..] const u8 fail
        where result from me or scratch
        where ends scratch
        where waits
        where scratch apart from me
    {
        let source = try .encodedBlock(index)
        if source.count > Swag.U32.Max
        {
            fail UnsupportedFormatError{"TIFF block exceeds the supported size"}
        }

        if .compression == COMPRESSION_NONE and source.count < expected
        {
            fail InvalidFormatError{"invalid source buffer"}
        }

        if not .fillReversed
        {
            if .compression == COMPRESSION_NONE
            {
                return source[until expected]
            }

            return try .unpackBytes(source, expected, limit, area, scratch)
        }

        var reversed: Array!{u8}
        reversed.reserve(source.count)
        for byte in source
        {
            reversed.add(Math.reverse(byte))
        }

        if .compression == COMPRESSION_NONE
        {
            scratch.decoded = #move reversed
            return scratch.decoded.toSlice()[until expected]
        }

        return try .unpackBytes(reversed.toSlice(), expected, limit, area, scratch)
    }

    // Decompresses `source`, which has the usual bit order. The result borrows `scratch`.
    mtd const unpackBytes(source: [..] const u8, expected, limit: u64, area: BlockArea, scratch: *BlockScratch)->[..] const u8 fail
        where result from scratch
        where ends scratch
        where waits
        where scratch apart from me, source
    {
        let target = ref scratch.decoded
        switch .compression
        {
        case COMPRESSION_LZW:
            let bytes = blockBytes(target, expected)
            try unpackLzw(bytes, source, ref scratch.lzwDictionary)
            return bytes

        case COMPRESSION_PACKBITS:
            let bytes = blockBytes(target, expected)
            try unpackBits(bytes, source)
            return bytes

        case COMPRESSION_ADOBE_DEFLATE, COMPRESSION_DEFLATE:
            target.clear()
            var zlib: Compress.ZLib
            try zlib.decompress(target, source, hintSize: expected, maxOutputSize: limit)

        case COMPRESSION_ZSTD:
            deref target = try Compress.Zstd.decompress(source, limit)

        case COMPRESSION_LZMA:
            deref target = try Compress.Xz.decompress(source, limit)

        case COMPRESSION_LERC:
            target.clear()
            try .unpackLerc(source, limit, area.storedRows, target)

        case COMPRESSION_THUNDERSCAN:
            let bytes = blockBytes(target, expected)
            try unpackThunderScan(bytes, source, .blockWidth, area.storedRows)
            return bytes

        case COMPRESSION_NEXT:
            let bytes = blockBytes(target, expected)
            try unpackNext(bytes, source, .blockWidth, area.storedRows)
            return bytes

        case COMPRESSION_LOG_RLE, COMPRESSION_LOG_LUV:
            let packed = .compression == COMPRESSION_LOG_LUV
            try unpackLogBlock(source, .blockWidth, area.storedRows, .samples.samples, packed, target)
            return target.toSlice()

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

            let bytes = blockBytes(target, area.storedRows * .blockWidth)
            for y in area.storedRows
            {
                Slice.copy(bytes[y * .blockWidth until (y + 1) * .blockWidth], imageRow(ref plane, y)[until .blockWidth])
            }

            return bytes
        }

        if target.count < expected
        {
            fail InvalidFormatError{"TIFF block ends before its last row"}
        }

        return target.toSlice()
    }

    mtd const loadBlock(index: u64, area: BlockArea, blocks: *BlockScratch, interleaved: *Array!{u8}, scratch: *RowScratch)->BlockRows fail
        where result from me or blocks or interleaved
        where ends blocks
        where ends interleaved
        where ends scratch
        where waits
        where blocks apart from me
        where interleaved apart from me, blocks
        where scratch apart from me, blocks, interleaved
    {
        if .hasChromaUnits()
        {
            let rowBytes = .chroma.rowBytes(.blockWidth)
            let unitRows = (area.storedRows + .chroma.vertical - 1) / .chroma.vertical
            let allRows  = (.blockHeight + .chroma.vertical - 1) / .chroma.vertical
            let units    = try .unpackBlock(index, rowBytes * unitRows, rowBytes * allRows, area, blocks)
            let pixels   = blockBytes(interleaved, .blockWidth * area.height * 3)
            if .samples.predictor == 2
            {
                let restored = blockBytes(ref scratch.row, rowBytes * unitRows)
                for y in unitRows
                {
                    let first = y * rowBytes
                    PackedPixel.restoreHorizontalDeltas(units[first until first + rowBytes], restored[first until first + rowBytes], 3)
                }

                .chroma.convert(restored, pixels, .blockWidth, area.height)
            }
            else
            {
                .chroma.convert(units, pixels, .blockWidth, area.height)
            }

            return {pixels, .blockWidth * 3, true}
        }

        let samples  = .blockWidth * .samplesPerBlockPixel()
        let rowBytes = (samples * .samples.bits + 7) / 8
        if not .planar
        {
            let bytes = try .unpackBlock(index, rowBytes * area.storedRows, rowBytes * .blockHeight, area, blocks)
            return {bytes, rowBytes, false}
        }

        // Gather the used planes as normalized interleaved samples.
        let storedBytes = .samples.storage.byteCount()
        let channels    = cast(u64, .samples.samples)
        let pixelBytes  = storedBytes * channels
        let pixels      = blockBytes(interleaved, .blockWidth * area.height * pixelBytes)
        let row         = blockBytes(ref scratch.row, .blockWidth * storedBytes)

        // The planes of ignored extra samples can be missing.
        let used = .samples.photometric == PHOTO_CMYK ? 4_u64 : cast(u64, .samples.channels)
        for plane in used
        {
            let source = try .unpackBlock(index + plane * .blockCount(), rowBytes * area.storedRows, rowBytes * .blockHeight, area, blocks)
            for y in area.height
            {
                .samples.normalizeRow(source[y * rowBytes until (y + 1) * rowBytes], row, .blockWidth, 1, ref scratch.bytes)
                let target = pixels[y * .blockWidth * pixelBytes + plane * storedBytes until]
                switch storedBytes
                {
                case 1:  spreadSamples!{u8}(row, target, channels)
                case 2:  spreadSamples!{u16}(row, target, channels)
                default: spreadSamples!{u32}(row, target, channels)
                }
            }
        }

        return {pixels, .blockWidth * pixelBytes, true}
    }

    // Writes `count` pixels of block row `y`, starting at column `left`.
    mtd const writeRow(rows: BlockRows, y, left: u64, target: [..] u8, count: u64, scratch: *RowScratch) fail
        where ends scratch
        where scratch apart from me, rows, target
    {
        let source = rows.bytes[y * rows.rowBytes until (y + 1) * rows.rowBytes]
        if .hasChromaUnits()
        {
            Slice.copy(target[until count * 3], source[left * 3 until (left + count) * 3])
            return
        }

        let samples     = cast(u64, .samples.samples)
        let sampleBytes = .samples.storage.byteCount()
        if rows.normalized
        {
            try .samples.convertRow(source[left * samples * sampleBytes until], target, count, .palette, ref scratch.bytes)
            return
        }

        let predicted = .samples.predictor != 1
        if .samples.isBaseline() and (not predicted or not left)
        {
            try .writeBaselineRow(source[left * samples until (left + count) * samples], target, ref scratch.row)
            return
        }

        // Prediction and packing start at the first column of the block. The floating-point
        // predictor also groups the bytes of the whole row.
        let fromStart = predicted or .samples.bits % 8 != 0
        let first     = fromStart ? left : 0_u64
        let end       = .samples.predictor == 3 ? .blockWidth : first + count
        let at        = fromStart ? 0_u64 : left * samples * .samples.bits / 8
        let row       = blockBytes(ref scratch.row, end * samples * sampleBytes)
        .samples.normalizeRow(source[at until], row, end * samples, samples, ref scratch.bytes)
        try .samples.convertRow(row[first * samples * sampleBytes until], target, count, .palette, ref scratch.bytes)
    }

    // Converts the stored samples of a row of pixels.
    #[Swag.Inline]
    mtd const writeBaselineRow(source: [..] const u8, target: [..] u8, scratch: *Array!{u8}) fail
        where ends scratch
        where scratch apart from me, source, target
    {
        let samples   = cast(u64, .samples.samples)
        let palette   = .samples.photometric == PHOTO_PALETTE
        let grayMask  = .samples.photometric == PHOTO_WHITE_IS_ZERO ? 255_u8 : 0_u8
        let predicted = .samples.predictor == 2
        if predicted and (palette or samples == 2)
        {
            let restored = blockBytes(scratch, source.count)
            PackedPixel.restoreHorizontalDeltas(source, restored, samples)
            if palette and samples == 1
            {
                try expandPaletteRow(restored, target, .palette)
            }
            else if samples == 2
            {
                expandGrayAlphaRow(restored, target, grayMask)
            }

            return
        }

        if samples == 2
        {
            expandGrayAlphaRow(source, target, grayMask)
        }
        else if samples != 1
        {
            if predicted
            {
                PackedPixel.restoreHorizontalDeltas(source, target[until source.count], samples)
            }
            else
            {
                Slice.copy(target[until source.count], source)
            }
        }
        else if palette
        {
            try expandPaletteRow(source, target, .palette)
        }
        else
        {
            expandGrayRow(source, target, grayMask, predicted)
        }
    }
}

// Copies the samples of one plane, of type `T`, to their channel of each pixel. The first one goes at the start of `target`.
private func spreadSamples!{T}(source: [..] const u8, target: [..] u8, channels: u64)
{
    for x in source.count / #sizeof(T)
    {
        Slice.storeAt(target, x * channels * #sizeof(T), Slice.loadAt!{T}(source, x * #sizeof(T)))
    }
}
