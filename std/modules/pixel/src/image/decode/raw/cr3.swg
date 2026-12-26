#global #[Swag.StrictSafety]

//! Format: Canon CR3 still-image container based on ISO BMFF.
//! Supported: Canon PRVW and THMB JPEG previews and a full-size, one-sample CRAW/JPEG track.
//! Excluded: CRX sensor data, movie samples, and RAW development.
//! Role: Finds a stored JPEG preview and the TIFF orientation in Canon boxes.

#global namespace Raw

using Core, Core.Errors

private const BoxFileType       = 0x66747970_u32     // ftyp
private const BoxMovie          = 0x6D6F6F76_u32     // moov
private const BoxTrack          = 0x7472616B_u32     // trak
private const BoxMedia          = 0x6D646961_u32     // mdia
private const BoxMediaInfo      = 0x6D696E66_u32     // minf
private const BoxSampleTable    = 0x7374626C_u32     // stbl
private const BoxDescription    = 0x73747364_u32     // stsd
private const BoxSampleSizes    = 0x7374737A_u32     // stsz
private const BoxSampleToChunk  = 0x73747363_u32     // stsc
private const BoxChunkOffset32  = 0x7374636F_u32     // stco
private const BoxChunkOffset64  = 0x636F3634_u32     // co64
private const BoxMediaData      = 0x6D646174_u32     // mdat
private const BoxUuid           = 0x75756964_u32     // uuid
private const BoxCanonSample    = 0x43524157_u32     // CRAW
private const BoxJpeg           = 0x4A504547_u32     // JPEG
private const BoxCanonTiff      = 0x434D5431_u32     // CMT1
private const BoxCanonPreview   = 0x50525657_u32     // PRVW
private const BoxCanonThumbnail = 0x54484D42_u32     // THMB
private const BrandCanonRaw     = 0x63727820_u32     // crx plus space

private const CanonMetadataId: [16] u8 = [0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0, 0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48]
private const CanonPreviewId:  [16] u8 = [0xEA, 0xF4, 0x2B, 0x5E, 0x1C, 0x98, 0x4B, 0x88, 0xB9, 0xFB, 0xB7, 0xDC, 0x40, 0x6E, 0x4D, 0x16]

private const MaxCr3Boxes = 16384_u32

private struct Cr3Box
{
    kind:         u32
    payload, end: u64
}

private struct Cr3Reader
{
    bytes:         [..] const u8
    preferredSide: u32
    candidate:     Candidate
    invalidJpeg:   bool
    orientation:   u32
    boxesLeft:     u32 = MaxCr3Boxes
    mediaBoxes:    Array!{Cr3Box}
}

private impl Cr3Reader
{
    mtd const read32(offset: u64)->u32 => Tiff.rd32(.bytes.buffer + offset, false)
    mtd const read64(offset: u64)->u64 => (cast(u64, .read32(offset)) << 32) | .read32(offset + 4)

    mtd readBox(offset, end: u64)->Cr3Box fail
    {
        if not .boxesLeft
        {
            fail UnsupportedFormatError{"Canon CR3 has too many boxes"}
        }

        .boxesLeft -= 1
        let remaining = end - offset
        if remaining < 8
        {
            fail InvalidFormatError{"Canon CR3 has a truncated box header"}
        }

        let kind   = .read32(offset + 4)
        var size   = cast(u64, .read32(offset))
        var header = 8_u64
        if size == 1
        {
            header = 16
            if remaining < header
            {
                fail InvalidFormatError{"Canon CR3 has a truncated extended box header"}
            }

            size = .read64(offset + 8)
        }
        else if not size
        {
            size = remaining
        }

        if size < header or size > remaining
        {
            fail InvalidFormatError{"Canon CR3 box extends outside its container"}
        }

        return {kind, offset + header, offset + size}
    }

