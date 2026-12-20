#global internal

using Core, Viewers

struct ZipFixtureEntry
{
    name:       String
    plain:      Array!{u8}
    packed:     Array!{u8}
    method:     u16
    crc32:      u32
    local:      u64
    creator:    u8
    attributes: u32
}

func zipFixtureU16(bytes: *Array!{u8}, value: u16)
{
    bytes.add(cast #bit (u8, value))
    bytes.add(cast #bit (u8, (value >> 8)))
}

func zipFixtureU32(bytes: *Array!{u8}, value: u32)
{
    zipFixtureU16(bytes, cast #bit (u16, value))
    zipFixtureU16(bytes, cast #bit (u16, (value >> 16)))
}

// One file of a stored ZIP archive that a test writes.
struct StoredZipFile
{
    name:  string
    bytes: [..] const u8
}

// Returns a ZIP archive holding `files` uncompressed and in order, with UTF-8 names.
func storedZipBytes(files: [..] const StoredZipFile)->Array!{u8}
{
    var result:  #returntype
    var crcs:    Array!{u32}
    var offsets: Array!{u32}
    for file in files
    {
        let crc = Hash.Crc32.compute(file.bytes)
        crcs.add(crc)
        offsets.add(cast(u32, result.count))
        zipFixtureU32(ref result, 0x04034B50)
        zipFixtureU16(ref result, 20)
        zipFixtureU16(ref result, 1 << 11)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU32(ref result, crc)
        zipFixtureU32(ref result, cast(u32, file.bytes.count))
        zipFixtureU32(ref result, cast(u32, file.bytes.count))
        zipFixtureU16(ref result, cast(u16, file.name.count))
        zipFixtureU16(ref result, 0)
        result.add(cast([..] const u8, file.name))
        result.add(file.bytes)
    }

    // The central directory repeats each local header and records where it starts.
    let directoryAt = result.count
    for file, index in files
    {
        zipFixtureU32(ref result, 0x02014B50)
        zipFixtureU16(ref result, 20)
        zipFixtureU16(ref result, 20)
        zipFixtureU16(ref result, 1 << 11)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU32(ref result, crcs[index])
        zipFixtureU32(ref result, cast(u32, file.bytes.count))
        zipFixtureU32(ref result, cast(u32, file.bytes.count))
        zipFixtureU16(ref result, cast(u16, file.name.count))
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU32(ref result, 0)
        zipFixtureU32(ref result, offsets[index])
        result.add(cast([..] const u8, file.name))
    }

    let directorySize = result.count - directoryAt
    zipFixtureU32(ref result, 0x06054B50)
    zipFixtureU16(ref result, 0)
    zipFixtureU16(ref result, 0)
    zipFixtureU16(ref result, cast(u16, files.count))
    zipFixtureU16(ref result, cast(u16, files.count))
    zipFixtureU32(ref result, cast(u32, directorySize))
    zipFixtureU32(ref result, cast(u32, directoryAt))
    zipFixtureU16(ref result, 0)
    return result
}

func addZipFixtureEntry(bytes: *Array!{u8}, entry: *ZipFixtureEntry)
{
    entry.crc32 = Hash.Crc32.compute(entry.plain.toSlice())
    entry.local = bytes.count
    zipFixtureU32(bytes, 0x04034B50)
    zipFixtureU16(bytes, 20)
    zipFixtureU16(bytes, 1 << 11)
    zipFixtureU16(bytes, entry.method)
    zipFixtureU16(bytes, 0)
    zipFixtureU16(bytes, 0)
    zipFixtureU32(bytes, entry.crc32)
    zipFixtureU32(bytes, cast(u32, entry.packed.count))
    zipFixtureU32(bytes, cast(u32, entry.plain.count))
    zipFixtureU16(bytes, cast(u16, entry.name.length))
    zipFixtureU16(bytes, 0)
    bytes.add(entry.name.toSlice())
    bytes.add(entry.packed.toSlice())
}

// Builds a stored or Deflate ZIP from the authored entries, including its central directory.
func buildZipEntries(entries: [..] ZipFixtureEntry)->Array!{u8}
{
    var result: #returntype
    for ref entry in entries
    {
        addZipFixtureEntry(ref result, entry)
    }

    let directoryAt = result.count
    for entry in entries
    {
        zipFixtureU32(ref result, 0x02014B50)
        zipFixtureU16(ref result, (cast(u16, entry.creator) << 8) | 20)
        zipFixtureU16(ref result, 20)
        zipFixtureU16(ref result, 1 << 11)
        zipFixtureU16(ref result, entry.method)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU32(ref result, entry.crc32)
        zipFixtureU32(ref result, cast(u32, entry.packed.count))
        zipFixtureU32(ref result, cast(u32, entry.plain.count))
        zipFixtureU16(ref result, cast(u16, entry.name.length))
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU16(ref result, 0)
        zipFixtureU32(ref result, entry.attributes)
        zipFixtureU32(ref result, cast(u32, entry.local))
        result.add(entry.name.toSlice())
    }

    let directorySize = result.count - directoryAt
    zipFixtureU32(ref result, 0x06054B50)
    zipFixtureU16(ref result, 0)
    zipFixtureU16(ref result, 0)
    zipFixtureU16(ref result, cast(u16, entries.count))
    zipFixtureU16(ref result, cast(u16, entries.count))
    zipFixtureU32(ref result, cast(u32, directorySize))
    zipFixtureU32(ref result, cast(u32, directoryAt))
    zipFixtureU16(ref result, 0)
    return result
}
