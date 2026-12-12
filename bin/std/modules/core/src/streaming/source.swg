#global public
#global namespace Streaming

using Swag

// How the bytes of a [[Core.Streaming.Read]] are stored at their source.
//
// A source that decompresses a codec itself, in software or in hardware, says so through
// [[Core.Streaming.ISource.decompresses]]; the loader decompresses `Zstd` on the CPU before the
// decode of the request, and fails a read of another codec that its source did not decompress.
// The values are those a [[Core.Streaming.PackWriter]] stores in the chunk table of a pack.
enum Codec: u32
{
    None     = 0     // Stored as they are used.
    Zstd     = 1     // One Zstandard frame.
    GDeflate = 2     // Reserved for DirectStorage, which decompresses it on the GPU.
    Kraken   = 3     // Reserved for the PlayStation 5 storage stack, which decompresses it in hardware.
    BcPack   = 4     // Reserved for the Xbox storage stack, which decompresses it in hardware.
}

// Where a [[Core.Streaming.Read]] delivers its bytes.
enum ReadTarget
{
    Staging     // Into `destination`, memory of the loader.
    Device      // Into a GPU buffer the owner names by `deviceTarget`, for a source that writes there directly.
}

// One byte-range read of a batch given to an [[Core.Streaming.ISource]].
//
// The loader fills the request fields and owns the record; the source fills the outcome and
// hands the record back through [[Core.Streaming.CompletionQueue.push]] exactly once. A source
// that decompresses `codec` writes `outputSize` bytes into `destination` and sets
// `decompressed`; otherwise it writes the `size` stored bytes. The bytes start at the first byte
// of `destination`, which may be larger: a source may write past them up to its end, such as a
// direct read rounded up to whole device blocks.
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
        destination:  [..] u8 = []              // Memory of a `Staging` read, at least as large as the bytes it receives.
        decompressed: bool                      // Set by a source that decompressed the range itself.
        failed:       bool                      // Set by a source that could not read the range.
        error:        String                    // Why the read failed.
    }

    owner: maybe *void     // The request the read belongs to.
}

impl Read
{
    // Records that the read failed with `message`; the source then pushes it as usual.
    mtd setFailed(message: string)
    {
        .failed = true
        .error  = String.from(message)
    }
}

// Where a source returns the reads it has completed, in batches.
//
// Pushing a batch wakes the loader that owns the queue, on the pushing thread, so the next stage
// of the requests starts without waiting for the next [[Core.Streaming.Loader.pump]]. Any thread
// may push. The queue must outlive every read pushed to it.
#[Swag.NoCopy]
struct CompletionQueue
{
    mutex:  Mutex
    reads:  Array!{*Read}
    notify: maybe func||()     // Called after each push, outside the lock.
    active: AtomicValue!{u32}  // Pushes not yet returned, which the owner waits for before it goes.
}

impl CompletionQueue
{
    // Returns completed reads to their loader.
    mtd push(reads: [..] *Read)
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
    {
        .mutex.lock()
        defer .mutex.unlock()
        reads.add(.reads.toSlice())
        .reads.clear()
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

    // Starts every read of `reads`; each is pushed to `completions` once it has completed or
    // failed, from any thread, possibly before `submit` returns.
    mtd submit(reads: [..] *Read, completions: *CompletionQueue)
}

// A source of resources held in memory, which completes each batch inside `submit`.
//
// It serves embedded data, generated data and tests. A missing resource or a range outside it
// fails the read.
#[Swag.NoCopy]
struct MemorySource
{
    mutex:     Mutex
    resources: HashTable!{String, [..] const u8}
}

impl MemorySource
{
    // Serves `bytes` under `name`; the bytes must outlive the source. Replaces an earlier entry.
    mtd add(name: string, bytes: [..] const u8)
    {
        .mutex.lock()
        defer .mutex.unlock()
        .resources.add(String.from(name), bytes)
    }
}

impl ISource for MemorySource
{
    mtd impl decompresses(_: Codec)->bool => false

    mtd impl submit(reads: [..] *Read, completions: *CompletionQueue)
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
                if read.offset > bytes.count or read.size > bytes.count - read.offset or read.size > read.destination.count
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