    mtd findBox(offset, end: u64, kind: u32)->Cr3Box fail
    {
        var cursor = offset
        while cursor < end
        {
            let box = try .readBox(cursor, end)
            if box.kind == kind
            {
                return box
            }

            cursor = box.end
        }

        return {}
    }

    mtd const isMediaRange(offset, length: u64)->bool
    {
        // Top-level media boxes are already sorted by file offset.
        var first: u64
        var end = .mediaBoxes.count
        while first < end
        {
            let middle = first + ((end - first) >> 1)
            let box    = .mediaBoxes[middle]
            if offset < box.payload
            {
                end = middle
            }
            else if offset >= box.end
            {
                first = middle + 1
            }
            else
            {
                return length <= box.end - offset
            }
        }

        return false
    }

    mtd consider(offset, length: u64)
    {
        if length > Swag.S32.Max
        {
            return
        }

        let bytes = .bytes[offset until offset + length]
        let jpeg  = catch inspectJpeg(bytes)
        {
            .invalidJpeg = true
            return
        }

        if not jpeg.width or not jpeg.quantization or not hasEoi(bytes)
        {
            .invalidJpeg = true
            return
        }

        if not .candidate.data.length or betterPreview(jpeg, .candidate.jpeg, .preferredSide)
        {
            .candidate = {{offset, length}, jpeg, 0}
        }
    }

    mtd considerCanonImage(box: Cr3Box, sizeField: u64) fail
    {
        const Header = 16
        if box.end - box.payload < Header
        {
            fail InvalidFormatError{"Canon CR3 JPEG preview box has a truncated header"}
        }

        let offset = box.payload + Header
        let size   = .read32(box.payload + sizeField)
        if size > box.end - offset
        {
            fail InvalidFormatError{"Canon CR3 JPEG preview exceeds its box"}
        }

        if size
        {
            .consider(offset, size)
        }
    }

    mtd readMetadata(box: Cr3Box) fail
    {
        if box.end - box.payload < 16 or not Slice.equals(.bytes[box.payload until box.payload + 16], CanonMetadataId)
        {
            return
        }

        var cursor = box.payload + 16
        while cursor < box.end
        {
            let child = try .readBox(cursor, box.end)
            switch child.kind
            {
            case BoxCanonTiff:      .orientation = try readTiffOrientation(.bytes[child.payload until child.end])
            case BoxCanonThumbnail: try .considerCanonImage(child, 8)
            }

            cursor = child.end
        }
    }

    mtd readTrack(track: Cr3Box) fail
    {
        let media       = try .findBox(track.payload, track.end, BoxMedia)
        let info        = try .findBox(media.payload, media.end, BoxMediaInfo)
        let table       = try .findBox(info.payload, info.end, BoxSampleTable)
        let description = try .findBox(table.payload, table.end, BoxDescription)
        if description.end - description.payload < 8 or
           .read32(description.payload) or
           .read32(description.payload + 4) != 1
        {
            return
        }

        let sample = try .readBox(description.payload + 8, description.end)

        // Canon appends four bytes to the ISO visual sample entry before its child boxes.
        const CanonVisualSampleHeader = 82
        if sample.kind != BoxCanonSample or sample.end - sample.payload < CanonVisualSampleHeader
        {
            return
        }

        let jpegMarker = try .findBox(sample.payload + CanonVisualSampleHeader, sample.end, BoxJpeg)
        if not jpegMarker.end
        {
            return
        }

        let sizes   = try .findBox(table.payload, table.end, BoxSampleSizes)
        let mapping = try .findBox(table.payload, table.end, BoxSampleToChunk)
        var chunk   = try .findBox(table.payload, table.end, BoxChunkOffset64)
        if not chunk.end
        {
            chunk = try .findBox(table.payload, table.end, BoxChunkOffset32)
        }

        let wide        = chunk.kind == BoxChunkOffset64
        let chunkHeader = wide ? 16_u64 : 12_u64
        if sizes.end - sizes.payload < 12 or
           mapping.end - mapping.payload < 20 or
           chunk.end - chunk.payload < chunkHeader
        {
            fail InvalidFormatError{"Canon CR3 JPEG track has incomplete sample tables"}
        }

        // A still preview has one sample, in one chunk, using the JPEG sample description.
        if .read32(sizes.payload) or
           .read32(mapping.payload) or
           .read32(chunk.payload) or
           .read32(sizes.payload + 8) != 1 or
           .read32(mapping.payload + 4) != 1 or
           .read32(chunk.payload + 4) != 1 or
           .read32(mapping.payload + 8) != 1 or
           .read32(mapping.payload + 12) != 1 or
           .read32(mapping.payload + 16) != 1
        {
            return
        }

        var size = .read32(sizes.payload + 4)
        if not size
        {
            if sizes.end - sizes.payload < 16
            {
                fail InvalidFormatError{"Canon CR3 JPEG track is missing its sample size"}
            }

            size = .read32(sizes.payload + 12)
        }

        let offset = wide ? .read64(chunk.payload + 8) : cast(u64, .read32(chunk.payload + 8))
        if not size or not .isMediaRange(offset, size)
        {
            fail InvalidFormatError{"Canon CR3 JPEG track sample is outside media data"}
        }

        .consider(offset, size)
    }

