#global #[Swag.StrictSafety]
#global private

using Compress, Swag

const Text = "A ZIP entry holds these bytes. A ZIP entry holds these bytes."

// One entry written the way a ZIP producer writes it, with its own records.
struct Member
{
    name:       string
    content:    string
    deflate:    bool
    descriptor: bool
    method:     u16     // Of `packed`, which another compressor wrote.
    packed:     [..] const u8 = []
}

func put16(result: *Array!{u8}, value: u64)
{
    result.add(Math.byteAt(value, 0))
    result.add(Math.byteAt(value, 1))
}

func put32(result: *Array!{u8}, value: u64)
{
    put16(result, value)
    put16(result, value >> 16)
}

func pack(member: Member)->Array!{u8}
{
    var result: #returntype
    if member.method
    {
        result.add(member.packed)
        return result
    }

    if not member.deflate
    {
        result.add(cast([..] const u8, member.content))
        return result
    }

    // A gzip member is a Deflate stream between a ten-byte header and an eight-byte trailer.
    var gzip: Gzip
    let framed = expect gzip.compress(member.content)
    result.add(framed[10 until framed.count - 8])
    return result
}

func build(members: [..] const Member)->Array!{u8}
{
    var result:    #returntype
    var directory: Array!{u8}
    for member in members
    {
        let packed = pack(member)
        let crc    = Hash.Crc32.compute(cast([..] const u8, member.content))
        let flags  = member.descriptor ? 8_u64 : 0_u64
        let method = member.deflate ? 8_u64 : cast(u64, member.method)
        let offset = result.count

        put32(ref result, 0x04034B50)
        put16(ref result, 20)
        put16(ref result, flags)
        put16(ref result, method)
        put32(ref result, 0)
        put32(ref result, member.descriptor ? 0 : crc)
        put32(ref result, member.descriptor ? 0 : packed.count)
        put32(ref result, member.descriptor ? 0 : member.content.count)
        put16(ref result, member.name.count)
        put16(ref result, 0)
        result.add(cast([..] const u8, member.name))
        result.add(packed.toSlice())
        if member.descriptor
        {
            put32(ref result, 0x08074B50)
            put32(ref result, crc)
            put32(ref result, packed.count)
            put32(ref result, member.content.count)
        }

        put32(ref directory, 0x02014B50)
        put16(ref directory, 20)
        put16(ref directory, 20)
        put16(ref directory, flags)
        put16(ref directory, method)
        put32(ref directory, 0)
        put32(ref directory, crc)
        put32(ref directory, packed.count)
        put32(ref directory, member.content.count)
        put16(ref directory, member.name.count)
        for _ in 4
        {
            put16(ref directory, 0)
        }

        put32(ref directory, 0)
        put32(ref directory, offset)
        directory.add(cast([..] const u8, member.name))
    }

    let directoryOffset = result.count
    result.add(directory.toSlice())
    put32(ref result, 0x06054B50)
    put32(ref result, 0)
    put16(ref result, members.count)
    put16(ref result, members.count)
    put32(ref result, directory.count)
    put32(ref result, directoryOffset)
    put16(ref result, 0)
    return result
}

func requireFault(reader: *Zip.Reader, index: u64, fault: Zip.Fault)
{
    var failure: Swag.Error
    discard catch reader.unpack(index, 1024) into failure
    Swag.require(not failure.isEmpty())
    Swag.require((assume cast(*Zip.ZipError, failure.value())).fault == fault)
}

const Members: [3] Member = [
    {"stored.txt",          Text, false, false},
    {"folder/deflated.txt", Text, true,  false},
    {"streamed.txt",        Text, true,  true}]

#test
{
    let archive = build(Members)
    var reader  = expect Zip.Reader.openMemory(archive.toSlice())
    Swag.require(reader.entries.count == 3)

    for index in Members.count
    {
        Swag.require(reader.name(index) == Members[index].name)
        let bytes = expect reader.unpack(index, 1024)
        Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, Text)))
    }
}

#test
{
    let path = Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-zip-%.zip", Guid128.random()))
    defer discard catch File.delete(path)
    let archive = build(Members)
    expect File.writeAllBytes(path, archive.toSlice())

    var reader = expect Zip.Reader.openFile(path)
    let bytes  = expect reader.unpack(1, 1024)
    Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, Text)))
}

