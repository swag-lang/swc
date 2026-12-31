#global #[Swag.StrictSafety]
#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

private const DebianHeaderSize  = 60_u64
private const DebianMemberLimit = 64_u64

// Debian AR fields use ASCII decimal or octal without prefixes.
private func debianNumber(field: [..] const u8, base: u64)->u64 fail
{
    let text = Latin1.trim(cast(string, field))
    if not text.count
    {
        fail Errors.InvalidFormatError{texts().err_DebianHeader}
    }

    var result: #returntype
    for digit in text
    {
        if digit < '0' or cast(u64, digit - '0') >= base
        {
            fail Errors.InvalidFormatError{texts().err_DebianHeader}
        }

        result = result * base + (digit - '0')
    }

    return result
}

private func debianMemberName(field: [..] const u8)->string fail
{
    var name = Latin1.trim(cast(string, field))
    if Utf8.endsWith(name, "/")
    {
        name = name[until name.count - 1]
    }

    if not name.count or name == "." or name == ".."
    {
        fail Errors.InvalidFormatError{texts().err_DebianHeader}
    }

    for byte in name where byte >= 128 or (not Latin1.isWord(byte) and byte != '.' and byte != '-' and byte != '+')
    {
        fail Errors.InvalidFormatError{texts().err_DebianHeader}
    }

    return name
}

private func debianTarMember(name, prefix: string)->bool
{
    if not Utf8.startsWith(name, prefix)
    {
        return false
    }

    switch name[prefix.count to]
    {
    case "", ".gz", ".xz", ".zst", ".bz2", ".lzma": return true
    default: return false
    }
}

private func readDebianVersion(file: *File.FileStream, offset, length: u64)->String fail
{
    var bytes: [16] u8
    if length < 4 or length > bytes.count or not try file.readExactAt(offset, bytes[until length])
    {
        fail Errors.InvalidFormatError{texts().err_DebianHeader}
    }

    if bytes[0] != '2' or bytes[1] != '.' or bytes[length - 1] != '\n'
    {
        fail Errors.UnsupportedFormatError{texts().err_DebianVersion}
    }

    for digit in bytes[2 until length - 1] where not Latin1.isDigit(digit)
    {
        fail Errors.UnsupportedFormatError{texts().err_DebianVersion}
    }

    return String.from(cast(string, bytes[until length - 1]))
}

// Reads only AR metadata and the short version marker. Member payloads stay in the source.
func loadDebianPackage(fileName: string)->Zip fail
{
    var file     = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
    let revision = try file.version()
    let fileSize = try file.size()
    var magic: [8] u8
    if not try file.readExactAt(0, magic) or cast(string, magic[until magic.count]) != "!<arch>\n"
    {
        fail Errors.InvalidFormatError{texts().err_DebianHeader}
    }

    var result: #returntype
    result.sourceVersion  = revision
    result.compressedSize = fileSize
    var at       = cast(u64, magic.count)
    var required = 0_u32
    while at < fileSize
    {
        if Swag.isCancelled()
        {
            fail File.SnapshotCopyCancelledError{}
        }

        if result.entries.count >= DebianMemberLimit
        {
            fail Errors.UnsupportedFormatError{texts().err_DebianLimit}
        }

        var header: [DebianHeaderSize] u8
        if DebianHeaderSize > fileSize - at or
           not try file.readExactAt(at, header) or
           header[58] != '`' or
           header[59] != '\n'
        {
            fail Errors.InvalidFormatError{texts().err_DebianHeader}
        }

        let name    = try debianMemberName(header[until 16])
        let size    = try debianNumber(header[48 until 58], 10)
        let dataAt  = at + DebianHeaderSize
        let padding = size & 1
        if size + padding > fileSize - dataAt
        {
            fail Errors.InvalidFormatError{texts().err_DebianPayload}
        }

        let control = debianTarMember(name, "control.tar")
        let data    = debianTarMember(name, "data.tar")
        if required == 0 and name == "debian-binary"
        {
            result.debianVersion = try readDebianVersion(ref file, dataAt, size)
            required += 1
        }
        else if (required == 1 and control) or (required == 2 and data)
        {
            required += 1
        }
        else if name == "debian-binary" or
                control or
                data or
                required == 0 or
                (required < 3 and name[0] != '_')
        {
            fail Errors.InvalidFormatError{texts().err_DebianMembers}
        }

        let mode    = catch debianNumber(header[40 until 48], 8) orelse Swag.U64.Max
        let seconds = catch debianNumber(header[16 until 28], 10) orelse Swag.U64.Max
        var entry: ZipEntry
        entry.path             = name
        entry.isDebian         = true
        entry.localOffset      = at
        entry.dataOffset       = dataAt
        entry.compressedSize   = size
        entry.uncompressedSize = size
        entry.sourceVersion    = revision
        if mode <= Swag.U16.Max
        {
            entry.unixMode      = cast(u16, mode)
            entry.unixModeKnown = true
        }

        // Last integral Unix second representable by Core's calendar.
        if seconds <= 253_402_300_799_u64
        {
            let epoch = Time.Timestamp.fromDateTime({1970, 1, 1})
            let stamp = Time.Timestamp.fromTicks(epoch.ticks + seconds * Time.TicksPerSecond)
            entry.modified = stamp.toDateTime().toLocal()
        }

        result.entries.add(#move entry)
        result.uncompressedSize += size
        at = dataAt + size + padding
    }

    if required != 3
    {
        fail Errors.InvalidFormatError{texts().err_DebianMembers}
    }

    if not revision.sameVersion(try file.version())
    {
        fail Errors.InvalidFormatError{texts().err_ArchiveChanged}
    }

    result.entries.sort(func(a, b) => Text.compareNames(a.path.toSlice(), b.path.toSlice(), {natural: false}))
    return result
}

// Copies one member's stored bytes into memory after checking the same source revision.
func loadDebianMember(fileName: string, entry: *const ZipEntry, range: maybe *MemberRange, expected: File.Version)->Array!{u8} fail
{
    if range
    {
        deref range = {}
    }

    var file     = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
    let revision = try file.version()
    if not entry.sourceVersion.sameVersion(revision) or (expected.sameFile(expected) and not expected.sameVersion(revision))
    {
        fail Errors.InvalidFormatError{texts().err_ArchiveChanged}
    }

    let length = try file.size()
    if entry.dataOffset > length or entry.uncompressedSize > length - entry.dataOffset
    {
        fail Errors.InvalidFormatError{texts().err_DebianPayload}
    }

    var result: #returntype
    result.resize(entry.uncompressedSize)
    var at: u64
    while at < result.count
    {
        if Swag.isCancelled()
        {
            fail File.SnapshotCopyCancelledError{}
        }

        let end = Math.min(at + 1024 * 1024, result.count)
        if not try file.readExactAt(entry.dataOffset + at, result[at until end])
        {
            fail Errors.InvalidFormatError{texts().err_DebianPayload}
        }

        at = end
    }

    if not revision.sameVersion(try file.version())
    {
        fail Errors.InvalidFormatError{texts().err_ArchiveChanged}
    }

    if range
    {
        deref range = {offset: entry.dataOffset, length: result.count, known: true}
    }

    return result
}
