#global public
#global namespace Cook

using Swag, Core

// One input of a recipe: a byte range of a source file, identified by its content.
struct Input
{
    public
    {
        path:   String     // File the range lies in.
        offset: u64        // First byte of the range.
        size:   u64 = Swag.U64.Max     // Bytes of the range; `Swag.U64.Max` for the rest of the file.
    }
}

// What the file system says of a source file, which tells whether it may have changed.
struct SourceStamp
{
    public
    {
        size:     u64     // Bytes of the file.
        modified: u64     // Last write time in 100-nanosecond ticks ([[Core.Time.Timestamp]]); zero when unknown.
        identity: u64     // Identity of the file on its machine ([[Core.File.FileInfo.identity]]); zero when unknown.
    }
}

// Counters of a [[Prism.Cook.SourceIndex]].
struct SourceIndexStats
{
    public
    {
        lookups:     u64     // Inputs whose digest was asked for.
        hits:        u64     // Of them, those the index answered without reading the file.
        hashed:      u64     // Inputs read and hashed.
        bytesHashed: u64     // Bytes read and hashed.
    }
}

// Remembers the content digest of the byte ranges of source files, so that an unchanged file is
// not read again to learn whether it changed.
//
// An entry maps a range to the MD5 digest of its bytes, under the stamp the file had when it was
// hashed: its size, its last write time and its identity (inode on Linux). The digest is trusted
// only while the file has that same stamp; any difference reads and hashes the range again. The
// decision to cook again therefore depends only on content: a file touched without changing keeps
// its key, after one more hash.
//
// A file written shortly before it was hashed could be written again within the precision of its
// last write time (two seconds on some network and FAT volumes) without changing its stamp. Such
// an entry is "racy": it is not recorded, and the range is hashed again on its next use, until
// the file is older than the racy window. A tool that sets a file's write time back to an earlier
// stamp after changing it, with the same size on the same inode, defeats the index; where that
// can happen, [[Prism.Cook.CacheOptions.verifySources]] hashes every input each time.
//
// The index is safe to use from several threads. It is saved to a file of its own, normally in
// the local tier of a [[Prism.Cook.Cache]], through a temporary file and a rename.
#[Swag.NoCopy]
struct SourceIndex
{
    mutex:     Mutex
    entries:   HashTable!{String, SourceRecord}
    path:      String
    racyTicks: u64
    dirty:     bool
    counters:  SourceIndexStats
}

#[Swag.NoDoc]
struct SourceRecord
{
    stamp:  SourceStamp
    digest: Hash.Md5.Digest
}

// Stamps the sources of a burst of lookups made in one call, asking the file system once for the
// ranges that follow each other in one file: opening a scene looks up every mesh and texture of
// one container. It must not outlive the call, since a file changed later has another stamp.
internal struct SourceStamps
{
    path:  String
    stamp: SourceStamp
    known: bool
}

internal impl SourceStamps
{
    // Returns the stamp of the file `path`, or a zero stamp when it cannot be read.
    mtd stampOf(path: string)->SourceStamp
    {
        if not .known or .path != path
        {
            .path  = path
            .stamp = catch SourceIndex.stampOf(path) orelse SourceStamp{}
            .known = true
        }

        return .stamp
    }
}

impl SourceIndex
{
    // Identifies a saved index: "SWAGSRCI" read as a little-endian u64.
    const Magic = 0x4943525347415753_u64

    // Version of the layout of a saved index.
    const Version = 1_u32

    // Bytes read at once while hashing a range.
    const BlockSize = 1024 * 1024_u64

    // Opens the index saved in `path`.
    //
    // The index is empty when there is none or it cannot be read; an empty `path` keeps it in
    // memory. `racyWindow` is the precision of the write times, in milliseconds, that a source
    // must be older than for its digest to be recorded.
    mtd open(path: string, racyWindow: u32)
        where ends .entries
    {
        .path      = path
        .racyTicks = cast(u64, racyWindow) * 10_000
        if path.count and File.exists(path)
        {
            catch .load()
            {
                .entries.clear()
            }
        }
    }

    // Returns the stamp of the file `path`.
    func stampOf(path: string)->SourceStamp fail
    {
        let info = try File.info(path)
        var result: #returntype
        result.size     = info.size
        result.identity = info.identity
        if info.lastWriteTime.isValid()
        {
            result.modified = cast(u64, Time.Timestamp.fromDateTime(info.lastWriteTime).ticks)
        }

        return result
    }

