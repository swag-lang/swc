//! Format: Portable Network Graphics (PNG) encoder component.
//! Supported: 8-bit grayscale and 8- or 16-bit RGB/BGR images with optional alpha, exact and quantized palettes, PNG filters, Deflate compression, and optional Adam7 interlacing.
//! Role: This file owns PNG chunk emission, validation, and top-level encoding.
//
// @LICENCE: BSD-2-Clause
// @ORIGIN: libspng, https://github.com/randy408/libspng
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#libspng

#global namespace Png

using Core, Core.Errors

private
{
    internal const Adam7StartX: [7] u32 = [0, 4, 0, 2, 0, 1, 0]
    internal const Adam7StartY: [7] u32 = [0, 0, 4, 0, 2, 0, 1]
    internal const Adam7DeltaX: [7] u32 = [8, 8, 4, 4, 2, 2, 1]
    internal const Adam7DeltaY: [7] u32 = [8, 8, 8, 4, 4, 2, 2]

    struct RowInfo
    {
        scanlineIdx: u32
        rowNum:      u32
        pass:        s32
        filter:      u8
    }

    #[Swag.EnumFlags]
    enum ColorType: u8
    {
        Paletted   = 1
        Color      = 2
        Alpha      = 4
        AlphaColor = Alpha | Color
    }

    struct EncodeFlags
    {
        filterChoice: FilterChoice
        interlace:    bool
        sameLayout:   bool
        toBigEndian:  bool
        progressive:  bool
        finalize:     bool
    }

    internal enum Filter
    {
        None
        Sub
        Up
        Average
        Paeth
    }

    #[Swag.EnumFlags]
    enum FilterChoice
    {
        Disabled = 0
        None     = 8
        Sub      = 16
        Up       = 32
        Average  = 64
        Paeth    = 128
        All      = (8 | 16 | 32 | 64 | 128)
    }

    internal const PngSignature: [8] u8 = [137, 80, 78, 71, 13, 10, 26, 10]
    internal const TypeIHdr:     [4] u8 = ['I', 'H', 'D', 'R']
    internal const TypeIDat:     [4] u8 = ['I', 'D', 'A', 'T']
    internal const TypeIEnd:     [4] u8 = ['I', 'E', 'N', 'D']
    const TypeTEXt: [4] u8 = ['t', 'E', 'X', 't']
    internal const MaxPngChunkLength    = 0x7FFF_FFFF_u64

    struct SubImage
    {
        width:         u32
        height:        u32
        outWidth:      u32
        scanlineWidth: u32
    }

    struct Ihdr
    {
        width:             u32
        height:            u32
        bitDepth:          u8
        colorType:         ColorType
        compressionMethod: u8
        filterMethod:      u8
        interlaceMethod:   u8
    }

    struct ChunkBitfield
    {
        ihdr:    bool
        plte:    bool
        chrm:    bool
        iccp:    bool
        gama:    bool
        sbit:    bool
        srgb:    bool
        text:    bool
        bkgd:    bool
        hist:    bool
        trns:    bool
        phys:    bool
        splt:    bool
        time:    bool
        offs:    bool
        exif:    bool
        unknown: bool
    }

    struct Chunk
    {
        offset: u64
        length: u32
        type:   [4] u8
        crc:    u32
    }
}

private const TypeITxt: [4] u8 = ['i', 'T', 'X', 't']
private const TypeZTxt: [4] u8 = ['z', 'T', 'X', 't']

// PNG tEXt keywords use the Latin-1 keyword alphabet and have at most 79 bytes.
private func isValidTextKeyword(keyword: [..] const u8)->bool
{
    if keyword.count == 0 or keyword.count > 79
    {
        return false
    }

    var previousSpace = false
    for byte, index in keyword
    {
        if byte < 32 or (byte > 126 and byte < 161)
        {
            return false
        }

        let isSpace = byte == ' '_u8
        if isSpace and (index == 0 or index + 1 == keyword.count or previousSpace)
        {
            return false
        }

        previousSpace = isSpace
    }

    return true
}

internal func validateChunkLength(chunkLength: u64) fail
{
    if chunkLength > MaxPngChunkLength
    {
        fail UnsupportedFormatError{"PNG chunk exceeds the maximum supported size"}
    }
}

