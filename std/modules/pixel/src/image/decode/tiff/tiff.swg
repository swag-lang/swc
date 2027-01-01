//! Format: Tagged Image File Format (TIFF) decoder component.
//! Supported: Classic and BigTIFF pages in either byte order, stored in strips or tiles with interleaved or separate planes.
//! Supported colors: Bilevel, grayscale, palette, RGB, CMYK, YCbCr, CIE L*a*b* and ICC L*a*b*, with an optional alpha channel.
//! Supported samples: Integers up to 64 bits, signed or not, and 16-, 24-, 32- or 64-bit floating point.
//! Supported compression: None, CCITT RLE, Group 3 and Group 4, LZW, PackBits, Deflate, LZMA, Zstandard, LERC, JPEG, JPEG 2000 and WebP.
//! Not supported: Complex samples, LogLuv, ThunderScan and NeXT.
//! Role: This file selects the layout of a page and owns top-level decoding.
//
#global namespace Tiff

using Core, Core.Errors

// Decodes the pages of classic TIFF and BigTIFF files.
internal struct Decoder
{
    bytes:       maybe [..] const u8
    directories: Array!{u64}
    regions:     Array!{bool}     // Pages that decode a region without their other blocks.
    previews:    Array!{bool}     // Pages whose stored pixels can be sampled directly.
}

// Geometry and sample layout of one page, validated before any pixel allocation.
private struct Page
{
    reader:      BlockReader
    alphaMode:   AlphaMode
    orientation: u32
}

private impl Page
{
    // Grayscale integers and geographic rasters hold measurements rather than light.
    mtd const usesDisplayRange(directory: *const Directory, options: DecodeOptions)->bool
    {
        let measured = .reader.samples.integers or directory.geographic or directory.noData
        return options.useDisplayRange and .reader.format == .GrayF32 and measured
    }
}

// Reads the value of missing samples, or NaN when the page does not declare one.
private func readMissingValue(file: FileLayout, directory: *const Directory)->f32 fail
{
    let field = directory.noData
    if not field
    {
        return Swag.F32.NaN
    }

    // A value that is not a number leaves every finite sample visible.
    let text   = cast(string, try file.fieldBytes(file.readEntry(field), 1))
    var result = Swag.F32.NaN
    catch
    {
        result = cast(f32, (try StrConv.parseF64Invariant(Latin1.trim(text))).value)
    }

    return result
}

// Returns the colors of the inks that a profile describes, or an empty transform without a valid one.
private func parseInks(profile: [..] const u8)->Icc.Transform => catch Icc.Transform.parse(profile) orelse {}

private func parseOrientation(file: FileLayout, directory: *const Directory)->u32 fail
{
    let field = directory.find(TAG_ORIENTATION)
    if not field
    {
        return 1
    }

    let entry = file.readEntry(field)
    if entry.type != TYPE_SHORT or entry.count != 1
    {
        fail InvalidFormatError{"TIFF orientation entry is invalid"}
    }

    let orientation = rd16(file.bytes, entry.place, file.littleEndian)
    if orientation < 1 or orientation > 8
    {
        fail InvalidFormatError{"TIFF orientation value is out of range"}
    }

    return orientation
}

// Returns the value shared by all samples of a page. An absent field takes its default.
private func readSampleField(file: FileLayout, directory: *const Directory, tag, samples, defValue: u32)->u32 fail
{
    let field = directory.find(tag)
    if not field
    {
        return defValue
    }

    // One value can stand for every sample, and values past the last sample have no meaning.
    let values = try file.readValues(field)
    if values.count < samples and values.count != 1
    {
        fail InvalidFormatError{"TIFF sample field count differs from samples per pixel"}
    }

    let first = values.read(0)
    for i in Math.min(values.count, cast(u64, samples)) where values.read(i) != first
    {
        fail UnsupportedFormatError{"TIFF samples with different layouts are not supported"}
    }

    return cast(u32, Math.min(first, cast(u64, Swag.U32.Max)))
}

