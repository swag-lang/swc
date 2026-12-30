#global namespace Compress.Zip
#global public

using Core.Errors

// Reads the entries of a ZIP archive held in memory or in a file.
//
// Opening reads the central directory only. An entry is unpacked on demand by
// [[Core.Compress.Zip.Reader.unpack]] after its local header has been checked against the
// directory, and nothing is written to disk. Entry names come from the archive and are not safe
// paths: validate them before creating a file from one.
//
// A reader of memory borrows the archive bytes, which must stay valid and unchanged.
//
// ```swag
// var reader = try Compress.Zip.Reader.openFile("photos.zip")
// for ref entry, index in reader.entries
// {
//     if entry.uncompressedSize <= 1024 * 1024
//     {
//         let bytes = try reader.unpack(index, maxSize: 1024 * 1024)
//         Console.println(reader.name(index), " ", bytes.count)
//     }
// }
// ```
#[Swag.NoCopy]
struct Reader
{
    public readonly
    {
        entries: Array!{Entry}     // Records in the order of the central directory.
    }

    private
    {
        memory:    [..] const u8 = ""     // Borrowed archive, when not reading a file.
        stream:    File.FileStream        // Open archive, when reading a file.
        directory: Array!{u8}             // Owns the names of a file archive, which the entries borrow.
        fileSize:  u64
        isFile:    bool
    }
}

// Returns the [[Core.Compress.Zip.ReadAt]] of an archive held in `bytes`, which it borrows.
func memoryReadAt(bytes: [..] const u8)->ReadAt
{
    return func|bytes|(offset: u64, buffer: [..] u8)->bool fail
    {
        if offset > bytes.count or buffer.count > bytes.count - offset
        {
            return false
        }

        Memory.copy(buffer.buffer, bytes.buffer + offset, buffer.count)
        return true
    }
}

// Entries a reader accepts by default. Each costs far more than its directory record.
const DefaultMaxEntries = 250_000_u64

impl Reader
{
    // Reads the directory of the archive held in `bytes`, which must outlive the reader.
    func openMemory(bytes: [..] const u8, maxEntries: u64 = DefaultMaxEntries)->Reader fail
    {
        var result: #returntype
        result.memory   = bytes
        result.fileSize = bytes.count
        try result.load(maxEntries)
        return result
    }

    // Opens `fileName` and reads its directory. The file stays open for the life of the reader.
    func openFile(fileName: string, maxEntries: u64 = DefaultMaxEntries)->Reader fail
    {
        var result: #returntype
        result.stream   = #move try File.openRead(fileName)
        result.fileSize = try result.stream.size()
        result.isFile   = true
        try result.load(maxEntries)
        return result
    }

    // Returns the decoded name of the entry `index`.
    mtd const name(index: u64)->String => decodeText(.entries[index].name, cast(bool, .entries[index].flags & FlagUtf8))

    // Unpacks the entry `index`, which must not expand beyond `maxSize` bytes.
    mtd unpack(index: u64, maxSize: u64)->Array!{u8} fail
    {
        let entry = ref .entries[index]
        try checkSupported(entry)
        if entry.uncompressedSize > maxSize
        {
            fail ZipError.from(.TooLarge)
        }

        let read   = .readAt()
        let offset = try payloadOffset(read, .fileSize, entry)
        return try unpack(read, entry, offset)
    }

    private mtd readAt()->ReadAt
    {
        if not .isFile
        {
            return memoryReadAt(.memory)
        }

        return func|reader = me|(offset: u64, buffer: [..] u8)->bool fail { return try reader.stream.readExactAt(offset, buffer) }
    }

    private mtd load(maxEntries: u64) fail
    {
        let read = .readAt()
        var tail: Array!{u8}
        tail.resize(Math.min(.fileSize, EndSearch))
        if tail.count and not (try read(.fileSize - tail.count, tail.toSlice()))
        {
            fail ZipError.from(.TooShort)
        }

        let found = try findDirectory(tail.toSlice(), .fileSize, read)
        if found.count > maxEntries
        {
            fail ZipError.from(.TooManyEntries)
        }

        if found.offset > found.end or found.size > found.end - found.offset
        {
            fail ZipError.from(.DirectoryOutside)
        }

        // The names of a memory archive borrow the caller's bytes, those of a file borrow a copy.
        var data: [..] const u8 = ""
        if .isFile
        {
            .directory.resize(found.size)
            if found.size and not (try read(found.offset, .directory.toSlice()))
            {
                fail ZipError.from(.DirectoryOutside)
            }

            data = .directory.toSlice()
        }
        else
        {
            data = .memory[found.offset until found.offset + found.size]
        }

        var at = 0_u64
        for _ in found.count
        {
            let record = try readEntry(data, at, found.offset, found.prefix)
            at += record.length
            .entries.add(record.entry)
        }
    }
}