// Encodes PNG images with configurable filtering, compression, and interlacing.
//
// The encoder is opaque; use [[Pixel.Png.EncodeOptions]] to configure output.
#[Swag.Opaque]
internal struct Encoder
{
    // Encoding state: the chunk being written, the scanline filter windows, and the
    // interlacing passes. Encode through the module entry points; none of this is a knob.

    private
    {
        stream:           maybe *ConcatBuffer     // Output buffer chunks are appended to.
        stored:           ChunkBitfield           // Chunks already written, to keep their order legal.
        ihdr:             Ihdr                    // Image header being written.
        currentChunk:     Chunk                   // Chunk currently open.
        tmpBuf:           [256] u8                // Scratch for small chunk payloads.
        writePtr:         maybe [*] u8            // Write cursor inside 'tmpBuf'.
        crc:              Hash.Crc32              // Running CRC of the chunk being written.
        subimage:         [7] SubImage            // Geometry of the seven Adam7 passes.
        widestPass:       s32                     // Widest pass, sizing the scanline buffers.
        lastPass:         s32                     // Index of the last pass to write.
        bytesPerPixel:    u32                     // Bytes per pixel of the output format.
        scanlineBuf:      maybe [*] u8            // Storage for the current scanline.
        prevScanlineBuf:  maybe [*] u8            // Storage for the previous scanline.
        row_buf:          maybe [*] u8            // Source row converted to the output format.
        scanline:         maybe [*] u8            // Current scanline, borrowed from the image or held in scratch.
        prevScanline:     maybe [*] u8            // Previous scanline, for the filter predictors.
        encodeFlags:      EncodeFlags             // Flags derived from the requested options.
        rowInfo:          RowInfo                 // Geometry of the row being filtered.
        pixelSize:        u32                     // Size of one source pixel, in bytes.
        bufferToCompress: Array!{u8}              // Filtered image data handed to Deflate.
        swapRB:           bool                    // Whether the source needs its red and blue swapped.
        userOptions:      EncodeOptions           // Options the caller asked for.
        indexed:          IndexedPixels           // Palette of an indexed image; without colors otherwise.
        indexImage:       Image                   // Indexes of that image, one byte per pixel.
    }
}

impl Encoder
{
    mtd writeData(buf: [*] const u8, bytes: u32)
    {
        .stream!.addBytes(Swag.makeSlice(buf, bytes))
    }

    mtd writeU32(val: u32)
    {
        var v = Math.nativeToBigEndian(val)
        .stream!.addBytes(Swag.makeSlice(cast([*] const u8, ref v), 4))
    }

    mtd writeHeader(chunkType: [4] const u8, chunkLength: u64)->[*] u8 fail
    {
        try validateChunkLength(chunkLength)

        let total  = chunkLength + 12
        let stream = unwrap .stream
        stream.grow(total)

        .currentChunk.length = cast(u32, chunkLength)
        .writeU32(.currentChunk.length)

        Memory.copy(ref .currentChunk.type, chunkType, 4)
        .writeData(.currentChunk.type, 4)

        .crc.reset()
        .crc.update(null)
        .crc.update(chunkType)
        .currentChunk.crc = .crc.value()

        return stream.reserveInPlace(chunkLength).buffer
    }

    mtd finishChunk()
    {
        .crc.update(Swag.makeSlice(.writePtr, .currentChunk.length))
        .currentChunk.crc = .crc.value()
        .writeU32(.currentChunk.crc)
    }

    mtd writeChunk(chunkType: [4] const u8, buf: *const u8, length: u64) fail
    {
        .writePtr = try .writeHeader(chunkType, length)
        if length
        {
            Memory.copy(.writePtr, buf, length)
        }

        .finishChunk()
    }

    mtd writeChunksBeforeIDat() fail
    {
        .writeData(PngSignature, 8)

        let dst = cast([*] u8, ref .tmpBuf[0])
        writeHeaderPayload(dst, .ihdr)
        try .writeChunk(TypeIHdr, dst, 13)
        try .writePalette()
    }

