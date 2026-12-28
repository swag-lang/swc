//! Format: Tagged Image File Format (TIFF) encoder component.
//! Supported: Little-endian grayscale and RGB with optional alpha, as 8- or 16-bit integers and 16- or 32-bit floating point.
//! Supported compression: None, PackBits, LZW and Deflate, in one strip.
//! Supported metadata: density, descriptive and EXIF fields, orientation, XMP and ICC profiles.
//! Not supported: Big-endian, planar, tiled, BigTIFF, and JPEG output. `PageWriter` writes several pages.
//! Role: This file owns IFD and strip emission, sample packing, and top-level encoding.
//
#global namespace Tiff

using Core, Core.Errors

// Encodes little-endian TIFF images.
internal struct Encoder {}

const HeaderBytes = 8_u64

// Directory entries and sample arrays of a page without its name and metadata.
private const MaxDirectoryBytes = 256_u64

// Selects the strip compression used by the TIFF encoder.
public enum Compression
{
    None         // Store uncompressed pixel bytes.
    PackBits     // Use PackBits run-length encoding.
    Lzw          // Use TIFF LZW compression with a predictor suited to the samples.
    Deflate      // Use Deflate compression with a predictor suited to the samples.
}

// Configures TIFF strip compression.
public struct EncodeOptions
{
    public compression: Compression     // Compression applied to image strips; defaults to `.None`.
}

private func nextPackBitsRun(source: [*] const u8, first, limit, count: u64)->u64
{
    let stop = Math.min(limit, count > 2 ? count - 2 : 0)
    var i    = first
    while i + 16 <= stop
    {
        let values = Math.Simd.load(source + i)
        let pairs  = values == Math.Simd.load(source + i + 1)
        let triple = pairs & (values == Math.Simd.load(source + i + 2))
        let mask   = Math.Simd.bitmask(triple)
        if mask
        {
            return i + Math.trailingZeros(mask)
        }

        i += 16
    }

    while i < stop
    {
        if source[i] == source[i + 1] and source[i] == source[i + 2]
        {
            return i
        }

        i += 1
    }

    return limit
}

private func countPackBitsRun(source: [*] const u8, start, limit: u64)->u64
{
    let value = source[start]
    let group = Math.Simd.splat(value)
    var end   = start + 3
    while end + 16 <= limit
    {
        let mask = Math.Simd.bitmask(Math.Simd.load(source + end) != group)
        if mask
        {
            return end + Math.trailingZeros(mask) - start
        }

        end += 16
    }

    while end < limit and source[end] == value
    {
        end += 1
    }

    return end - start
}

func packBitsRow(result: *Array!{u8}, source: [*] const u8, count: u64)
{
    var index: u64
    while index < count
    {
        let limit = Math.min(index + 128, count)
        if count - index >= 3 and
           source[index] == source[index + 1] and
           source[index] == source[index + 2]
        {
            let length = countPackBitsRun(source, index, limit)
            result.add(cast(u8, (257 - length)))
            result.add(source[index])
            index += length
        }
        else
        {
            let end    = nextPackBitsRun(source, index + 1, limit, count)
            let length = end - index
            result.add(cast(u8, (length - 1)))
            result.add(Swag.makeSlice(source + index, length))
            index = end
        }
    }
}

// The internal rows run bottom to top; TIFF stores them top to bottom in RGB(A) order.
private func encodeFileRows(image: Image, output: [*] u8, rowBytes: u64)
{
    let pixels = image.pixels.storage()
    for fileY in image.height
    {
        let source      = pixels + cast(u64, image.height - fileY - 1) * cast(u64, image.rowStride)
        let destination = output + cast(u64, fileY) * rowBytes
        switch image.pixelFormat
        {
        case .BGR8:  PackedPixel.swapRedBlue24(Swag.makeSlice(source, cast(u64, image.width) * 3), Swag.makeSlice(destination, cast(u64, image.width) * 3))
        case .BGRA8: PackedPixel.swapRedBlue32(Swag.makeSlice(source, cast(u64, image.width) * 4), Swag.makeSlice(destination, cast(u64, image.width) * 4))
        default:     Memory.copy(destination, source, rowBytes)
        }
    }
}

private func encodePackBitsRows(output: *Array!{u8}, image: Image, rowBytes: u64)
{
    let swizzled = image.pixelFormat == .BGR8 or image.pixelFormat == .BGRA8
    var converted: Array!{u8}
    if swizzled
    {
        converted.reserve(rowBytes)
    }

    let pixels = image.pixels.storage()
    for fileY in image.height
    {
        let source = pixels + cast(u64, image.height - fileY - 1) * cast(u64, image.rowStride)
        if swizzled
        {
            let destination = converted.storage()
            if image.pixelFormat == .BGR8
            {
                PackedPixel.swapRedBlue24(Swag.makeSlice(source, cast(u64, image.width) * 3), Swag.makeSlice(destination, cast(u64, image.width) * 3))
            }
            else
            {
                PackedPixel.swapRedBlue32(Swag.makeSlice(source, cast(u64, image.width) * 4), Swag.makeSlice(destination, cast(u64, image.width) * 4))
            }

            packBitsRow(output, destination, rowBytes)
        }
        else
        {
            packBitsRow(output, source, rowBytes)
        }
    }
}

