#global public
#global namespace Streaming

using Swag, Core

// How the bytes of a [[Prism.Streaming.Read]] are stored at their source.
//
// A source that decompresses a codec itself, in software or in hardware, says so through
// [[Prism.Streaming.ISource.decompresses]]; the loader decompresses `Zstd` on the CPU before the
// decode of the request, and fails a read of another codec that its source did not decompress.
// The values are those a [[Prism.Streaming.Pack.Writer]] stores in the chunk table of a pack.
enum Codec: u32
{
    None     = 0     // Stored as they are used.
    Zstd     = 1     // One Zstandard frame.
    GDeflate = 2     // Reserved for DirectStorage, which decompresses it on the GPU.
    Kraken   = 3     // Reserved for the PlayStation 5 storage stack, which decompresses it in hardware.
    BcPack   = 4     // Reserved for the Xbox storage stack, which decompresses it in hardware.
}

// Where a [[Prism.Streaming.Read]] delivers its bytes.
enum ReadTarget
{
    Staging     // Into `destination`, memory of the loader.
    Device      // Into a GPU buffer the owner names by `deviceTarget`, for a source that writes there directly.
}

// One chunk of a [[Prism.Streaming.Read]] left to the loader to check and decompress.
//
// A source that does neither lists the chunks of a read in `Read.chunks`.
struct ReadChunk
{
    public
    {
        storedOffset: u64     // First byte of the chunk in `Read.stored`.
        storedSize:   u64     // Bytes of the chunk as stored.
        outputSize:   u64     // Bytes of the chunk once decompressed.
        codec:        Codec = .None     // Storage of the chunk.
        hash:         u64     // xxHash64 of the stored bytes.
        skip:         u64     // Bytes of its output before the ones the read wants.
        used:         u64     // Bytes of its output the read wants, which follow those of the chunks before it in `destination`.
    }
}

// One byte-range read of a batch given to an [[Prism.Streaming.ISource]].
//
// The loader fills the request fields and owns the record; the source fills the outcome and
// hands the record back through [[Prism.Streaming.CompletionQueue.push]] exactly once. A source
// that decompresses `codec` writes `outputSize` bytes into `destination` and sets
// `decompressed`; otherwise it writes the `size` stored bytes. The bytes start at the first byte
// of `destination`, which may be larger: a source may write past them up to its end, such as a
// direct read rounded up to whole device blocks.
//
// A source that stores a range as independent chunks, each with its codec and hash, as a pack
// does, may instead put their stored bytes in `stored` and list them in `chunks`: the loader then
// checks and decompresses them into `destination` on a decode worker
// ([[Prism.Streaming.Read.unpackChunks]]), so that the thread completing the I/O only moves bytes.
struct Read
{
    public
    {
        resource:     String                    // Name of the resource read, such as a file path.
        offset:       u64                       // First byte of the stored range.
        size:         u64                       // Stored bytes of the range.
        codec:        Codec      = .None        // Storage of the range.
        outputSize:   u64                       // Bytes once decompressed; `size` when `codec` is `None`.
        target:       ReadTarget = .Staging     // Where the bytes go.
        deviceTarget: u64                       // Opaque name of the GPU buffer of a `Device` read, chosen by its owner.
        deviceOffset: u64                       // Byte offset in that buffer.
        destination:  [..] u8    = []           // Memory of a `Staging` read, at least as large as the bytes it receives.
        decompressed: bool                      // Set by a source that decompressed the range itself.
        failed:       bool                      // Set by a source that could not read the range.
        error:        String                    // Why the read failed.
        stored:       Array!{u8}                // Stored bytes of `chunks`, which the source moved there.
        chunks:       Array!{ReadChunk}         // Chunks the loader checks and decompresses into `destination`; empty when the source wrote it.
    }

    owner:               maybe *void     // The request the read belongs to.
    profileCapture:      maybe *ProfileSnapshot
    profileLoadId:       u64
    profileAsset:        String
    profileType:         ProfileAssetType = .Unspecified
    borrowedDestination: bool     // The loader reads into memory supplied by its caller.
    verifyBorrowedChunks: bool     // Keep the chunk checks for a borrowed destination in a local pack.
    checkInPlace:        bool     // Contiguous raw chunks are already in the destination and only need hash checks.
    transientFile:       bool     // Keep a file handle only for this read, so eviction can recover its disk space.
    stampFile:           bool     // Read the current file and report the version of its handle.
    fileStamp:           Cook.SourceStamp
}