    mtd writePalette() fail
    {
        const TypePLte: [4] u8 = ['P', 'L', 'T', 'E']
        const TypeTRns: [4] u8 = ['t', 'R', 'N', 'S']
        let colors = .indexed.colors.toSlice()
        if not colors.count
        {
            return
        }

        .writePtr = try .writeHeader(TypePLte, colors.count * 3)
        for color, i in colors
        {
            .writePtr[i * 3]     = cast(u8, color & 255)
            .writePtr[i * 3 + 1] = cast(u8, (color >> 8) & 255)
            .writePtr[i * 3 + 2] = cast(u8, (color >> 16) & 255)
        }

        .finishChunk()
        if not .indexed.translucents
        {
            return
        }

        .writePtr = try .writeHeader(TypeTRns, .indexed.translucents)
        for i in .indexed.translucents
        {
            .writePtr[i] = cast(u8, colors[i] >> 24)
        }

        .finishChunk()
    }

    func writeHeaderPayload(dst: [*] u8, header: Ihdr)
    {
        Math.writeBigEndian!{u32}(dst, header.width)
        Math.writeBigEndian!{u32}(dst + 4, header.height)
        dst[8]  = header.bitDepth
        dst[9]  = cast(u8, header.colorType)
        dst[10] = header.compressionMethod
        dst[11] = header.filterMethod
        dst[12] = header.interlaceMethod
    }

    mtd writeRecordChunk(type: [4] const u8, payload: [..] const u8) fail
    {
        if payload.count
        {
            .writePtr = try .writeHeader(type, payload.count)
            Memory.copy(.writePtr, payload.buffer, payload.count)
            .finishChunk()
        }
    }

    // A JFIF header and a PNG record hold the same values. EXIF keeps its own.
    mtd writeDensity(image: Image) fail
    {
        const TypePHys: [4] u8 = ['p', 'H', 'Y', 's']
        for ref md in image.metadata where Metadata.isDensityRecord(md)
        {
            try .writeRecordChunk(TypePHys, md.toSlice())
            return
        }

        for ref md in image.metadata where Metadata.isJfif(md)
        {
            let density = Metadata.densityOf(Swag.makeSlice(md, 1))
            if density.isKnown()
            {
                try .writeRecordChunk(TypePHys, Metadata.densityRecord(density).toSlice())
            }

            return
        }
    }

    mtd writeMetadata(image: Image) fail
    {
        try .writeDensity(image)
        for ref md in image.metadata
        {
            if not md.tag.count or Metadata.isJfif(md) or Metadata.isDensityRecord(md)
            {
                continue
            }

            if md.signature == 1 and md.isTag("Exif")
            {
                const TypeEXIf: [4] u8 = ['e', 'X', 'I', 'f']
                try .writeRecordChunk(TypeEXIf, Exif.blockOf(md))
                continue
            }

            if Metadata.isXmp(md)
            {
                try .writeRecordChunk(TypeITxt, Metadata.internationalXmp(md.toSlice()).toSlice())
                continue
            }

            // The payload of these chunks starts with a keyword that the decoder checked.
            if md.signature == 0 and (md.isTag("iTXt") or md.isTag("zTXt"))
            {
                try .writeRecordChunk(md.isTag("iTXt") ? TypeITxt : TypeZTxt, md.toSlice())
                continue
            }

            if not isValidTextKeyword(md.tag.toSlice())
            {
                fail UnsupportedFormatError{"PNG text metadata tag is not a valid tEXt keyword"}
            }

            if md.tag.count >= MaxPngChunkLength or md.value.count > MaxPngChunkLength - md.tag.count - 1
            {
                fail UnsupportedFormatError{"PNG text metadata exceeds the maximum chunk size"}
            }

            let chunkLength = md.tag.count + 1 + md.value.count
            .writePtr = try .writeHeader(TypeTEXt, chunkLength)
            Memory.copy(.writePtr, md.tag.storage(), md.tag.count)
            .writePtr[md.tag.count] = 0
            if md.value.count
            {
                Memory.copy(.writePtr + md.tag.count + 1, md.value.storage(), md.value.count)
            }

            .finishChunk()
        }
    }
}

