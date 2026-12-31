#global #[Swag.StrictSafety]
#global internal

using Core

struct ZipFixtureEntry
{
    name:       String
    plain:      Array!{u8}
    packed:     Array!{u8}
    method:     u16
    creator:    u8
    attributes: u32
}

func zipFixtureU16(bytes: *Array!{u8}, value: u16)
    where ends bytes.buffer
{
    bytes.add(cast #bit (u8, value))
    bytes.add(cast #bit (u8, (value >> 8)))
}

func zipFixtureU32(bytes: *Array!{u8}, value: u32)
    where ends bytes.buffer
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

private struct ZipFixtureWriter
{
    bytes:     Array!{u8}
    directory: Array!{u8}
    count:     u64
}

impl ZipFixtureWriter
{
    mtd add(name: string, plain, packed: [..] const u8, method = 0_u16, creator = 0_u8, attributes = 0_u32)
    {
        let local = .bytes.count
        let crc   = Hash.Crc32.compute(plain)
        zipFixtureU32(ref .bytes, 0x04034B50)
        zipFixtureU16(ref .bytes, 20)
        zipFixtureU16(ref .bytes, 1 << 11)
        zipFixtureU16(ref .bytes, method)
        zipFixtureU16(ref .bytes, 0)
        zipFixtureU16(ref .bytes, 0)
        zipFixtureU32(ref .bytes, crc)
        zipFixtureU32(ref .bytes, cast(u32, packed.count))
        zipFixtureU32(ref .bytes, cast(u32, plain.count))
        zipFixtureU16(ref .bytes, cast(u16, name.count))
        zipFixtureU16(ref .bytes, 0)
        .bytes.add(cast([..] const u8, name))
        .bytes.add(packed)

        zipFixtureU32(ref .directory, 0x02014B50)
        zipFixtureU16(ref .directory, (cast(u16, creator) << 8) | 20)
        zipFixtureU16(ref .directory, 20)
        zipFixtureU16(ref .directory, 1 << 11)
        zipFixtureU16(ref .directory, method)
        zipFixtureU16(ref .directory, 0)
        zipFixtureU16(ref .directory, 0)
        zipFixtureU32(ref .directory, crc)
        zipFixtureU32(ref .directory, cast(u32, packed.count))
        zipFixtureU32(ref .directory, cast(u32, plain.count))
        zipFixtureU16(ref .directory, cast(u16, name.count))
        zipFixtureU16(ref .directory, 0)
        zipFixtureU16(ref .directory, 0)
        zipFixtureU16(ref .directory, 0)
        zipFixtureU16(ref .directory, 0)
        zipFixtureU32(ref .directory, attributes)
        zipFixtureU32(ref .directory, cast(u32, local))
        .directory.add(cast([..] const u8, name))
        .count += 1
    }

    mtd finish()->Array!{u8}
    {
        let directoryAt = .bytes.count
        .bytes.add(.directory.toSlice())
        zipFixtureU32(ref .bytes, 0x06054B50)
        zipFixtureU16(ref .bytes, 0)
        zipFixtureU16(ref .bytes, 0)
        zipFixtureU16(ref .bytes, cast(u16, .count))
        zipFixtureU16(ref .bytes, cast(u16, .count))
        zipFixtureU32(ref .bytes, cast(u32, .directory.count))
        zipFixtureU32(ref .bytes, cast(u32, directoryAt))
        zipFixtureU16(ref .bytes, 0)
        return #move .bytes
    }
}

// Returns a ZIP archive holding `files` uncompressed and in order, with UTF-8 names.
func storedZipBytes(files: [..] const StoredZipFile)->Array!{u8}
{
    var writer: ZipFixtureWriter
    for file in files
    {
        writer.add(file.name, file.bytes, file.bytes)
    }

    return writer.finish()
}

// Builds a stored or Deflate ZIP from the authored entries, including its central directory.
func buildZipEntries(entries: [..] const ZipFixtureEntry)->Array!{u8}
{
    var writer: ZipFixtureWriter
    for ref entry in entries
    {
        writer.add(entry.name, entry.plain.toSlice(), entry.packed.toSlice(), entry.method, entry.creator, entry.attributes)
    }

    return writer.finish()
}