// Each damage is reported with its own cause.
#test
{
    let archive = build(Members)

    var payload = build(Members)
    payload[30 + "stored.txt".count] ^= 1
    var reader = expect Zip.Reader.openMemory(payload.toSlice())
    requireFault(ref reader, 0, .Checksum)

    var renamed = build(Members)
    renamed[30] ^= 1
    var renamedReader = expect Zip.Reader.openMemory(renamed.toSlice())
    requireFault(ref renamedReader, 0, .LocalName)

    var flagged = build(Members)
    flagged[6] ^= 1
    var flaggedReader = expect Zip.Reader.openMemory(flagged.toSlice())
    requireFault(ref flaggedReader, 0, .LocalMethodFlags)

    var failure: Swag.Error
    discard catch Zip.Reader.openMemory(archive[until archive.count - 1]) into failure
    Swag.require((assume cast(*Zip.ZipError, failure.value())).fault == .EndMissing)

    discard catch Zip.Reader.openMemory(archive.toSlice(), maxEntries: 2) into failure
    Swag.require((assume cast(*Zip.ZipError, failure.value())).fault == .TooManyEntries)
}

#test
{
    let archive = build(Members)
    var reader  = expect Zip.Reader.openMemory(archive.toSlice())
    var failure: Swag.Error
    discard catch reader.unpack(0, Text.count - 1) into failure
    Swag.require((assume cast(*Zip.ZipError, failure.value())).fault == .TooLarge)
}

// A stream longer than its declared size is damage, stored whole or streamed.
#test
{
    for descriptor in [false, true]
    {
        let members: [1] Member = [{"a.txt", Text, true, descriptor}]
        var archive = build(members)

        // The uncompressed size of the only record, and of the record the payload comes with.
        let record = archive.count - 22 - 46 - "a.txt".count
        archive[record + 24] = 10
        if descriptor
        {
            archive[record - 4] = 10
        }
        else
        {
            archive[22] = 10
        }

        var reader = expect Zip.Reader.openMemory(archive.toSlice())
        requireFault(ref reader, 0, .SizeMismatch)
    }
}

// Names without the UTF-8 flag are code page 437.
#test
{
    let bytes: [?] u8 = ['c', 'a', 'f', 0x82]
    Swag.require(Zip.decodeText(bytes, utf8: false) == "café")
    Swag.require(Zip.dosDateTime(0, 0).year == 0)
}

func temporaryDirectory()->String
{
    return Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-unzip-%", Guid128.random()))
}

// Gives the directory record of the only entry a Unix creator and `mode`.
func setUnixMode(archive: *Array!{u8}, name: string, mode: u64)
{
    let record = archive.count - 22 - 46 - name.count
    archive[record + 5]  = 3
    archive[record + 40] = Math.byteAt(mode, 0)
    archive[record + 41] = Math.byteAt(mode, 1)
}

func requireRefusal(archive: [..] const u8, fault: ExtractFault, options: ExtractOptions = {})
{
    let directory = temporaryDirectory()
    var reader    = expect Zip.Reader.openMemory(archive)
    var failure: Swag.Error
    catch Zip.extract(ref reader, directory, options) into failure
    Swag.require(not failure.isEmpty())
    Swag.require((assume cast(*ExtractError, failure.value())).fault == fault)
    Swag.require(not Directory.exists(directory))
}

#test
{
    let directory = temporaryDirectory()
    defer discard catch Directory.delete(directory, recurse: true)

    let members: [3] Member = [
        {"bin/",                "",   false, false},
        {"bin/deflated.txt",    Text, true,  false},
        {"docs/a/streamed.txt", Text, true,  true}]
    let archive = build(members)
    var reader  = expect Zip.Reader.openMemory(archive.toSlice())
    expect Zip.extract(ref reader, directory)

    Swag.require(expect File.readAllText(Path.combine(directory, "bin/deflated.txt")) == Text)
    Swag.require(expect File.readAllText(Path.combine(directory, "docs/a/streamed.txt")) == Text)

    var failure: Swag.Error
    catch Zip.extract(ref reader, directory) into failure
    Swag.require((assume cast(*ExtractError, failure.value())).fault == .DestinationExists)
}

