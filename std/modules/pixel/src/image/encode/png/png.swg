//! Format: Portable Network Graphics (PNG) encoder component.
//! Supported: 8-bit grayscale and 8- or 16-bit RGB/BGR images with optional alpha, exact and quantized palettes, PNG filters, Deflate compression, and optional Adam7 interlacing.
//! Role: This file owns PNG chunk emission, validation, and top-level encoding.
//
// @LICENCE: BSD-2-Clause
// @ORIGIN: libspng, https://github.com/randy408/libspng
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#libspng

#global #[Swag.StrictSafety]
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
        stored:           ChunkBitfield      // Chunks already written, to keep their order legal.
        ihdr:             Ihdr               // Image header being written.
        subimage:         [7] SubImage       // Geometry of the seven Adam7 passes.
        widestPass:       s32                // Widest pass, sizing the scanline buffers.
        lastPass:         s32                // Index of the last pass to write.
        bytesPerPixel:    u32                // Bytes per pixel of the output format.
        lines:            [2] Array!{u8}     // Two rows in the samples of the file, when the ones of the image are not.
        encodeFlags:      EncodeFlags        // Flags derived from the requested options.
        rowInfo:          RowInfo            // Geometry of the row being filtered.
        pixelSize:        u32                // Size of one source pixel, in bytes.
        bufferToCompress: Array!{u8}         // Filtered image data handed to Deflate.
        swapRB:           bool               // Whether the source needs its red and blue swapped.
        userOptions:      EncodeOptions      // Options the caller asked for.
        indexed:          IndexedPixels      // Palette of an indexed image; without colors otherwise.
        indexImage:       Image              // Indexes of that image, one byte per pixel.
    }
}

impl Encoder
{
    // Appends the header of a chunk and returns its payload, which the caller writes. 'finishChunk' comes next.
    func beginChunk(stream: *ConcatBuffer, type: [4] const u8, length: u64)->[..] u8 fail
        where result from stream
        where ends stream.firstBucket
    {
        try validateChunkLength(length)
        stream.grow(length + 12)
        stream.addBigEndian(cast(u32, length))
        stream.addBytes(type)
        return stream.reserveInPlace(length)
    }

    // Returns the checksum of a chunk, which covers its type and its payload.
    func chunkCrc(type: [4] const u8, payload: [..] const u8)->u32
    {
        var crc: Hash.Crc32
        crc.update(type)
        crc.update(payload)
        return crc.value()
    }

    func finishChunk(stream: *ConcatBuffer, crc: u32)
        where ends stream.firstBucket
    {
        stream.addBigEndian(crc)
    }

    func writeChunk(stream: *ConcatBuffer, type: [4] const u8, payload: [..] const u8) fail
        where ends stream.firstBucket
    {
        let target = try beginChunk(stream, type, payload.count)
        Slice.copy(target, payload)
        finishChunk(stream, chunkCrc(type, target))
    }

    mtd writeChunksBeforeIDat(stream: *ConcatBuffer) fail
        where ends stream.firstBucket
    {
        stream.addBytes(PngSignature)
        var header: [13] u8
        writeHeaderPayload(header, .ihdr)
        try writeChunk(stream, TypeIHdr, header)
        try .writePalette(stream)
    }

    mtd writePalette(stream: *ConcatBuffer) fail
        where ends stream.firstBucket
    {
        const TypePLte: [4] u8 = ['P', 'L', 'T', 'E']
        const TypeTRns: [4] u8 = ['t', 'R', 'N', 'S']
        let colors = .indexed.colors.toSlice()
        if not colors.count
        {
            return
        }

        let entries = try beginChunk(stream, TypePLte, colors.count * 3)
        for color, i in colors
        {
            entries[i * 3]     = cast(u8, color & 255)
            entries[i * 3 + 1] = cast(u8, (color >> 8) & 255)
            entries[i * 3 + 2] = cast(u8, (color >> 16) & 255)
        }

        finishChunk(stream, chunkCrc(TypePLte, entries))
        if not .indexed.translucents
        {
            return
        }

        let alphas = try beginChunk(stream, TypeTRns, .indexed.translucents)
        for i in .indexed.translucents
        {
            alphas[i] = cast(u8, colors[i] >> 24)
        }

        finishChunk(stream, chunkCrc(TypeTRns, alphas))
    }

