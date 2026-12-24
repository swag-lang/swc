//! Format: Olympus and OM System ORF maker notes.
//! Supported: JPEG thumbnails and CameraSettings previews in TIFF-based ORF containers.
//! Role: Resolves the JPEG ranges and selects the preview using the camera RAW reader's policy.

#global namespace Raw

using Core, Core.Errors

private struct OrfMakerNote
{
    bytes:         [..] const u8
    origin:        u64
    littleEndian:  bool
    legacy:        bool
    orientation:   u32
    preferredSide: u32
    candidate:     Candidate
    malformed:     bool
}

private impl OrfMakerNote
{
    mtd const fields(offset: u64)->[..] const u8 fail
    {
        if offset > .bytes.count or .bytes.count - offset < 2
        {
            fail InvalidFormatError{"ORF maker note directory exceeds its bounds"}
        }

        let length = cast(u64, Tiff.rd16(.bytes.buffer + offset, .littleEndian)) * 12
        let start  = offset + 2
        if length > .bytes.count - start
        {
            fail InvalidFormatError{"ORF maker note entries exceed the directory bounds"}
        }

        return .bytes[start until start + length]
    }

    mtd consider(offset, length: u64)
    {
        if not offset and not length
        {
            return
        }

        if not offset or
           not length or
           length > Swag.S32.Max or
           offset > .bytes.count or
           length > .bytes.count - offset
        {
            .malformed = true
            return
        }

        var jpeg = .bytes[offset until offset + length]
        if .legacy and length == 11 * 1024
        {
            // Legacy compact cameras store the JPEG in an 11 KiB slot padded with 0xFF.
            var end = length
            while end >= 8 and deref cast(*const u64, jpeg.buffer + end - 8) == Swag.U64.Max
            {
                end -= 8
            }

            while end and jpeg[end - 1] == 0xFF
            {
                end -= 1
            }

            jpeg = jpeg[0 until end]
        }

        let header = catch inspectJpeg(jpeg)
        {
            .malformed = true
            return
        }

        if not header.width or not header.quantization or not hasEoi(jpeg)
        {
            .malformed = true
            return
        }

        if not .candidate.data.length or betterPreview(header, .candidate.jpeg, .preferredSide)
        {
            .candidate = {{.origin + offset, jpeg.count}, header, .orientation}
        }
    }

    mtd considerSettings(offset: u32) fail
    {
        let fields = try .fields(offset)
        var valid  = true
        var start, length: u32
        for index in fields.count / 12
        {
            let entry = fields.buffer + index * 12
            if Tiff.rd16(entry + 2, .littleEndian) != 4 or Tiff.rd32(entry + 4, .littleEndian) != 1
            {
                continue
            }

            switch Tiff.rd16(entry, .littleEndian)
            {
            case 0x0100: valid = Tiff.rd32(entry + 8, .littleEndian) != 0
            case 0x0101: start = Tiff.rd32(entry + 8, .littleEndian)
            case 0x0102: length = Tiff.rd32(entry + 8, .littleEndian)
            }
        }

        if valid
        {
            .consider(start, length)
        }
    }
}

internal func selectOrfNotePreview(bytes: [..] const u8,
                                   noteRange: ByteRange,
                                   littleEndian: bool,
                                   orientation,
                                   preferredSide: u32,
                                   current: Candidate)->Candidate fail
{
    const LegacySignature:  [6] u8  = ['O', 'L', 'Y', 'M', 'P', 0]
    const OlympusSignature: [8] u8  = ['O', 'L', 'Y', 'M', 'P', 'U', 'S', 0]
    const OmSignature:      [10] u8 = ['O', 'M', ' ', 'S', 'Y', 'S', 'T', 'E', 'M', 0]
    if noteRange.offset > bytes.count or noteRange.length > bytes.count - noteRange.offset
    {
        fail InvalidFormatError{"ORF maker note exceeds the file bounds"}
    }

    let data   = bytes[noteRange.offset until noteRange.offset + noteRange.length]
    let legacy = data.count >= LegacySignature.count and
                 Memory.compare(data.buffer, LegacySignature.buffer, LegacySignature.count) == 0
    var headerBytes: u64
    if legacy
    {
        headerBytes = 8
    }
    else if data.count >= OlympusSignature.count and
            Memory.compare(data.buffer, OlympusSignature.buffer, OlympusSignature.count) == 0
    {
        headerBytes = 12
    }
    else if data.count >= OmSignature.count and
            Memory.compare(data.buffer, OmSignature.buffer, OmSignature.count) == 0
    {
        headerBytes = 16
    }
    else
    {
        return current
    }

    if data.count < headerBytes
    {
        fail InvalidFormatError{"ORF maker note has a truncated header"}
    }

    var note = OrfMakerNote{bytes: data, origin: noteRange.offset, littleEndian: littleEndian,
                            legacy: legacy, orientation: orientation, preferredSide: preferredSide,
                            candidate: current}
    if not legacy
    {
        let order = headerBytes - 4
        let first = data[order]
        if first != data[order + 1] or (first != 'I' and first != 'M')
        {
            fail InvalidFormatError{"ORF maker note has an invalid TIFF byte order"}
        }

        note.littleEndian = first == 'I'
    }

    let fields = try note.fields(headerBytes)
    if legacy
    {
        // The directory stays within the note. Legacy thumbnail offsets address the outer TIFF.
        note.bytes  = bytes
        note.origin = 0
    }

    var settings: u32
    for index in fields.count / 12
    {
        let entry = fields.buffer + index * 12
        let tag   = Tiff.rd16(entry, note.littleEndian)
        let kind  = Tiff.rd16(entry + 2, note.littleEndian)
        let count = Tiff.rd32(entry + 4, note.littleEndian)
        let value = Tiff.rd32(entry + 8, note.littleEndian)
        if tag == 0x0100 and kind == 7 and count > 4
        {
            note.consider(value, count)
        }
        else if not legacy and tag == 0x2020 and (kind == 4 or kind == 13) and count == 1
        {
            settings = value
        }
    }

    if settings >= headerBytes
    {
        catch note.considerSettings(settings) { note.malformed = true }
    }
    else if settings
    {
        note.malformed = true
    }

    if note.malformed and not note.candidate.data.length
    {
        fail InvalidFormatError{"ORF maker note declares a malformed JPEG preview"}
    }

    return note.candidate
}