// Nothing is left behind by a refused or damaged archive.
#test
{
    for name in ["../escape", "/rooted", "a//b", "a/./b", "a\\b"]
    {
        let members: [1] Member = [{name, Text, false, false}]
        requireRefusal(build(members).toSlice(), .UnsafePath)
    }

    let twice: [2] Member = [{"a.txt", Text, false, false}, {"A.txt", Text, false, false}]
    requireRefusal(build(twice).toSlice(), .Duplicate)
    let shadowed: [2] Member = [{"a", Text, false, false}, {"a/b", Text, false, false}]
    requireRefusal(build(shadowed).toSlice(), .Duplicate)

    let one: [1] Member = [{"a.txt", Text, false, false}]
    var link = build(one)
    setUnixMode(ref link, "a.txt", 0xA1FF)
    requireRefusal(link.toSlice(), .Link)

    requireRefusal(build(Members).toSlice(), .TooManyEntries, {maxEntries: 2})
    requireRefusal(build(Members).toSlice(), .TooLarge, {maxTotalSize: 2 * Text.count})

    // The second entry is damaged, after the first one was written.
    let pair: [2] Member = [{"a.txt", Text, false, false}, {"b.txt", Text, false, false}]
    var damaged = build(pair)
    damaged[2 * (30 + "a.txt".count) + Text.count] ^= 1
    let directory = temporaryDirectory()
    var reader    = expect Zip.Reader.openMemory(damaged.toSlice())
    var failure: Swag.Error
    catch Zip.extract(ref reader, directory) into failure
    Swag.require((assume cast(*Zip.ZipError, failure.value())).fault == .Checksum)
    Swag.require(not Directory.exists(directory))
}

#static if #os == Swag.TargetOs.Linux
{
    #test
    {
        let directory = temporaryDirectory()
        defer discard catch Directory.delete(directory, recurse: true)

        let one: [1] Member = [{"run", Text, false, false}]
        var archive         = build(one)
        setUnixMode(ref archive, "run", 0x81ED)
        var reader = expect Zip.Reader.openMemory(archive.toSlice())
        expect Zip.extract(ref reader, directory)

        let path   = Path.combine(directory, "run")
        let status = expect File.nativeMetadataAt(Linux.AT_FDCWD, path.toString(), 0)
        Swag.require((status.stx_mode & 0x40) != 0)
    }
}

// Writes one stored entry with every size and offset in the ZIP64 records.
func build64(name, content: string)->Array!{u8}
{
    var result: #returntype
    let crc = Hash.Crc32.compute(cast([..] const u8, content))

    func put64(result: *Array!{u8}, value: u64)
    {
        put32(result, value)
        put32(result, value >> 32)
    }

    put32(ref result, 0x04034B50)
    put16(ref result, 45)
    put16(ref result, 0)
    put16(ref result, 0)
    put32(ref result, 0)
    put32(ref result, crc)
    put32(ref result, 0xFFFF_FFFF)
    put32(ref result, 0xFFFF_FFFF)
    put16(ref result, name.count)
    put16(ref result, 20)
    result.add(cast([..] const u8, name))
    put16(ref result, 1)
    put16(ref result, 16)
    put64(ref result, content.count)
    put64(ref result, content.count)
    result.add(cast([..] const u8, content))

    let directoryOffset = result.count
    put32(ref result, 0x02014B50)
    put16(ref result, 45)
    put16(ref result, 45)
    put16(ref result, 0)
    put16(ref result, 0)
    put32(ref result, 0)
    put32(ref result, crc)
    put32(ref result, 0xFFFF_FFFF)
    put32(ref result, 0xFFFF_FFFF)
    put16(ref result, name.count)
    put16(ref result, 28)
    for _ in 3
    {
        put16(ref result, 0)
    }

    put32(ref result, 0)
    put32(ref result, 0xFFFF_FFFF)
    result.add(cast([..] const u8, name))
    put16(ref result, 1)
    put16(ref result, 24)
    put64(ref result, content.count)
    put64(ref result, content.count)
    put64(ref result, 0)

    let endOffset = result.count
    put32(ref result, 0x06064B50)
    put64(ref result, 44)
    put16(ref result, 45)
    put16(ref result, 45)
    put32(ref result, 0)
    put32(ref result, 0)
    put64(ref result, 1)
    put64(ref result, 1)
    put64(ref result, endOffset - directoryOffset)
    put64(ref result, directoryOffset)

    put32(ref result, 0x07064B50)
    put32(ref result, 0)
    put64(ref result, endOffset)
    put32(ref result, 1)

    put32(ref result, 0x06054B50)
    put32(ref result, 0)
    put16(ref result, 0xFFFF)
    put16(ref result, 0xFFFF)
    put32(ref result, 0xFFFF_FFFF)
    put32(ref result, 0xFFFF_FFFF)
    put16(ref result, 0)
    return result
}

#test
{
    let archive = build64("big.txt", Text)
    var reader  = expect Zip.Reader.openMemory(archive.toSlice())
    Swag.require(reader.entries.count == 1)
    Swag.require(reader.entries[0].sizes64 and reader.entries[0].uncompressedSize == Text.count)
    let bytes = expect reader.unpack(0, 1024)
    Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, Text)))
}

