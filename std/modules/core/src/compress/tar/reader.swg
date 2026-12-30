#global namespace Compress.Tar
#global public
#global #[Swag.StrictSafety]

using Core.Errors

// Why a TAR archive cannot be read.
enum Fault
{
    Number             // A header number is malformed, negative, or exceeds 64 bits.
    Checksum           // A header checksum does not match.
    Path               // A path is not valid UTF-8.
    Extended           // An extended header is malformed or too large.
    Type               // The entry type is not supported.
    PayloadOutside     // A payload lies outside the archive.
    LinkLimit          // A link target exceeds [[Core.Compress.Tar.MaxLinkBytes]].
    LinkPayload        // A link declares a file payload.
}

// The failure of the TAR reader.
//
// `fault` lets a consumer report the cause in its own words, or in another language.
struct TarError
{
    public
    {
        using base: Swag.BaseError     // Error state.
        fault:      Fault     // Cause of the failure.
        type:       u8        // Entry type of the header, for [[Core.Compress.Tar.Fault.Type]].
    }
}

impl TarError
{
    // Whether the archive is well formed but uses a feature the reader does not handle.
    mtd const isUnsupported()->bool => .fault == .Type or .fault == .LinkLimit

    // Builds the error of `fault` with its default message.
    func from(fault: Fault, type: u8 = 0)->TarError
    {
        var result = TarError{{faultMessage(fault)}, fault, type}
        if fault == .Type
        {
            result.message = Errors.mkString(Format.toString("TAR entry type % is not supported", type))
        }

        return result
    }
}

private func faultMessage(fault: Fault)->string
{
    switch fault
    {
    case .Number:         return "TAR header contains an invalid or unsupported number"
    case .Checksum:       return "TAR header checksum does not match"
    case .Path:           return "TAR path is not valid UTF-8"
    case .Extended:       return "TAR extended header is invalid or exceeds the supported limit"
    case .Type:           return "TAR entry type is not supported"
    case .PayloadOutside: return "TAR entry payload lies outside the file"
    case .LinkLimit:      return "TAR link metadata exceeds the supported size"
    case .LinkPayload:    return "a TAR link declares a file payload"
    }
}

// Types that GNU gives to a header whose payload is the path or the link target of the next member.
private const LongNameType = cast(u8, 'L')
private const LongLinkType = cast(u8, 'K')

private const SparseType     = cast(u8, 'S')
private const ContiguousType = cast(u8, '7')     // An ordinary file on nearly every system.

const BlockSize        = 512_u64
const MaxLinkBytes     = 32 * 1024_u64       // Largest accepted link target.
const MaxExtendedBytes = 1024 * 1024_u64     // Largest accepted extended header.

// What a TAR entry stands for. A link never carries a file payload.
enum EntryKind
{
    File
    Directory
    HardLink
    SymbolicLink
}

// One member of a TAR archive.
struct Entry
{
    public
    {
        path:       String        // Path as stored. It is not a safe file system path.
        linkTarget: String        // Target of a hard or symbolic link.
        kind:       EntryKind     // What the member stands for.
        size:       u64           // Payload bytes, zero for a directory or a link.
        offset:     u64           // Offset of the header block.
        dataOffset: u64           // Offset of the payload.
        mode:       u16           // POSIX mode, when `hasMode` is set.
        hasMode:    bool
        modified:   Time.DateTime     // Local modification time, or zero when unavailable.
    }
}

// Walks the members of a TAR archive held in memory: Version 7, ustar, POSIX PAX records, and the long names
// and large numbers of GNU. Sparse files, whose payload leaves holes out, are not supported.
//
// The reader borrows the archive bytes. Payloads are not copied: read `bytes[entry.dataOffset]`
// for `entry.size` bytes. Compressed archives are decompressed by the caller.
//
// ```swag
// var reader = Compress.Tar.Reader.create(bytes)
// var entry: Compress.Tar.Entry
// while try reader.next(ref entry)
// {
//     Console.println(entry.path, " ", entry.size)
// }
//
// if not reader.isTerminated()
// {
//     Console.println("truncated archive")
// }
// ```
struct Reader
{
    private
    {
        bytes:       [..] const u8 = ""
        at:          u64
        zeroHeaders: u8
        archive:     Overrides     // Records that apply to every following member.
        pending:     Overrides
    }
}

private struct Overrides
{
    path:        String
    linkPath:    String
    size:        u64
    hasPath:     bool
    hasLinkPath: bool
    hasSize:     bool
    modified:    Time.DateTime
    hasModified: bool
    isSparse:    bool     // The payload starts with a map of the holes that it leaves out.
}