impl Encoder
{
    #[Swag.Inline]
    mtd encodeScanlines(image: Image, x: s32 = 0, y: s32 = 0) fail
    {
        try .calculateSubImages()

        var filteredBytes = 0_u64
        for pass in .subimage
        {
            filteredBytes += cast(u64, pass.scanlineWidth) * pass.height
        }

        .bufferToCompress.reserve(filteredBytes)

        .bytesPerPixel = Math.max(.numChannels() * (.ihdr.bitDepth / 8), 1)
        var scanlineBufSize = .subimage[.widestPass].scanlineWidth
        scanlineBufSize += 32

        .scanlineBuf     = Memory.alloc(cast(u64, scanlineBufSize))
        .prevScanlineBuf = Memory.alloc(cast(u64, scanlineBufSize))
        defer Memory.free(.scanlineBuf, cast(u64, scanlineBufSize))
        defer Memory.free(.prevScanlineBuf, cast(u64, scanlineBufSize))

        .scanline     = .scanlineBuf + 16
        .prevScanline = .prevScanlineBuf + 16

        .pixelSize = image.bytesPerPixel
        .encodeFlags.toBigEndian  = image.pixelFormat.bitDepth() == 16
        .encodeFlags.filterChoice = .Disabled
        if .userOptions.filtering and
           .userOptions.compressionLevel != .NoCompression and
           not (.ihdr.colorType & .Paletted)
        {
            .encodeFlags.filterChoice = .All
        }

        let srcPixels    = cast([*] u8, image.pixels.storage())
        let directRows   = not .ihdr.interlaceMethod and not .swapRB and .ihdr.bitDepth >= 8
        let native16Rows = directRows and .encodeFlags.toBigEndian
        for
        {
            let ioffset = ((image.height - y - .rowInfo.rowNum - 1) * image.width + x) * image.bytesPerPixel
            let row     = srcPixels + ioffset

            // Read non-interlaced native rows directly and convert their output byte order.
            if directRows
            {
                .scanline = row
            }

            if try .encodeRow(row, native16Rows)
            {
                break
            }
        }
    }

    func encodeAnimationFrame(image: Image, area: FrameRectangle, options: EncodeOptions, compressor: *Compress.ZLib)->Array!{u8} fail
    {
        var encoder: Encoder
        encoder.userOptions = options
        encoder.ihdr        = {width: cast(u32, area.width),
                               height: cast(u32, area.height),
                               bitDepth: image.pixelFormat.bitDepth(),
                               colorType: .AlphaColor,
                               interlaceMethod: options.interlace ? 1 : 0}
        encoder.swapRB = image.pixelFormat == .BGRA8
        try encoder.encodeScanlines(image, area.x, area.y)
        var packed = #move try compressor.compressParallelChunks(encoder.bufferToCompress.toSlice(), options.compressionLevel)
        return packed.moveToArray()
    }
}

internal impl Encoder
{
    // Writes the PNG image data of an eight-bit grayscale image without the still PNG envelope.
    func writeGrayscalePayload(sink: *ByteSink, image: Image, options: EncodeOptions) fail
    {
        var encoder: Encoder
        encoder.userOptions = options
        encoder.ihdr        = {width: cast(u32, image.width), height: cast(u32, image.height), bitDepth: 8}
        try encoder.encodeScanlines(image)

        var compressor: Compress.ZLib
        var packed  = #move try compressor.compressParallelChunks(encoder.bufferToCompress.toSlice(), options.compressionLevel)
        let payload = #move packed.moveToArray()
        try writeFramedChunk(sink, TypeIDat, payload.toSlice())
    }
}

// Configures PNG filtering, Deflate behavior, Adam7 interlacing, and palettes.
//
// The palette settings apply to still images. Animations always store true color.
public struct EncodeOptions
{
    public
    {
        compressionLevel = Compress.Deflate.CompressionLevel.Default     // Deflate compression level.
        filtering        = true        // Select adaptive PNG scanline filters.
        interlace        = false       // Encode seven-pass Adam7 interlacing.
        palette          = PaletteMode.None     // Use of a color palette.
        paletteColors    = 256_u32     // Largest number of palette colors, from 2 to 256.
        dithering        = true        // Spread the error of a quantized palette over the neighboring pixels.
    }
}

// Encodes an image as PNG and returns an owned, segmented [[Core.ConcatBuffer]].
//
// Premultiplied images are converted to straight alpha. Invalid images and PNG
// encoding errors are reported through `fail`.
public func encode(image: Image, options: EncodeOptions = {})->ConcatBuffer fail
    => try image.encodeWith!{Encoder}(options)

