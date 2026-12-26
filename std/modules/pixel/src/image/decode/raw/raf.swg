#global #[Swag.StrictSafety]

//! Format: Fujifilm RAF still-image container.
//! Supported: The header's JPEG preview and a JPEG thumbnail in its EXIF IFD1.
//! Role: Selects a stored image range or a validated sensor fallback.

#global namespace Raw

using Core, Core.Errors

private const RafSignature = "FUJIFILMCCD-RAW "
private const RafMinimumHeaderBytes = 108

internal func hasRafSignature(bytes: [..] const u8)->bool
{
    return bytes.count >= RafSignature.count and
           Slice.equals(bytes[until RafSignature.count], RafSignature)
}

internal func findRafPreview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    if not hasRafSignature(bytes)
    {
        fail InvalidFormatError{"Fujifilm RAF signature is missing"}
    }

    if bytes.count < RafMinimumHeaderBytes
    {
        fail InvalidFormatError{"Fujifilm RAF preview header is truncated"}
    }

    let canDevelop = hasRafSensorProfile(bytes)

    // The preview offset and byte count are absolute big-endian values.
    let offset = cast(u64, Tiff.rd32(bytes.buffer + 84, false))
    let length = cast(u64, Tiff.rd32(bytes.buffer + 88, false))
    if not offset and not length
    {
        if canDevelop
        {
            return {rafSensor: true}
        }

        fail UnsupportedFormatError{"Fujifilm RAF has no embedded JPEG preview"}
    }

    if offset < RafMinimumHeaderBytes or offset > bytes.count or length > bytes.count - offset
    {
        fail InvalidFormatError{"Fujifilm RAF JPEG preview extends outside its image data"}
    }

    if length > Swag.S32.Max
    {
        fail UnsupportedFormatError{"Fujifilm RAF preview exceeds the JPEG decoder byte limit"}
    }

    let jpeg   = bytes[offset until offset + length]
    let header = try inspectJpeg(jpeg, keepExifFromIncomplete: canDevelop)
    if not header.width or not header.quantization
    {
        if canDevelop
        {
            return {rafSensor: true}
        }

        fail UnsupportedFormatError{"Fujifilm RAF has no supported embedded JPEG preview"}
    }

    var selected: Candidate
    if hasEoi(jpeg)
    {
        selected = {{offset, length}, header, 0}
    }

    let exif = header.exif
    if exif.length
    {
        // IFD1 can also hold the only complete JPEG when the main preview is truncated.
        var thumbnail: Candidate
        catch { thumbnail = try readTiffJpegThumbnail(jpeg[exif.offset until exif.offset + exif.length]) }
        {
            thumbnail = {}
        }

        if thumbnail.data.length and (not selected.data.length or betterPreview(thumbnail.jpeg, selected.jpeg, preferredSide))
        {
            thumbnail.data.offset += offset + exif.offset
            return thumbnail
        }
    }

    if not selected.data.length
    {
        if canDevelop
        {
            return {rafSensor: true}
        }

        fail InvalidFormatError{"Fujifilm RAF JPEG preview has no end marker"}
    }

    return selected
}
