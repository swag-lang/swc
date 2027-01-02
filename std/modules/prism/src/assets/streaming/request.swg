#global public
#global namespace Streaming

using Swag, Core

// Staging memory that a loader has on any machine, and keeps between reads.
internal const MinStagingBytes = 256 * 1024 * 1024_u64

// Limits of a [[Prism.Streaming.Loader]].
struct LoaderOptions
{
    public
    {
        maxReadsInFlight:   u32                                 // Reads given to sources and not yet harvested; zero for one per processor, 16 at least.
        maxDecodesInFlight: u32                                 // Decodes running at once; zero for one per processor.
        stagingBudget:      u64                                 // Staged data and read reservations allowed before admission pauses, including temporary decompression buffers. Zero for a share of the free memory, 256 MiB at least.
        submitOnWorker:     bool                                // Whether to submit selected reads to sources on a dedicated thread. Manual loaders submit inside `pump`.
        manual:             bool                                // Whether requests advance only inside `pump`, decodes included, for deterministic tests.
        decodePriority:     Swag.TaskPriority = .Background     // Priority of the decodes on the runtime pool: `Normal` for loads a frame waits to show, which must not queue behind other background work.
    }
}

// Names one holder's claim on a load of a [[Prism.Streaming.Loader]]; the zero value names none.
//
// A handle stays valid until its holder releases it; afterwards its generation no longer matches
// and every query answers as for a released request.
struct Request
{
    index:      u32
    generation: u32
}

impl Request
{
    // Returns whether the handle was returned by a request; it may have been released since.
    mtd const isValid()->bool => .index != 0

    // Returns whether both handles name the same claim.
    mtd const opEquals(other: Request)->bool => .index == other.index and .generation == other.generation

    // Returns a number that differs between the handles of one loader.
    //
    // Holders use it to key a table of what they attach to their handles.
    mtd const id()->u64 => (cast(u64, .generation) << 32) | .index
}

// Where a request is in its life.
enum RequestState
{
    Released     // The handle was released, or never named a request.
    Queued       // Waiting for its read to start.
    Reading      // Its read is with the source.
    Waiting      // Read, waiting for dependencies or decode capacity.
    Decoding     // Decompressed and decoded on a worker.
    Ready        // Its data can be used, until the handle is released.
    Failed       // It could not be read or decoded; [[Prism.Streaming.Loader.error]] says why.
}

internal enum MeshBoundsInput
{
    None
    Geometry
    Cooked
}

// Describes a request given to [[Prism.Streaming.Loader.request]].
struct RequestDesc
{
    public
    {
        source:     maybe ISource                         // Where the bytes are read; null for a request that reads nothing.
        resource:   string             = ""               // Name of the resource in the source.
        offset:     u64                                   // First byte of the stored range.
        size:       u64                                   // Stored bytes of the range; zero reads nothing and decodes once `after` is ready.
        codec:      Codec              = .None            // Storage of the range.
        outputSize: u64                                   // Bytes once decompressed; ignored when `codec` is `None`.
        priority:   f32                                   // Urgency: higher reads and decodes first.
        key:        u64                                   // Identity shared by identical requests, which then load once; zero for none.
        after:      [..] const Request = []               // Requests whose data the decode reads; they must be ready first.
        decode:     maybe func||(*DecodeContext) fail     // Turns the bytes read into the data delivered; null delivers them as read.
        parameters: [..] const u8      = []               // Bytes the loader keeps for the decode ([[Prism.Streaming.DecodeContext.parameters]]), for what does not fit in the captures of its closure.
    }

    profileAsset: string = ""
    profileStage: string = "Decode streamed asset"
    profileType:  ProfileAssetType = .Unspecified
    verifyBorrowedChunks: bool
    cookMemory:   Shared!{Cook.MemoryCharge}
    cookInput:    bool                     // `cookMemory` pays for a later decode that reads this result.
    decodeFile:   Shared!{PrimitiveFile}   // Keeps a replaceable terrain file alive for its decode.
    meshBounds:   MeshBoundsInput
    stampFile:    bool
    transientFile: bool     // Open the file named at read time without retaining its handle.
    serialRead:   bool      // Admit one of these reads at a time through the end of its decode.

