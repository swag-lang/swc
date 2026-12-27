#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Rejects an offset table this module cannot read, naming the container it found
// instead of reporting every one of them as an unknown format.
#[Swag.Propagate]
func checkSfntVersion(data: [..] const u8, offset: u64) fail
{
    let tag = readU32(data, offset)
    if tag == TAG_WOF2
    {
        fault(.Woff2Container)
    }

    if tag != TAG_SFNT and tag != TAG_TRUE and tag != TAG_OTTO
    {
        fault(.UnknownFormat)
    }
}

// Returns how many faces the font data holds: the face count of a `ttcf`
// collection, and one for a bare font file.
#[Swag.Propagate]
func countFacesIn(data: [..] const u8)->u32 fail
{
    if data.count < 12
    {
        fault(.UnknownFormat)
    }

    if readU32(data, 0) == TAG_TTCF
    {
        let faceCount = readU32(data, 8)
        if not faceCount
        {
            fault(.UnknownFormat)
        }

        assertRange(data, 12, cast(u64, faceCount) * 4)
        return faceCount
    }

    if readU32(data, 0) == TAG_WOFF
    {
        discard readWoffDirectory(data)
        return 1
    }

    checkSfntVersion(data, 0)
    return 1
}

// Returns the offset of the offset table 'faceIndex' selects.
//
// A collection stores one such offset per face after a twelve-byte header; every
// table record inside a member still addresses the whole file, so only the
// directory moves.
#[Swag.Propagate]
func findFaceOffset(data: [..] const u8, faceIndex: u32)->u64 fail
{
    if data.count < 12
    {
        fault(.UnknownFormat)
    }

    var offset = 0_u64
    if readU32(data, 0) == TAG_TTCF
    {
        if faceIndex >= readU32(data, 8)
        {
            fault(.FaceIndex)
        }

        offset = cast(u64, readU32(data, 12 + cast(u64, faceIndex) * 4))
    }
    else if faceIndex != 0
    {
        fault(.FaceIndex)
    }

    checkSfntVersion(data, offset)
    return offset
}

// Locates one table of the directory at 'faceOffset', without building a face.
func findTableAt(data: [..] const u8, faceOffset: u64, tag: u32)->maybe [..] const u8 fail
{
    let numTables = try readU16(data, faceOffset + 4)
    for index in numTables
    {
        let record = faceOffset + 12 + cast(u64, index) * 16
        if try readU32(data, record) == tag
        {
            return try getSlice(data, try readU32(data, record + 8), try readU32(data, record + 12))
        }
    }

    return null
}

// Returns the sfnt form of a font file: its own bytes, or a WOFF1 file rebuilt into `expanded`.
func sfntBytes(data: [..] const u8, expanded: *Array!{u8})->[..] const u8 fail
    where waits
    where ends expanded
    where result from data or expanded
{
    if peekU32(data, 0) != TAG_WOFF
    {
        return data
    }

    deref expanded = try inflateWoff(data)
    return expanded.toSlice()
}
