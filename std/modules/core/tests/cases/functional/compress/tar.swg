#global #[Swag.StrictSafety]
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

// Writes the checksum of a header, which reads its own field as spaces.
func sign(header: [..] u8)
{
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
}

// Appends one header and its payload, padded to whole blocks.
func append(archive: *Array!{u8},
            name,
            content: string,
            type:   u8     = '0',
            link:   string = "",
            mode:   u64    = 420,
            magic:  string = "ustar",
            prefix: string = "")
{
    var header: [512] u8
    Slice.copy(header[0 until name.count], name)
    octal(header[100 until 108], mode)
    octal(header[124 until 136], content.count)
    header[156] = type
    Slice.copy(header[157 until 157 + link.count], link)
    Slice.copy(header[257 until 257 + magic.count], magic)
    Slice.copy(header[345 until 345 + prefix.count], prefix)

    sign(header)
    archive.add(header)
    archive.add(cast([..] const u8, content))
    for _ in (512 - content.count % 512) % 512
    {
        archive.add(0_u8)
    }
}

func terminate(archive: *Array!{u8})
{
    for _ in 1024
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

func temporaryDirectory()->String
{
    return Path.combine(Env.getSpecialDirectory(.Temp).toString(), Format.toString("swag-untar-%", Guid128.random()))
}

func requireRefusal(archive: [..] const u8, fault: ExtractFault)
{
    let directory = temporaryDirectory()
    var failure: Swag.Error
    catch Tar.extract(archive, directory) into failure
    Swag.require(not failure.isEmpty())
    Swag.require((assume cast(*ExtractError, failure.value())).fault == fault)
    Swag.require(not Directory.exists(directory))
}

#test
{
    let directory = temporaryDirectory()
    defer discard catch Directory.delete(directory, recurse: true)

    var archive: Array!{u8}
    append(ref archive, "./", "", '5')
    append(ref archive, "./bin/", "", '5', mode: 493)
    append(ref archive, "./bin/run", "program", mode: 493)
    append(ref archive, "./docs/a/read.txt", "text")
    terminate(ref archive)
    expect Tar.extract(archive.toSlice(), directory)

    Swag.require(expect File.readAllText(Path.combine(directory, "bin/run")) == "program")
    Swag.require(expect File.readAllText(Path.combine(directory, "docs/a/read.txt")) == "text")

    #static if #os == Swag.TargetOs.Linux
    {
        let path = Path.combine(directory, "bin/run")
        var status: Linux.stat
        #[Swag.Trusted("The path is a String, which ends with a zero byte, and the kernel writes one stat structure in status")]
        {
            Swag.require(Linux.fstatat(Linux.AT_FDCWD, path.storage(), ref status, 0) == 0)
        }

        Swag.require((status.st_mode & 0x40) != 0)
    }
}

#test
{
    var escaping: Array!{u8}
    append(ref escaping, "../escape", "payload")
    terminate(ref escaping)
    requireRefusal(escaping.toSlice(), .UnsafePath)

    var link: Array!{u8}
    append(ref link, "link", "", '2', "/etc/passwd")
    terminate(ref link)
    requireRefusal(link.toSlice(), .Link)

    var cut: Array!{u8}
    append(ref cut, "file", "payload")
    requireRefusal(cut.toSlice(), .Truncated)
}

// A global record applies to every member after it, a local one to the next only.
#test
{
    var archive: Array!{u8}
    append(ref archive, "global", "15 path=shared\n", 'g')
    append(ref archive, "record", "9 size=3\n", 'x')
    append(ref archive, "first", "payload")
    append(ref archive, "second", "payload")
    terminate(ref archive)

    var reader = Tar.Reader.create(archive.toSlice())
    var entry: Tar.Entry
    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == "shared" and entry.size == 3)
    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == "shared" and entry.size == 7)
}

#test
{
    func requireFault(archive: [..] const u8, fault: Tar.Fault)
    {
        var reader = Tar.Reader.create(archive)
        var entry:   Tar.Entry
        var failure: Swag.Error
        discard catch reader.next(ref entry) into failure
        Swag.require(not failure.isEmpty())
        Swag.require((assume cast(*Tar.TarError, failure.value())).fault == fault)
    }

    var extended: Array!{u8}
    append(ref extended, "record", "99 path=x\n", 'x')
    requireFault(extended.toSlice(), .Extended)

    var unknown: Array!{u8}
    append(ref unknown, "device", "", '3')
    requireFault(unknown.toSlice(), .Type)

    var linked: Array!{u8}
    append(ref linked, "link", "payload", '2', "target")
    requireFault(linked.toSlice(), .LinkPayload)
}

