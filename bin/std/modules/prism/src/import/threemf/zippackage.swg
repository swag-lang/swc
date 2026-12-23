#global namespace ThreeMf

using Core, Core.Math

private const EndSignature          = 0x06054B50_u32
private const End64LocatorSignature = 0x07064B50_u32
private const End64Signature        = 0x06064B50_u32
private const DirectorySignature    = 0x02014B50_u32
private const LocalSignature        = 0x04034B50_u32
private const EndBytes              = 22_u64
private const End64LocatorBytes     = 20_u64
private const End64Bytes            = 56_u64
private const DirectoryBytes        = 46_u64
private const LocalBytes            = 30_u64
private const Zip64ExtraId          = 1_u16
private const FlagEncrypted         = 1_u16
private const MethodStored          = 0_u16
private const MethodDeflate         = 8_u16

// Deflate cannot expand its input further, so a larger declared size is false.
private const MaxDeflateRatio = 1032_u64

// Parts in one package. Each costs an index entry far larger than its directory record.
private const MaxParts = 65536_u64

// One file stored in a package, as the central directory describes it.
private struct Part
{
    name:        string     // Name as written, borrowed from the package bytes.
    packedSize:  u64
    size:        u64
    localOffset: u64
    crc:         u32
    flags:       u16
    method:      u16
}

// Reads the parts of a ZIP package held in memory, such as an Open Packaging Conventions document.
//
// Opening reads the central directory only. A part is unpacked on demand by
// [[Prism.ThreeMf.ZipPackage.read]], and nothing is ever written to disk, so a part name cannot
// reach a file outside the package. Part names are compared without ASCII case, as the packaging
// conventions require, and two parts of the same name are refused.
//
// The package borrows the bytes it was opened from.
struct ZipPackage
{
    private
    {
        bytes: [..] const u8 = ""
        parts: Array!{Part}
        names: HashTable!{String, u32}
    }
}

func nameKey(name: string)->String
{
    var result = String.from(name)
    result.makeLower(.Latin1)
    return result
}

// Location of the central directory and its number of records.
private struct Directory
{
    offset: u64
    size:   u64
    count:  u64
}

// Finds the end record, the last one whose comment ends exactly with the file.
private func findEndRecord(bytes: [..] const u8)->u64 fail
{
    if bytes.count >= EndBytes
    {
        let last = bytes.count - EndBytes
        for commentSize in Math.min(last, cast(u64, Swag.U16.Max)) + 1
        {
            let at = last - commentSize
            if readLittleEndian!{u32}(bytes, at) == EndSignature and readLittleEndian!{u16}(bytes, at + 20) == commentSize
            {
                return at
            }
        }
    }

    fail invalidError("ZIP package has no end of central directory record")
}

private func readDirectory(bytes: [..] const u8)->Directory fail
{
    let end = try findEndRecord(bytes)
    var result: #returntype
    result.count  = readLittleEndian!{u16}(bytes, end + 10)
    result.size   = readLittleEndian!{u32}(bytes, end + 12)
    result.offset = readLittleEndian!{u32}(bytes, end + 16)

    var disks    = cast(u32, readLittleEndian!{u16}(bytes, end + 4)) | readLittleEndian!{u16}(bytes, end + 6)
    var limit    = end
    let extended = result.count == Swag.U16.Max or result.size == Swag.U32.Max or result.offset == Swag.U32.Max
    if extended and
       end >= End64LocatorBytes and
       readLittleEndian!{u32}(bytes, end - End64LocatorBytes) == End64LocatorSignature
    {
        let record = readLittleEndian!{u64}(bytes, end - End64LocatorBytes + 8)
        limit = end - End64LocatorBytes
        if limit < End64Bytes or
           record > limit - End64Bytes or
           readLittleEndian!{u32}(bytes, record) != End64Signature
        {
            fail invalidError("ZIP64 locator does not lead to an end of central directory record")
        }

        disks         = readLittleEndian!{u32}(bytes, record + 16) | readLittleEndian!{u32}(bytes, record + 20)
        result.count  = readLittleEndian!{u64}(bytes, record + 32)
        result.size   = readLittleEndian!{u64}(bytes, record + 40)
        result.offset = readLittleEndian!{u64}(bytes, record + 48)
        limit         = record
    }

    if disks != 0
    {
        fail unsupportedError("ZIP package is split over several disks")
    }

    if result.offset > limit or result.size > limit - result.offset
    {
        fail invalidError("ZIP central directory lies outside the package")
    }

    if result.count > MaxParts
    {
        fail limitError("ZIP package exceeds the limit of % parts", MaxParts)
    }

    return result
}

// Replaces the sizes and the offset that overflow 32 bits by those of the ZIP64 extra field.
private func applyZip64(part: *Part, extra: [..] const u8) fail
{
    if part.size != Swag.U32.Max and
       part.packedSize != Swag.U32.Max and
       part.localOffset != Swag.U32.Max
    {
        return
    }

    var at = 0_u64
    while extra.count - at >= 4
    {
        let id   = readLittleEndian!{u16}(extra, at)
        let size = cast(u64, readLittleEndian!{u16}(extra, at + 2))
        at += 4
        if size > extra.count - at
        {
            break
        }

        if id != Zip64ExtraId
        {
            at += size
            continue
        }

        // Only the values that overflow are present, always in this order.
        let end = at + size
        for value in [ref part.size, ref part.packedSize, ref part.localOffset] where deref value == Swag.U32.Max
        {
            if end - at < 8
            {
                fail invalidError("ZIP64 field of part \"%\" is truncated", part.name)
            }

            deref value = readLittleEndian!{u64}(extra, at)
            at += 8
        }

        return
    }
}

