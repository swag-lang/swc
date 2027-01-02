#global namespace Compress.Zip
#global public
#global #[Swag.StrictSafety]

using Core.Errors, Swag

// Fills `buffer` with the bytes of an archive starting at `offset`, and returns false when the
// archive does not hold that whole range.
alias ReadAt = func||(offset: u64, buffer: [..] u8)->bool fail

// Largest distance from the end of an archive at which its end record can start.
const EndSearch = 0xFFFF + 22_u64

// General-purpose flags of an entry.
const FlagEncrypted  = 1_u16
const FlagDescriptor = 1_u16 << 3      // The sizes and the checksum follow the payload.
const FlagUtf8       = 1_u16 << 11     // The name and the comment are UTF-8.

const MethodStored  = 0_u16      // The payload is the content.
const MethodDeflate = 8_u16      // The payload is a raw Deflate stream.
const MethodBzip2   = 12_u16     // The payload is a bzip2 stream.
const MethodLzma    = 14_u16     // The payload is the properties of an LZMA stream, then the stream.
const MethodZstd    = 93_u16     // The payload is a Zstandard frame.
const MethodXz      = 95_u16     // The payload is an xz stream.

// Where the central directory of an archive lies, as its end records describe it.
//
// The values come from the archive: check them against its size and your own limits before use.
struct Directory
{
    public
    {
        offset:        u64     // First byte of the central directory, `prefix` included.
        size:          u64     // Bytes of the central directory.
        count:         u64     // Entries it lists.
        end:           u64     // Offset of the first end record, which the directory precedes.
        commentOffset: u64     // Offset of the archive comment.
        commentLength: u64     // Bytes of the archive comment.
        prefix:        u64     // Bytes before the archive, such as a program that unpacks it, when its offsets leave them out.
    }
}

// One record of the central directory.
struct Entry
{
    public
    {
        name:               [..] const u8 = ""     // Stored name, borrowed from the directory bytes. See [[Core.Compress.Zip.decodeText]].
        nameDigest:         Hash.Sha256.Digest     // Digest of the stored name, which the local header must repeat.
        compressedSize:     u64                    // Bytes of the payload.
        uncompressedSize:   u64                    // Declared bytes once unpacked.
        localOffset:        u64                    // Offset of the local header.
        crc32:              u32                    // CRC-32 of the unpacked bytes.
        externalAttributes: u32                    // Host attributes, whose meaning depends on `creator`.
        flags:              u16                    // General-purpose flags.
        method:             u16                    // Compression method.
        dosTime:            u16                    // MS-DOS time, see [[Core.Compress.Zip.dosDateTime]].
        dosDate:            u16                    // MS-DOS date.
        utcModified:        Time.DateTime          // Modification in UTC from the extended timestamp field. Zero when none reads.
        creator:            u8                     // Host system that wrote the entry: 3 Unix, 19 macOS, 0 MS-DOS.
        sizes64:            bool                   // A size saturated its 32-bit field.
        directoryOffset:    u64                    // Start of the central directory, which payloads precede.
    }
}

// Decodes a stored name or comment: as UTF-8 when `utf8` is set and the bytes are valid, as
// code page 437 otherwise.
func decodeText(bytes: [..] const u8, utf8: bool)->String
{
    if not bytes.count
    {
        return {}
    }

    if utf8 and Utf8.isValid(bytes)
    {
        return cast(string, bytes)
    }

    var result: #returntype
    result.reserve(bytes.count)
    for value in bytes
    {
        if value < 0x80
        {
            result += value
        }
        else
        {
            result += Cp437High[value - 0x80]
        }
    }

    return result
}

// Decodes the MS-DOS time and date of an entry. An impossible date reads as none.
func dosDateTime(time, date: u16)->Time.DateTime
{
    var result: #returntype
    result.year   = 1980 + (date >> 9)
    result.month  = (date >> 5) & 0xF
    result.day    = date & 0x1F
    result.hour   = Math.min(time >> 11, 23)
    result.minute = Math.min((time >> 5) & 0x3F, 59)
    result.second = Math.min((time & 0x1F) * 2, 59)
    return result.isValid() ? result : {}
}

