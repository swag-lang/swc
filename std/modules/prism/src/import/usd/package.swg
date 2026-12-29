#global namespace Usd

using Core, Core.Math

// Reads and writes USDZ packages: ZIP archives that store their files uncompressed, the data of
// each one aligned on 64 bytes, the first one being the layer the package stands for.

// Alignment of the data of a file in a package, so a mapped package can be used in place.
private const PackageAlignment = 64_u64

private const LocalSignature     = 0x04034B50_u32
private const DirectorySignature = 0x02014B50_u32
private const EndSignature       = 0x06054B50_u32

private const LocalHeaderSize     = 30_u64
private const DirectoryHeaderSize = 46_u64
private const EndRecordSize       = 22_u64

// Identifier of the extra field that holds the alignment padding, the one other USD tools write.
private const PaddingFieldId = 0x1986_u16

// 1 January 1980, the first MS-DOS date: a package depends on nothing but its files.
private const PackageDate = 0x0021_u16

// One file of a package.
struct PackageEntry
{
    path:   String
    offset: u64     // Of its data in the package.
    size:   u64
    crc:    u32
}

// The directory of a package held in memory. It borrows the bytes of the package.
struct Package
{
    bytes:   [..] const u8 = ""
    entries: Array!{PackageEntry}     // In the order of their data: the first one is the default layer.
    lookup:  HashTable!{String, u32}
}

// A file to write in a package.
struct PackageFile
{
    path:  String
    bytes: Array!{u8}
}

private func writeU16(bytes: *Array!{u8}, value: u16)
{
    bytes.add(Math.byteAt(value, 0))
    bytes.add(Math.byteAt(value, 1))
}

private func writeU32(bytes: *Array!{u8}, value: u32)
{
    for index in 4_u32
    {
        bytes.add(Math.byteAt(value, index))
    }
}

// Reports whether `head`, the first bytes of a file, starts a package.
func isPackage(head: [..] const u8)->bool => head.count >= 4 and readLittleEndian!{u32}(head, 0) == LocalSignature

// Reports whether `path` can name a file of a package: relative, and without `.` or `..`.
private func isMemberPath(path: string)->bool
{
    if path.count == 0
    {
        return false
    }

    var start = 0_u64
    for index in path.count + 1
    {
        if index != path.count and path[index] != '/'
        {
            if path[index] < 0x20 or path[index] == '\\' or path[index] == ':'
            {
                return false
            }

            continue
        }

        let segment = path[start until index]
        if segment.count == 0 or segment == "." or segment == ".."
        {
            return false
        }

        start = index + 1
    }

    return true
}

// Reports a failure of the ZIP reader as a failure of the package, about `subject`.
private func raisePackageFailure(failure: *const Swag.Error, subject: string) fail
{
    if failure.value() is Compress.Zip.ZipError as zip
    {
        if zip.isUnsupported()
        {
            fail unsupportedError("%: %", subject, zip.message)
        }

        fail invalidError("%: %", subject, zip.message)
    }

    try failure.raise()
}

impl Package
{
    // Reads the directory of the package `bytes`, which must outlive the result.
    //
    // Every range is checked here. The content of a file is checked when [[Package.read]] copies it.
    func open(bytes: [..] const u8)->Package fail
    {
        var result: #returntype
        result.bytes = bytes

        var failure: Swag.Error
        catch
        {
            try result.readDirectory()
        } into failure

        try raisePackageFailure(ref failure, "USD package")
        if result.entries.isEmpty()
        {
            fail invalidError("USD package has no file")
        }

        result.entries.sort(func(a, b) => a.offset <=> b.offset)
        for ref entry, index in result.entries
        {
            if result.lookup.contains(entry.path)
            {
                fail invalidError("USD package has two files named \"%\"", entry.path)
            }

            result.lookup.add(entry.path, cast(u32, index))
        }

        return result
    }

