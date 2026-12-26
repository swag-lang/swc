#global #[Swag.StrictSafety, Swag.NeverLocks]

//! Format: Embedded previews in Kodak DCR files.
//! Supported: Full-height Kodak 65000 RGB and YCbCr strips and 16-bit RGB thumbnails.
//! Role: Qualifies the stored preview, reconstructs the samples and renders an RGB8 image.

#global namespace Raw

using Swag, Core, Core.Errors

internal enum KodakPreviewLayout
{
    RgbWord
    RgbCompressed
    YcbcrCompressed
}

internal struct KodakPreview
{
    data:         ByteRange
    blockEnds:    Values
    width:        u32
    height:       u32
    orientation:  u32
    layout:       KodakPreviewLayout
    littleEndian: bool
}

internal struct KodakCalibration
{
    expansion: Values
    gain:      Math.Vector3 = {1, 1, 1}
}

internal func readKodakCalibration(reader: *Reader, root: *const Directory)->KodakCalibration fail
{
    var result: #returntype
    if root.model and reader.read16(root.model + 2) == 2
    {
        let field = try reader.entryData(root.model, 1)
        let count = Math.min(cast(u64, field.count), 16)
        let model = cast(string, reader.bytes[field.offset until field.offset + count])

        // The daylight channel gains are the DCS760C and DCS Pro SLR reference calibrations.
        if Utf8.startsWith(model, "DCS760C", .Latin1NoCase)
        {
            result.gain = {1.25717807, 0.985624492, 1.77565002}
        }
        else if Utf8.startsWith(model, "DCS Pro SLR", .Latin1NoCase)
        {
            result.gain = {1.35827601, 0.922497272, 1.22810924}
        }
    }

    let ifd = try reader.scalar(root.kodakDirectory)
    if ifd
    {
        let fields = try reader.readDirectory(ifd)
        let curve  = try reader.values(fields.kodakExpansion)
        if curve.count and (curve.size != 2 or curve.count > 4096)
        {
            fail UnsupportedFormatError{"Kodak preview expansion table has an unsupported layout"}
        }

        result.expansion = curve
    }

    return result
}

internal func inspectKodakPreview(reader: *const Reader, fields: *const Directory, orientation: u32)->KodakPreview fail
{
    if try reader.scalar(fields.subfileType) != 1 or
       not fields.stripOffsets or
       not fields.stripLengths or
       try reader.scalar(fields.samplesPerPixel) != 3 or
       fields.iccProfile or
       (fields.planarConfiguration and try reader.scalar(fields.planarConfiguration) != 1) or
       (fields.predictor and try reader.scalar(fields.predictor) != 1)
    {
        return {}
    }

    let photometric = try reader.scalar(fields.photometric)
    let compression = try reader.scalar(fields.compression)
    var layout:       KodakPreviewLayout
    var expectedBits: u32
    if photometric == 2 and (compression == 0 or compression == 1)
    {
        layout       = .RgbWord
        expectedBits = 16
    }
    else if compression == 65000 and (photometric == 2 or photometric == 6)
    {
        layout       = photometric == 2 ? .RgbCompressed : .YcbcrCompressed
        expectedBits = 12
    }
    else
    {
        return {}
    }

    let bits = try reader.values(fields.bitsPerSample)
    if bits.count != 3 or
       reader.valueAt(bits, 0) != expectedBits or
       reader.valueAt(bits, 1) != expectedBits or
       reader.valueAt(bits, 2) != expectedBits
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
    if not width or not height or width > Swag.S32.Max / 6 or height > Swag.S32.Max - 1
    {
        fail InvalidFormatError{"Kodak preview dimensions are out of range"}
    }

    if fields.rowsPerStrip and try reader.scalar(fields.rowsPerStrip) < height
    {
        return {}
    }

    let offset = try reader.scalar(fields.stripOffsets)
    let length = try reader.scalar(fields.stripLengths)
    if offset < reader.headerBytes or not length
    {
        fail InvalidFormatError{"Kodak preview strip has no valid byte range"}
    }

    discard try reader.checkedRange(offset, length)
    if layout == .RgbWord and length < cast(u64, width) * height * 6
    {
        fail InvalidFormatError{"Kodak RGB strip does not cover its declared rows"}
    }

    var result: #returntype
    result.data         = {offset, length}
    result.width        = width
    result.height       = height
    result.orientation  = orientation
    result.layout       = layout
    result.littleEndian = reader.littleEndian
    if layout == .YcbcrCompressed
    {
        // Both axes include the edge sample of the last complete 2 × 2 chroma cell.
        result.width  += width & 1
        result.height += height & 1
    }

    if layout != .RgbWord
    {
        let blockEnds  = try reader.values(fields.kodakBlockEnds)
        let blockWidth = try reader.scalar(fields.kodakBlockWidth)
        let columns    = layout == .YcbcrCompressed ? 128_u32 : 256_u32
        let rows       = layout == .YcbcrCompressed ? 2_u32 : 1_u32
        let blocks     = cast(u64, (result.width + columns - 1) / columns) * (result.height / rows)
        if blockWidth and blockWidth != 256
        {
            fail UnsupportedFormatError{"Kodak preview has an unsupported block width"}
        }

        if blockEnds.count and (blockEnds.size != 4 or blockEnds.count != blocks)
        {
            fail InvalidFormatError{"Kodak preview block table does not match its dimensions"}
        }

        result.blockEnds = blockEnds
    }

    return result
}