impl ZipPackage
{
    // Reads the directory of the package held in `bytes`, which must outlive the result.
    //
    // Accepts ZIP64 packages, and those written as a stream, whose sizes follow the data. Fails
    // when the directory is malformed, spans several disks, names a part twice or lists more
    // than 65536 parts.
    func open(bytes: [..] const u8)->ZipPackage fail
    {
        let directory = try readDirectory(bytes)
        var result: #returntype
        result.bytes = bytes

        let end = directory.offset + directory.size
        var at  = directory.offset
        for directory.count
        {
            if end - at < DirectoryBytes or readLittleEndian!{u32}(bytes, at) != DirectorySignature
            {
                fail invalidError("ZIP central directory has a malformed record")
            }

            let nameEnd    = at + DirectoryBytes + readLittleEndian!{u16}(bytes, at + 28)
            let extraEnd   = nameEnd + readLittleEndian!{u16}(bytes, at + 30)
            let commentEnd = extraEnd + readLittleEndian!{u16}(bytes, at + 32)
            if commentEnd > end
            {
                fail invalidError("ZIP central directory has a truncated record")
            }

            with var part: Part
            {
                .name        = cast(string, bytes[at + DirectoryBytes until nameEnd])
                .flags       = readLittleEndian!{u16}(bytes, at + 8)
                .method      = readLittleEndian!{u16}(bytes, at + 10)
                .crc         = readLittleEndian!{u32}(bytes, at + 16)
                .packedSize  = readLittleEndian!{u32}(bytes, at + 20)
                .size        = readLittleEndian!{u32}(bytes, at + 24)
                .localOffset = readLittleEndian!{u32}(bytes, at + 42)
            }

            try applyZip64(ref part, bytes[nameEnd until extraEnd])
            at = commentEnd

            // A name ending with a slash only records a directory.
            if part.name.count == 0 or part.name[part.name.count - 1] == '/'
            {
                continue
            }

            let key = nameKey(part.name)
            if result.names.contains(key)
            {
                fail invalidError("ZIP package names the part \"%\" twice", part.name)
            }

            result.names.add(key, cast(u32, result.parts.count))
            result.parts.add(part)
        }

        return result
    }

    // Unpacks the part `name`, and takes its size from `budget`.
    //
    // Fails when the part is absent, encrypted, compressed by another method than Deflate,
    // larger than `budget`, or when its data does not match its declared size and checksum.
    // The declared size bounds the memory used.
    mtd const read(name: string, budget: *u64)->Array!{u8} fail
    {
        let found = .names.tryFind(nameKey(name))
        if not found
        {
            fail invalidError("ZIP package has no part \"%\"", name)
        }

        let part = .parts[found.value]
        if part.flags & FlagEncrypted
        {
            fail unsupportedError("ZIP part \"%\" is encrypted", name)
        }

        if part.method != MethodStored and part.method != MethodDeflate
        {
            fail unsupportedError("ZIP part \"%\" uses the compression method %, neither stored nor Deflate", name, part.method)
        }

        if part.size > deref budget
        {
            fail limitError("ZIP part \"%\" unpacks to % bytes and exceeds the % bytes left to read", name, part.size, deref budget)
        }

        let packed         = try .packedBytes(ref part)
        let isSizePossible = part.method == MethodStored ? part.size == packed.count : part.size / MaxDeflateRatio <= packed.count
        if not isSizePossible
        {
            fail invalidError("ZIP part \"%\" declares % bytes, which its % packed bytes cannot give", name, part.size, packed.count)
        }

        var result: #returntype
        result.reserve(part.size)
        if part.method == MethodStored
        {
            result.add(packed)
        }
        else
        {
            var inflater: Compress.Inflate
            catch inflater.decompress(ref result, packed, maxOutputSize: part.size) as e
            {
                fail invalidError("ZIP part \"%\" cannot be unpacked: %", name, Errors.message(e))
            }
        }

        if result.count != part.size
        {
            fail invalidError("ZIP part \"%\" unpacks to % bytes instead of %", name, result.count, part.size)
        }

        if Hash.Crc32.compute(result.toSlice()) != part.crc
        {
            fail invalidError("ZIP part \"%\" does not match its checksum", name)
        }

        deref budget -= part.size
        return result
    }

    // Returns the packed bytes of `part`, which follow its local header.
    private mtd const packedBytes(part: *const Part)->[..] const u8 fail
    {
        if part.localOffset > .bytes.count or
           .bytes.count - part.localOffset < LocalBytes or
           readLittleEndian!{u32}(.bytes, part.localOffset) != LocalSignature
        {
            fail invalidError("ZIP part \"%\" has no local header", part.name)
        }

        let name  = part.localOffset + LocalBytes
        let start = name + readLittleEndian!{u16}(.bytes, part.localOffset + 26) + readLittleEndian!{u16}(.bytes, part.localOffset + 28)
        if start > .bytes.count or part.packedSize > .bytes.count - start
        {
            fail invalidError("ZIP part \"%\" extends outside the package", part.name)
        }

        // A directory that renames a stored part would show another package to other readers.
        let nameSize = cast(u64, readLittleEndian!{u16}(.bytes, part.localOffset + 26))
        if cast(string, .bytes[name until name + nameSize]) != part.name
        {
            fail invalidError("ZIP part \"%\" has another name in its local header", part.name)
        }

        return .bytes[start until start + part.packedSize]
    }
}