    mtd readMovie(box: Cr3Box) fail
    {
        var cursor = box.payload
        while cursor < box.end
        {
            let child = try .readBox(cursor, box.end)
            switch child.kind
            {
            case BoxTrack: try .readTrack(child)
            case BoxUuid:  try .readMetadata(child)
            }

            cursor = child.end
        }
    }
}

internal func hasCr3Brand(bytes: [..] const u8)->bool
{
    if bytes.count < 12 or Tiff.rd32(bytes.buffer + 4, false) != BoxFileType
    {
        return false
    }

    let brand = Tiff.rd32(bytes.buffer, false) == 1 ? 16_u64 : 8_u64
    return bytes.count - 4 >= brand and Tiff.rd32(bytes.buffer + brand, false) == BrandCanonRaw
}

internal func findCr3Preview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    var reader   = Cr3Reader{bytes: bytes, preferredSide: preferredSide}
    let fileType = try reader.readBox(0, bytes.count)
    if fileType.end - fileType.payload < 8
    {
        fail InvalidFormatError{"Canon CR3 has an incomplete file type box"}
    }

    if fileType.kind != BoxFileType or reader.read32(fileType.payload) != BrandCanonRaw
    {
        fail UnsupportedFormatError{"unsupported Canon CR3 file type"}
    }

    var movie: Cr3Box
    var cursor = fileType.end
    while cursor < bytes.count
    {
        let box = try reader.readBox(cursor, bytes.count)
        if box.kind == BoxMovie
        {
            if movie.end
            {
                fail InvalidFormatError{"Canon CR3 has more than one movie box"}
            }

            movie = box
        }
        else if box.kind == BoxMediaData
        {
            reader.mediaBoxes.add(box)
        }
        else if box.kind == BoxUuid and
                box.end - box.payload >= 24 and
                Slice.equals(bytes[box.payload until box.payload + 16], CanonPreviewId)
        {
            // Canon places two 32-bit words before the PRVW box in this UUID payload.
            let preview = try reader.findBox(box.payload + 24, box.end, BoxCanonPreview)
            if preview.end
            {
                try reader.considerCanonImage(preview, 12)
            }
        }

        cursor = box.end
    }

    if movie.end
    {
        try reader.readMovie(movie)
    }

    if not reader.candidate.data.length
    {
        if reader.invalidJpeg
        {
            fail InvalidFormatError{"Canon CR3 declares a malformed JPEG preview"}
        }

        fail UnsupportedFormatError{"Canon CR3 has no supported embedded JPEG preview"}
    }

    reader.candidate.orientation = reader.orientation
    return reader.candidate
}