private var g_ProfileLoadCount: Swag.AtomicValue!{u64}

internal struct ReadProfile
{
    work:      ProfileWork
    asset:     String
    assetType: ProfileAssetType = .Unspecified
    bytes:     u64
}

internal impl ReadProfile
{
    mtd const finish()
        where ends any ProfileSnapshot.pipelineSpans
        where ends any ProfileSnapshot.streaming => .work.finish(.asset, .bytes, .assetType)
}

impl Read
{
    internal mtd observeFile(stream: *const File.FileStream)
    {
        if .stampFile
        {
            .fileStamp = catch Cook.SourceIndex.stampOf(try stream.version()) orelse Cook.SourceStamp{}
        }
    }

    // A read and its decode run in order, even when they use different workers.
    // Allocate their shared ID only when there is a capture to publish it to.
    internal mtd profileWork(capture: *ProfileSnapshot, name: string)->ProfileWork
        where result from capture or name
    {
        var work = capture.beginWork(name)
        if work.capture and .owner
        {
            if not .profileLoadId
            {
                .profileLoadId = g_ProfileLoadCount.add(1) + 1
            }

            work.loadId = .profileLoadId
        }

        return work
    }

    internal mtd beginProfile(name: string)->ReadProfile
        where result from me or name
    {
        let work = .profileCapture ? .profileWork(.profileCapture, name) : ProfileWork{}
        if not work.capture
        {
            return {}
        }

        // A completion can publish and recycle the read before the event is written.
        return {work, .profileAsset, .profileType, .size}
    }

    // Records that the read failed with `message`; the source then pushes it as usual.
    mtd setFailed(message: string)
    {
        .failed = true
        .error  = String.from(message)
    }

    // Checks each of `chunks` against its hash and writes the bytes the read wants of it to
    // `destination`, decompressed, one chunk after the other; then frees `stored` and `chunks`.
    //
    // The loader calls it on a decode worker; a caller that reads through a source without a
    // loader calls it once the read completes. Fails with [[Core.Errors.InvalidFormatError]] when
    // a chunk lies outside `stored` or `destination`, does not match its hash or does not
    // decompress to its output size, and with [[Core.Errors.UnsupportedFormatError]] when its
    // codec is one only a platform storage stack decompresses.
    mtd unpackChunks() fail
        where ends .chunks
        where ends .stored
    {
        try .unpackChunks(null)
    }

    internal mtd unpackChunks(hashTicks: maybe *u64) fail
        where ends .chunks
        where ends .stored
    {
        let stored:   [..] const u8 = .checkInPlace ? .destination[0 until .size] : .stored.toSlice()
        var written = 0_u64
        var inflated: Array!{u8}
        for chunk in .chunks
        {
            if chunk.storedOffset > stored.count or
               chunk.storedSize > stored.count - chunk.storedOffset or
               chunk.skip > chunk.outputSize or
               chunk.used > chunk.outputSize - chunk.skip or
               chunk.used > .destination.count - written
            {
                fail Errors.InvalidFormatError{"a chunk lies outside the bytes of its read"}
            }

            let bytes = stored[chunk.storedOffset until chunk.storedOffset + chunk.storedSize]
            let started = hashTicks ? Time.monotonicTicks() : 0
            let hash    = Hash.xxHash64(bytes)
            if hashTicks
            {
                deref hashTicks += Time.monotonicTicks() - started
            }

            if hash != chunk.hash
            {
                fail Errors.InvalidFormatError{"a stored chunk is damaged"}
            }

            var target = .destination[written until written + chunk.used]
            switch chunk.codec
            {
            case .None:
                if chunk.storedSize != chunk.outputSize
                {
                    fail Errors.InvalidFormatError{"a stored chunk does not have its output size"}
                }

                if not .checkInPlace
                {
                    Memory.copy(target.buffer, bytes.buffer + chunk.skip, target.count)
                }

            case .Zstd:
                if chunk.skip == 0 and chunk.used == chunk.outputSize
                {
                    if try Compress.Zstd.decompressInto(target, bytes) != target.count
                    {
                        fail Errors.InvalidFormatError{"a stored chunk does not have its output size"}
                    }
                }
                else
                {
                    if inflated.capacity < chunk.outputSize
                    {
                        inflated.free()
                    }

                    inflated.resizeUninitialized(chunk.outputSize)
                    if try Compress.Zstd.decompressInto(inflated.toSlice(), bytes) != chunk.outputSize
                    {
                        fail Errors.InvalidFormatError{"a stored chunk does not have its output size"}
                    }

                    Memory.copy(target.buffer, unwrap inflated.buffer + chunk.skip, target.count)
                }

            default:
                fail Errors.UnsupportedFormatError{"the chunk is stored in a codec only a platform storage stack decompresses"}
            }

            written += chunk.used
        }

        .stored.free()
        .chunks.free()
        .checkInPlace    = false
    }
}

