#global #[Swag.StrictSafety]

//! Format: Minolta and Konica Minolta MRW with a TTW TIFF record.
//! Role: Selects a JPEG from the TIFF directories and Minolta maker note.

#global namespace Raw

using Core, Core.Errors

private const MrwSignature = 0x004D524D_u32     // \0MRM
private const MrwTtwBlock  = 0x00545457_u32     // \0TTW

internal func hasMrwSignature(bytes: [..] const u8)->bool =>
    bytes.count >= 4 and Tiff.rd32(bytes, 0, false) == MrwSignature

private struct MrwTiff
{
    bytes:         [..] const u8
    origin:        u64
    littleEndian:  bool
    orientation:   u32
    preferredSide: u32
    candidate:     Candidate
    malformed:     bool
}

private impl MrwTiff
{
    mtd const entries(offset, end: u64)->[..] const u8 fail
    {
        if offset < 8 or offset > end or end - offset < 2
        {
            fail InvalidFormatError{"MRW TIFF directory exceeds its bounds"}
        }

        let length = cast(u64, Tiff.rd16(.bytes, offset, .littleEndian)) * 12
        let start  = offset + 2
        if length > end - start
        {
            fail InvalidFormatError{"MRW TIFF entries exceed the directory bounds"}
        }

        return .bytes[start until start + length]
    }

    mtd consider(jpegRange: ByteRange)
    {
        if not jpegRange.offset and not jpegRange.length
        {
            return
        }

        let offset = jpegRange.offset
        let length = jpegRange.length
        if offset < 8 or
           length < 2 or
           length > Swag.S32.Max or
           offset > .bytes.count or
           length > .bytes.count - offset
        {
            .malformed = true
            return
        }

        let jpeg = .bytes[offset until offset + length]
        if not hasEoi(jpeg)
        {
            .malformed = true
            return
        }

        // Early DiMAGE previews store a zero in place of the first SOI byte.
        let repair = jpeg[0] == 0 and jpeg[1] == 0xD8
        let header = catch inspectJpeg(jpeg, repair ? 0_u8 : 0xFF_u8)
        {
            .malformed = true
            return
        }

        if not header.width or not header.quantization
        {
            .malformed = true
            return
        }

        if not .candidate.data.length or betterPreview(header, .candidate.jpeg, .preferredSide)
        {
            .candidate = {data: {.origin + offset, length}, jpeg: header,
                          orientation: .orientation, repairJpegStart: repair}
        }
    }

    mtd considerMakerNote(exif: u32) fail
    {
        let fields = try .entries(exif, .bytes.count)
        for index in fields.count / 12
        {
            let entry = index * 12
            if Tiff.rd16(fields, entry, .littleEndian) != 0x927C or Tiff.rd16(fields, entry + 2, .littleEndian) != 7
            {
                continue
            }

            let offset = cast(u64, Tiff.rd32(fields, entry + 8, .littleEndian))
            let length = cast(u64, Tiff.rd32(fields, entry + 4, .littleEndian))
            if length <= 4 or offset > .bytes.count or length > .bytes.count - offset
            {
                fail InvalidFormatError{"MRW maker note extends outside its TIFF record"}
            }

            let note = try .entries(offset, offset + length)
            var stored, pair: ByteRange
            for noteIndex in note.count / 12
            {
                let field = noteIndex * 12
                let tag   = Tiff.rd16(note, field, .littleEndian)
                let kind  = Tiff.rd16(note, field + 2, .littleEndian)
                let count = Tiff.rd32(note, field + 4, .littleEndian)
                let value = Tiff.rd32(note, field + 8, .littleEndian)
                if tag == 0x0081 and kind == 7 and count > 4
                {
                    // This data can follow the maker note. Its offset is relative to the TIFF.
                    stored = {value, count}
                }
                else if kind == 4 and count == 1
                {
                    switch tag
                    {
                    case 0x0088: pair.offset = value
                    case 0x0089: pair.length = value
                    }
                }
            }

            .consider(stored)
            .consider(pair)
            return
        }
    }
}

private func readMrwTiff(bytes: [..] const u8, origin: u64, preferredSide: u32)->Candidate fail
{
    // The shared EXIF reader validates the TIFF header and first directory.
    let orientation = try readTiffOrientation(bytes)
    let little      = bytes[0] == 'I'
    var reader      = MrwTiff{bytes: bytes, origin: origin, littleEndian: little,
                              orientation: orientation, preferredSide: preferredSide}
    let fields = try reader.entries(Tiff.rd32(bytes, 4, little), bytes.count)
    var exif:     u32
    var rootJpeg: ByteRange
    for index in fields.count / 12
    {
        let entry = index * 12
        if Tiff.rd16(fields, entry + 2, little) != 4 or Tiff.rd32(fields, entry + 4, little) != 1
        {
            continue
        }

        switch Tiff.rd16(fields, entry, little)
        {
        case 0x0201: rootJpeg.offset = Tiff.rd32(fields, entry + 8, little)
        case 0x0202: rootJpeg.length = Tiff.rd32(fields, entry + 8, little)
        case 0x8769: exif = Tiff.rd32(fields, entry + 8, little)
        }
    }

    reader.consider(rootJpeg)
    if exif
    {
        catch reader.considerMakerNote(exif) { reader.malformed = true }
    }

    var thumbnail: Candidate
    catch { thumbnail = try readTiffJpegThumbnail(bytes) } { thumbnail = {} }
    if thumbnail.data.length and
       (not reader.candidate.data.length or betterPreview(thumbnail.jpeg, reader.candidate.jpeg, preferredSide))
    {
        thumbnail.data.offset += origin
        return thumbnail
    }

    if reader.candidate.data.length
    {
        return reader.candidate
    }

    if reader.malformed
    {
        fail InvalidFormatError{"MRW declares a malformed JPEG preview"}
    }

    fail UnsupportedFormatError{"MRW has no supported embedded JPEG preview"}
}

internal func findMrwPreview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    if not hasMrwSignature(bytes) or bytes.count < 8
    {
        fail InvalidFormatError{"MRW header has a missing or truncated signature"}
    }

    let end = 8 + cast(u64, Tiff.rd32(bytes, 4, false))
    if end > bytes.count
    {
        fail InvalidFormatError{"MRW metadata extends outside the file"}
    }

    var offset = 8_u64
    for _ in 1024
    {
        if offset == end
        {
            fail UnsupportedFormatError{"MRW has no TIFF preview metadata block"}
        }

        if end - offset < 8
        {
            fail InvalidFormatError{"MRW metadata block has a truncated header"}
        }

        let start  = offset + 8
        let length = cast(u64, Tiff.rd32(bytes, offset + 4, false))
        if length > end - start
        {
            fail InvalidFormatError{"MRW metadata block extends outside the metadata area"}
        }

        if Tiff.rd32(bytes, offset, false) == MrwTtwBlock
        {
            return try readMrwTiff(bytes[start until start + length], start, preferredSide)
        }

        offset = start + length
    }

    fail UnsupportedFormatError{"MRW has too many metadata blocks"}
}