// One compressed page, ready to be placed at any even offset of a file.
struct EncodedPage
{
    data:           Array!{u8}     // Compressed strip, or empty when the pixels are stored as they are.
    storedBytes:    u64
    rowBytes:       u64
    compressionTag: u32
    predictor:      u32
    name:           string = ""     // Borrows the caller's text.
    paged:          bool
    number:         u32     // Position in a file of several pages.
}

// Checks the image and compresses its strip.
func compressPage(image: Image, options: EncodeOptions)->EncodedPage fail
{
    if image.width <= 0 or
       image.height <= 0 or
       not image.isValid() or
       image.pixels.count != image.byteCount
    {
        fail InvalidFormatError{"invalid image"}
    }

    if not image.pixelFormat.isPacked()
    {
        fail UnsupportedFormatError{"unsupported pixel format"}
    }

    let samples    = cast(u32, image.pixelFormat.channels())
    let bits       = cast(u32, image.pixelFormat.bitDepth())
    let floating   = image.pixelFormat.isFloat()
    let height     = cast(u64, image.height)
    let rowBytes   = cast(u64, image.width) * samples * bits / 8
    let rawDataLen = rowBytes * height
    if rawDataLen > Swag.U32.Max
    {
        fail UnsupportedFormatError{"image is too big"}
    }

    var result = EncodedPage{}
    result.rowBytes       = rowBytes
    result.storedBytes    = rawDataLen
    result.compressionTag = COMPRESSION_NONE
    result.predictor      = 1
    if options.compression == .Lzw or options.compression == .Deflate
    {
        var rawData: Array!{u8}
        rawData.reserve(rawDataLen)
        let raw = rawData.storage()
        encodeFileRows(image, raw, rowBytes)
        result.predictor = floating ? 3 : 2
        if floating
        {
            applyFloatPredictor(raw, rowBytes, height, samples, cast(u64, bits) / 8)
        }
        else if bits == 16
        {
            applyWordPredictor(raw, rowBytes, height, samples)
        }
        else
        {
            applyHorizontalPredictor(raw, rowBytes, height, samples)
        }

        if options.compression == .Lzw
        {
            packLzw(ref result.data, raw, rawDataLen)
            result.compressionTag = COMPRESSION_LZW
        }
        else
        {
            var zlib: Compress.ZLib
            var parts = #move try zlib.compressParallelChunks(Swag.makeSlice(raw, rawDataLen))
            result.data = #move parts.moveToArray()
            result.compressionTag = COMPRESSION_ADOBE_DEFLATE
        }

        result.storedBytes = result.data.count
    }
    else if options.compression == .PackBits
    {
        encodePackBitsRows(ref result.data, image, rowBytes)
        result.storedBytes    = result.data.count
        result.compressionTag = COMPRESSION_PACKBITS
    }

    return result
}

impl EncodedPage
{
    // Offset of the directory in a page that starts at `start`.
    mtd const directoryOffset(start: u64)->u64 => start + .storedBytes + (.storedBytes & 1)

    // Adds the metadata that the page keeps. The EXIF density gives way to the one that has priority.
    mtd const addDescription(fields: *Exif.Fields, image: Image)
        where ends fields.image
    {
        let metadata    = image.metadata.toSlice()
        let orientation = Exif.orientationOf(metadata)
        fields.removeImageField(Exif.TagOrientation)
        if orientation != 1
        {
            fields.image.add(Exif.shortField(TAG_ORIENTATION, [cast(u16, orientation)]))
        }

        let density = Metadata.densityOf(metadata)
        if density.isKnown()
        {
            fields.removeImageField(Exif.TagResolutionX)
            fields.removeImageField(Exif.TagResolutionY)
            fields.removeImageField(Exif.TagResolutionUnit)
            fields.addDensity(density)
        }

        let xmp = Metadata.xmpOf(metadata)
        if xmp.count
        {
            fields.image.add(Exif.byteField(TAG_XMP, TYPE_BYTE, xmp))
        }

        let profile = Metadata.profileOf(metadata)
        if profile.count
        {
            fields.image.add(Exif.byteField(TAG_ICC_PROFILE, TYPE_UNDEFINED, profile.toSlice()))
        }
    }