// Encodes an image as PNG and returns the encoded bytes in one owned block.
//
// Uses the same alpha conversion and error behavior as [[Pixel.Png.encode]].
public func encodeToBytes(image: Image, options: EncodeOptions = {})->Array!{u8} fail
{
    var buffer = try encode(image, options)
    return buffer.moveToArray()
}

impl Encoder
{
    // Selects a palette allowed by the options. The result is false when the image keeps its samples.
    mtd selectPalette(image: Image)->bool fail
        where ends .indexed.colors
    {
        let options = ref .userOptions
        if options.palette == .None
        {
            return false
        }

        if options.paletteColors < 2 or options.paletteColors > MaximumPaletteColors
        {
            fail BadParameterError{"PNG palette size must be between 2 and 256"}
        }

        let format = image.pixelFormat
        let deep   = format.bitDepth() > 8
        if deep and options.palette == .Exact
        {
            return false
        }

        // Eight-bit indexes with their table are larger than the gray samples they replace.
        let exactLimit = format == .Gray8 ? Math.min(options.paletteColors, 16) : options.paletteColors
        let source     = image.convertedTo(.RGBA8)
        let pixels     = Swag.makeSlice(cast([*] const u32, source.pixels.storage()), source.pixels.count / 4)
        if buildExactPalette(ref .indexed, pixels, options.palette == .Exact ? exactLimit : options.paletteColors)
        {
            return true
        }

        if options.palette == .Exact
        {
            .indexed = {}
            return false
        }

        buildQuantizedPalette(ref .indexed, pixels, cast(u32, image.width), options.paletteColors, options.dithering)
        return true
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"PNG - Portable Network Graphics", ".png"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
    {
        var defaultOptions: EncodeOptions
        .userOptions = defaultOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"PNG encoder options must be Png.EncodeOptions"}
            }

            .userOptions = deref cast(*const EncodeOptions, unwrap options.buffer)
        }

        let supported = image.pixelFormat == .Gray8 or
                        image.pixelFormat == .GrayAlpha8 or
                        image.pixelFormat == .Gray16 or
                        image.pixelFormat == .GrayAlpha16 or
                        image.pixelFormat == .BGR8 or
                        image.pixelFormat == .BGRA8 or
                        image.pixelFormat == .RGB8 or
                        image.pixelFormat == .RGBA8 or
                        image.pixelFormat == .RGB16 or
                        image.pixelFormat == .RGBA16
        if not supported
        {
            fail UnsupportedFormatError{"unsupported pixel format"}
        }

        if not image.isValid() or image.pixels.count != image.byteCount
        {
            fail InvalidFormatError{"invalid image"}
        }

        if image.width <= 0 or image.height <= 0
        {
            fail UnsupportedFormatError{"unsupported size"}
        }

        .swapRB = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8

        .stream = result

        .stored.ihdr          = true
        .ihdr.width           = image.width
        .ihdr.height          = image.height
        .ihdr.bitDepth        = image.pixelFormat.bitDepth()
        .ihdr.colorType       = image.pixelFormat.isGrayscale() ? cast(ColorType, 0) : .Color
        .ihdr.interlaceMethod = .userOptions.interlace ? 1 : 0
        if image.pixelFormat.hasAlpha()
        {
            .ihdr.colorType |= .Alpha
        }

        let paletted = try .selectPalette(image)
        if paletted
        {
            let colors = cast(u32, .indexed.colors.count)
            .ihdr.colorType    = .Color | .Paletted
            .ihdr.bitDepth     = colors <= 2 ? 1 : colors <= 4 ? 2 : colors <= 16 ? 4 : 8
            .swapRB            = false
            .indexImage        = Image.create(image.width, image.height, .Gray8)
            .indexImage.pixels = #move .indexed.indexes
        }

        let deferHeader = image.metadata.isEmpty() and not result.count()
        if not deferHeader
        {
            try .writeChunksBeforeIDat()
            try .writeMetadata(image)
        }

        if paletted
        {
            try .encodeScanlines(.indexImage)
        }
        else
        {
            try .encodeScanlines(image)
        }

        try .finishIDat(deferHeader)
        discard try .writeHeader(TypeIEnd, 0)
        .finishChunk()
    }
}
