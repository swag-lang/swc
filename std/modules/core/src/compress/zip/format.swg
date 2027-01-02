#global namespace Compress.Zip
#global #[Swag.StrictSafety]

using Core.Errors

// Record signatures and the little-endian readers of the ZIP format.

const LocalSignature        = 0x04034B50_u32
const DirectorySignature    = 0x02014B50_u32
const DescriptorSignature   = 0x08074B50_u32
const EndSignature          = 0x06054B50_u32
const Zip64EndSignature     = 0x06064B50_u32
const Zip64LocatorSignature = 0x07064B50_u32

// A size, offset or count saturated at its field's maximum is stored in the ZIP64 records.
const Value32Overflow = 0xFFFF_FFFF_u64
const Value16Overflow = 0xFFFF_u64

// The upper half of code page 437, the encoding of names stored without the UTF-8 flag.
const Cp437High: [128] rune = [
    0x00C7, 0x00FC, 0x00E9, 0x00E2, 0x00E4, 0x00E0, 0x00E5, 0x00E7, 0x00EA, 0x00EB, 0x00E8, 0x00EF, 0x00EE, 0x00EC, 0x00C4, 0x00C5,
    0x00C9, 0x00E6, 0x00C6, 0x00F4, 0x00F6, 0x00F2, 0x00FB, 0x00F9, 0x00FF, 0x00D6, 0x00DC, 0x00A2, 0x00A3, 0x00A5, 0x20A7, 0x0192,
    0x00E1, 0x00ED, 0x00F3, 0x00FA, 0x00F1, 0x00D1, 0x00AA, 0x00BA, 0x00BF, 0x2310, 0x00AC, 0x00BD, 0x00BC, 0x00A1, 0x00AB, 0x00BB,
    0x2591, 0x2592, 0x2593, 0x2502, 0x2524, 0x2561, 0x2562, 0x2556, 0x2555, 0x2563, 0x2551, 0x2557, 0x255D, 0x255C, 0x255B, 0x2510,
    0x2514, 0x2534, 0x252C, 0x251C, 0x2500, 0x253C, 0x255E, 0x255F, 0x255A, 0x2554, 0x2569, 0x2566, 0x2560, 0x2550, 0x256C, 0x2567,
    0x2568, 0x2564, 0x2565, 0x2559, 0x2558, 0x2552, 0x2553, 0x256B, 0x256A, 0x2518, 0x250C, 0x2588, 0x2584, 0x258C, 0x2590, 0x2580,
    0x03B1, 0x00DF, 0x0393, 0x03C0, 0x03A3, 0x03C3, 0x00B5, 0x03C4, 0x03A6, 0x0398, 0x03A9, 0x03B4, 0x221E, 0x03C6, 0x03B5, 0x2229,
    0x2261, 0x00B1, 0x2265, 0x2264, 0x2320, 0x2321, 0x00F7, 0x2248, 0x00B0, 0x2219, 0x00B7, 0x221A, 0x207F, 0x00B2, 0x25A0, 0x00A0]

func readU16(bytes: [..] const u8, at: u64)->u16 fail
{
    if at > bytes.count or 2 > bytes.count - at
    {
        fail ZipError.from(.ShortField16)
    }

    return Math.make16(bytes[at + 1], bytes[at])
}

func readU32(bytes: [..] const u8, at: u64)->u32 fail
{
    if at > bytes.count or 4 > bytes.count - at
    {
        fail ZipError.from(.ShortField32)
    }

    return Math.make32(bytes[at + 3], bytes[at + 2], bytes[at + 1], bytes[at])
}

func readU64(bytes: [..] const u8, at: u64)->u64 fail
{
    let low = try readU32(bytes, at)
    return Math.make64(try readU32(bytes, at + 4), low)
}

// Returns the ZIP64 field of an extra area, or an empty slice.
func zip64Extra(extra: [..] const u8)->[..] const u8 fail
{
    var at: u64
    while at + 4 <= extra.count
    {
        let kind   = try readU16(extra, at)
        let length = cast(u64, try readU16(extra, at + 2))
        at += 4
        if length > extra.count - at
        {
            fail ZipError.from(.ExtraField)
        }

        if kind == 1
        {
            return extra[at until at + length]
        }

        at += length
    }

    return extra[until 0]
}

