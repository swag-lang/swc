#global private

using Compress, Swag

func octal(result: [..] u8, value: u64)
{
    var rest = value
    for index in reversed(result.count - 1)
    {
        result[index] = cast(u8, '0' + (rest & 7))
        rest >>= 3
    }
}

// Appends one header and its payload, padded to whole blocks.
func append(archive: *Array!{u8}, name, content: string, type: u8 = '0', link: string = "")
{
    var header: [512] u8
    Memory.copy(ref header[0], name.buffer, name.count)
    octal(header[100 until 108], 420)
    octal(header[124 until 136], content.count)
    header[156] = type
    Memory.copy(ref header[157], link.buffer, link.count)
    Memory.copy(ref header[257], "ustar".buffer, 5)

    for index in 148 until 156
    {
        header[index] = ' '
    }

    var checksum: u64
    for value in header
    {
        checksum += value
    }

    octal(header[148 until 155], checksum)

    archive.add(header)
    archive.add(cast([..] const u8, content))
    for (512 - content.count % 512) % 512
    {
        archive.add(0_u8)
    }
}

func terminate(archive: *Array!{u8})
{
    for 1024
    {
        archive.add(0_u8)
    }
}

#test
{
    var archive: Array!{u8}
    append(ref archive, "folder/", "", '5')
    append(ref archive, "folder/file.txt", "payload")
    append(ref archive, "link", "", '2', "folder/file.txt")
    append(ref archive, "record", "20 path=very/long/x\n", 'x')
    append(ref archive, "short", "renamed")
    terminate(ref archive)
    Swag.require(Tar.isHeader(archive.toSlice(), archive.count))

    var reader = Tar.Reader.create(archive.toSlice())
    var entry: Tar.Entry
    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == "folder/" and entry.kind == .Directory and entry.size == 0)

    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == "folder/file.txt" and entry.kind == .File and entry.hasMode and entry.mode == 420)
    let payload = archive[entry.dataOffset until entry.dataOffset + entry.size]
    Swag.require(Slice.equals(payload, cast([..] const u8, "payload")))

    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.kind == .SymbolicLink and entry.linkTarget == "folder/file.txt")

    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == "very/long/x" and entry.size == 7)

    Swag.require(not expect reader.next(ref entry))
    Swag.require(reader.isTerminated())
}

#test
{
    var archive: Array!{u8}
    append(ref archive, "file", "payload")
    var entry: Tar.Entry

    var reader = Tar.Reader.create(archive.toSlice())
    Swag.require(expect reader.next(ref entry))
    Swag.require(not expect reader.next(ref entry))
    Swag.require(not reader.isTerminated())

    var damaged = archive
    damaged[0] ^= 1
    reader     = Tar.Reader.create(damaged.toSlice())
    var failure: Swag.Error
    discard catch reader.next(ref entry) into failure
    Swag.require((assume cast(*Tar.TarError, failure.value())).fault == .Checksum)

    reader = Tar.Reader.create(archive[until 512])
    discard catch reader.next(ref entry) into failure
    Swag.require((assume cast(*Tar.TarError, failure.value())).fault == .PayloadOutside)
}