// Only a POSIX header has a path prefix: GNU and Version 7 headers give these bytes other uses.
#test
{
    var archive: Array!{u8}
    append(ref archive, "file", "", prefix: "long/folder")
    append(ref archive, "file", "", magic: "ustar  ", prefix: "14371573220")
    append(ref archive, "file", "", magic: "", prefix: "unused")
    terminate(ref archive)

    var reader = Tar.Reader.create(archive.toSlice())
    var entry: Tar.Entry
    for path in ["long/folder/file", "file", "file"]
    {
        Swag.require(expect reader.next(ref entry))
        Swag.require(entry.path == path)
    }

    Swag.require(not expect reader.next(ref entry))
}

// Appends an extended header that gives `value` as the modification time.
func appendModified(archive: *Array!{u8}, value: string, type: u8 = 'x')
{
    let body = Format.toString("mtime=%\n", value)
    var size = body.count + 2
    while Format.toString("% %", size, body).count != size
    {
        size += 1
    }

    append(archive, "record", Format.toString("% %", size, body), type)
}

// The time of an extended header replaces the one of the member, with its fraction and its sign.
#test
{
    var archive: Array!{u8}
    appendModified(ref archive, "1704067201", 'g')
    append(ref archive, "global", "")
    for value in ["1704067201.25", "1704067201.0098", "-1.5", "0", "1e9", "", "1.x", "99999999999999999999", "9999999999999", "-62135596801"]
    {
        appendModified(ref archive, value)
        append(ref archive, "local", "")
    }

    append(ref archive, "after", "")
    terminate(ref archive)

    let start = Time.DateTime{2024, 1, 1, 0, 0, 1}
    let expected: [?] Time.DateTime = [
        start, {2024, 1, 1, 0, 0, 1, 250}, {2024, 1, 1, 0, 0, 1, 9}, {1969, 12, 31, 23, 59, 58, 500}, {1970, 1, 1},
        {}, {}, {}, {}, {}, {}, start]
    var reader = Tar.Reader.create(archive.toSlice())
    var entry: Tar.Entry
    for time in expected
    {
        Swag.require(expect reader.next(ref entry))
        Swag.require(entry.modified == (time.year ? time.toLocal() : time))
    }
}

// The headers `L` and `K` of GNU carry what does not fit in the header of the next member.
#test
{
    const LongPath   = "a/path/that/needs/more/than/the/hundred/bytes/of/a/header/because/its/folders/are/deep/and/it/goes/on/file.txt"
    const LongTarget = "../target"

    // The mode covers its hundred-and-first byte, in the middle of a character.
    const CutPath = "a/path/that/needs/more/than/the/hundred/bytes/of/a/header/because/its/folders/are/deep/and/it/goes/é"
    var archive: Array!{u8}
    append(ref archive, "././@LongLink", "../target\0", 'K', magic: "ustar  ")
    append(ref archive, "././@LongLink", Format.toString("%\0", LongPath), 'L', magic: "ustar  ")
    append(ref archive, CutPath, "", '2', "cut", magic: "ustar  ")
    append(ref archive, "contiguous", "payload", '7', magic: "ustar  ")
    terminate(ref archive)

    var reader = Tar.Reader.create(archive.toSlice())
    var entry: Tar.Entry
    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == LongPath and entry.kind == .SymbolicLink and entry.linkTarget == LongTarget)
    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == "contiguous" and
                 entry.kind == .File and
                 entry.size == 7 and
                 entry.linkTarget.isEmpty())
    Swag.require(not expect reader.next(ref entry))
}

// GNU stores the numbers that need too many octal digits as big-endian integers.
#test
{
    var archive: Array!{u8}
    append(ref archive, "file", "payload")
    append(ref archive, "next", "")
    terminate(ref archive)

    let header = archive[until 512]
    const Before1970: [12] u8 = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    const Seven:      [12] u8 = [0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7]
    const TooLarge:   [12] u8 = [0x80, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0]
    Slice.copy(header[124 until 136], Seven)
    Slice.copy(header[136 until 148], Before1970)
    sign(header)

    var reader = Tar.Reader.create(archive.toSlice())
    var entry: Tar.Entry
    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.size == 7 and entry.modified == Time.DateTime{1969, 12, 31, 23, 59, 59}.toLocal())
    Swag.require(expect reader.next(ref entry))
    Swag.require(entry.path == "next")

    for value in [TooLarge, Before1970]
    {
        Slice.copy(header[124 until 136], value)
        sign(header)
        reader = Tar.Reader.create(archive.toSlice())
        var failure: Swag.Error
        discard catch reader.next(ref entry) into failure
        Swag.require((assume cast(*Tar.TarError, failure.value())).fault == .Number)
    }
}

// The payload of a sparse file is not its content, so nobody may take it for that.
#test
{
    var archive: Array!{u8}
    append(ref archive, "record", "22 GNU.sparse.major=1\n", 'x')
    append(ref archive, "GNUSparseFile.0/file", "1\n0\n7\n")
    var reader = Tar.Reader.create(archive.toSlice())
    var entry:   Tar.Entry
    var failure: Swag.Error
    discard catch reader.next(ref entry) into failure
    let error = assume cast(*Tar.TarError, failure.value())
    Swag.require(error.fault == .Type and error.isUnsupported())
}
