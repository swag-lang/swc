#global #[Swag.StrictSafety]

//! Format: Epson ERF maker notes.
//! Supported: JPEG previews with a camera-specific start marker.
//! Role: Resolves the JPEG range from the Epson TIFF maker note.

#global namespace Raw

using Core, Core.Errors

internal func considerEpsonPreview(reader: *Reader, entry: u64, orientation: u32) fail
    where ends reader.candidate
{
    const Signature: [6] u8 = ['E', 'P', 'S', 'O', 'N', 0]
    const HeaderSize        = 8_u64
    const EpsonSoi          = 0xEE_u8
    if reader.read16(entry + 2) != 7
    {
        return
    }

    let field = try reader.entryData(entry, 1)
    if field.count < Signature.count or not Slice.equals(reader.bytes[field.offset until field.offset + Signature.count], Signature)
    {
        return
    }

    // The note uses the enclosing TIFF byte order and absolute offsets, even for an external JPEG field.
    let directory = field.offset + HeaderSize
    if field.count < HeaderSize + 6
    {
        fail InvalidFormatError{"ERF maker note has a truncated directory"}
    }

    let count = reader.read16(directory)
    if cast(u64, count) * 12 > field.count - HeaderSize - 6
    {
        fail InvalidFormatError{"ERF maker note entries exceed the directory bounds"}
    }

    if count > reader.remainingEntries
    {
        fail UnsupportedFormatError{"ERF maker note entries exceed the preview reader limit"}
    }

    reader.remainingEntries -= count
    for index in count
    {
        let item = directory + 2 + cast(u64, index) * 12
        if reader.read16(item) != 0x0280
        {
            continue
        }

        if reader.read16(item + 2) != 1
        {
            fail InvalidFormatError{"ERF preview is not a TIFF byte field"}
        }

        let preview = try reader.entryData(item, 1)
        if preview.count < 4 or preview.count > Swag.S32.Max
        {
            fail InvalidFormatError{"ERF preview has an invalid length"}
        }

        let jpeg   = reader.bytes[preview.offset until preview.offset + preview.count]
        let repair = jpeg[0] == EpsonSoi
        let header = try inspectJpeg(jpeg, repair ? EpsonSoi : 0xFF_u8)
        if not header.width or not header.quantization or not hasEoi(jpeg)
        {
            fail InvalidFormatError{"ERF preview does not contain a complete JPEG"}
        }

        if not reader.candidate.data.length or betterPreview(header, reader.candidate.jpeg, reader.preferredSide)
        {
            reader.candidate = {data: {preview.offset, preview.count}, jpeg: header, orientation: orientation, repairJpegStart: repair}
        }

        return
    }
}