// Chooses how samples are stored after unpacking.
private func sampleStorage(bits, sampleFormat, photometric: u32)->SampleStorage fail
{
    const FormatUnsigned = 1
    const FormatSigned   = 2
    const FormatFloat    = 3
    const FormatUnknown  = 4

    switch sampleFormat
    {
    case FormatUnsigned, FormatUnknown:
        if bits >= 1 and bits <= 8
        {
            return .U8
        }

        if bits > 8 and bits <= 16 and photometric != PHOTO_PALETTE
        {
            return .U16
        }

        if (bits == 24 or bits == 32 or bits == 64) and (photometric == PHOTO_BLACK_IS_ZERO or photometric == PHOTO_RGB)
        {
            return .F32
        }

    case FormatSigned where photometric == PHOTO_BLACK_IS_ZERO or photometric == PHOTO_RGB:
        if bits == 8 or bits == 16 or bits == 24 or bits == 32 or bits == 64
        {
            return .F32
        }

    case FormatFloat where photometric <= PHOTO_RGB:
        if bits == 16 and photometric != PHOTO_WHITE_IS_ZERO
        {
            return .F16
        }

        if bits == 24 or bits == 32 or bits == 64
        {
            return .F32
        }
    }

    fail UnsupportedFormatError{"unsupported TIFF sample format or bit depth"}
}

// Meaning of the first sample stored after the colors.
private enum ExtraChannel
{
    Unspecified
    AssociatedAlpha
    StraightAlpha
}

// Colors use the first samples of a pixel. ExtraSamples describes the others.
private func parseExtraChannel(file: FileLayout, directory: *const Directory, extras: u32)->ExtraChannel fail
{
    let field = directory.find(TAG_EXTRA_SAMPLES)
    if not field
    {
        // Common writers omit the tag beside a single alpha channel.
        if extras == 1
        {
            return .StraightAlpha
        }

        fail InvalidFormatError{"TIFF extra samples are not described"}
    }

    let entry = file.readEntry(field)
    if entry.type != TYPE_SHORT or entry.count != extras
    {
        fail InvalidFormatError{"TIFF extra samples entry is invalid"}
    }

    switch (try file.readValues(field)).read(0)
    {
    case 0:  return .Unspecified
    case 1:  return .AssociatedAlpha
    case 2:  return .StraightAlpha
    default: fail UnsupportedFormatError{"TIFF alpha association is not supported"}
    }
}

private func colorChannels(photometric: u32)->u32 fail
{
    switch photometric
    {
    case PHOTO_WHITE_IS_ZERO, PHOTO_BLACK_IS_ZERO, PHOTO_PALETTE, PHOTO_LOG_L: return 1
    case PHOTO_RGB, PHOTO_YCBCR, PHOTO_CIELAB, PHOTO_ICCLAB, PHOTO_LOG_LUV:    return 3
    case PHOTO_CMYK:                                                           return 4
    default:                                                                   fail UnsupportedFormatError{"unsupported photometric"}
    }
}

func parseChroma(file: FileLayout, directory: *const Directory)->ChromaLayout fail
{
    var result: ChromaLayout
    result.horizontal = 2
    result.vertical   = 2
    if let field = directory.find(TAG_YCC_SUBSAMPLING) where field
    {
        let factors = try file.readValues(field)
        if factors.count != 2
        {
            fail InvalidFormatError{"TIFF chroma subsampling entry is invalid"}
        }

        result.horizontal = cast(u32, Math.min(factors.read(0), 255_u64))
        result.vertical   = cast(u32, Math.min(factors.read(1), 255_u64))
    }

    for factor in [result.horizontal, result.vertical] where factor != 1 and factor != 2 and factor != 4
    {
        fail InvalidFormatError{"TIFF chroma subsampling factor is invalid"}
    }

    try directory.readReals(file, TAG_YCC_COEFFICIENTS, result.coefficients)
    try directory.readReals(file, TAG_REFERENCE_LEVELS, result.levels)
    if not result.coefficients[1] or
       result.levels[0] == result.levels[1] or
       result.levels[2] == result.levels[3] or
       result.levels[4] == result.levels[5]
    {
        fail InvalidFormatError{"TIFF luma and chroma levels are invalid"}
    }

    return result
}