    func writeHeaderPayload(dst: [..] u8, header: Ihdr)
    {
        Math.writeBigEndian(dst, 0, header.width)
        Math.writeBigEndian(dst, 4, header.height)
        dst[8]  = header.bitDepth
        dst[9]  = cast(u8, header.colorType)
        dst[10] = header.compressionMethod
        dst[11] = header.filterMethod
        dst[12] = header.interlaceMethod
    }

    func writeRecordChunk(stream: *ConcatBuffer, type: [4] const u8, payload: [..] const u8) fail
        where ends stream.firstBucket
    {
        if payload.count
        {
            try writeChunk(stream, type, payload)
        }
    }

    // A JFIF header and a PNG record hold the same values. EXIF keeps its own.
    func writeDensity(stream: *ConcatBuffer, image: Image) fail
        where ends stream.firstBucket
    {
        const TypePHys: [4] u8 = ['p', 'H', 'Y', 's']
        for ref md in image.metadata where Metadata.isDensityRecord(md)
        {
            try writeRecordChunk(stream, TypePHys, md.toSlice())
            return
        }

        for ref md in image.metadata where Metadata.isJfif(md)
        {
            let density = Metadata.densityOf(Slice.ofValue(md))
            if density.isKnown()
            {
                try writeRecordChunk(stream, TypePHys, Metadata.densityRecord(density).toSlice())
            }

            return
        }
    }

    func writeMetadata(stream: *ConcatBuffer, image: Image) fail
        where ends stream.firstBucket
    {
        try writeDensity(stream, image)
        for ref md in image.metadata
        {
            if not md.tag.count or Metadata.isJfif(md) or Metadata.isDensityRecord(md)
            {
                continue
            }

            if md.signature == 1 and md.isTag("Exif")
            {
                const TypeEXIf: [4] u8 = ['e', 'X', 'I', 'f']
                try writeRecordChunk(stream, TypeEXIf, Exif.blockOf(md))
                continue
            }

            if Metadata.isXmp(md)
            {
                try writeRecordChunk(stream, TypeITxt, Metadata.internationalXmp(md.toSlice()).toSlice())
                continue
            }

            // The payload of these chunks starts with a keyword that the decoder checked.
            if md.signature == 0 and (md.isTag("iTXt") or md.isTag("zTXt"))
            {
                try writeRecordChunk(stream, md.isTag("iTXt") ? TypeITxt : TypeZTxt, md.toSlice())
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
            let text        = try beginChunk(stream, TypeTEXt, chunkLength)
            Slice.copy(text[until md.tag.count], md.tag.toSlice())
            text[md.tag.count] = 0
            Slice.copy(text[md.tag.count + 1 to], md.value.toSlice())
            finishChunk(stream, chunkCrc(TypeTEXt, text))
        }
    }
}

impl Encoder
{
    mtd prepareScanlines(image: Image) fail
    {
        try .calculateSubImages()

        .bytesPerPixel            = Math.max(.numChannels() * (.ihdr.bitDepth / 8), 1)
        .pixelSize                = image.bytesPerPixel
        .encodeFlags.toBigEndian  = image.pixelFormat.bitDepth() == 16
        .encodeFlags.filterChoice = .Disabled
        if .userOptions.filtering and
           .userOptions.compressionLevel != .NoCompression and
           not (.ihdr.colorType & .Paletted)
        {
            .encodeFlags.filterChoice = .All
        }
    }