// Where a source returns the reads it has completed, in batches.
//
// Pushing a batch wakes the loader that owns the queue, on the pushing thread, so the next stage
// of the requests starts without waiting for the next [[Prism.Streaming.Loader.pump]]. Any thread
// may push. The queue must outlive every read pushed to it.
#[Swag.NoCopy]
struct CompletionQueue
{
    mutex:   Mutex
    reads:   Array!{*Read}
    notify:  maybe func||()        // Called after each push, outside the lock.
    active:  AtomicValue!{u32}     // Pushes not yet returned, which the owner waits for before it goes.
    pending: AtomicValue!{u32}     // The queue contains a completed read ready for its owner.
}

impl CompletionQueue
{
    // Returns completed reads to their loader.
    mtd push(reads: [..] const (*Read))
        where ends .reads
    {
        if not reads.count
        {
            return
        }

        discard .active.add(1)
        defer discard .active.sub(1)
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            .reads.add(reads)
            .pending.storeRelease(1)
        }

        if let notify = .notify
        {
            notify()
        }
    }

    // Moves the completed reads into `reads`.
    //
    // The loader that owns the queue harvests it this way; so does any other owner, such as a
    // source that reads through another source.
    mtd take(reads: *Array!{*Read})
        where ends reads
    {
        .mutex.lock()
        defer .mutex.unlock()
        reads.add(.reads.toSlice())
        .reads.clear()
        .pending.storeRelease(0)
    }
}

// Reads byte ranges of resources in batches: files today, packs, network and platform storage
// stacks later.
//
// The loader hands a source every read it starts at once, as one batch, and harvests the
// completions in batches, as a DirectStorage queue or an `io_uring` ring does; a source never
// blocks the caller of `submit` for its I/O. A source may own decompression: it reports the codecs
// it decompresses, and reads that target a GPU buffer go only to a source that writes there.
interface ISource
{
    // Returns whether the source decompresses `codec` itself, into the destination of the read.
    mtd decompresses(codec: Codec)->bool

    // Starts every read of `reads`.
    //
    // Each read is pushed to `completions` once it has completed or failed, from any thread,
    // possibly before `submit` returns.
    mtd submit(reads: [..] const (*Read), completions: *CompletionQueue)
        where me keeps completions
        where ends any FileRing
        where ends completions.reads
        where ends me
}

// A source of resources held in memory, which completes each batch inside `submit`.
//
// It serves embedded data, generated data and tests. A missing resource or a range outside it
// fails the read.
#[Swag.NoCopy]
struct MemorySource
{
    mutex:     Mutex
    resources: HashTable!{String, #type [..] const u8}
}

impl MemorySource
{
    // Serves `bytes` under `name`; the bytes must outlive the source. Replaces an earlier entry.
    mtd add(name: string, bytes: [..] const u8)
        where .resources keeps bytes
    {
        .mutex.lock()
        defer .mutex.unlock()
        .resources.add(String.from(name), bytes)
    }
}

impl ISource for MemorySource
{
    mtd impl decompresses(_: Codec)->bool => false

    mtd impl submit(reads: [..] const (*Read), completions: *CompletionQueue)
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for read in reads
            {
                let entry = .resources.tryFind(read.resource)
                if not entry
                {
                    read.setFailed("the resource does not exist")
                    continue
                }

                let bytes = entry.value
                if read.offset > bytes.count or
                   read.size > bytes.count - read.offset or
                   read.size > read.destination.count
                {
                    read.setFailed("the range is outside the resource")
                    continue
                }

                Memory.copy(read.destination.buffer, bytes.buffer + read.offset, read.size)
            }
        }

        completions.push(reads)
    }
}