// Rejects codecs that cannot carry the sample layout of the page.
private func checkCompression(reader: *const BlockReader) fail
{
    let samples     = ref reader.samples
    let photometric = samples.photometric
    let byteSamples = samples.storage == .U8 and samples.bits == 8
    switch reader.compression
    {
    case COMPRESSION_NONE, COMPRESSION_LZW, COMPRESSION_PACKBITS,
         COMPRESSION_ADOBE_DEFLATE, COMPRESSION_DEFLATE, COMPRESSION_LZMA, COMPRESSION_ZSTD:
        return

    case COMPRESSION_CCITT_RLE, COMPRESSION_CCITT_GROUP3, COMPRESSION_CCITT_GROUP4:
        const UncompressedMode = 2
        if samples.bits == 1 and samples.samples == 1 and not (reader.faxOptions & UncompressedMode)
        {
            return
        }

    case COMPRESSION_OLD_JPEG, COMPRESSION_JPEG:
        let colors = samples.samples == samples.channels and
                     (samples.channels == 1 or samples.channels == 3)
        if byteSamples and photometric == PHOTO_CMYK and samples.samples == 4 and not reader.planar
        {
            return
        }

        // A separate plane keeps the packed rows of its file, which only bytes already have.
        if (byteSamples or (samples.storage == .U16 and not reader.planar)) and
           colors and
           photometric <= PHOTO_YCBCR and
           photometric != PHOTO_PALETTE and
           photometric != PHOTO_CMYK and
           not (reader.planar and photometric == PHOTO_YCBCR)
        {
            return
        }

    case COMPRESSION_LERC:
        let integers = samples.storage == .U8 or samples.storage == .U16 or samples.integers
        let bytes    = samples.bits == 8 or samples.bits == 16 or samples.bits == 32
        let floats   = samples.storage == .F32 and (samples.bits == 32 or samples.bits == 64)
        if (integers ? bytes : floats) and samples.predictor == 1 and photometric != PHOTO_YCBCR
        {
            return
        }

    case COMPRESSION_THUNDERSCAN, COMPRESSION_NEXT:
        let bits = reader.compression == COMPRESSION_NEXT ? 2_u32 : 4_u32
        if samples.bits == bits and samples.samples == 1
        {
            return
        }

    case COMPRESSION_WEBP:
        if byteSamples and photometric == PHOTO_RGB and not reader.planar
        {
            return
        }

    case COMPRESSION_JPEG2000:
        let words = samples.storage == .U8 or samples.storage == .U16
        if words and
           photometric <= PHOTO_RGB and
           samples.samples == samples.channels and
           not reader.planar
        {
            return
        }

    default:
        fail UnsupportedFormatError{"unsupported compression"}
    }

    fail UnsupportedFormatError{"TIFF compression does not support this sample layout"}
}

// Describes the floats that a LogL or LogLuv page decodes to. Its sample tags vary between writers.
private func logSamples(reader: *const BlockReader, channels, samples, predictor: u32)->SampleLayout fail
{
    let packed = reader.compression == COMPRESSION_LOG_LUV and channels == 3
    if (reader.compression != COMPRESSION_LOG_RLE and not packed) or
       samples != channels or
       predictor != 1 or
       reader.planar
    {
        fail UnsupportedFormatError{"TIFF logarithmic samples need their own compression and one block per area"}
    }

    let photometric = channels == 1 ? cast(u32, PHOTO_BLACK_IS_ZERO) : PHOTO_RGB
    return {.F32, 32, samples, channels, 1, photometric, not BIG_ENDIAN}
}