impl Overrides
{
    // Takes the values that `found` has, and keeps the others.
    private mtd take(found: #move Overrides)
        where ends me
    {
        if found.hasModified
        {
            .modified    = found.modified
            .hasModified = true
        }

        if found.hasPath
        {
            .path    = #move found.path
            .hasPath = true
        }

        if found.hasLinkPath
        {
            .linkPath    = #move found.linkPath
            .hasLinkPath = true
        }

        if found.hasSize
        {
            .size    = found.size
            .hasSize = true
        }

        .isSparse = .isSparse or found.isSparse
    }
}

impl Reader
{
    // Starts a walk over `bytes`, which must outlive the reader.
    func create(bytes: [..] const u8)->Reader
    {
        var result: #returntype
        result.bytes = bytes
        return result
    }

    // Whether the walk ended on the two zero blocks that close an archive.
    mtd const isTerminated()->bool => .zeroHeaders >= 2

    // Fills `entry` with the next member, or returns false at the end of the archive.
    mtd next(entry: *Entry)->bool fail
        where ends me
        where ends entry
    {
        let fileSize = .bytes.count
        while .zeroHeaders < 2 and .at <= fileSize and BlockSize <= fileSize - .at
        {
            let header  = .bytes[.at until .at + BlockSize]
            var allZero = true
            for byte in header where byte
            {
                allZero = false
                break
            }

            if allZero
            {
                .zeroHeaders += 1
                .at += BlockSize
                continue
            }

            .zeroHeaders = 0
            if not try hasValidChecksum(header)
            {
                fail TarError.from(.Checksum)
            }

            let headerSize = try number(header[124 until 136])
            let dataAt     = .at + BlockSize
            let padded     = try paddedSize(headerSize, fileSize - dataAt)

            let type = header[156]
            switch type
            {
            case 'x', 'g', LongNameType, LongLinkType:
                if headerSize > MaxExtendedBytes
                {
                    fail TarError.from(.Extended)
                }

                try .applyExtended(.bytes[dataAt until dataAt + headerSize], type)
                .at = dataAt + padded

            case 0, '0', '1', '2', '5', ContiguousType:
                deref entry = try .readMember(headerSize)
                return true

            default:
                fail TarError.from(.Type, type)
            }
        }

        return false
    }

    // Returns the member whose header starts at the current place, and goes past it.
    private mtd readMember(headerSize: u64)->Entry fail
        where ends .pending
    {
        let header       = .bytes[.at until .at + BlockSize]
        let name         = field(header[0 until 100])
        var path: String = name

        // Only a POSIX header has a path prefix: GNU and Version 7 headers give these bytes other uses.
        if Slice.equals(header[257 until 263], cast([..] const u8, "ustar\0"))
        {
            let prefix = field(header[345 until 500])
            if prefix.count
            {
                path = Format.toString("%/%", prefix, name)
            }
        }

        // A name that another header replaces can be cut inside a character.
        if .pending.hasPath
        {
            path = .pending.path.toString()
        }
        else if .archive.hasPath
        {
            path = .archive.path.toString()
        }
        else if not Utf8.isValid(path.toSlice())
        {
            fail TarError.from(.Path)
        }

        if .pending.isSparse
        {
            fail TarError.from(.Type, SparseType)
        }

        let type   = header[156]
        let isLink = type == '1' or type == '2'
        var size   = .pending.hasSize ? .pending.size : .archive.hasSize ? .archive.size : headerSize
        var target: String
        if isLink
        {
            if headerSize or size
            {
                fail TarError.from(.LinkPayload)
            }

            target = .pending.hasLinkPath ? .pending.linkPath.toString() : .archive.linkPath.toString()
            if target.isEmpty()
            {
                target = Zip.decodeText(cast([..] const u8, field(header[157 until 257])), utf8: true)
            }
        }

        var entry: #returntype
        readMode(header[100 until 108], ref entry)
        entry.modified = .pending.hasModified ? .pending.modified :
                         .archive.hasModified ? .archive.modified : headerTime(header[136 until 148])
        .pending = {}
        if type == '5'
        {
            size = 0
        }

        let dataAt = .at + BlockSize
        if size > .bytes.count - dataAt
        {
            fail TarError.from(.PayloadOutside)
        }

        let padded = try paddedSize(size, .bytes.count - dataAt)
        entry.offset     = .at
        entry.dataOffset = dataAt
        entry.size       = size
        entry.kind       = type == '1' ? EntryKind.HardLink :
                           type == '2' ? EntryKind.SymbolicLink :
                           type == '5' or Utf8.endsWith(path, "/") ? EntryKind.Directory : EntryKind.File
        entry.path       = #move path
        entry.linkTarget = #move target

        .at = dataAt + padded
        return entry
    }