// Reads the modification time of the extended timestamp field, 0x5455: a byte of flags, whose
// bit 0 announces it, then the signed Unix seconds. An absent or malformed field reads as none,
// because the MS-DOS fields remain.
func extendedModified(extra: [..] const u8)->Time.DateTime
{
    var at: u64
    while at <= extra.count and 4 <= extra.count - at
    {
        let kind   = Math.make16(extra[at + 1], extra[at])
        let length = cast(u64, Math.make16(extra[at + 3], extra[at + 2]))
        at += 4
        if length > extra.count - at
        {
            break
        }

        if kind == 0x5455
        {
            if length < 5 or not (extra[at] & 1)
            {
                break
            }

            let seconds = cast(s32, Math.make32(extra[at + 4], extra[at + 3], extra[at + 2], extra[at + 1]))
            let epoch   = Time.Timestamp.fromDateTime({1970, 1, 1})
            let ticks   = cast(s64, epoch.ticks) + cast(s64, seconds) * cast(s64, Time.TicksPerSecond)
            return Time.Timestamp.fromTicks(cast(u64, ticks)).toDateTime()
        }

        at += length
    }

    return {}
}

// Replaces each saturated directory field with its required ZIP64 value, stored in this order.
func applyZip64(extra: [..] const u8, entry: *Entry, disk: *u64) fail
{
    let wide = try zip64Extra(extra)
    var at: u64
    if entry.uncompressedSize == Value32Overflow
    {
        if wide.count - at < 8
        {
            fail ZipError.from(.Zip64Uncompressed)
        }

        entry.uncompressedSize = try readU64(wide, at)
        at += 8
    }

    if entry.compressedSize == Value32Overflow
    {
        if wide.count - at < 8
        {
            fail ZipError.from(.Zip64Compressed)
        }

        entry.compressedSize = try readU64(wide, at)
        at += 8
    }

    if entry.localOffset == Value32Overflow
    {
        if wide.count - at < 8
        {
            fail ZipError.from(.Zip64Offset)
        }

        entry.localOffset = try readU64(wide, at)
        at += 8
    }

    if deref disk == Value16Overflow
    {
        if wide.count - at < 4
        {
            fail ZipError.from(.Zip64Disk)
        }

        deref disk = try readU32(wide, at)
    }
}

// A local header written before its payload leaves zero where the descriptor will say.
func matchesDirectory(local, central: u64, descriptor: bool)->bool => local == central or (descriptor and local == 0)

func validateLocalSizes(header, extra: [..] const u8, entry: *const Entry, descriptor: bool)->bool fail
{
    let packed  = cast(u64, try readU32(header, 18))
    let plain   = cast(u64, try readU32(header, 22))
    let wide    = try zip64Extra(extra)
    let sizes64 = packed == Value32Overflow or plain == Value32Overflow or (descriptor and wide.count >= 16)
    if (packed != Value32Overflow and not matchesDirectory(packed, entry.compressedSize, descriptor)) or
       (plain != Value32Overflow and not matchesDirectory(plain, entry.uncompressedSize, descriptor))
    {
        fail ZipError.from(.LocalSizes)
    }

    if sizes64
    {
        if wide.count < 16
        {
            fail ZipError.from(.LocalZip64Sizes)
        }

        if not matchesDirectory(try readU64(wide, 0), entry.uncompressedSize, descriptor) or
           not matchesDirectory(try readU64(wide, 8), entry.compressedSize, descriptor)
        {
            fail ZipError.from(.LocalSizes)
        }
    }

    return sizes64
}

func validateDescriptor(read: ReadAt, entry: *const Entry, at, limit: u64, sizes64: bool) fail
{
    var buffer: [24] u8
    let size  = sizes64 ? 20_u64 : 12_u64
    let bytes = buffer[until Math.min(limit - at, size + 4)]
    if bytes.count < size or not (try read(at, bytes))
    {
        fail ZipError.from(.DescriptorTruncated)
    }

    // The first word can be the checksum of an unsigned descriptor, even when it equals the signature.
    if try descriptorMatches(bytes[until size], entry, sizes64)
    {
        return
    }

    if (try readU32(bytes, 0)) == DescriptorSignature
    {
        if bytes.count < size + 4
        {
            fail ZipError.from(.DescriptorTruncated)
        }

        if try descriptorMatches(bytes[4 to], entry, sizes64)
        {
            return
        }
    }

    fail ZipError.from(.DescriptorMismatch)
}

func descriptorMatches(bytes: [..] const u8, entry: *const Entry, sizes64: bool)->bool fail
{
    if (try readU32(bytes, 0)) != entry.crc32
    {
        return false
    }

    let packed = sizes64 ? (try readU64(bytes, 4)) : cast(u64, try readU32(bytes, 4))
    let plain  = sizes64 ? (try readU64(bytes, 12)) : cast(u64, try readU32(bytes, 8))
    return packed == entry.compressedSize and plain == entry.uncompressedSize
}
