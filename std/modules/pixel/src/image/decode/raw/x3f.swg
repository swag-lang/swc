#global #[Swag.StrictSafety]

//! Format: Sigma Foveon X3F still-image container.
//! Supported: JPEG preview sections, EXIF IFD1 thumbnails, and Sigma version 3 maker note previews.
//! Role: Selects a stored image range from the directory at the end of the file.

#global namespace Raw

using Core, Core.Errors

private const X3fSignature = 0x62564F46_u32     // FOVb
private const X3fDirectory = 0x64434553_u32     // SECd
private const X3fImage     = 0x69434553_u32     // SECi
private const X3fImageTag  = 0x47414D49_u32     // IMAG
private const X3fImageTag2 = 0x32414D49_u32     // IMA2

private const X3fDirectoryHeaderBytes = 12_u64
private const X3fDirectoryEntryBytes  = 12_u64
private const X3fImageHeaderBytes     = 28_u64

internal func hasX3fSignature(bytes: [..] const u8)->bool
{
    return bytes.count >= 4 and Tiff.rd32(bytes.buffer, true) == X3fSignature
}

private func selectX3fExifPreview(bytes: [..] const u8, preferredSide: u32)->Candidate
{
    func readMakerNotePreview(bytes: [..] const u8)->Candidate fail
    {
        const Signature: [10] u8 = ['S', 'I', 'G', 'M', 'A', 0, 0, 0, 0, 3]
        var reader = Reader{bytes: bytes}
        let root   = try reader.readExifRoot()
        let offset = try reader.scalar(root.exifDirectory)
        if not offset
        {
            return {}
        }

        let exif = try reader.readDirectory(offset)
        if not exif.makerNote or reader.read16(exif.makerNote + 2) != 7
        {
            return {}
        }

        let field = try reader.entryData(exif.makerNote, 1)
        let note  = try reader.checkedRange(field.offset, field.count)
        if note.count < Signature.count + 2 or not Slice.equals(note[until Signature.count], Signature)
        {
            return {}
        }

        let count   = cast(u64, Tiff.rd16(note.buffer + Signature.count, reader.littleEndian))
        let entries = Signature.count + 2
        if count > (note.count - entries) / 12
        {
            fail InvalidFormatError{"Sigma maker note entries extend outside their range"}
        }

        var start, length: u32
        for index in count
        {
            let entry = note.buffer + entries + index * 12
            if Tiff.rd16(entry + 2, reader.littleEndian) != 4 or Tiff.rd32(entry + 4, reader.littleEndian) != 1
            {
                continue
            }

            switch Tiff.rd16(entry, reader.littleEndian)
            {
            case 0x001C: start = Tiff.rd32(entry + 8, reader.littleEndian)
            case 0x001D: length = Tiff.rd32(entry + 8, reader.littleEndian)
            }
        }

        // These offsets are relative to the containing TIFF, outside the maker note's IFD.
        if start < reader.headerBytes or not length
        {
            return {}
        }

        try reader.consider({start, length}, try reader.orientationOf(root), interchange: false)
        return reader.candidate
    }

    var thumbnail, preview: Candidate
    catch { thumbnail = try readTiffJpegThumbnail(bytes) } { thumbnail = {} }
    catch { preview = try readMakerNotePreview(bytes) } { preview = {} }
    if preview.data.length and (not thumbnail.data.length or betterPreview(preview.jpeg, thumbnail.jpeg, preferredSide))
    {
        return preview
    }

    return thumbnail
}