    // Called once per load under the loader lock, even when several tickets share it.
    queued:  maybe func||()
    skipped: maybe func||(RequestFailureKind)     // The decode never ran. A cancelled load passes .None.
}

// What a decode function reads and writes.
//
// The function runs on a worker. It reads `input` and the data of the requests it depends on,
// and fills `output`, which becomes the data of the request. A long decode can return early when
// [[Prism.Streaming.DecodeContext.isCancelled]] answers true.
struct DecodeContext
{
    public
    {
        input:      [..] const u8 = ""     // The bytes read, decompressed.
        parameters: [..] const u8 = ""     // The parameters of the request, as [[Prism.Streaming.RequestDesc.parameters]] gave them.
        output:     Array!{u8}             // The data delivered; empty until the function fills it.
    }

    dependencies: Array!{#type [..] const u8}
    loader:       maybe *Loader
    internal sourceChanged: bool     // A replacement can serve its own reader only.
    internal sourceReadInvalid: bool // A retained source changed and must be read again.
    entry:        maybe *LoadEntry
    profile:      StreamingPhases
    publication:  Cook.Publication
    cookMemory:   Shared!{Cook.MemoryCharge}
    packBytes:    u64     // Bytes of the packs the decode queued, which share its charge until they are written.
    retryMemory:  bool
    memoryRevision: u64
}

impl DecodeContext
{
    // Returns the data of the `index`-th request of `RequestDesc.after`.
    mtd const dependency(index: u64)->[..] const u8 => .dependencies[index]

    // Returns the number of requests the request depends on.
    mtd const dependencyCount()->u64 => .dependencies.count

    // A decode that owns its parsed data can release the borrowed source ranges
    // before continuing with a memory-intensive stage.
    internal mtd releaseSourceRanges()
    {
        .dependencies.clear()
        if let loader = .loader
        {
            loader.releaseDecodeRanges(unwrap .entry)
        }
    }

    // Accounts for an optional result of a decode that has no input allocation.
    internal mtd reserveSourceOutput(bytes: u64)->bool
    {
        if let loader = .loader
        {
            return loader.reserveSourceOutput(unwrap .entry, bytes)
        }

        return false
    }

    // Parks a raw decode without giving up its source. Call before producing output or
    // releasing any dependency. The next cook memory change makes it eligible again.
    internal mtd retryAfterCookMemory(revision: u64)
    {
        .retryMemory    = true
        .memoryRevision = revision
    }

    // Returns whether every holder released the request: its result will be discarded.
    mtd const isCancelled()->bool => .entry?.cancelled.isRaised() orelse false

    // The flag stays valid while this decode owns its load entry.
    internal mtd const cancellationFlag()->maybe *const Swag.AtomicFlag
        where result from me
    {
        if let entry = .entry
        {
            return ref entry.cancelled
        }

        return null
    }

    internal mtd const fileStamp()->Cook.SourceStamp
    {
        if let entry = .entry
        {
            return entry.read.fileStamp
        }

        return {}
    }
}

// Counters of a [[Prism.Streaming.Loader]], as [[Prism.Streaming.Loader.stats]] reports them.
struct LoaderStats
{
    public
    {
        queued:           u32     // Loads waiting for their read.
        reading:          u32     // Reads with a source.
        waiting:          u32     // Loads read and waiting for their dependencies or a decode slot.
        decoding:         u32     // Decodes running.
        ready:            u32     // Loads ready or failed, held by their requests.
        stagingBytes:     u64     // Staged data and reserved temporary read buffers.
        peakStagingBytes: u64     // Largest simultaneous staging charge.
        stagingCapacity:  u64     // Bytes allocated by the loader's staging arena, including its free blocks.
        bytesRead:        u64     // Stored bytes read since creation.
        completed:        u64     // Loads that became ready.
        failed:           u64     // Loads that failed.
        cancelled:        u64     // Loads released before they became ready.
        coalesced:        u64     // Requests that joined a load already requested.
        batches:          u64     // Batches of reads given to sources.
    }
}

internal enum RequestFailureKind
{
    None
    Read
    Decode
    Dependency
    DependencyRead
    OtherSource
}
