//! Format: Tagged Image File Format (TIFF) encoder component.
//! Supported: Little-endian grayscale and RGB with optional alpha, as 8- or 16-bit integers and 16- or 32-bit floating point.
//! Supported compression: None, PackBits, LZW and Deflate, in one strip.
//! Supported metadata: ICC profiles.
//! Not supported: Big-endian, planar, tiled, multi-page, BigTIFF, and JPEG output.
//! Role: This file owns IFD and strip emission, sample packing, and top-level encoding.
//
#global namespace Tiff

using Core, Core.Errors

// Encodes little-endian TIFF images.
internal struct Encoder {}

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

// Append one 12-byte IFD entry (little-endian).
func addEntry(result: *ConcatBuffer, tag, type: u16, count, value: u32)
{
    result.addNative(tag)
    result.addNative(type)
    result.addNative(count)
    result.addNative(value)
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
        case .BGR8:  PackedPixel.swapRedBlue24Row(source, destination, cast(u64, image.width))
        case .BGRA8: PackedPixel.swapRedBlue32Row(source, destination, cast(u64, image.width))
        default:     Memory.copy(destination, source, rowBytes)
        }
    }
}

// Returns the first embedded ICC profile that fits a TIFF field stored outside its entry.
private func findIccProfile(image: Image)->maybe *const ImageMetadata
{
    for ref record in image.metadata where record.signature == 0 and record.isTag("ICC") and record.value.count > 4
    {
        return record
    }

    return null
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
                PackedPixel.swapRedBlue24Row(source, destination, cast(u64, image.width))
            }
            else
            {
                PackedPixel.swapRedBlue32Row(source, destination, cast(u64, image.width))
            }

            packBitsRow(output, destination, rowBytes)
        }
        else
        {
            packBitsRow(output, source, rowBytes)
        }
    }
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

        let width     = image.width
        let height    = image.height
        let hasAlpha  = image.pixelFormat.hasAlpha()
        let samples   = cast(u32, image.pixelFormat.channels())
        let grayscale = samples <= 2
        let bits      = cast(u32, image.pixelFormat.bitDepth())
        let floating  = image.pixelFormat.isFloat()
        let icc       = findIccProfile(image)

        let rowBytes   = cast(u64, width) * samples * bits / 8
        let rawDataLen = rowBytes * cast(u64, height)
        if rawDataLen > Swag.U32.Max
        {
            fail UnsupportedFormatError{"image is too big"}
        }

        var packedData: Array!{u8}
        var storedLen      = rawDataLen
        var compressionTag = COMPRESSION_NONE
        var predictor      = 1_u32
        if userOptions.compression == .Lzw or userOptions.compression == .Deflate
        {
            var rawData: Array!{u8}
            rawData.reserve(rawDataLen)
            let raw = rawData.storage()
            encodeFileRows(image, raw, rowBytes)
            predictor = floating ? 3 : 2
            if floating
            {
                applyFloatPredictor(raw, rowBytes, cast(u64, height), samples, cast(u64, bits) / 8)
            }
            else if bits == 16
            {
                applyWordPredictor(raw, rowBytes, cast(u64, height), samples)
            }
            else
            {
                applyHorizontalPredictor(raw, rowBytes, cast(u64, height), samples)
            }

            if userOptions.compression == .Lzw
            {
                packLzw(ref packedData, raw, rawDataLen)
                compressionTag = COMPRESSION_LZW
            }
            else
            {
                var zlib: Compress.ZLib
                var parts = #move try zlib.compressParallelChunks(Swag.makeSlice(raw, rawDataLen))
                packedData     = #move parts.moveToArray()
                compressionTag = COMPRESSION_ADOBE_DEFLATE
            }

            storedLen = packedData.count
        }
        else if userOptions.compression == .PackBits
        {
            encodePackBitsRows(ref packedData, image, rowBytes)
            storedLen      = packedData.count
            compressionTag = COMPRESSION_PACKBITS
        }

        // Layout: header(8) | pixel data | IFD | BitsPerSample array | SampleFormat array | ICC profile.
        // One or two SHORT values fit in the entry itself.
        let dataPad    = storedLen & 1
        let ifdOffset  = 8 + storedLen + dataPad
        let iccBytes   = icc ? icc.value.count : 0_u64
        let arrayBytes = samples > 2 ? cast(u64, samples) * 2 : 0_u64
        var numEntries = 9_u32
        for present in [hasAlpha, predictor != 1, floating, iccBytes != 0]
        {
            numEntries += cast(u32, present)
        }

        let ifdLen    = 2_u64 + cast(u64, numEntries) * 12 + 4
        let bpsOffset = ifdOffset + ifdLen
        let formatsAt = bpsOffset + arrayBytes
        let iccOffset = formatsAt + (floating ? arrayBytes : 0)
        let fileSize  = iccOffset + iccBytes
        if fileSize > Swag.U32.Max
        {
            fail UnsupportedFormatError{"image is too big"}
        }

        // A single output bucket can be moved to the byte-array API without a copy.
        if compressionTag == COMPRESSION_NONE and fileSize > result.granularity and not result.count()
        {
            result.grow(fileSize)
        }

        // Header
        result.addNative(0x4949_u16)     // "II" little-endian
        result.addNative(42_u16)         // magic
        result.addNative(cast(u32, ifdOffset))     // offset to first IFD

        if compressionTag == COMPRESSION_NONE
        {
            encodeFileRows(image, result.reserveInPlace(storedLen), rowBytes)
        }
        else
        {
            result.addBytes(packedData.toSlice())
        }

        if dataPad
        {
            result.addNative(0_u8)
        }

        // IFD (entries must be in ascending tag order)
        result.addNative(cast(u16, numEntries))
        addEntry(result, TAG_IMAGE_WIDTH, TYPE_LONG, 1, cast(u32, width))
        addEntry(result, TAG_IMAGE_LENGTH, TYPE_LONG, 1, cast(u32, height))
        addEntry(result, TAG_BITS_PER_SAMPLE, TYPE_SHORT, samples, samples > 2 ? cast(u32, bpsOffset) : bits * (samples == 2 ? 0x10001 : 1))
        addEntry(result, TAG_COMPRESSION, TYPE_SHORT, 1, compressionTag)
        addEntry(result, TAG_PHOTOMETRIC, TYPE_SHORT, 1, grayscale ? PHOTO_BLACK_IS_ZERO : PHOTO_RGB)
        addEntry(result, TAG_STRIP_OFFSETS, TYPE_LONG, 1, 8)
        addEntry(result, TAG_SAMPLES_PER_PIXEL, TYPE_SHORT, 1, samples)
        addEntry(result, TAG_ROWS_PER_STRIP, TYPE_LONG, 1, cast(u32, height))
        addEntry(result, TAG_STRIP_BYTE_COUNTS, TYPE_LONG, 1, cast(u32, storedLen))
        if predictor != 1
        {
            addEntry(result, TAG_PREDICTOR, TYPE_SHORT, 1, predictor)
        }

        if hasAlpha
        {
            addEntry(result, TAG_EXTRA_SAMPLES, TYPE_SHORT, 1, 2)     // 2 = unassociated alpha
        }

        const FormatFloat = 3_u32
        if floating
        {
            let formats = samples > 2 ? cast(u32, formatsAt) : FormatFloat * (samples == 2 ? 0x10001 : 1)
            addEntry(result, TAG_SAMPLE_FORMAT, TYPE_SHORT, samples, formats)
        }

        if icc and iccBytes
        {
            addEntry(result, TAG_ICC_PROFILE, TYPE_UNDEFINED, cast(u32, iccBytes), cast(u32, iccOffset))
        }

        result.addNative(0_u32)     // next IFD offset

        if samples > 2
        {
            for samples
            {
                result.addNative(cast(u16, bits))
            }

            for floating ? samples : 0_u32
            {
                result.addNative(cast(u16, FormatFloat))
            }
        }

        if icc and iccBytes
        {
            result.addBytes(icc.value.toSlice())
        }
    }
}