internal func findX3fPreview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    func read32(data: [..] const u8, offset: u64)->u32 => Tiff.rd32(data.buffer + offset, true)

    if bytes.count < 8
    {
        fail InvalidFormatError{"Sigma X3F file has a truncated header"}
    }

    if not hasX3fSignature(bytes)
    {
        fail InvalidFormatError{"Sigma X3F file signature is missing"}
    }

    let version = read32(bytes, 4) >> 16
    if version < 2 or version > 5
    {
        fail UnsupportedFormatError{"Sigma X3F file has an unsupported version"}
    }

    // Version 4 moved the rotation field, and retained the directory layout.
    let rotationOffset = version >= 4 ? 48_u64 : 36_u64
    let headerEnd      = rotationOffset + 4
    if bytes.count < headerEnd + X3fDirectoryHeaderBytes + 4
    {
        fail InvalidFormatError{"Sigma X3F file has a truncated directory"}
    }

    let trailer   = bytes.count - 4
    let directory = cast(u64, read32(bytes, trailer))
    if directory < headerEnd or directory > trailer or trailer - directory < X3fDirectoryHeaderBytes
    {
        fail InvalidFormatError{"Sigma X3F directory is outside its file range"}
    }

    if read32(bytes, directory) != X3fDirectory
    {
        fail InvalidFormatError{"Sigma X3F directory signature is missing"}
    }

    if (read32(bytes, directory + 4) >> 16) != 2
    {
        fail UnsupportedFormatError{"Sigma X3F directory has an unsupported version"}
    }

    let entries = directory + X3fDirectoryHeaderBytes
    let count   = read32(bytes, directory + 8)
    if count > (trailer - entries) / X3fDirectoryEntryBytes
    {
        fail InvalidFormatError{"Sigma X3F directory entries extend past the trailer"}
    }

    if count > 1024
    {
        fail UnsupportedFormatError{"Sigma X3F directory exceeds the preview reader entry limit"}
    }

    var selected: Candidate
    var brokenJpeg = false
    for index in count
    {
        let entry = entries + cast(u64, index) * X3fDirectoryEntryBytes
        let kind  = read32(bytes, entry + 8)
        if kind != X3fImageTag and kind != X3fImageTag2
        {
            continue
        }

        let start = cast(u64, read32(bytes, entry))
        let size  = cast(u64, read32(bytes, entry + 4))
        if start < headerEnd or
           start > directory or
           size > directory - start or
           size < X3fImageHeaderBytes
        {
            fail InvalidFormatError{"Sigma X3F image section extends outside its data range"}
        }

        // Type 2 is a processed preview. Format 18 contains a complete JPEG codestream.
        if read32(bytes, start) != X3fImage or
           (read32(bytes, start + 4) >> 16) != 2 or
           read32(bytes, start + 8) != 2 or
           read32(bytes, start + 12) != 18
        {
            continue
        }

        let offset = start + X3fImageHeaderBytes
        let length = size - X3fImageHeaderBytes
        if length > Swag.S32.Max
        {
            continue
        }

        let jpeg   = bytes[offset until offset + length]
        let header = catch inspectJpeg(jpeg)
        {
            brokenJpeg = true
            continue
        }

        // Quattro cameras pad the JPEG section after EOI.
        var end = jpeg.count
        while end and jpeg.count - end < 64 and not jpeg[end - 1]
        {
            end -= 1
        }

        if not header.width or
           not header.quantization or
           end < 2 or
           jpeg[end - 2] != 0xFF or
           jpeg[end - 1] != 0xD9
        {
            brokenJpeg = true
        }
        else if not selected.data.length or betterPreview(header, selected.jpeg, preferredSide)
        {
            selected = {{offset, length}, header, 0}
        }

        let exif = header.exif
        if exif.length
        {
            var thumbnail = selectX3fExifPreview(jpeg[exif.offset until exif.offset + exif.length], preferredSide)
            if thumbnail.data.length and (not selected.data.length or betterPreview(thumbnail.jpeg, selected.jpeg, preferredSide))
            {
                thumbnail.data.offset += offset + exif.offset
                selected = thumbnail
            }
        }
    }

    if not selected.data.length
    {
        if brokenJpeg
        {
            fail InvalidFormatError{"Sigma X3F declares a malformed JPEG preview"}
        }

        fail UnsupportedFormatError{"Sigma X3F has no embedded JPEG preview"}
    }

    if not selected.orientation and selected.jpeg.exif.length
    {
        let exif  = selected.jpeg.exif
        let start = selected.data.offset + exif.offset
        selected.orientation = catch readTiffOrientation(bytes[start until start + exif.length]) orelse 0
    }

    if not selected.orientation
    {
        switch read32(bytes, rotationOffset)
        {
        case 0:   selected.orientation = 1
        case 90:  selected.orientation = 6
        case 180: selected.orientation = 3
        case 270: selected.orientation = 8
        }
    }

    return selected
}
