#global #[Swag.StrictSafety]

//! Format: Panasonic RW2 and Leica RWL with the cameras' TIFF-derived header.
//! Role: Selects a JPEG from the two preview tags and optional EXIF thumbnails.

#global namespace Raw

using Core, Core.Errors

internal const Rw2HeaderSize    = 24_u32
private const Rw2Magic: [16] u8 = [0x88, 0xE7, 0x74, 0xD8, 0xF8, 0x25, 0x1D, 0x4D, 0x94, 0x7A, 0x6E, 0x77, 0x82, 0x2B, 0x5D, 0x6A]

internal struct Rw2Root
{
    previews: [2] u64     // TIFF field offsets for JpgFromRaw and JpgFromRaw2.
    orientation, directory: u32
}

internal func hasRw2Magic(bytes: [..] const u8)->bool =>
    bytes.count >= Rw2HeaderSize and
    Tiff.rd32(bytes.buffer, true) == 0x00554949 and
    Slice.equals(bytes[8 until 8 + Rw2Magic.count], Rw2Magic)

internal func readRw2Root(bytes: [..] const u8)->Rw2Root fail
{
    if not hasRw2Magic(bytes)
    {
        fail InvalidFormatError{"Panasonic RAW header has an invalid signature"}
    }

    let offset = cast(u64, Tiff.rd32(bytes.buffer + 4, true))
    if offset < Rw2HeaderSize or offset > bytes.count - 2
    {
        fail InvalidFormatError{"Panasonic RAW root directory is outside the file"}
    }

    let count   = Tiff.rd16(bytes.buffer + offset, true)
    let entries = offset + 2
    if cast(u64, count) * 12 + 4 > bytes.count - entries
    {
        fail InvalidFormatError{"Panasonic RAW root directory is truncated"}
    }

    var result = Rw2Root{directory: cast(u32, offset)}
    for index in count
    {
        let entry = entries + cast(u64, index) * 12
        let field = bytes.buffer + entry
        switch Tiff.rd16(field, true)
        {
        case 0x002E:
            result.previews[0] = entry

        case 0x0127:
            result.previews[1] = entry

        case 0x0112:
            if Tiff.rd16(field + 2, true) == 3 and Tiff.rd32(field + 4, true) == 1
            {
                let orientation = Tiff.rd16(field + 8, true)
                if orientation <= 8
                {
                    result.orientation = orientation
                }
            }
        }
    }

    return result
}

private func rw2JpegLength(bytes: [..] const u8)->u64
{
    if bytes.count < 2
    {
        return 0
    }

    // Some cameras round the JPEG field up to a sector and leave arbitrary padding.
    // Probe only that final sector, independent of the size of the JPEG or sensor data.
    const SectorSize = 512_u64
    let possibleEnds = bytes.count % SectorSize == 0 ? SectorSize : 1_u64
    for padding in possibleEnds
    {
        let end = bytes.count - padding
        if end >= 2 and bytes[end - 2] == 0xFF and bytes[end - 1] == 0xD9
        {
            return end
        }
    }

    return 0
}

private func readRw2Jpeg(bytes: [..] const u8, entry: u64, orientation: u32)->Candidate fail
{
    let field = bytes.buffer + entry
    let declaredLength = cast(u64, Tiff.rd32(field + 4, true))
    if not declaredLength or declaredLength > Swag.S32.Max
    {
        return {}
    }

    let kind   = Tiff.rd16(field + 2, true)
    let offset = cast(u64, Tiff.rd32(field + 8, true))
    if (kind != 7 and kind != 1) or
       declaredLength <= 4 or
       offset < Rw2HeaderSize or
       offset > bytes.count or
       declaredLength > bytes.count - offset
    {
        fail InvalidFormatError{"Panasonic RAW JPEG field has an invalid range"}
    }

    let preview = bytes[offset until offset + declaredLength]
    if preview[0] != 0xFF or preview[1] != 0xD8
    {
        fail InvalidFormatError{"Panasonic RAW JPEG preview has no start marker"}
    }

    let jpeg = try inspectJpeg(preview)
    if not jpeg.width or not jpeg.quantization
    {
        return {}
    }

    let length = rw2JpegLength(preview)
    if not length or jpeg.exif.offset + jpeg.exif.length > length
    {
        fail InvalidFormatError{"Panasonic RAW JPEG preview has no end marker"}
    }

    return {{offset, length}, jpeg, orientation}
}

internal func findRw2Preview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    let root      = try readRw2Root(bytes)
    var selected: Candidate
    var malformed = false
    for entry in root.previews where entry
    {
        let candidate = catch readRw2Jpeg(bytes, entry, root.orientation)
        {
            malformed = true
            continue
        }

        if not candidate.data.length
        {
            continue
        }

        if not selected.data.length or betterPreview(candidate.jpeg, selected.jpeg, preferredSide)
        {
            selected = candidate
        }

        let exif = candidate.jpeg.exif
        if not exif.length
        {
            continue
        }

        let tiff = candidate.data.offset + exif.offset
        var thumbnail: Candidate
        catch { thumbnail = try readTiffJpegThumbnail(bytes[tiff until tiff + exif.length]) }
        {
            thumbnail = {}
        }

        if thumbnail.data.length and betterPreview(thumbnail.jpeg, selected.jpeg, preferredSide)
        {
            thumbnail.data.offset += tiff
            if not thumbnail.orientation
            {
                thumbnail.orientation = root.orientation
            }

            selected = thumbnail
        }
    }

    if selected.data.length
    {
        return selected
    }

    if malformed
    {
        fail InvalidFormatError{"Panasonic RAW declares a malformed JPEG preview"}
    }

    if try hasPanasonicPreviewProfile(bytes, root.directory)
    {
        return {panasonicSensor: true}
    }

    fail UnsupportedFormatError{"Panasonic RAW has no supported embedded JPEG preview"}
}