    // Returns the digest recorded for `input` under `stamp`, if any.
    mtd find(input: Input, stamp: SourceStamp)->{found: bool, digest: Hash.Md5.Digest}
    {
        .mutex.lock()
        defer .mutex.unlock()
        .counters.lookups += 1
        var result: #returntype
        if let entry = .entries.tryFind(nameOf(input))
        {
            if Memory.compare(ref entry.value.stamp, ref stamp, #sizeof(SourceStamp)) == 0
            {
                .counters.hits += 1
                result.found   = true
                result.digest  = entry.value.digest
            }
        }

        return result
    }

    // Records that `input` had `digest` under `stamp`, hashed at `hashedAt` (ticks).
    //
    // A racy stamp, or an unknown write time, is forgotten instead.
    mtd record(input: Input, stamp: SourceStamp, digest: Hash.Md5.Digest, hashedAt: u64)
    {
        .mutex.lock()
        defer .mutex.unlock()
        let name = nameOf(input)
        if stamp.modified == 0 or stamp.modified + .racyTicks > hashedAt
        {
            .entries.remove(name)
            return
        }

        .entries.add(name, SourceRecord{stamp, digest})
        .dirty = true
    }

    // Returns the digest of the bytes of `input`, from the index when the file has the stamp it
    // was hashed under, by reading the range otherwise. With `verify`, always reads the range.
    //
    // Fails when the file cannot be read or the range lies outside it.
    mtd digestOf(input: Input, verify = false)->Hash.Md5.Digest fail
    {
        let stamp = try stampOf(input.path)
        if not verify
        {
            let known = .find(input, stamp)
            if known.found
            {
                return known.digest
            }
        }

        let hashedAt = cast(u64, Time.Timestamp.utcNow().ticks)
        let digest   = try .hash(input, stamp.size)

        // The file may have changed while it was read: record only under the stamp it still has.
        let after = try stampOf(input.path)
        if Memory.compare(ref after, ref stamp, #sizeof(SourceStamp)) == 0
        {
            .record(input, stamp, digest, hashedAt)
        }

        return digest
    }

    // Returns the digest of `bytes`, read from `input`, and records it.
    //
    // The digest is recorded under `stamp`, taken before the bytes were read, when the file still
    // has that stamp.
    mtd digestRead(input: Input, stamp: SourceStamp, bytes: [..] const u8, hashedAt: u64)->Hash.Md5.Digest
    {
        let digest = Hash.Md5.compute(bytes)
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            .counters.hashed      += 1
            .counters.bytesHashed += bytes.count
        }

        let after = catch stampOf(input.path) orelse SourceStamp{}
        if Memory.compare(ref after, ref stamp, #sizeof(SourceStamp)) == 0
        {
            .record(input, stamp, digest, hashedAt)
        }

        return digest
    }

    // Writes the index to its file when it changed since it was opened or saved.
    mtd save() fail
    {
        try .save(0)
    }

    internal mtd save(minimumFreeSpace: u64) fail
    {
        .mutex.lock()
        defer .mutex.unlock()
        if not .dirty or not .path.count
        {
            return
        }

        var bytes: Array!{u8}
        appendValue(ref bytes, Magic)
        appendValue(ref bytes, Version)
        appendValue(ref bytes, cast(u32, .entries.count))
        for name, record in .entries
        {
            appendValue(ref bytes, cast(u32, name.count))
            bytes.add(name.toSlice())
            appendValue!{SourceRecord}(ref bytes, record)
        }

        try writeReplacing(.path, bytes.toSlice(), minimumFreeSpace: minimumFreeSpace)
        .dirty = false
    }

    // Returns the counters of the index.
    mtd stats()->SourceIndexStats
    {
        .mutex.lock()
        defer .mutex.unlock()
        return .counters
    }

    // Returns the number of digests the index holds.
    mtd count()->u64
    {
        .mutex.lock()
        defer .mutex.unlock()
        return .entries.count
    }
}

private impl SourceIndex
{
    // Returns the name of the entry of `input`.
    func nameOf(input: Input)->String => Format.toString("%|%|%", input.path, input.offset, input.size)

    // Reads and hashes the bytes of `input` in a file of `fileSize` bytes.
    mtd hash(input: Input, fileSize: u64)->Hash.Md5.Digest fail
    {
        if input.offset > fileSize
        {
            fail Errors.InvalidFormatError{"the input range lies outside its file"}
        }

        let size = input.size == Swag.U64.Max ? fileSize - input.offset : input.size
        if size > fileSize - input.offset
        {
            fail Errors.InvalidFormatError{"the input range lies outside its file"}
        }

        var stream = try File.openRead(input.path)
        var block: Array!{u8}
        block.resize(Math.min(size, BlockSize))
        var md5: Hash.Md5
        var done = 0_u64
        while done < size
        {
            let count = Math.min(size - done, BlockSize)
            if not try stream.readExactAt(input.offset + done, block.toSlice()[0 until count])
            {
                fail Errors.InvalidFormatError{"the input file ended before its range"}
            }

            md5.update(block.toSlice()[0 until count])
            done += count
        }

        .mutex.lock()
        defer .mutex.unlock()
        .counters.hashed      += 1
        .counters.bytesHashed += size
        return md5.finalize()
    }

    // Reads the entries of the saved index; fails when it is not one of this version.
    mtd load() fail
    {
        let bytes  = try File.readAllBytes(.path)
        var reader = ByteReader{bytes: bytes.toSlice()}
        if try reader.value!{u64}() != Magic or try reader.value!{u32}() != Version
        {
            fail Errors.InvalidFormatError{"the source index has another format"}
        }

        let count = try reader.value!{u32}()
        for count
        {
            let size   = try reader.value!{u32}()
            let name   = try reader.take(size)
            let record = try reader.value!{SourceRecord}()
            .entries.add(String.from(cast(string, name)), record)
        }
    }
}

// Appends the bytes of `value` to `bytes`.
#[Swag.NoDoc]
func appendValue!{T}(bytes: *Array!{u8}, value: T)
{
    bytes.add(Swag.makeSlice(cast([*] const u8, ref value), #sizeof(T)))
}

// Reads values one after the other from bytes, failing past their end.
#[Swag.NoDoc]
struct ByteReader
{
    bytes:  [..] const u8
    offset: u64
}

impl ByteReader
{
    // Returns the next `count` bytes.
    mtd take(count: u64)->[..] const u8 fail
    {
        if count > .bytes.count - .offset
        {
            fail Errors.InvalidFormatError{"the data ends before its content"}
        }

        let result = .bytes[.offset until .offset + count]
        .offset += count
        return result
    }

    // Returns the next value of `T`.
    mtd value!{T}()->T fail
    {
        let raw = try .take(#sizeof(T))
        var result: T
        Memory.copy(ref result, raw.buffer, #sizeof(T))
        return result
    }
}

internal struct CacheFreeSpaceError
{
    public using base: Swag.BaseError
}

// Writes `bytes` to `path` through a temporary file of the same directory renamed over it, so that
// a reader never sees the file partly written. Creates the directory.
#[Swag.NoDoc]
func writeReplacing(path: string, bytes: [..] const u8, minimumFreeSpace: u64 = 0, requireRemote = false) fail
{
    let directory = Path.directoryName(path) orelse ""
    if directory.count
    {
        try Directory.create(directory, true)
    }

    var staged = File.stage(path)
    try commitCookFile(ref staged, bytes, directory, minimumFreeSpace, requireRemote)
}

internal func commitCookFile(staged: *File.StagedFile, bytes: [..] const u8, directory: string, minimumFreeSpace: u64 = 0, requireRemote = false) fail
{
    if try File.writeAllBytes(staged.path.toString(), bytes) != bytes.count
    {
        fail Errors.InvalidFormatError{"the file was not written whole"}
    }

    // Include the blocks allocated by the staged write and any concurrent volume usage.
    if minimumFreeSpace
    {
        let volume = try Directory.volumeSpace(directory.count ? directory : ".")
        if volume.available < minimumFreeSpace
        {
            fail CacheFreeSpaceError{"the cook cache write would use the free-space reserve"}
        }
    }

    if requireRemote and not Directory.isRemote(directory)
    {
        fail Swag.SystemError{"the shared cook cache mount is unavailable"}
    }

    try staged.commit(durable: false)
}