private func parsePage(file: FileLayout, directory: *const Directory, options: DecodeOptions)->Page fail
{
    let width  = try directory.readScalar(file, TAG_IMAGE_WIDTH, 0)
    let height = try directory.readScalar(file, TAG_IMAGE_LENGTH, 0)
    if width == 0 or height == 0
    {
        fail InvalidFormatError{"invalid dimensions"}
    }

    if width > Swag.S32.Max or height > Swag.S32.Max
    {
        fail UnsupportedFormatError{"image is too big"}
    }

    // The depths tell the number of samples when its own field is missing.
    var describedSamples = 1_u32
    if let field = directory.find(TAG_BITS_PER_SAMPLE) where field
    {
        describedSamples = cast(u32, Math.clamp((try file.readValues(field)).count, 1_u64, cast(u64, Swag.U32.Max)))
    }

    let samples     = try directory.readScalar(file, TAG_SAMPLES_PER_PIXEL, describedSamples)
    let photometric = try directory.readScalar(file, TAG_PHOTOMETRIC, PHOTO_BLACK_IS_ZERO)
    let planar      = try directory.readScalar(file, TAG_PLANAR_CONFIG, 1)
    let predictor   = try directory.readScalar(file, TAG_PREDICTOR, 1)
    let colors      = try colorChannels(photometric)

    const MaxSamples = 256
    const InkSetCmyk = 1
    if samples < colors or samples > MaxSamples
    {
        fail UnsupportedFormatError{"unsupported samples per pixel"}
    }

    if planar != 1 and planar != 2
    {
        fail UnsupportedFormatError{"unsupported planar configuration"}
    }

    if photometric == PHOTO_CMYK and try directory.readScalar(file, TAG_INK_SET, InkSetCmyk) != InkSetCmyk
    {
        fail UnsupportedFormatError{"TIFF ink set is not CMYK"}
    }

    var result = Page{BlockReader.create(file), .Straight, 1}
    result.orientation = try parseOrientation(file, directory)
    var extra = ExtraChannel.Unspecified
    if samples > colors
    {
        extra = try parseExtraChannel(file, directory, samples - colors)
    }

    // Alpha accompanies grayscale and RGB. Other extra samples do not reach the image.
    let hasAlpha = extra != .Unspecified and photometric <= PHOTO_RGB
    if extra == .AssociatedAlpha and hasAlpha
    {
        result.alphaMode = .Premultiplied
    }

    let bits         = try readSampleField(file, directory, TAG_BITS_PER_SAMPLE, samples, 1)
    let sampleFormat = try readSampleField(file, directory, TAG_SAMPLE_FORMAT, samples, 1)
    let logarithmic  = photometric == PHOTO_LOG_L or photometric == PHOTO_LOG_LUV
    let storage      = logarithmic ? SampleStorage.F32 : try sampleStorage(bits, sampleFormat, photometric)
    let channels     = photometric == PHOTO_CMYK ? 3 : colors + cast(u32, hasAlpha)
    let reader       = ref result.reader
    with reader
    {
        .width        = width
        .height       = height
        .compression  = try directory.readScalar(file, TAG_COMPRESSION, COMPRESSION_NONE)
        .planar       = planar == 2 and samples > 1 and .compression != COMPRESSION_OLD_JPEG     // Its planes become scans.
        .faxOptions   = try directory.readScalar(file, TAG_T4_OPTIONS, 0)
        .fillReversed = try directory.readScalar(file, TAG_FILL_ORDER, 1) == 2
        .samples      = {storage, bits, samples, channels, predictor, photometric, file.littleEndian,
                         integers: storage == .F32 and sampleFormat != 3, signed: sampleFormat == 2}
    }

    if logarithmic
    {
        reader.samples = try logSamples(reader, channels, samples, predictor)
    }
    else
    {
        try checkCompression(reader)
    }

    if reader.compression == COMPRESSION_LERC
    {
        // Blobs hold typed values instead of file bytes.
        reader.samples.littleEndian = not BIG_ENDIAN
        if let field = directory.lerc where field
        {
            let parameters = try file.readValues(field)
            if parameters.count >= 2
            {
                reader.lercWrapping = cast(u32, Math.min(parameters.read(1), 255_u64))
            }
        }
    }

    switch predictor
    {
    case 1:  break
    case 2 where bits == 8 or bits == 16 or bits == 32 or bits == 64: break
    case 3 where (storage == .F16 or storage == .F32) and not reader.samples.integers: break
    default: fail UnsupportedFormatError{"unsupported predictor"}
    }

    if photometric == PHOTO_CIELAB or photometric == PHOTO_ICCLAB or photometric == PHOTO_YCBCR
    {
        if bits != 8 or storage != .U8
        {
            fail UnsupportedFormatError{"unsupported TIFF sample format or bit depth"}
        }
    }

    if reader.hasChromaUnits()
    {
        reader.chroma = try parseChroma(file, directory)
        let subsampled = reader.chroma.horizontal * reader.chroma.vertical != 1
        if reader.planar or samples != 3 or (subsampled and predictor != 1)
        {
            fail UnsupportedFormatError{"unsupported TIFF chroma layout"}
        }
    }

    // Grayscale bytes are replicated and tagged BGR8 like in the other decoders.
    // JPEG blocks already use that channel order.
    const Bytes: [4] PixelFormat = [.BGR8, .RGBA8, .RGB8, .RGBA8]
    const Words: [4] PixelFormat = [.Gray16, .GrayAlpha16, .RGB16, .RGBA16]
    const Halfs: [4] PixelFormat = [.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16]
    const Reals: [4] PixelFormat = [.GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32]
    switch #complete storage
    {
    case .U8:  reader.format = Bytes[channels - 1]
    case .U16: reader.format = Words[channels - 1]
    case .F16: reader.format = Halfs[channels - 1]
    case .F32: reader.format = Reals[channels - 1]
    }

    let jpeg = reader.compression == COMPRESSION_JPEG or reader.compression == COMPRESSION_OLD_JPEG
    if photometric == PHOTO_PALETTE
    {
        reader.format = .RGB8
    }
    else if jpeg and not reader.planar and storage == .U8
    {
        reader.format = .BGR8
    }

    let bytesPerPixel = cast(u32, reader.pixelBytes())
    if width > cast(u32, Swag.S32.Max) / bytesPerPixel
    {
        fail UnsupportedFormatError{"TIFF image row exceeds the image limits"}
    }

    let tiled = directory.find(TAG_TILE_WIDTH) or
                directory.find(TAG_TILE_LENGTH) or
                directory.find(TAG_TILE_OFFSETS) or
                directory.find(TAG_TILE_BYTE_COUNTS)
    if tiled
    {
        let tileWidth  = try directory.readScalar(file, TAG_TILE_WIDTH, 0)
        let tileHeight = try directory.readScalar(file, TAG_TILE_LENGTH, 0)
        if not tileWidth or not tileHeight
        {
            fail InvalidFormatError{"TIFF tile dimensions are missing or invalid"}
        }

        if tileWidth > cast(u32, Swag.S32.Max) / bytesPerPixel or tileHeight > Swag.S32.Max
        {
            fail UnsupportedFormatError{"TIFF tile dimensions exceed the image limits"}
        }

        // Edge tiles include padding, so their decoded block can exceed the visible image.
        try options.checkImage(cast(s32, tileWidth), cast(s32, tileHeight), reader.format)
        reader.tiled       = true
        reader.blockWidth  = tileWidth
        reader.blockHeight = tileHeight
    }
    else
    {
        let rowsPerStrip = try directory.readScalar(file, TAG_ROWS_PER_STRIP, height)
        reader.blockWidth  = width
        reader.blockHeight = rowsPerStrip and rowsPerStrip < height ? rowsPerStrip : height
    }

    // An old-style JPEG page is one stream that ignores the declared strips.
    if reader.compression == COMPRESSION_OLD_JPEG
    {
        reader.tiled       = false
        reader.blockWidth  = width
        reader.blockHeight = height
    }

    reader.columns = (width - 1) / reader.blockWidth + 1
    reader.rows    = (height - 1) / reader.blockHeight + 1
    return result
}