    // Applies one header of `type` that describes others: the next member, or all the following ones.
    private mtd applyExtended(bytes: [..] const u8, type: u8) fail
        where ends .archive
        where ends .pending
    {
        if type == LongNameType or type == LongLinkType
        {
            .pending.take(try parseLongName(bytes, isLink: type == LongLinkType))
            return
        }

        var found = try parseExtended(bytes)
        if type == 'g'
        {
            .archive.take(#move found)
        }
        else
        {
            .pending.take(#move found)
        }
    }
}

// Whether `bytes`, the start of a file of `fileSize` bytes, look like a TAR header: ustar, or the
// first header of a Version 7 archive, which has no magic field.
func isHeader(bytes: [..] const u8, fileSize: u64)->bool
{
    if bytes.count < BlockSize
    {
        return false
    }

    let header = bytes[until BlockSize]
    if field(header[257 until 262]) == "ustar"
    {
        return true
    }

    const EndBytes = 2 * BlockSize
    let type = header[156]
    if fileSize < BlockSize + EndBytes or
       not header[0] or
       (type != 0 and type != '0' and type != '1' and type != '2' and type != '5')
    {
        return false
    }

    for value in header[257 to] where value
    {
        return false
    }

    let size      = catch octal(header[124 until 136]) { return false }
    let available = (fileSize - BlockSize - EndBytes) & ~(BlockSize - 1)
    if size > available or ((type == '1' or type == '2' or type == '5') and size)
    {
        return false
    }

    return catch hasValidChecksum(header) orelse false
}

// Returns `size` rounded up to whole blocks, which must fit in `available` bytes.
private func paddedSize(size, available: u64)->u64 fail
{
    let padded = size > Swag.U64.Max - (BlockSize - 1) ? Swag.U64.Max : (size + BlockSize - 1) & ~(BlockSize - 1)
    if size > available or padded > available
    {
        fail TarError.from(.PayloadOutside)
    }

    return padded
}

// Validates a POSIX header checksum, reading its own field as eight spaces.
private func hasValidChecksum(header: [..] const u8)->bool fail
{
    let checksum = header[148 until 156]
    let expected = try octal(checksum)
    const VectorSize = #sizeof(Math.Simd.U8x32)
    let blocks = header.count / VectorSize
    var actual: u64
    for block in blocks
    {
        actual += Math.Simd.sumWide(Slice.loadAt!{Math.Simd.U8x32}(header, block * VectorSize))
    }

    for byte in header[blocks * VectorSize to]
    {
        actual += byte
    }

    // The stored digits count as eight spaces, whatever their encoding.
    actual += checksum.count * 32
    for byte in checksum
    {
        actual -= byte
    }

    return expected == actual
}

// Reads a TAR number, whose digits are octal. The highest bit of the first byte tells the numbers that GNU
// stores as a big-endian integer because they have too many digits.
private func number(bytes: [..] const u8)->u64 fail
{
    if not (bytes[0] & BinaryNumber)
    {
        return try octal(bytes)
    }

    var result = cast(u64, bytes[0] & ~BinaryNumber)
    for byte in bytes[1 to]
    {
        if result >> 56
        {
            fail TarError.from(.Number)
        }

        result = (result << 8) | byte
    }

    return result
}

private const BinaryNumber = 0x80_u8

// Reads an octal number, and rejects any other digit.
private func octal(bytes: [..] const u8)->u64 fail
{
    var result = 0_u64
    for byte in bytes
    {
        if byte == 0 or byte == ' '
        {
            continue
        }

        if byte < '0' or byte > '7' or result > (Swag.U64.Max - (byte - '0')) / 8
        {
            fail TarError.from(.Number)
        }

        result = result * 8 + (byte - '0')
    }

    return result
}

private func decimal(bytes: [..] const u8)->u64 fail
{
    if not bytes.count
    {
        fail TarError.from(.Extended)
    }

    var result = 0_u64
    for byte in bytes
    {
        if byte < '0' or byte > '9' or result > (Swag.U64.Max - (byte - '0')) / 10
        {
            fail TarError.from(.Extended)
        }

        result = result * 10 + (byte - '0')
    }

    return result
}

// A fixed field ends at its first zero byte.
private func field(bytes: [..] const u8)->string
{
    var length = 0_u64
    while length < bytes.count and bytes[length] != 0
    {
        length += 1
    }

    return cast(string, bytes[until length])
}

// A missing or unreadable optional mode does not prevent listing the member.
private func readMode(bytes: [..] const u8, entry: *Entry)
{
    if not Latin1.trim(field(bytes)).count
    {
        return
    }

    let mode = catch octal(bytes)
    {
        return
    }

    if mode <= Swag.U16.Max
    {
        entry.mode    = cast(u16, mode)
        entry.hasMode = true
    }
}

// Reads the second count of a header. An empty or malformed field gives the zero date.
private func headerTime(bytes: [..] const u8)->Time.DateTime
{
    if bytes[0] & BinaryNumber
    {
        // The last eight bytes hold any time of the calendar, with its sign.
        let seconds = Math.readBigEndian!{s64}(bytes, bytes.count - #sizeof(s64))
        return dateTime(Math.magnitude(seconds), 0, seconds < 0)
    }

    let digits = cast([..] const u8, Latin1.trim(field(bytes)))
    if not digits.count
    {
        return {}
    }

    for byte in digits where byte < '0' or byte > '7'
    {
        return {}
    }

    return dateTime(catch octal(digits) { return {} }, 0)
}

// Reads the decimal second count of a PAX record, which may have a sign and a fraction. A malformed
// one gives the zero date.
private func extendedTime(value: [..] const u8)->Time.DateTime
{
    let isNegative = value.count != 0 and value[0] == '-'
    let digits     = isNegative ? value[1 to] : value
    let point      = Math.min(Utf8.indexOf(cast(string, digits), "."), digits.count)
    let seconds    = catch decimal(digits[until point]) { return {} }
    var milliseconds: u64
    if point < digits.count
    {
        let fraction = digits[point + 1 to]
        for byte in fraction where byte < '0' or byte > '9'
        {
            return {}
        }

        for index in 3_u64
        {
            milliseconds = milliseconds * 10 + (index < fraction.count ? fraction[index] - '0' : 0)
        }
    }

    return dateTime(seconds, milliseconds, isNegative)
}

// Returns the local time at this distance from the start of 1970, after it or before it when
// `isNegative` is set, or the zero date when the calendar does not reach it.
private func dateTime(seconds, milliseconds: u64, isNegative = false)->Time.DateTime
{
    const MaxSeconds = 1_u64 << 36     // What the twelve octal digits of a header can say.
    let epoch = Time.Timestamp.fromDateTime({1970, 1, 1})
    if seconds >= (isNegative ? epoch.ticks / Time.TicksPerSecond - 366 * 24 * 3600 : MaxSeconds)
    {
        return {}
    }

    let distance = seconds * Time.TicksPerSecond + milliseconds * Time.TicksPerMillisecond
    let ticks    = isNegative ? epoch.ticks - distance : epoch.ticks + distance
    return Time.Timestamp.fromTicks(ticks).toDateTime().toLocal()
}

// Reads the payload of a GNU header, a path or a link target that ends at its first zero byte.
private func parseLongName(bytes: [..] const u8, isLink: bool)->Overrides fail
{
    let name = field(bytes)
    if isLink and name.count > MaxLinkBytes
    {
        fail TarError.from(.LinkLimit)
    }

    if not Utf8.isValid(name)
    {
        fail TarError.from(isLink ? .Extended : .Path)
    }

    return isLink ? {linkPath: name, hasLinkPath: true} : {path: name, hasPath: true}
}

// Reads bounded POSIX PAX records, and notes modification times that supersede the header.
private func parseExtended(bytes: [..] const u8)->Overrides fail
{
    var result: #returntype
    var at = 0_u64
    while at < bytes.count
    {
        var length = 0_u64
        var digits = 0_u64
        while at + digits < bytes.count and bytes[at + digits] != ' '
        {
            let byte = bytes[at + digits]
            if byte < '0' or byte > '9' or length > (Swag.U64.Max - (byte - '0')) / 10
            {
                fail TarError.from(.Extended)
            }

            length = length * 10 + (byte - '0')
            digits += 1
        }

        if not digits or
           at + digits >= bytes.count or
           length <= digits + 2 or
           length > bytes.count - at
        {
            fail TarError.from(.Extended)
        }

        let end = at + length
        if bytes[end - 1] != '\n'
        {
            fail TarError.from(.Extended)
        }

        let keyAt    = at + digits + 1
        var equalsAt = keyAt
        while equalsAt < end - 1 and bytes[equalsAt] != '='
        {
            equalsAt += 1
        }

        if equalsAt == keyAt or equalsAt >= end - 1
        {
            fail TarError.from(.Extended)
        }

        let key   = cast(string, bytes[keyAt until equalsAt])
        let value = bytes[equalsAt + 1 until end - 1]
        if key == "path"
        {
            if not Utf8.isValid(value)
            {
                fail TarError.from(.Path)
            }

            result.path    = cast(string, value)
            result.hasPath = true
        }
        else if key == "linkpath"
        {
            if value.count > MaxLinkBytes
            {
                fail TarError.from(.LinkLimit)
            }

            if not Utf8.isValid(value)
            {
                fail TarError.from(.Extended)
            }

            result.linkPath    = cast(string, value)
            result.hasLinkPath = true
        }
        else if key == "size"
        {
            result.size    = try decimal(value)
            result.hasSize = true
        }
        else if key == "mtime"
        {
            result.modified    = extendedTime(value)
            result.hasModified = true
        }
        else if Utf8.startsWith(key, "GNU.sparse.")
        {
            result.isSparse = true
        }

        at = end
    }

    return result
}
