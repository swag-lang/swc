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
        let method = member.deflate ? 8_u64 : 0_u64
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
        for 4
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

    var payload = archive
    payload[30 + "stored.txt".count] ^= 1
    var reader = expect Zip.Reader.openMemory(payload.toSlice())
    requireFault(ref reader, 0, .Checksum)

    var renamed = archive
    renamed[30] ^= 1
    reader      = #move expect Zip.Reader.openMemory(renamed.toSlice())
    requireFault(ref reader, 0, .LocalName)

    var flagged = archive
    flagged[6] ^= 1
    reader     = #move expect Zip.Reader.openMemory(flagged.toSlice())
    requireFault(ref reader, 0, .LocalMethodFlags)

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