    // Reads every record of the central directory.
    private mtd readDirectory() fail
    {
        let bytes     = .bytes
        let tail      = bytes[bytes.count - Math.min(bytes.count, Compress.Zip.EndSearch) until bytes.count]
        let input     = Compress.Zip.memoryReadAt(bytes)
        let directory = try Compress.Zip.findDirectory(tail, bytes.count, input)

        // Without ZIP64 records, the directory ends at the record that the comment follows.
        if directory.end + EndRecordSize != directory.commentOffset
        {
            fail unsupportedError("USD package uses ZIP64 records, which USDZ does not allow")
        }

        if directory.offset > directory.end or directory.size > directory.end - directory.offset
        {
            fail invalidError("USD package has a directory outside of the file")
        }

        let records = bytes[directory.offset until directory.offset + directory.size]
        var at      = 0_u64
        for _ in directory.count
        {
            let record = try Compress.Zip.readEntry(records, at, directory.offset)
            at += record.length
            try .readEntry(ref record.entry, input)
        }
    }

    // Adds the file that a directory record describes.
    private mtd readEntry(record: *const Compress.Zip.Entry, input: Compress.Zip.ReadAt) fail
    {
        let name = cast(string, record.name)
        if not Utf8.isValid(name)
        {
            fail invalidError("USD package has a file name that is not UTF-8")
        }

        if name.count and name[name.count - 1] == '/' and record.uncompressedSize == 0
        {
            return     // A directory holds nothing.
        }

        if not isMemberPath(name)
        {
            fail invalidError("USD package has a file with the invalid name \"%\"", name)
        }

        if record.flags & Compress.Zip.FlagEncrypted
        {
            fail unsupportedError("USD package file \"%\" is encrypted, which USDZ does not allow", name)
        }

        if record.method != Compress.Zip.MethodStored
        {
            fail unsupportedError("USD package file \"%\" is compressed, which USDZ does not allow", name)
        }

        if record.sizes64
        {
            fail unsupportedError("USD package file \"%\" uses ZIP64 records, which USDZ does not allow", name)
        }

        if record.compressedSize != record.uncompressedSize
        {
            fail invalidError("USD package file \"%\" has two sizes", name)
        }

        var failure: Swag.Error
        let offset = catch Compress.Zip.payloadOffset(input, .bytes.count, record) into failure orelse 0
        try raisePackageFailure(ref failure, Format.toString("USD package file \"%\"", name).toString())
        .entries.add(PackageEntry{name, offset, record.uncompressedSize, record.crc32})
    }

    // Returns the path of the layer the package stands for.
    mtd const defaultLayer()->string => .entries[0].path

    // Returns the content of the file `path`, or null when the package has none.
    mtd const find(path: string)->maybe [..] const u8
    {
        let found = .lookup.tryFind(path)
        if not found
        {
            return null
        }

        let entry = ref .entries[found.value]
        return .bytes[entry.offset until entry.offset + entry.size]
    }

    // Returns the content of the file `path` after checking it against its checksum, or null when
    // the package has none.
    mtd const read(path: string)->maybe [..] const u8 fail
    {
        let found = .lookup.tryFind(path)
        if not found
        {
            return null
        }

        let entry   = ref .entries[found.value]
        let content = .bytes[entry.offset until entry.offset + entry.size]
        if Hash.Crc32.compute(content) != entry.crc
        {
            fail invalidError("USD package file \"%\" does not match its checksum", path)
        }

        return content
    }
}

