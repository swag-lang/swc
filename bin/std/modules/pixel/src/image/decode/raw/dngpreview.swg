//! Format: DNG rendered RGB preview directories.
//! Supported: Reduced sRGB images with 8-bit RGB samples in uncompressed chunky strips.
//! Role: Qualifies the rendered preview and delegates pixel decoding to TIFF.

#global namespace Raw

using Swag, Core, Core.Errors

internal struct DngTiffPreview
{
    width, height: u32
    directory: u32
    orientation: u32
    encodedBytes: u64
}

internal func inspectDngTiffPreview(reader: const *Reader, fields: const *Directory, directory: u32, orientation: u32)->DngTiffPreview fail
{
    if not fields.stripOffsets or not fields.stripLengths or fields.iccProfile or
       try reader.scalar(fields.subfileType) != 1 or
       (fields.dngPreviewColorSpace and try reader.scalar(fields.dngPreviewColorSpace) != 2) or
       try reader.scalar(fields.photometric) != 2 or
       (fields.compression and try reader.scalar(fields.compression) != 1) or
       try reader.scalar(fields.samplesPerPixel) != 3 or
       (fields.planarConfiguration and try reader.scalar(fields.planarConfiguration) != 1) or
       (fields.predictor and try reader.scalar(fields.predictor) != 1)
    {
        return {}
    }

    let bits = try reader.values(fields.bitsPerSample)
    if bits.count != 3 or reader.valueAt(bits, 0) != 8 or reader.valueAt(bits, 1) != 8 or reader.valueAt(bits, 2) != 8
    {
        return {}
    }

    if fields.sampleFormat
    {
        let format = try reader.values(fields.sampleFormat)
        if format.count != 3 or reader.valueAt(format, 0) != 1 or reader.valueAt(format, 1) != 1 or reader.valueAt(format, 2) != 1
        {
            return {}
        }
    }

    let width  = try reader.scalar(fields.width)
    let height = try reader.scalar(fields.height)
    if not width or not height or width > Swag.S32.Max / 3 or height > Swag.S32.Max
    {
        fail InvalidFormatError{"DNG preview dimensions are out of range"}
    }

    let offsets      = try reader.values(fields.stripOffsets)
    let lengths      = try reader.values(fields.stripLengths)
    let declaredRows = try reader.scalar(fields.rowsPerStrip)
    let stripRows    = declaredRows ? declaredRows : height
    let expected     = (height - 1) / stripRows + 1
    if offsets.count != expected or lengths.count != expected
    {
        fail InvalidFormatError{"DNG preview strip count differs from the image geometry"}
    }

    if expected > 65_536
    {
        fail UnsupportedFormatError{"DNG preview strip count exceeds the reader limit"}
    }

    let rowBytes = cast(u64, width) * 3
    var encoded: u64
    for index in expected
    {
        let offset = cast(u64, reader.valueAt(offsets, index))
        let length = cast(u64, reader.valueAt(lengths, index))
        let rows   = Math.min(stripRows, height - index * stripRows)
        if offset < 8 or length < rowBytes * rows
        {
            fail InvalidFormatError{"DNG preview strip does not cover its declared rows"}
        }

        discard try reader.checkedRange(offset, length)
        encoded += length
        if encoded > reader.bytes.count
        {
            fail InvalidFormatError{"DNG preview strip sizes exceed the file size"}
        }
    }

    return {width, height, directory, orientation, encoded}
}

internal func decodeDngTiffPreview(bytes: const [..] u8, candidate: DngTiffPreview, options: DecodeOptions)->Image fail
{
    var decoder: Tiff.Decoder
    return try decoder.decodePage(bytes, options, candidate.directory, applyOrientation: false)
}