// A descriptor must repeat what the directory says.
#test
{
    let members: [1] Member = [{"a.txt", Text, true, true}]
    var archive = build(members)
    archive[archive.count - 22 - 46 - "a.txt".count - 12] ^= 1
    var reader = expect Zip.Reader.openMemory(archive.toSlice())
    requireFault(ref reader, 0, .DescriptorMismatch)
}

// A date that the calendar does not have reads as none, and a time past the end of its range stops
// at the last one.
#test
{
    func packed(year, month, day: u16)->u16 => (year - 1980) << 9 | month << 5 | day

    for date in [packed(2023, 2, 29), packed(2024, 4, 31), packed(2024, 0, 1), packed(2024, 13, 1), packed(2024, 1, 0)]
    {
        Swag.require(Zip.dosDateTime(0, date) == Time.DateTime{})
    }

    Swag.require(Zip.dosDateTime(0xFFFF, packed(2024, 2, 29)) == Time.DateTime{2024, 2, 29, 23, 59, 59})
}

// The extended timestamp of the central directory gives the UTC modification time. A field that is
// absent, short or without a modification time leaves none.
#test
{
    func entryTime(extra: [..] const u8)->Time.DateTime
    {
        var record: Array!{u8}
        put32(ref record, 0x02014B50)
        for _ in 12
        {
            put16(ref record, 0)
        }

        put16(ref record, 1)
        put16(ref record, extra.count)
        for _ in 7
        {
            put16(ref record, 0)
        }

        record.add('a'_u8)
        record.add(extra)
        let read = expect Zip.readEntry(record.toSlice(), 0, 0)
        return read.entry.utcModified
    }

    let stamped: [?] u8 = [0x55, 0x54, 5, 0, 3, 0xD3, 0x44, 0x77, 0x68]
    Swag.require(entryTime(stamped) == Time.DateTime{2025, 7, 16, 6, 21, 7})
    let early: [?] u8 = [0x55, 0x54, 5, 0, 1, 0xFF, 0xFF, 0xFF, 0xFF]
    Swag.require(entryTime(early) == Time.DateTime{1969, 12, 31, 23, 59, 59})
    let noFlag: [?] u8 = [0x55, 0x54, 5, 0, 2, 0xD3, 0x44, 0x77, 0x68]
    Swag.require(entryTime(noFlag) == Time.DateTime{})
    let short: [?] u8 = [0x55, 0x54, 4, 0, 1, 0xD3, 0x44, 0x77]
    Swag.require(entryTime(short) == Time.DateTime{})
    Swag.require(entryTime([]) == Time.DateTime{})
}