// Locates the encoded blocks of a page.
private func parseBlocks(reader: *BlockReader, directory: *const Directory) fail
{
    if let field = directory.find(TAG_JPEG_TABLES) where field
    {
        // Drop the end marker so that the tables can precede the frame of each block.
        const EndMarker: [2] u8 = [0xFF, 0xD9]
        var tables = try reader.file.fieldBytes(reader.file.readEntry(field), 1)
        if tables.count >= 4 and Slice.equals(tables[tables.count - 2 until], EndMarker)
        {
            tables = tables[until tables.count - 2]
        }

        reader.jpegTables = tables
    }

    var interchange: [..] const u8 = []
    if reader.compression == COMPRESSION_OLD_JPEG and directory.find(TAG_JPEG_OFFSET)
    {
        let offset = cast(u64, try directory.readScalar(reader.file, TAG_JPEG_OFFSET, 0))
        let bytes  = try reader.file.view(offset, 4)
        if bytes[0] == 0xFF and bytes[1] == 0xD8
        {
            let available = reader.file.bytes[offset until]
            let count     = cast(u64, try directory.readScalar(reader.file, TAG_JPEG_BYTE_COUNT, 0))
            interchange = count and count < available.count ? available[until count] : available

            // The stream either holds the whole page, or only the headers of the strips.
            if not directory.find(TAG_STRIP_OFFSETS) or try holdsJpegScan(interchange)
            {
                reader.embedded = available
                try reader.readJpegLevels(directory)
                return
            }
        }
    }

    // Early tiled TIFFs carry both tile dimensions and the older strip offset tag pair.
    // Use that pair only if neither of the standard tile offset tags is present.
    let tiled         = reader.tiled
    let standardTiles = directory.find(TAG_TILE_OFFSETS) or directory.find(TAG_TILE_BYTE_COUNTS)
    let offsetEntry   = directory.find(standardTiles ? TAG_TILE_OFFSETS : TAG_STRIP_OFFSETS)
    let countEntry    = directory.find(standardTiles ? TAG_TILE_BYTE_COUNTS : TAG_STRIP_BYTE_COUNTS)
    if not offsetEntry or not countEntry
    {
        fail InvalidFormatError{tiled ? "missing TIFF tile data" : "missing strip data"}
    }

    reader.offsets = try reader.file.readValues(offsetEntry)
    reader.counts  = try reader.file.readValues(countEntry)
    var planes = reader.planar ? reader.samples.samples : 1_u32
    if reader.compression == COMPRESSION_OLD_JPEG and try directory.readScalar(reader.file, TAG_PLANAR_CONFIG, 1) == 2
    {
        planes = reader.samples.samples
    }

    let blocks = reader.blockCount() * planes
    if reader.offsets.count != reader.counts.count or
       reader.offsets.count < blocks or
       (tiled and reader.offsets.count != blocks)
    {
        fail InvalidFormatError{tiled ? "invalid TIFF tile data" : "invalid strip data"}
    }

    if reader.compression == COMPRESSION_OLD_JPEG
    {
        let rowsPerStrip = try directory.readScalar(reader.file, TAG_ROWS_PER_STRIP, cast(u32, reader.height))
        try reader.openOldJpeg(directory, interchange, Math.clamp(rowsPerStrip, 1_u32, cast(u32, reader.height)), planes)
        try reader.readJpegLevels(directory)
    }
}