// Locates the central directory of an archive of `fileSize` bytes.
//
// `tail` holds the last bytes of the archive, at least [[Core.Compress.Zip.EndSearch]] of them or
// the whole archive. `read` reaches the ZIP64 records, which can lie before the tail. The end
// record must close the archive exactly, and multi-disk archives fail.
//
// An archive appended to other bytes can keep offsets that count from its own start. The directory is then the
// one that ends where the end records start, and `prefix` tells what to add to the offsets of its entries.
func findDirectory(tail: [..] const u8, fileSize: u64, read: ReadAt)->Directory fail
{
    if tail.count < 22
    {
        fail ZipError.from(.TooShort)
    }

    let tailOffset = fileSize - tail.count

    // The last record whose comment ends exactly with the archive is the end record.
    var endAt = Swag.U64.Max
    for scan in reversed(tail.count - 21)
    {
        if try readU32(tail, scan) == EndSignature and scan + 22 + (try readU16(tail, scan + 20)) == tail.count
        {
            endAt = scan
            break
        }
    }

    if endAt == Swag.U64.Max
    {
        fail ZipError.from(.EndMissing)
    }

    if (try readU16(tail, endAt + 4)) or
       (try readU16(tail, endAt + 6)) or
       (try readU16(tail, endAt + 8)) != (try readU16(tail, endAt + 10))
    {
        fail ZipError.from(.MultiDisk)
    }

    var result: #returntype
    result.count         = try readU16(tail, endAt + 10)
    result.size          = try readU32(tail, endAt + 12)
    result.offset        = try readU32(tail, endAt + 16)
    result.end           = tailOffset + endAt
    result.commentOffset = result.end + 22
    result.commentLength = try readU16(tail, endAt + 20)

    let offsetsSaturated = result.size == Value32Overflow or result.offset == Value32Overflow
    if not offsetsSaturated and result.count != Value16Overflow
    {
        try findPrefix(ref result, read)
        return result
    }

    var locator: [20] u8
    if result.end < 20 or
       not (try read(result.end - 20, locator)) or
       try readU32(locator, 0) != Zip64LocatorSignature
    {
        // An archive can hold exactly 65535 entries without any ZIP64 record.
        if offsetsSaturated
        {
            fail ZipError.from(.Zip64Locator)
        }

        try findPrefix(ref result, read)
        return result
    }

    if (try readU32(locator, 4)) or (try readU32(locator, 16)) != 1
    {
        fail ZipError.from(.Zip64MultiDisk)
    }

    var recordOffset = try readU64(locator, 8)
    var record: [56] u8
    if recordOffset > fileSize or 56 > fileSize - recordOffset or not (try read(recordOffset, record))
    {
        fail ZipError.from(.Zip64EndOutside)
    }

    // The record stands right before its locator, where a prefix moved it too.
    if try readU32(record, 0) != Zip64EndSignature and result.end >= 20 + 56
    {
        recordOffset = result.end - 20 - 56
        if not (try read(recordOffset, record))
        {
            fail ZipError.from(.Zip64EndOutside)
        }
    }

    if try readU32(record, 0) != Zip64EndSignature
    {
        fail ZipError.from(.Zip64EndSignature)
    }

    if (try readU32(record, 16)) or
       (try readU32(record, 20)) or
       (try readU64(record, 24)) != (try readU64(record, 32))
    {
        fail ZipError.from(.Zip64MultiDisk)
    }

    result.count  = try readU64(record, 32)
    result.size   = try readU64(record, 40)
    result.offset = try readU64(record, 48)
    result.end    = recordOffset
    try findPrefix(ref result, read)
    return result
}

// Moves `directory` to the place right before its end record, when it is there and not where it is stated.
private func findPrefix(directory: *Directory, read: ReadAt) fail
{
    func isDirectory(offset: u64, read: ReadAt)->bool fail
    {
        var signature: [4] u8
        return (try read(offset, signature)) and try readU32(signature, 0) == DirectorySignature
    }

    if not directory.count or
       directory.offset > directory.end or
       directory.size >= directory.end - directory.offset or
       try isDirectory(directory.offset, read)
    {
        return
    }

    let found = directory.end - directory.size
    if try isDirectory(found, read)
    {
        directory.prefix = found - directory.offset
        directory.offset = found
    }
}

// Decodes the record at `at` of the central directory held in `data`, and returns its length.
//
// The name of the entry borrows `data`. `directoryOffset` and `prefix` are those of the
// [[Core.Compress.Zip.Directory]].
func readEntry(data: [..] const u8, at: u64, directoryOffset: u64, prefix = 0_u64)->struct {entry: Entry, length: u64} fail
{
    var result: #returntype
    if at > data.count or 46 > data.count - at
    {
        fail ZipError.from(.DirectoryTruncated)
    }

    if try readU32(data, at) != DirectorySignature
    {
        fail ZipError.from(.EntrySignature)
    }

    let nameLength    = cast(u64, try readU16(data, at + 28))
    let extraLength   = cast(u64, try readU16(data, at + 30))
    let commentLength = cast(u64, try readU16(data, at + 32))
    result.length = 46 + nameLength + extraLength + commentLength
    if result.length > data.count - at
    {
        fail ZipError.from(.EntryOverflow)
    }

    let entry = ref result.entry
    with entry
    {
        .creator            = data[at + 5]
        .flags              = try readU16(data, at + 8)
        .method             = try readU16(data, at + 10)
        .dosTime            = try readU16(data, at + 12)
        .dosDate            = try readU16(data, at + 14)
        .crc32              = try readU32(data, at + 16)
        .compressedSize     = try readU32(data, at + 20)
        .uncompressedSize   = try readU32(data, at + 24)
        .externalAttributes = try readU32(data, at + 38)
        .localOffset        = try readU32(data, at + 42)
        .directoryOffset    = directoryOffset
    }

    var disk = cast(u64, try readU16(data, at + 34))
    entry.name    = data[at + 46 until at + 46 + nameLength]
    entry.sizes64 = entry.uncompressedSize == Value32Overflow or entry.compressedSize == Value32Overflow
    try applyZip64(data[at + 46 + nameLength until at + 46 + nameLength + extraLength], entry, ref disk)
    if disk
    {
        fail ZipError.from(.MultiDiskEntry)
    }

    if entry.localOffset > Swag.U64.Max - prefix
    {
        fail ZipError.from(.LocalOutside)
    }

    entry.localOffset += prefix
    entry.utcModified  = extendedModified(data[at + 46 + nameLength until at + 46 + nameLength + extraLength])

    entry.nameDigest = Hash.Sha256.compute(entry.name)
    return result
}

// Copies only complete ranges from the borrowed archive.
internal func readMemoryRange(bytes: [..] const u8, offset: u64, buffer: [..] u8)->bool
{
    if offset > bytes.count or buffer.count > bytes.count - offset
    {
        return false
    }

    Slice.copy(buffer, bytes[offset until offset + buffer.count])
    return true
}