// Each method decodes with the module that owns it, within the declared size. The bzip2, LZMA and xz payloads
// are those that Python writes.
#test
{
    const Bzip2Payload: [?] u8 = [
        0x42, 0x5A, 0x68, 0x39, 0x31, 0x41, 0x59, 0x26, 0x53, 0x59, 0xC7, 0xF8, 0x96, 0x21, 0x00, 0x00,
        0x06, 0x97, 0x80, 0x40, 0x01, 0x20, 0x20, 0x40, 0x10, 0x16, 0x45, 0x9C, 0x20, 0x20, 0x00, 0x40,
        0x55, 0x53, 0x6A, 0x62, 0x68, 0xD3, 0x4D, 0xA8, 0x50, 0xD3, 0x4C, 0x00, 0x52, 0x18, 0x59, 0x2D,
        0x96, 0xBE, 0x18, 0x41, 0xEA, 0xC8, 0x4B, 0x4A, 0x21, 0xB6, 0x55, 0x55, 0xF3, 0x93, 0x2B, 0xB6,
        0x94, 0xBF, 0x17, 0x72, 0x45, 0x38, 0x50, 0x90, 0xC7, 0xF8, 0x96, 0x21]
    const LzmaPayload: [?] u8 = [
        0x09, 0x04, 0x05, 0x00, 0x5D, 0x00, 0x00, 0x80, 0x00, 0x00, 0x20, 0x88, 0x07, 0x44, 0xD3, 0xA0,
        0xF4, 0xE1, 0x4B, 0xCF, 0x8E, 0x29, 0xFF, 0x2E, 0x3D, 0xE3, 0x79, 0x5B, 0x07, 0xCC, 0xFC, 0xBB,
        0xA7, 0x7C, 0x18, 0x91, 0xDB, 0xE1, 0xC3, 0x8E, 0xAF, 0x41, 0xF5, 0x17, 0x29, 0x74, 0xCB, 0xFF,
        0xFF, 0xFA, 0xF8, 0xC0, 0x00]
    const XzPayload: [?] u8 = [
        0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00, 0x00, 0x04, 0xE6, 0xD6, 0xB4, 0x46, 0x02, 0x00, 0x21, 0x01,
        0x16, 0x00, 0x00, 0x00, 0x74, 0x2F, 0xE5, 0xA3, 0xE0, 0x00, 0x3C, 0x00, 0x26, 0x5D, 0x00, 0x20,
        0x88, 0x07, 0x44, 0xD3, 0xA0, 0xF4, 0xE1, 0x4B, 0xCF, 0x8E, 0x29, 0xFF, 0x2E, 0x3D, 0xE3, 0x79,
        0x5B, 0x07, 0xCC, 0xFC, 0xBB, 0xA7, 0x7C, 0x18, 0x91, 0xDB, 0xE1, 0xC3, 0x8E, 0xAF, 0x41, 0xF5,
        0x17, 0x1E, 0xBD, 0x80, 0x00, 0x00, 0x00, 0x00, 0x85, 0x02, 0x04, 0xC5, 0x74, 0xB7, 0xD0, 0x7F,
        0x00, 0x01, 0x42, 0x3D, 0xBD, 0xD4, 0xA1, 0xBA, 0x1F, 0xB6, 0xF3, 0x7D, 0x01, 0x00, 0x00, 0x00,
        0x00, 0x04, 0x59, 0x5A]
    let zstdPayload         = Zstd.compress(cast([..] const u8, Text))
    let members: [4] Member = [
        {"a.bz2",  Text, false, false, Zip.MethodBzip2, Bzip2Payload},
        {"b.lzma", Text, false, true,  Zip.MethodLzma,  LzmaPayload},
        {"c.xz",   Text, false, false, Zip.MethodXz,    XzPayload},
        {"d.zst",  Text, false, false, Zip.MethodZstd,  zstdPayload.toSlice()}]
    let archive = build(members)
    var reader  = expect Zip.Reader.openMemory(archive.toSlice())
    for index in members.count
    {
        let bytes = expect reader.unpack(index, 1024)
        Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, Text)))
    }

    var short = members
    for ref member in short
    {
        member.content = Text[until Text.count - 1]
    }

    let shortArchive = build(short)
    var shortReader  = expect Zip.Reader.openMemory(shortArchive.toSlice())
    for index in short.count
    {
        var failure: Swag.Error
        discard catch shortReader.unpack(index, 1024) into failure

        // The LZMA decoder knows the size, and refuses the match that passes it.
        if short[index].method == Zip.MethodLzma
        {
            Swag.require(failure.value() is Errors.InvalidFormatError)
            continue
        }

        Swag.require((assume cast(*Zip.ZipError, failure.value())).fault == .SizeMismatch)
    }
}

#test
{
    const Payload: [4] u8     = [1, 2, 3, 4]
    const Unknown: [1] Member = [{"a", Text, false, false, 98, Payload}]
    let archive = build(Unknown)
    var reader  = expect Zip.Reader.openMemory(archive.toSlice())
    requireFault(ref reader, 0, .Method)
}

// Returns `archive` after a program, with its offsets unchanged.
func appendToProgram(archive: [..] const u8)->Array!{u8}
{
    var result: #returntype
    result.add(cast([..] const u8, "#!/bin/sh\nexit\n"))
    result.add(archive)
    return result
}

// The offsets of an archive appended to a program can count from its own start.
#test
{
    let archive = build(Members)
    let joined  = appendToProgram(archive.toSlice())
    var reader  = expect Zip.Reader.openMemory(joined.toSlice())
    Swag.require(reader.entries.count == Members.count)
    for index in Members.count
    {
        let bytes = expect reader.unpack(index, 1024)
        Swag.require(Slice.equals(bytes.toSlice(), cast([..] const u8, Text)))
    }

    // Neither place holds a directory.
    var damaged = joined
    damaged[Slice.findSubslice(joined.toSlice(), "PK\x01\x02")] ^= 1
    var failure: Swag.Error
    discard catch Zip.Reader.openMemory(damaged.toSlice()) into failure
    Swag.require((assume cast(*Zip.ZipError, failure.value())).fault == .EntrySignature)
}

// A read at the end succeeds only for an empty range. Refused ranges leave the output alone.
#test
{
    const Archive = [1_u8, 2, 3]
    var output: [2] u8

    Swag.require(Zip.readMemoryRange(Archive, 1, output))
    Swag.require(Slice.equals(output, [2_u8, 3]))
    Swag.require(Zip.readMemoryRange(Archive, 3, output[until 0]))
    Swag.require(not (Zip.readMemoryRange(Archive, 3, output)))
    Swag.require(not (Zip.readMemoryRange(Archive, 4, output[until 0])))
    Swag.require(Slice.equals(output, [2_u8, 3]))
}