    #[Swag.Inline]
    mtd encodeScanlines(image: Image, x: s32 = 0, y: s32 = 0) fail
        where ends .bufferToCompress.buffer
        where ends .lines
    {
        if .userOptions.filterPlacement == .Gpu
        {
            fail UnsupportedFormatError{"Use Png.encodeWithPlacement for GPU scanline filtering"}
        }

        try .prepareScanlines(image)

        var filteredBytes = 0_u64
        for pass in .subimage
        {
            filteredBytes += cast(u64, pass.scanlineWidth) * pass.height
        }

        .bufferToCompress.reserve(filteredBytes)

        let pixels       = image.pixels.toSlice()
        let stride       = cast(u64, image.width) * image.bytesPerPixel
        let top          = cast(u64, image.height - y - 1)
        let left         = cast(u64, x) * image.bytesPerPixel
        let directRows   = not .ihdr.interlaceMethod and not .swapRB and .ihdr.bitDepth >= 8
        let native16Rows = directRows and .encodeFlags.toBigEndian
        let lineBytes    = cast(u64, .subimage[.widestPass].scanlineWidth) - 1
        .lines[0].resize(lineBytes)
        if not directRows
        {
            .lines[1].resize(lineBytes)
        }

        for
        {
            let start = (top - .rowInfo.rowNum) * stride + left
            if not directRows
            {
                if .encodeConvertedRow(pixels[start to])
                {
                    break
                }

                continue
            }

            // Read non-interlaced native rows directly and convert their output byte order.
            let row    = pixels[start until start + lineBytes]
            let output = .bufferToCompress.emplaceInitSlice(lineBytes + 1)
            if .rowInfo.rowNum
            {
                if .encodeDirectRow(output, row, pixels[start + stride until start + stride + lineBytes], native16Rows)
                {
                    break
                }
            }
            else if .encodeDirectRow(output, row, .lines[0].toSlice(), native16Rows)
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
        where ends sink
        where ends sink.buffer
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
        filterPlacement  = Swag.ComputePlacement.Auto // Execution of noninterlaced direct scanline filters via Png.encodeWithPlacement.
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
        where ends .indexed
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
        var colors: Array!{u32}
        colors.resize(source.pixels.count / 4)
        Slice.copy(Slice.asMutableBytes(colors.toSlice()), source.pixels.toSlice())
        let pixels = colors.toSlice()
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

impl Encoder
{
    mtd prepareImage(image: Image)->bool fail
        where ends .indexed
        where ends .indexImage
    {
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

        return paletted
    }

    mtd prepareOutput(result: *ConcatBuffer, image: Image)->bool fail
        where ends result.firstBucket
    {
        let deferHeader = image.metadata.isEmpty() and not result.count()
        if not deferHeader
        {
            try .writeChunksBeforeIDat(result)
            try writeMetadata(result, image)
        }

        return deferHeader
    }

    // Writes a whole file with the options of 'userOptions'.
    mtd encodeImage(result: *ConcatBuffer, image: Image) fail
        where ends result.firstBucket
        where ends .bufferToCompress.buffer
        where ends .indexed
        where ends .indexImage
        where ends .lines
    {
        if .userOptions.filterPlacement == .Gpu
        {
            fail UnsupportedFormatError{"Use Png.encodeWithPlacement for GPU scanline filtering"}
        }

        let paletted    = try .prepareImage(image)
        let deferHeader = try .prepareOutput(result, image)
        if paletted
        {
            try .encodeScanlines(.indexImage)
        }
        else
        {
            try .encodeScanlines(image)
        }

        try .finishIDat(result, deferHeader)
        try writeChunk(result, TypeIEnd, [])
    }
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"PNG - Portable Network Graphics", ".png"}

    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
        where ends result.firstBucket
    {
        // The state of a file is not kept in the encoder, which can serve several of them.
        var encoder: Encoder
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"PNG encoder options must be Png.EncodeOptions"}
            }

            encoder.userOptions = assume cast(EncodeOptions, options)
        }

        try encoder.encodeImage(result, image)
    }
}
