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
        identity: u64     // Fingerprint of the observed file version; zero when unknown.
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
// hashed: its size, last write time and version fingerprint, which includes the file's identity
// and change time. The digest is trusted only while the file has that same stamp. The
// decision to cook again therefore depends only on content: a file touched without changing keeps
// its key, after one more hash.
//
// A file written shortly before it was hashed could be written again within the precision of its
// last write time (two seconds on some network and FAT volumes) without changing its stamp. Such
// an entry is "racy": it is not recorded, and the range is hashed again on its next use, until
// the file is older than the racy window. Where the source cannot report all changes through
// its metadata, [[Prism.Cook.CacheOptions.verifySources]] hashes every input each time.
//
// The index is safe to use from several threads. It is saved to a file of its own, normally in
// the local tier of a [[Prism.Cook.Cache]], through a temporary file and a rename.
#[Swag.NoCopy]
struct SourceIndex
{
    mutex:      Mutex
    entries:    HashTable!{String, SourceRecord}
    entryBytes: u64
    internal maxEntryBytes: u64 = 16 * 1024 * 1024
    path:       String
    racyTicks:  u64
    lastUse:    u64     // Recency of the last entry used.
    dirty:      bool
    counters:   SourceIndexStats
}

#[Swag.NoDoc]
struct SourceRecord
{
    stamp:  SourceStamp
    digest: Hash.Md5.Digest
    used:   u64     // In-memory recency. The on-disk order preserves it without changing version.
}

private struct SourceIndexOrder
{
    name: String
    used: u64
}

// Shares a synchronous observation between consecutive ranges of the same source file. A later
// lookup must observe the file again, since it may have changed.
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

// A burst of streamed lookups shares one worker observation of each path. The burst owns
// the initial tickets, and the dependent lookups keep them alive after it returns.
#[Swag.NoCopy]
internal struct SourceStampRequests
{
    loader:   maybe *Streaming.Loader
    requests: HashTable!{String, Streaming.Request}
}

internal struct SourceObservation
{
    stamp: SourceStamp
    at:    u64
}

internal impl SourceStampRequests
{
    mtd opDrop()
    {
        if let loader = .loader
        {
            for _, request in .requests
            {
                loader.release(request)
            }
        }
    }

    mtd requestOf(loader: *Streaming.Loader, path: string, priority: f32, asset: string, assetType: ProfileAssetType)->Streaming.Request
        where .loader keeps loader
    {
        Swag.assert(not .loader or .loader == loader, "a source observation belongs to one loader")
        if let entry = .requests.tryFind(path)
        {
            return entry.value
        }

        let decode = func||(context: *Streaming.DecodeContext) fail
        {
            let at = cast(u64, Time.Timestamp.utcNow().ticks)
            let observed = catch SourceIndex.stampOf(cast(string, context.parameters)) orelse SourceStamp{}
            appendValue(ref context.output, SourceObservation{observed, at})
            context.output.add(context.parameters)
        }

        let request = loader.request({priority: priority, decode: decode, parameters: path, profileAsset: asset,
                                      profileStage: "Read cook source metadata", profileType: assetType})
        discard .requests.add(String.from(path), request)
        .loader = loader
        return request
    }
}

impl SourceIndex
{
    // Identifies a saved index: "SWAGSRCI" read as a little-endian u64.
    const Magic = 0x4943525347415753_u64

