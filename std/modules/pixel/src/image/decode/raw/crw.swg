#global #[Swag.StrictSafety]

//! Format: Canon CRW still-image container based on CIFF.
//! Supported: JPEG image and thumbnail records, with rotation from ImageInfo.
//! Role: Reads the CIFF directory blocks and selects a stored JPEG range.

#global namespace Raw

using Core, Core.Errors

private const CrwSignature           = "HEAPCCDR"
private const CrwSignatureOffset     = 6_u64
private const CrwHeaderBytes         = CrwSignatureOffset + CrwSignature.count
private const CrwDirectoryEntryBytes = 10_u64

private const CrwImageInfo     = 0x1810
private const CrwJpegPreview   = 0x2007
private const CrwJpegThumbnail = 0x2008

private struct CrwReader
{
    bytes:            [..] const u8
    littleEndian:     bool
    preferredSide:    u32
    remainingEntries: u32 = 4096
    orientation:      u32
    candidate:        Candidate
    invalidJpeg:      bool
}

private impl CrwReader
{
    mtd const read16(offset: u64)->u32 => Tiff.rd16(.bytes.buffer + offset, .littleEndian)
    mtd const read32(offset: u64)->u32 => Tiff.rd32(.bytes.buffer + offset, .littleEndian)

    mtd considerJpeg(offset, length: u64)
    {
        if not length or length > Swag.S32.Max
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
        }
        else if not .candidate.data.length or betterPreview(jpeg, .candidate.jpeg, .preferredSide)
        {
            .candidate = {{offset, length}, jpeg, 0}
        }

        let exif = jpeg.exif
        if exif.length
        {
            var thumbnail: Candidate
            catch { thumbnail = try readTiffJpegThumbnail(bytes[exif.offset until exif.offset + exif.length]) }
            {
                thumbnail = {}
            }

            if thumbnail.data.length and (not .candidate.data.length or betterPreview(thumbnail.jpeg, .candidate.jpeg, .preferredSide))
            {
                thumbnail.data.offset += offset + exif.offset
                .candidate = thumbnail
            }
        }
    }

    mtd readBlock(start, length: u64, depth: u32) fail
        where ends .candidate
    {
        if depth >= 16
        {
            fail UnsupportedFormatError{"Canon CRW exceeds the directory nesting limit"}
        }

        if length < 6
        {
            fail InvalidFormatError{"Canon CRW directory block is truncated"}
        }

        // Every CIFF heap keeps a pointer to its directory in its last four bytes.
        let trailer   = start + length - 4
        let directory = cast(u64, .read32(trailer))
        if directory > length - 6
        {
            fail InvalidFormatError{"Canon CRW directory starts outside its block"}
        }

        let count   = .read16(start + directory)
        let entries = start + directory + 2
        if count > (trailer - entries) / CrwDirectoryEntryBytes
        {
            fail InvalidFormatError{"Canon CRW directory entries extend past their block"}
        }

        if count > .remainingEntries
        {
            fail UnsupportedFormatError{"Canon CRW exceeds the directory entry limit"}
        }

        .remainingEntries -= count
        for index in count
        {
            let entry = entries + cast(u64, index) * CrwDirectoryEntryBytes
            let tag   = .read16(entry)
            if tag & 0xC000
            {
                // Both inline values and reserved storage modes lack a data range.
                continue
            }

            let kind  = tag & 0x3800
            let child = kind == 0x2800 or kind == 0x3000
            if not child and tag != CrwImageInfo and tag != CrwJpegPreview and tag != CrwJpegThumbnail
            {
                continue
            }

            let size   = cast(u64, .read32(entry + 2))
            let offset = cast(u64, .read32(entry + 6))
            if offset > directory or size > directory - offset
            {
                fail InvalidFormatError{"Canon CRW record extends outside its data block"}
            }

            let data = start + offset
            if child
            {
                try .readBlock(data, size, depth + 1)
            }
            else if tag != CrwImageInfo
            {
                .considerJpeg(data, size)
            }
            else if not .orientation and size >= 16
            {
                switch cast #bit (s32, .read32(data + 12))
                {
                case 0:         .orientation = 1
                case 90, -270:  .orientation = 6
                case 180, -180: .orientation = 3
                case 270, -90:  .orientation = 8
                }
            }
        }
    }
}

internal func hasCrwSignature(bytes: [..] const u8)->bool
{
    if bytes.count < CrwHeaderBytes
    {
        return false
    }

    let order = bytes[0]
    return (order == 'I' or order == 'M') and
           order == bytes[1] and
           Slice.equals(bytes[CrwSignatureOffset until CrwSignatureOffset + CrwSignature.count], CrwSignature)
}

internal func findCrwPreview(bytes: [..] const u8, preferredSide: u32)->Candidate fail
{
    if not hasCrwSignature(bytes)
    {
        fail InvalidFormatError{"Canon CRW file signature is missing"}
    }

    var reader = CrwReader{bytes: bytes, littleEndian: bytes[0] == 'I', preferredSide: preferredSide}
    let start  = cast(u64, reader.read32(2))
    if start < CrwHeaderBytes or start > bytes.count
    {
        fail InvalidFormatError{"Canon CRW header points outside its file range"}
    }

    try reader.readBlock(start, bytes.count - start, 0)
    if not reader.candidate.data.length
    {
        if reader.invalidJpeg
        {
            fail InvalidFormatError{"Canon CRW declares a malformed JPEG preview"}
        }

        fail UnsupportedFormatError{"Canon CRW has no embedded JPEG preview"}
    }

    if not reader.candidate.orientation
    {
        reader.candidate.orientation = reader.orientation
    }

    return reader.candidate
}