// Writes a package holding `files`, the first one being its default layer.
func writePackage(files: [..] const PackageFile)->Array!{u8} fail
{
    if files.count == 0
    {
        fail invalidError("USD package needs a layer as its first file")
    }

    if files.count >= Swag.U16.Max
    {
        fail limitError("USD package cannot hold % files", files.count)
    }

    // Where a file goes: its local header at `start`, then its name, its padding and its content.
    struct Place
    {
        start:     u64
        extraSize: u64
    }

    var places: Array!{Place}
    var names:  HashSet!{String}
    var directorySize = 0_u64
    var filesEnd      = 0_u64
    for ref file in files
    {
        if not isMemberPath(file.path) or not Utf8.isValid(file.path) or file.path.count > Swag.U16.Max
        {
            fail invalidError("USD package cannot name a file \"%\"", file.path)
        }

        if names.contains(file.path)
        {
            fail invalidError("USD package has two files named \"%\"", file.path)
        }

        names.add(file.path)

        // The padding is an extra field, whose own header takes four bytes.
        let start     = filesEnd
        let unpadded  = start + LocalHeaderSize + file.path.count
        var extraSize = (PackageAlignment - unpadded % PackageAlignment) % PackageAlignment
        if extraSize != 0 and extraSize < 4
        {
            extraSize += PackageAlignment
        }

        filesEnd = unpadded + extraSize + file.bytes.count
        if filesEnd + directorySize >= Swag.U32.Max
        {
            fail limitError("USD package would exceed 4 GB with the file \"%\"", file.path)
        }

        places.add({start, extraSize})
        directorySize += DirectoryHeaderSize + file.path.count
    }

    if filesEnd + directorySize >= Swag.U32.Max
    {
        fail limitError("USD package would exceed 4 GB")
    }

    // Both headers describe a file with the same fields.
    func writeDescription(output: *Array!{u8}, file: PackageFile, crc: u32, extraSize: u64)
    {
        writeU16(output, 10)     // Version needed to extract: 1.0.
        writeU16(output, Compress.Zip.FlagUtf8)
        writeU16(output, 0)     // Stored.
        writeU16(output, 0)     // Time.
        writeU16(output, PackageDate)
        writeU32(output, crc)
        writeU32(output, cast(u32, file.bytes.count))
        writeU32(output, cast(u32, file.bytes.count))
        writeU16(output, cast(u16, file.path.count))
        writeU16(output, cast(u16, extraSize))
    }

    var result: #returntype
    result.reserve(filesEnd + directorySize + EndRecordSize)
    result.count = filesEnd

    // Every file has its own bytes of the package, so they are checked and copied in parallel.
    var checksums: Array!{u32}
    checksums.resize(files.count)
    parallel for |ref result, ref checksums, ref places, files| index in files.count
    {
        let file  = ref files[index]
        let place = places[index]
        let crc   = Hash.Crc32.compute(file.bytes.toSlice())
        checksums[index] = crc

        var header: Array!{u8}
        header.reserve(LocalHeaderSize + file.path.count + place.extraSize)
        writeU32(ref header, LocalSignature)
        writeDescription(ref header, deref file, crc, place.extraSize)
        header.add(file.path.toSlice())
        if place.extraSize != 0
        {
            writeU16(ref header, PaddingFieldId)
            writeU16(ref header, cast(u16, place.extraSize - 4))
            header.resize(LocalHeaderSize + file.path.count + place.extraSize)
        }

        let target = result.storage() + place.start
        Memory.copy(target, header.storage(), header.count)
        Memory.copy(target + header.count, file.bytes.storage(), file.bytes.count)
    }

    for ref file, index in files
    {
        writeU32(ref result, DirectorySignature)
        writeU16(ref result, 10)     // Version made by: 1.0, MS-DOS attributes.
        writeDescription(ref result, file, checksums[index], 0)
        writeU16(ref result, 0)     // Comment.
        writeU16(ref result, 0)     // Disk.
        writeU16(ref result, 0)     // Internal attributes.
        writeU32(ref result, 0)     // External attributes.
        writeU32(ref result, cast(u32, places[index].start))
        result.add(file.path.toSlice())
    }

    writeU32(ref result, EndSignature)
    writeU16(ref result, 0)     // Disk.
    writeU16(ref result, 0)     // Disk of the directory.
    writeU16(ref result, cast(u16, files.count))
    writeU16(ref result, cast(u16, files.count))
    writeU32(ref result, cast(u32, directorySize))
    writeU32(ref result, cast(u32, filesEnd))
    writeU16(ref result, 0)     // Comment.
    return result
}