// Reads the color map of a page as packed RGB entries. A page without indexes has an empty one.
private func readPalette(file: FileLayout, directory: *const Directory, photometric: u32)->Array!{u32} fail
    where result from nothing
{
    if photometric != PHOTO_PALETTE
    {
        return {}
    }

    let field = directory.find(TAG_COLOR_MAP)
    if not field
    {
        fail InvalidFormatError{"missing color map"}
    }

    // Some writers store bytes in the 16-bit entries.
    let map     = try file.readValues(field)
    let entries = map.count / 3
    var shift   = 0_u32
    for i in entries * 3 where map.read(i) > 255
    {
        shift = 8
        break
    }

    var result: #returntype
    result.reserve(entries)
    for i in entries
    {
        let r = cast(u32, map.read(i)) >> shift
        let g = cast(u32, map.read(entries + i)) >> shift
        let b = cast(u32, map.read(2 * entries + i)) >> shift
        result.add(Math.byteSwap((r << 16) | (g << 8) | b) >> 8)
    }

    return result
}

private func decodePageBlocks(reader: *const BlockReader, pixels: [..] u8, rowStride: u64) fail
    where waits
    where lends reader
    where lends pixels
{
    // Compressed blocks need enough output to amortize worker dispatch.
    const MinParallelBytes = 256 * 1024
    const MinBlocks        = 4
    let blocks     = reader.blockCount()
    let compressed = reader.compression != COMPRESSION_NONE and
                     reader.compression != COMPRESSION_PACKBITS and
                     (reader.compression != COMPRESSION_LZW or reader.samples.samples != 1)
    var lanes = 1_u64
    if compressed and blocks >= MinBlocks and pixels.count >= MinParallelBytes
    {
        lanes = Math.min(cast(u64, Swag.workerCount()), cast(u64, blocks), pixels.count / (MinParallelBytes / 4))
    }

    let tiles = reader.tiles(pixels, rowStride)
    if lanes <= 1
    {
        try reader.decodeBlocks(tiles.runs(1)[0])
        return
    }

    var runs = tiles.runs(lanes)
    var group: Swag.TaskGroup
    for _ in 1 until runs.count()
    {
        let run = runs.take()
        group.spawn(func|reader, run|() fail { try reader.decodeBlocks(run) })
    }

    try reader.decodeBlocks(runs.take())
    try group.join()
}

