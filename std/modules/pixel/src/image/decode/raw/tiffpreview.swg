//! Format: Rendered RGB preview directories in camera RAW files.
//! Supported: Reduced 8-bit RGB images in uncompressed chunky TIFF strips.
//! Role: Qualifies the rendered preview and delegates pixel decoding to TIFF.

#global namespace Raw
#global #[Swag.StrictSafety]

using Swag, Core, Core.Errors

internal struct TiffRgbPreview
{
    width, height: u32
    directory:     u32
    orientation:   u32
    encodedBytes:  u64
    profile:       TiffPreviewProfile
}

internal func inspectReducedTiffRgbPreview(reader: *const Reader, fields: *const Directory, directory: u32, orientation: u32)->TiffRgbPreview fail
{
    if try reader.scalar(fields.subfileType) != 1 or
       (fields.dngPreviewColorSpace and try reader.scalar(fields.dngPreviewColorSpace) != 2)
    {
        return {}
    }

    return try inspectTiffRgbPreview(reader, fields, directory, orientation)
}

internal func inspectTiffRgbPreview(reader: *const Reader, fields: *const Directory, directory: u32, orientation: u32)->TiffRgbPreview fail
{
    if not fields.stripOffsets or
       not fields.stripLengths or
       try reader.scalar(fields.photometric) != 2 or
       (fields.compression and try reader.scalar(fields.compression) != 1) or
       try reader.scalar(fields.samplesPerPixel) != 3 or
       (fields.planarConfiguration and try reader.scalar(fields.planarConfiguration) != 1) or
       (fields.predictor and try reader.scalar(fields.predictor) != 1)
    {
        return {}
    }

    var profile: TiffPreviewProfile
    if fields.iccProfile
    {
        if not reader.nikon or (reader.read16(fields.iccProfile + 2) != 7 and reader.read16(fields.iccProfile + 2) != 1)
        {
            return {}
        }

        let data = try reader.entryData(fields.iccProfile, 1)
        profile = catch readTiffPreviewProfile(reader.bytes[data.offset until data.offset + data.count]) orelse {}
        if not profile.enabled
        {
            return {}
        }
    }

    let bits = try reader.values(fields.bitsPerSample)
    if bits.count != 3 or
       reader.valueAt(bits, 0) != 8 or
       reader.valueAt(bits, 1) != 8 or
       reader.valueAt(bits, 2) != 8
    {
        return {}
    }

    if fields.sampleFormat
    {
        let format = try reader.values(fields.sampleFormat)
        if format.count != 3 or
           reader.valueAt(format, 0) != 1 or
           reader.valueAt(format, 1) != 1 or
           reader.valueAt(format, 2) != 1
        {
            return {}
        }
    }

    let width  = try reader.scalar(fields.width)
    let height = try reader.scalar(fields.height)
    if not width or not height or width > Swag.S32.Max / 3 or height > Swag.S32.Max
    {
        fail InvalidFormatError{"camera RAW RGB preview dimensions are out of range"}
    }

    let offsets      = try reader.values(fields.stripOffsets)
    let lengths      = try reader.values(fields.stripLengths)
    let declaredRows = try reader.scalar(fields.rowsPerStrip)
    let stripRows    = declaredRows ? declaredRows : height
    let expected     = (height - 1) / stripRows + 1
    if offsets.count != expected or lengths.count != expected
    {
        fail InvalidFormatError{"camera RAW RGB preview strip count differs from the image geometry"}
    }

    if expected > 65_536
    {
        fail UnsupportedFormatError{"camera RAW RGB preview strip count exceeds the reader limit"}
    }

    let rowBytes = cast(u64, width) * 3
    var encoded: u64
    for index in expected
    {
        let offset = cast(u64, reader.valueAt(offsets, index))
        let length = cast(u64, reader.valueAt(lengths, index))
        let rows   = Math.min(stripRows, height - index * stripRows)
        if offset < reader.headerBytes or length < rowBytes * rows
        {
            fail InvalidFormatError{"camera RAW RGB preview strip does not cover its declared rows"}
        }

        discard try reader.checkedRange(offset, length)
        encoded += length
        if encoded > reader.bytes.count
        {
            fail InvalidFormatError{"camera RAW RGB preview strip sizes exceed the file size"}
        }
    }

    return {width, height, directory, orientation, encoded, profile}
}

internal func decodeTiffRgbPreview(bytes: [..] const u8, candidate: TiffRgbPreview, options: DecodeOptions)->Image fail
    where waits
{
    var decoder: Tiff.Decoder
    var result = try decoder.decodePage(try Tiff.FileLayout.parse(bytes), options, candidate.directory, applyOrientation: false)
    if candidate.profile.enabled and options.decodePixels
    {
        if result.pixelFormat != .RGB8
        {
            fail UnsupportedFormatError{"camera RAW ICC conversion needs an RGB8 preview"}
        }

        convertTiffPreviewToSrgb(ref result, ref candidate.profile)
        var index = result.metadata.count
        while index
        {
            index -= 1
            if cast(string, result.metadata[index].tag.toSlice()) == "ICC"
            {
                result.metadata.removeAtOrdered(index)
            }
        }
    }

    return #move result
}