    // Version of the layout of a saved index.
    const Version = 2_u32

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
                .entryBytes = 0
            }
        }
    }

    // Returns the stamp of the file `path`.
    func stampOf(path: string)->SourceStamp fail
    {
        let version = catch File.version(path)
        {
            // Some filesystems provide the length without a stable identity.
            let info = try File.info(path)
            return SourceStamp{size: info.size}
        }

        return stampOf(version)
    }

    internal func stampOf(version: File.Version)->SourceStamp
    {
        let modified = version.lastWriteTime()
        var result: #returntype
        result.size = version.size()
        if modified.isValid()
        {
            result.modified = cast(u64, Time.Timestamp.fromDateTime(modified).ticks)
            result.identity = version.fingerprint()
        }

        return result
    }

    // Returns the digest recorded for `input` under `stamp`, if any.
    mtd find(input: Input, stamp: SourceStamp)->struct {found: bool, digest: Hash.Md5.Digest}
    {
        .mutex.lock()
        defer .mutex.unlock()
        .counters.lookups += 1
        var result: #returntype
        if let entry = .entries.tryFind(nameOf(input))
        {
            if Memory.compare(ref entry.value.stamp, ref stamp, #sizeof(SourceStamp)) == 0
            {
                .counters.hits   += 1
                entry.value.used = .nextUse()
                result.found     = true
                result.digest    = entry.value.digest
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
            if .entries.tryFind(name)
            {
                .entries.remove(name)
                .entryBytes -= entrySize(name)
                .dirty      = true
            }

            return
        }

        .keep(name, {stamp, digest, .nextUse()})
        if .entryBytes > .maxEntryBytes
        {
            .trim(.maxEntryBytes - .maxEntryBytes / 4)
        }

        .dirty = true
    }

    // Returns the digest of the bytes of `input`, from the index when the file has the stamp it
    // was hashed under, by reading the range otherwise. With `verify`, always reads the range.
    //
    // Fails when the file cannot be read or the range lies outside it.
    mtd digestOf(input: Input, verify = false)->Hash.Md5.Digest fail
    {
        if not verify
        {
            let known = .find(input, try stampOf(input.path))
            if known.found
            {
                return known.digest
            }
        }

        return try .digestFile(input, cast(u64, Time.Timestamp.utcNow().ticks))
    }

    internal mtd digestFile(input: Input, hashedAt: u64, expected: SourceStamp = {}, destination: [..] u8 = [])->Hash.Md5.Digest fail
    {
        var stream = try File.openRead(input.path)
        let opened = catch stampOf(try stream.version()) orelse SourceStamp{}
        if expected.modified and Memory.compare(ref expected, ref opened, #sizeof(SourceStamp)) != 0
        {
            fail Errors.InvalidFormatError{"the cook source changed before its range was hashed"}
        }

        let size   = opened.modified ? opened.size : try stream.size()
        let digest = try .hash(input, ref stream, size, destination)
        // A replaced path must still identify the version held by the stream before the read.
        let after = catch stampOf(input.path) orelse SourceStamp{}
        if opened.modified and Memory.compare(ref after, ref opened, #sizeof(SourceStamp)) == 0
        {
            .record(input, opened, digest, hashedAt)
        }
        else if expected.modified
        {
            fail Errors.InvalidFormatError{"the cook source changed while its range was hashed"}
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

        let directory = Path.directoryName(.path) orelse ""
        if directory.count
        {
            try Directory.create(directory, true)
        }

        let lockPath = String.join(.path.toString(), ".lock")
        var writer: File.FileStream
        let started  = monotonicMilliseconds()
        while not writer.isOpen()
        {
            writer = try tryLockLocalWriter(lockPath)
            if not writer.isOpen()
            {
                if Swag.jit() or monotonicMilliseconds() - started >= 2000
                {
                    fail Swag.SystemError{"the source index writer is busy"}
                }

                Threading.Thread.sleep(2_ms)
            }
        }

        // Every process started from its own snapshot. Read the last published
        // entries with the lock held before replacing that snapshot.
        catch .load(merge: true)

        .trim(.maxEntryBytes)
        let names = .newestFirst()
        var bytes: Array!{u8}
        bytes.reserve(.entryBytes + #sizeof(u64) + 2 * #sizeof(u32))
        appendValue(ref bytes, Magic)
        appendValue(ref bytes, Version)
        appendValue(ref bytes, cast(u32, names.count))
        for entry in names
        {
            let record = unwrap .entries.tryFind(entry.name)
            appendValue(ref bytes, cast(u32, entry.name.count))
            bytes.add(entry.name.toSlice())
            appendValue(ref bytes, record.value.stamp)
            appendValue(ref bytes, record.value.digest)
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
    // Returns the recency of an entry used now, above every other one even when the clock gives the same time twice.
    mtd nextUse()->u64
    {
        .lastUse = Math.max(.lastUse + 1, cast(u64, Time.Timestamp.utcNow().ticks))
        return .lastUse
    }

    func entrySize(name: String)->u64
        => #sizeof(u32) + name.count + #sizeof(SourceStamp) + #sizeof(Hash.Md5.Digest)

    mtd keep(name: String, record: SourceRecord)
    {
        if not .entries.tryFind(name)
        {
            .entryBytes += entrySize(name)
        }

        .entries.add(name, record)
    }

    mtd newestFirst()->Array!{SourceIndexOrder}
    {
        var names: #returntype
        names.reserve(.entries.count)
        for name, record in .entries
        {
            names.add({name, record.used})
        }

        names.sort(func||(a, b: SourceIndexOrder)->s32 => b.used <=> a.used)
        return names
    }

    mtd trim(budget: u64)
    {
        if .entryBytes <= budget
        {
            return
        }

        let names = .newestFirst()
        for index in reversed(names.count)
        {
            let name = names[index].name
            .entries.remove(name)
            .entryBytes -= entrySize(name)
            if .entryBytes <= budget
            {
                return
            }
        }
    }

    // Returns the name of the entry of `input`.
    func nameOf(input: Input)->String => Format.toString("%|%|%", input.path, input.offset, input.size)

    // Reads and hashes the bytes of `input` in a file of `fileSize` bytes.
    mtd hash(input: Input, stream: *File.FileStream, fileSize: u64, destination: [..] u8)->Hash.Md5.Digest fail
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

        Swag.assert(not destination.count or destination.count == size)
        var scratch: Array!{u8}
        if not destination.count
        {
            scratch.resizeUninitialized(Math.min(size, BlockSize))
        }

        var md5: Hash.Md5
        var done = 0_u64
        while done < size
        {
            let count = Math.min(size - done, BlockSize)
            let block = destination.count ? destination[done until done + count] : scratch.toSlice()[0 until count]
            if not try stream.readExactAt(input.offset + done, block)
            {
                fail Errors.InvalidFormatError{"the input file ended before its range"}
            }

            md5.update(block)
            done += count
        }

        .mutex.lock()
        defer .mutex.unlock()
        .counters.hashed      += 1
        .counters.bytesHashed += size
        return md5.finalize()
    }

    // Reads the entries of the saved index; fails when it is not one of this version.
    mtd load(merge = false) fail
    {
        var file = try File.open(.path, .Open, .Read, .Read | .Delete)
        let size = try file.size()
        if size > .maxEntryBytes + #sizeof(u64) + 2 * #sizeof(u32)
        {
            fail Errors.InvalidFormatError{"the source index exceeds its size limit"}
        }

        var bytes: Array!{u8}
        bytes.resizeUninitialized(size)
        if not try file.readExact(bytes.toSlice())
        {
            fail Errors.InvalidFormatError{"the source index is truncated"}
        }

        var reader = ByteReader{bytes: bytes.toSlice()}
        if try reader.value!{u64}() != Magic or try reader.value!{u32}() != Version
        {
            fail Errors.InvalidFormatError{"the source index has another format"}
        }

        let count = try reader.value!{u32}()
        for rank in count
        {
            let size   = try reader.value!{u32}()
            let name   = try reader.take(size)
            let stamp  = try reader.value!{SourceStamp}()
            let digest = try reader.value!{Hash.Md5.Digest}()
            let key    = String.from(cast(string, name))
            if merge
            {
                if let current = .entries.tryFind(key) where current.value.stamp.modified >= stamp.modified
                {
                    continue
                }
            }

            .keep(key, {stamp, digest, cast(u64, count - rank)})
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
    try writeReplacing(path, func|bytes|(stagedPath: string) fail
    {
        if try File.writeAllBytes(stagedPath, bytes) != bytes.count
        {
            fail Errors.InvalidFormatError{"the file was not written whole"}
        }
    }, minimumFreeSpace, requireRemote)
}

#[Swag.NoDoc]
func writeReplacing(path: string, write: func||(string) fail, minimumFreeSpace: u64 = 0, requireRemote = false) fail
{
    let directory = Path.directoryName(path) orelse ""
    if directory.count
    {
        try Directory.create(directory, true)
    }

    var staged = File.stage(path)
    try write(staged.path.toString())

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