impl Decoder
{
    // Decodes the page whose directory starts at `offset`, or only its geometry and metadata.
    mtd const decodePage(file: FileLayout, options: DecodeOptions, offset: u64, applyOrientation = true, region: maybe *const ImageRegion = null)->Image fail
        where waits
    {
        var directory: Directory
        try directory.init(file, offset)

        // The reader of the page borrows them.
        var inks: Icc.Transform
        var page   = try parsePage(file, ref directory, options)
        let reader = ref page.reader

        var width  = cast(s32, reader.width)
        var height = cast(s32, reader.height)
        if region
        {
            width  = region.sampleWidth()
            height = region.sampleHeight()
        }

        try options.checkImage(width, height, reader.format)
        var result: #returntype
        if options.decodePixels
        {
            result.init(width, height, reader.format, page.alphaMode)
        }
        else
        {
            let turned = applyOrientation and page.orientation >= 5
            result.init(turned ? height : width, turned ? width : height, reader.format, page.alphaMode)
        }

        if reader.compression == COMPRESSION_LOG_RLE or reader.compression == COMPRESSION_LOG_LUV
        {
            result.setColorEncoding(.Linear)
        }

        let isInk = reader.samples.photometric == PHOTO_CMYK
        var profile: ImageMetadata
        if directory.iccProfile and (options.decodeMetadata or (isInk and options.decodePixels))
        {
            var profileError: Swag.Error
            catch { profile = try directory.readIccProfile(file, options) } into profileError
            if not profileError.isEmpty() and not options.skipsDamagedProfile
            {
                try profileError.raise()
            }
        }

        inks = parseInks(isInk and options.decodePixels ? profile.value.toSlice() : [])
        if inks.space == .Cmyk
        {
            reader.samples.inks = ref inks
        }

        if options.decodeMetadata and profile.value.count
        {
            // The pixels of a CMYK page are RGB, so its profile no longer describes them.
            if isInk
            {
                profile.tag = "ICC.CMYK"
            }

            result.metadata.add(#move profile)
        }

        if options.decodeMetadata
        {
            try addDescription(ref result.metadata, file, ref directory, offset, applyOrientation, options)
        }

        if not options.decodePixels
        {
            return result
        }

        let palette = try readPalette(file, ref directory, reader.samples.photometric)
        reader.palette = palette.toSlice()
        try parseBlocks(reader, ref directory)
        result.allocPixels()
        if region
        {
            try reader.decodeRegion(result.pixels.toSlice(), cast(u64, result.rowStride), deref region)
            return result
        }

        try decodePageBlocks(reader, result.pixels.toSlice(), cast(u64, result.rowStride))
        if page.usesDisplayRange(ref directory, options)
        {
            applyDisplayRange(ref result, options.decodeMetadata, try readMissingValue(file, ref directory))
        }

        if applyOrientation
        {
            result.orient(page.orientation)
        }

        return result
    }
}

private impl Decoder
{
    // Adds the EXIF fields and the XMP packet of a page. The orientation is left out when the
    // decoder turns the pixels, so that nobody turns them again.
    func addDescription(metadata: *Array!{ImageMetadata}, file: FileLayout, directory: *const Directory, offset: u64, isUpright: bool, options: DecodeOptions) fail
        where ends metadata
        where metadata apart from file, directory
    {
        var fields = Exif.Fields.collect(file, offset)
        if isUpright
        {
            fields.removeImageField(Exif.TagOrientation)
        }

        if not fields.isEmpty()
        {
            var record = ImageMetadata{signature: 1}
            record.tag   = "Exif"
            record.value = fields.encode()
            metadata.add(#move record)
        }

        if let field = directory.xmp where field
        {
            let entry  = file.readEntry(field)
            let packet = entry.type == TYPE_BYTE or entry.type == TYPE_UNDEFINED ? catch file.fieldBytes(entry, 1) orelse [] : []
            try options.checkRetainedBytes(0, packet.count)
            if packet.count
            {
                metadata.add(Metadata.xmpRecord(packet))
            }
        }
    }

    // Records which partial reads avoid decoding a whole page.
    mtd addCapabilities(file: FileLayout, offset: u64, options: DecodeOptions) fail
        where ends .previews
        where ends .regions
    {
        var directory: Directory
        try directory.init(file, offset)
        let page    = try parsePage(file, ref directory, options)
        let reader  = ref page.reader
        let raw     = reader.compression == COMPRESSION_NONE
        let upright = page.orientation == 1

        // The display range depends on every sample of the page.
        let whole = page.usesDisplayRange(ref directory, options)

        // One region expands every block that it touches, which must stay cheaper than the page.
        let small = reader.blockCount() > 1 and reader.blockWidth * reader.blockHeight <= 128 * 1024 * 1024
        .regions.add(upright and not whole and (raw or small))
        .previews.add(upright and
                      raw and
                      not reader.tiled and
                      not reader.planar and
                      reader.samples.isBaseline() and
                      reader.samples.predictor == 1)
    }
}

impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"TIFF - Tagged Image File Format", ".tif;.tiff;.btf;.tf8"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
        where waits
    {
        let file = try FileLayout.parse(buffer)
        return try .decodePage(file, options, file.firstDirectory)
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where .bytes keeps buffer
        where ends .directories
        where ends .previews
        where ends .regions
        where waits
    {
        .bytes = buffer
        .directories.clear()
        .regions.clear()
        .previews.clear()
        var probeOptions = options
        probeOptions.decodePixels = false
        let file   = try FileLayout.parse(buffer)
        var offset = file.firstDirectory
        var result:        #returntype
        var visited:       HashSet!{u64}
        var largestOffset: u64
        if not offset
        {
            fail InvalidFormatError{"TIFF file has no directory"}
        }

        while offset
        {
            try options.checkFrameCount(.directories.count + 1)
            if visited.count or offset <= largestOffset
            {
                // Increasing offsets are unique. Index the prior offsets only when
                // the directory chain visits a lower address for the first time.
                if not visited.count
                {
                    visited.reserve(.directories.count + 1)
                    for prior in .directories
                    {
                        discard visited.add(prior)
                    }
                }

                let count = visited.count
                discard visited.add(offset)
                if visited.count == count
                {
                    fail InvalidFormatError{"TIFF directory chain contains a cycle"}
                }
            }
            else
            {
                largestOffset = offset
            }

            let probe = try .decodePage(file, probeOptions, offset)
            result.frames.add({kind: ImageFrameKind.Page, width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat})
            var directory: Directory
            try directory.init(file, offset)
            result.frames[result.frames.count - 1].name = try directory.readText(file, TAG_PAGE_NAME)
            .directories.add(offset)
            try .addCapabilities(file, offset, options)
            offset = try file.nextDirectory(offset)
        }

        return result
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
        where waits
    {
        if index >= .directories.count
        {
            fail InvalidFormatError{"TIFF page index is out of range"}
        }

        return try .decodePage(try FileLayout.parse(unwrap .bytes), options, .directories[index])
    }
}

impl IImageRegionDecoder for Decoder
{
    mtd const impl supportsRegion(_: [..] const u8, index: u32)->bool => index < .regions.count and .regions[index]

    mtd const impl decodeRegion(buffer: [..] const u8, index: u32, region: ImageRegion, options: DecodeOptions)->Image fail
        where waits
    {
        return try .decodePage(try FileLayout.parse(buffer), options, .directories[index], region: ref region)
    }
}

internal impl IImagePreviewDecoder for Decoder
{
    mtd impl decodePreview(target: *Image, buffer: [..] const u8, index: u32, sourceWidth, sourceHeight, maximumSide: s32, options: DecodeOptions)->bool fail
        where ends target
        where waits
    {
        if index >= .previews.count or not .previews[index] or maximumSide <= 0
        {
            return false
        }

        let sourceSide  = Math.max(sourceWidth, sourceHeight)
        let quarterSide = (sourceSide - 1) / 4 + 1
        if quarterSide < maximumSide
        {
            return false
        }

        let region  = ImageRegion{0, 0, sourceWidth, sourceHeight, 4}
        let preview = try .decodePage(try FileLayout.parse(buffer), options, .directories[index], applyOrientation: false, region: ref region)
        deref target = #move preview
        return true
    }
}