    // Adds the fields that locate and describe the strip, which starts at `start`.
    mtd const addStorage(fields: *Array!{Exif.Field}, image: Image, start: u64)
        where ends fields
    {
        let samples   = cast(u32, image.pixelFormat.channels())
        let grayscale = samples <= 2
        var bits, formats: Array!{u16}
        const FormatFloat = 3_u16
        for _ in samples
        {
            bits.add(cast(u16, image.pixelFormat.bitDepth()))
            formats.add(FormatFloat)
        }

        fields.add(Exif.longField(TAG_IMAGE_WIDTH, cast(u32, image.width)))
        fields.add(Exif.longField(TAG_IMAGE_LENGTH, cast(u32, image.height)))
        fields.add(Exif.shortField(TAG_BITS_PER_SAMPLE, bits.toSlice()))
        fields.add(Exif.shortField(TAG_COMPRESSION, [cast(u16, .compressionTag)]))
        fields.add(Exif.shortField(TAG_PHOTOMETRIC, [cast(u16, grayscale ? PHOTO_BLACK_IS_ZERO : PHOTO_RGB)]))
        fields.add(Exif.longField(TAG_STRIP_OFFSETS, cast(u32, start)))
        fields.add(Exif.shortField(TAG_SAMPLES_PER_PIXEL, [cast(u16, samples)]))
        fields.add(Exif.longField(TAG_ROWS_PER_STRIP, cast(u32, image.height)))
        fields.add(Exif.longField(TAG_STRIP_BYTE_COUNTS, cast(u32, .storedBytes)))
        if .predictor != 1
        {
            fields.add(Exif.shortField(TAG_PREDICTOR, [cast(u16, .predictor)]))
        }

        if image.pixelFormat.hasAlpha()
        {
            const UnassociatedAlpha = 2_u16
            fields.add(Exif.shortField(TAG_EXTRA_SAMPLES, [UnassociatedAlpha]))
        }

        if image.pixelFormat.isFloat()
        {
            fields.add(Exif.shortField(TAG_SAMPLE_FORMAT, formats.toSlice()))
        }

        if .paged
        {
            // The total of zero means unknown, because pages are written one at a time.
            const OnePageOfSeveral = 2_u32
            fields.add(Exif.longField(TAG_NEW_SUBFILE_TYPE, OnePageOfSeveral))
            fields.add(Exif.shortField(TAG_PAGE_NUMBER, [cast(u16, Math.min(.number, 65535)), 0]))
        }

        if .name.count
        {
            var name: Array!{u8}
            name.add(cast([..] const u8, .name))
            name.add(0)
            fields.add(Exif.byteField(TAG_PAGE_NAME, TYPE_ASCII, name.toSlice()))
        }
    }

    // Appends the strip, the directory and its values, and returns the offset of the field that
    // locates the next directory. `start` is the even file offset of the first appended byte.
    mtd const write(result: *ConcatBuffer, image: Image, start: u64)->u64 fail
    {
        var values: Array!{u8}
        let ifdOffset = .directoryOffset(start)
        var fields    = Exif.Fields.ofMetadata(image.metadata.toSlice())
        .addDescription(ref fields, image)
        .addStorage(ref fields.image, image, start)
        let link = fields.write(ref values, ifdOffset)
        if ifdOffset + values.count > Swag.U32.Max
        {
            fail UnsupportedFormatError{"image is too big"}
        }

        if .compressionTag == COMPRESSION_NONE
        {
            encodeFileRows(image, result.reserveInPlace(.storedBytes).buffer, .rowBytes)
        }
        else
        {
            result.addBytes(.data.toSlice())
        }

        if .storedBytes & 1
        {
            result.addNative(0_u8)
        }

        result.addBytes(values.toSlice())
        return ifdOffset + link
    }
}

private func metadataBytes(image: Image)->u64
{
    var result: u64
    for ref record in image.metadata
    {
        result += record.value.count
    }

    return result
}

func writeHeader(result: *ConcatBuffer, firstDirectory: u64)
{
    result.addNative(0x4949_u16)     // "II" little-endian
    result.addNative(42_u16)         // magic
    result.addNative(cast(u32, firstDirectory))
}

internal impl IImageEncoder for Encoder
{
    mtd impl format()->ImageFormat => {"TIFF - Tagged Image File Format", ".tif;.tiff"}

    // Encode a little-endian, single-strip TIFF.
    mtd impl encode(result: *ConcatBuffer, image: Image, options: maybe any) fail
    {
        var userOptions: EncodeOptions
        if options.buffer != null
        {
            if Swag.kindOf(options) != EncodeOptions
            {
                fail BadParameterError{"TIFF encoder options must be Tiff.EncodeOptions"}
            }

            userOptions = deref cast(*const EncodeOptions, unwrap options.buffer)
        }

        let page = try compressPage(image, userOptions)

        // A single output bucket can be moved to the byte-array API without a copy.
        let expected = page.directoryOffset(HeaderBytes) + MaxDirectoryBytes + metadataBytes(image)
        if page.compressionTag == COMPRESSION_NONE and
           expected > result.granularity and
           not result.count()
        {
            result.grow(expected)
        }

        writeHeader(result, page.directoryOffset(HeaderBytes))
        discard try page.write(result, image, HeaderBytes)
    }
}
