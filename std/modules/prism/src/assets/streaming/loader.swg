#global public
#global namespace Streaming

using Swag, Core

/*
Loads byte ranges of resources asynchronously, by priority, and hands them back ready to use.

A request names a range of a resource on an [[Prism.Streaming.ISource]], a priority, the
requests it depends on, and an optional decode function that turns the bytes read into the bytes
its owner uses, such as the GPU blocks of one texture level. A request of zero bytes reads
nothing: its decode composes the data of the requests it depends on, such as a mesh built from the
byte ranges of its vertex arrays. The loader reads the most urgent
requests first, a bounded number at a time and within a staging memory budget, gives the reads to
their source in batches, then, on the runtime pool at `Background` priority, checks and
decompresses what the source did not and decodes, and delivers the results through
[[Prism.Streaming.Loader.pump]], on the thread that calls it, typically once per frame. Use
[[Prism.Streaming.Loader.tryBatch]] to skip the pump when a worker is updating the loader. Reads
land in page-aligned staging memory that the loader keeps from one read to the next, within its
budget, so a read does not pay the page faults of fresh memory; a range with nothing to check,
decode or inflate is ready as it lands and is delivered from that memory.

Each call to [[Prism.Streaming.Loader.request]] returns a handle that its holder releases with
[[Prism.Streaming.Loader.release]]. Requests with the same nonzero `key` share one load: each
holder gets its own handle, the load runs at the highest priority of its holders, and it is
cancelled once every holder has released it. A cancelled load stops at the end of the stage it is
in, frees its memory, and is never delivered. A request that depends on others decodes once they
are ready, reads their results, and fails when one of them fails.

```swag
var source: Streaming.MemorySource
source.add("greeting", "hello")
var loader = Streaming.Loader.create({manual: true})
let request = loader.request({source: ref source, resource: "greeting", size: 5})
var delivered: Array!{Streaming.Request}
loader.pump(ref delivered)
Swag.assert(loader.state(request) == .Ready and cast(string, loader.data(request)) == "hello")
loader.release(request)
```
*/
#[Swag.NoCopy]
struct Loader
{
    options:         LoaderOptions
    mutex:           Mutex
    batchOwner:      AtomicValue!{u64}     // Thread that acquired a nonblocking batch.
    batchAdvance:    bool     // The batch changed requests the submission worker can advance.
    completions:     CompletionQueue
    dispatcher:      maybe *ReadDispatcher
    profileCapture:  maybe *ProfileSnapshot
    batchesSent:     AtomicValue!{u64}
    entries:         Array!{*LoadEntry}     // Every entry ever allocated; their addresses never change.
    freeEntries:     Array!{*LoadEntry}     // Entries ready for reuse.
    retiring:        Array!{*LoadEntry}     // Freed entries whose decode unit may still read as pending.
    tickets:         Array!{Ticket}         // Handles, indexed by `Request.index - 1`.
    freeTickets:     Array!{u32}
    keys:            HashTable!{u64, *LoadEntry}
    contents:        HashTable!{Hash.Md5.Digest, *LoadEntry}     // Verified recipes, separate from physical read keys.
    readQueue:       Array!{*LoadEntry}     // Heap of the queued entries, most urgent first.
    serialReadQueue: Array!{*LoadEntry}     // Reads that share one read and decode admission.
    serialRead:      maybe *LoadEntry      // Holds the admission through decode, even when cancelled.
    decodeQueue:     Array!{*LoadEntry}     // Heap of the entries ready to decode, most urgent first.
    memoryWaits:     Array!{*LoadEntry}     // Decodes parked until a cook reservation changes.
    memoryWaitCount: AtomicValue!{u32}
    delivery:        Array!{u32}            // Heap of completed ticket indices, most urgent first.
    staging:         StagingArena           // Memory the reads land in, reused from one read to the next.
    stagingReuse:    bool = true
    sharedStaging:   maybe *StagingBudget
    stagingOwner:    u64
    sequence:        u64     // Order of creation, which breaks priority ties.
    readsInFlight:   u32
    decodesInFlight: u32
    submissions:     Array!{LoadSubmission}     // One per thread that submits loads, under the lock.
    readBatches:     u32     // Callbacks collecting requests before their reads can start.
    closing:         bool
    statistics:      LoaderStats

    private drained:        AtomicFlag            // Closing with every read and decode published.
    private manualRevision: AtomicValue!{u64}     // Request or staging changes a manual wait must revisit.
    internal manualParked:  AtomicValue!{u32}     // Manual waits parked until a change or a completion.
}

// Collects locally so exporting the details never takes the capture lock while a loader lock is held.
private struct TextureVerificationProfile
{
    enabled:      bool
    prepareLock:  ProfileInterval
    chunks:       ProfileInterval
    finishLock:   ProfileInterval
    publish:      ProfileInterval
    schedule:     ProfileInterval
    submit:       ProfileInterval
    dispatchLock: ProfileInterval
    hashTicks:    u64
}

private impl TextureVerificationProfile
{
    mtd const now()->u64 => .enabled ? snapshotNow() : 0

    mtd const finish(span: *const ProfileWork, asset: string, bytes: u64, assetType: ProfileAssetType, stages: [..] const StreamingPhase)
    {
        if not .enabled
        {
            span.finish(asset, bytes, assetType, stages)
            return
        }

        let phases: [7] StreamingPhase = [
            {"Wait for loader lock", .prepareLock},
            {"Check texture chunks", .chunks, .hashTicks},
            {"Wait for loader lock", .finishLock},
            {"Publish streaming result", .publish},
            {"Schedule streaming requests", .schedule},
            {"Submit streaming reads", .submit},
            {"Wait for dispatch lock", .dispatchLock}]
        span.finish(asset, bytes, assetType, phases)
    }
}

// Transfers reserved read and decode slots out of the loader lock for submission.
private struct ScheduledLoads
{
    reads:   Array!{*Read}
    decodes: Array!{*LoadEntry}
}

// The loads that one thread gives to the sources and to the pool of a loader. A batch reserved while one of them runs on this
// thread waits for its turn, so that a chain of loads does not deepen the stack.
private struct LoadSubmission
{
    thread:  u64
    waiting: Array!{ScheduledLoads}
}

// Owns batches selected by the loader until its submission thread gives them to the sources.
#[Swag.NoCopy]
private struct ReadDispatcher
{
    executor:     Executor
    decoders:     [8] Executor
    decoderBusy:  u32     // Slots reserved by the loader under its mutex.
    decoderCount: u32
    work:         Work
    mutex:        Mutex
    ready:        Condition
    batches:      Array!{Array!{*Read}}
    started:      bool
    stopping:     bool
    advance:      bool
    stagingWait:  AtomicFlag
}

// Shared admission for the live staging bytes of the renderer's asset loaders.
#[Swag.NoCopy]
internal struct StagingBudget
{
    limit:          u64 = 256 * 1024 * 1024
    mutex:          Mutex
    used:           u64
    owners:         u64
    overflowOwner:  u64
    granted:        maybe *ReadDispatcher
    waiters:        Array!{*ReadDispatcher}
}

internal impl StagingBudget
{
    mtd addOwner()->u64
    {
        Sync.scopedLock(ref .mutex)
        .owners += 1
        return .owners
    }

    mtd room()->u64
    {
        Sync.scopedLock(ref .mutex)
        return .used ? .limit - Math.min(.limit, .used) : Swag.U64.Max
    }

    // Whether [[reserve]] admits a read of `bytes` now.
    mtd admits(bytes: u64)->bool
    {
        Sync.scopedLock(ref .mutex)
        let spare = not .overflowOwner and not .granted
        return bytes <= .limit - Math.min(.limit, .used) or (spare and (not .used or .isOversized(bytes)))
    }

    // Whether a read is larger than the whole budget while the budget is not exceeded. Such a read
    // never fits beside another one. It starts over the budget, one at a time: a scene that keeps
    // streaming never leaves the budget empty, and the read would wait for as long as it does.
    private mtd const isOversized(bytes: u64)->bool => bytes > .limit and .used <= .limit

    mtd reserve(dispatcher: *ReadDispatcher, owner, bytes: u64, dependency: bool)->bool
    {
        Sync.scopedLock(ref .mutex)
        let available = .limit - Math.min(.limit, .used)
        let spare = not .overflowOwner and not .granted
        if bytes <= available or (spare and (not .used or .isOversized(bytes))) or .granted == dispatcher or
           (dependency and (spare or .overflowOwner == owner))
        {
            if bytes > available
            {
                .overflowOwner = owner
            }

            .used += bytes
            .removeWaiter(dispatcher)
            return true
        }

        if dispatcher.stagingWait.raise()
        {
            .waiters.add(dispatcher)
        }

        return false
    }

    // A speculative decode may keep extra output only if it can fit now.
    mtd tryReserveSpare(bytes: u64)->bool
    {
        Sync.scopedLock(ref .mutex)
        if .waiters.count or .granted or bytes > .limit - Math.min(.limit, .used)
        {
            return false
        }

        .used += bytes
        return true
    }

    mtd peerWaiting(dispatcher: *ReadDispatcher)->bool
    {
        Sync.scopedLock(ref .mutex)
        for waiting in .waiters where waiting != dispatcher
        {
            return true
        }

        return false
    }

    // When a prepared asset cannot publish, a different loader may still admit a base.
    // Grant one read until its excess charge is released.
    mtd grantPeerProgress(dispatcher: *ReadDispatcher)
    {
        Sync.scopedLock(ref .mutex)
        if .overflowOwner or .granted
        {
            return
        }

        for waiting in .waiters where waiting != dispatcher
        {
            .granted = waiting
            wake(waiting)
            return
        }
    }

    mtd withdraw(dispatcher: *ReadDispatcher)
    {
        Sync.scopedLock(ref .mutex)
        .removeWaiter(dispatcher)
    }

    private mtd removeWaiter(dispatcher: *ReadDispatcher)
    {
        if dispatcher.stagingWait.isRaised()
        {
            for waiting, index in .waiters where waiting == dispatcher
            {
                .waiters.removeAt(index)
                if .granted == dispatcher
                {
                    .granted = null
                }

                dispatcher.stagingWait.reset()
                break
            }
        }
    }

    mtd change(owner, before, after, ownerBytes: u64)
    {
        if before == after
        {
            return
        }

        Sync.scopedLock(ref .mutex)
        .used = .used - before + after
        if .used <= .limit or (not ownerBytes and .overflowOwner == owner)
        {
            .overflowOwner = 0
        }

        if after < before
        {
            for dispatcher in .waiters
            {
                wake(dispatcher)
            }
        }
    }

    private func wake(dispatcher: *ReadDispatcher)
    {
        scope
        {
            Sync.scopedLock(ref dispatcher.mutex)
            dispatcher.advance = true
        }

        dispatcher.ready.wake()
    }
}

// Limits of a [[Prism.Streaming.Loader]].
struct LoaderOptions
{
    public
    {
        maxReadsInFlight:   u32 = 16                            // Reads given to sources and not yet harvested.
        maxDecodesInFlight: u32                                 // Decodes running at once; zero for one per processor.
        stagingBudget:      u64 = 256 * 1024 * 1024             // Staged data and read reservations allowed before admission pauses, including temporary decompression buffers.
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

// One load, shared by the handles of its holders.
#[Swag.NoDoc,
  Swag.NoCopy]
struct LoadEntry
{
    decodeWorker:       u32    = Swag.U32.Max
    profileStage:       string = ""
    read:               Read
    work:               Work
    source:             maybe ISource
    pendingPack:        maybe *Pack.Source
    packStaging:        Pack.ReadStaging
    decode:             maybe func||(*DecodeContext) fail
    meshBounds:         MeshBoundsInput
    drawBounds:         Array!{WorldBox}
    key:                u64
    content:            Hash.Md5.Digest
    keyedByContent:     bool
    sourceChanged:      bool
    generation:         u32
    state:              RequestState
    priority:           f32     // Highest priority of its tickets.
    sequence:           u64
    heapIndex:          u64
    memoryWaitIndex:    u64 = Swag.U64.Max
    memoryRevision:     u64
    cancelled:          AtomicFlag     // Raised once no holder remains.
    sourceSubmitted:    bool           // Whether this selected read reached its source.
    serialRead:         bool
    live:               bool
    failOnRead:         bool     // A dependency failed while the read was with the source.
    failureKind:        RequestFailureKind
    staged:             StagingBlock       // Staging memory the read lands in.
    resultStaged:       bool               // The data delivered stays in staging or in the caller's destination.
    releaseDestination: maybe func||()     // Gives a borrowed destination back to its owner.
    skipped:            maybe func||(RequestFailureKind)
    output:             Array!{u8}     // Data delivered by a decode.
    publication:        Cook.Publication
    cookMemory:         Shared!{Cook.MemoryCharge}
    decodeFile:         Shared!{PrimitiveFile}
    parameters:         Array!{u8}     // Parameters of the decode, kept until the entry is freed.
    charged:            u64            // Staging bytes charged to the budget.
    error:              String
    tickets:            Array!{LoadHolder}     // Heap of tickets that hold this entry, highest priority first.
    dependencies:       Array!{u32}            // Internal tickets on the entries this one depends on.
    dependents:         Array!{LoadDependent}
}

private struct LoadHolder
{
    index: u32
}

private impl LoadHolder
{
    mtd const opEquals(other: LoadHolder)->bool => .index == other.index
}

private struct LoadDependent
{
    entry:  *LoadEntry
    ticket: u32     // The holder on the target, with the reverse index into its dependents.
}

// One holder's claim on an entry.
#[Swag.NoDoc]
struct Ticket
{
    entry:          maybe *LoadEntry
    generation:     u32
    priority:       f32
    byDependent:    bool     // Held by a dependent entry rather than by a caller.
    otherSource:    bool     // Joined by content. Can retry its own range if the original source changed.
    delivered:      bool
    deliveryIndex:  u64 = Swag.U64.Max
    holderIndex:    u64 = Swag.U64.Max
    dependentIndex: u64 = Swag.U64.Max
}

impl Loader
{
    // Creates a loader with `options`.
    func create(options: LoaderOptions = {})->Loader
        => create(options, "Prism Load")

    internal func create(options: LoaderOptions, dispatcherName: string, decodeWorkers: u32 = 0)->Loader
    {
        var result: #returntype
        result.options = options
        if not result.options.maxDecodesInFlight
        {
            result.options.maxDecodesInFlight = Math.max(Hardware.processorCount(), 1)
        }

        result.options.maxReadsInFlight = Math.max(result.options.maxReadsInFlight, 1)
        if options.submitOnWorker and not options.manual and not Swag.jit()
        {
            let dispatcher = Memory.new!{ReadDispatcher}()
            dispatcher.executor.start(dispatcherName)
            if decodeWorkers
            {
                dispatcher.decoderCount = Math.min(decodeWorkers, Math.min(cast(u32, dispatcher.decoders.count), result.options.maxDecodesInFlight))
                result.options.maxDecodesInFlight = dispatcher.decoderCount
                for index in dispatcher.decoderCount
                {
                    dispatcher.decoders[index].start(Format.toString("% Decode %", dispatcherName, index + 1), .Background)
                }
            }

            result.dispatcher = dispatcher
        }

        return result
    }

    // Joins a budget before issuing any reads. The dispatcher wakes as shared room returns.
    internal mtd shareStagingBudget(budget: *StagingBudget)
        where .sharedStaging keeps budget
    {
        if .dispatcher
        {
            .sharedStaging = budget
            .stagingOwner  = budget.addOwner()
        }
    }

    // Waits for every read and decode in flight, then frees every load.
    //
    // Sources must complete the reads they were given, and outlive the loader; the handles still
    // held become invalid.
    mtd opDrop()
    {
        .stop()
        for entry in .entries
        {
            .staging.give(entry.staged)
            if let released = entry.releaseDestination
            {
                released()
            }

            .releasePendingPack(entry)
            Memory.delete(entry)
        }

        if let budget = .sharedStaging
        {
            .staging.trim(0)
            budget.change(.stagingOwner, .statistics.stagingBytes, 0, 0)
        }
    }

    // Stops admission, waits for every read and decode in flight, and ends the threads of the
    // loader. Only its destruction can follow.
    //
    // Destroying storage while a worker borrows a part of it breaks the stability of value
    // arguments, and the check precedes `opDrop`. The owner of a loader that may be busy therefore
    // stops it before destroying or replacing it.
    internal mtd stop()
    {
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            .closing = true
            if let dispatcher = .dispatcher
            {
                .sharedStaging?.withdraw(dispatcher)
            }

            .noteDrained()
        }

        while not .isDrained()
        {
            .harvest()
            let loader = me
            helpUntil(func|loader|()->bool => loader.hasCompletions() or loader.isDrained())
        }

        // A source may still be returning from the push that completed its last read.
        let queue = ref .completions
        helpUntil(func|queue|()->bool => queue.active.load() == 0)
        if let entry = .dispatcher
        {
            let dispatcher: *ReadDispatcher = entry
            scope
            {
                dispatcher.mutex.lock()
                defer dispatcher.mutex.unlock()
                dispatcher.stopping = true
            }

            dispatcher.ready.wake()
            dispatcher.executor.close()
            for index in dispatcher.decoderCount
            {
                dispatcher.decoders[index].close()
            }

            .dispatcher = null
            Memory.delete(dispatcher)
        }

        // A published decode can still be returning from its work. Join every entry before
        // releasing any of the borrowed destinations or entry storage.
        for entry in .entries
        {
            entry.work.wait()
        }
    }

    // Reports whether a closing loader has published all in-flight results.
    internal mtd const isDrained()->bool => .drained.isRaised()

    // Stops admission and releases all caller tickets before teardown joins the in-flight work.
    internal mtd abandon()
        where ends .freeTickets
    {
        .mutex.lock()
        defer .mutex.unlock()
        .closing = true
        for ticket, index in .tickets where ticket.entry and not ticket.byDependent
        {
            .dropTicket({cast(u32, index + 1), ticket.generation})
        }
    }

    // Starts loading what `desc` describes and returns the caller's handle on it.
    //
    // A request with the `key` of a load that is not released joins it instead: its priority
    // raises the load's, and it is delivered at the next pump when the load is already ready or
    // failed. A request whose dependency was released fails. A request of zero bytes skips the
    // read: it waits for its dependencies, then decodes.
    mtd request(desc: RequestDesc)->Request => .startRequest(desc, [], null)

    // Reads a range into caller-owned memory and delivers a view of that memory.
    //
    // Supply a nonempty read with no codec, key or decode, and memory of at least its size. A pack
    // can still check and unpack its own chunks into that memory. Keep the destination valid
    // until `released` runs, even after releasing a request while its read is in flight. The loader
    // calls it exactly once on release or teardown, possibly on a worker and under its lock.
    // The callback must neither block nor call the loader.
    mtd requestInto(desc: RequestDesc, destination: [..] u8, released: func||())->Request
    {
        Swag.assert(not desc.key, "a read into caller memory needs an unshared byte range")
        return .requestIntoOrJoin(desc, destination, released)
    }

    // Borrows the destination for a new load. If the key already has a load,
    // joins it and returns the unused destination before the call ends.
    internal mtd requestIntoOrJoin(desc: RequestDesc, destination: [..] u8, released: func||())->Request
    {
        Swag.assert(desc.size != 0 and desc.size <= destination.count and desc.codec == .None and not desc.decode,
                    "a read into caller memory needs a nonempty byte range")
        return .startRequest(desc, destination, released)
    }

    // Shares a read except for an earlier failed attempt, whose existing tickets keep their failure.
    internal mtd retryRead(desc: RequestDesc)->Request => .startRequest(desc, [], null, retryFailed: true)

    // A cook may join before submitting any of its own range reads.
    internal mtd joinContent(content: Hash.Md5.Digest, priority: f32)->Request
        where ends .delivery
        where ends .tickets
    {
        .lock()
        defer .unlock()
        if let found = .contents.tryFind(content)
        {
            return .joinEntry(found.value, priority)
        }

        return {}
    }

    // The full digest includes the recipe and its input bytes. Register and join under the same lock.
    internal mtd requestContent(desc: RequestDesc, content: Hash.Md5.Digest)->Request
        => .startRequest(desc, [], null, content: ref content)

    private mtd startRequest(desc: RequestDesc, destination: [..] u8, released: maybe func||(), retryFailed = false, content: maybe *const Hash.Md5.Digest = null)->Request
    {
        Swag.assert(desc.size == 0 or desc.source != null, "a request that reads bytes names its source")
        var batch:  ScheduledLoads
        var result: Request
        scope
        {
            .lock()
            defer .unlock()
            result = .addRequest(desc, destination, released, retryFailed, content)
            .advance(ref batch)
        }

        .submitLoads(#move batch)
        return result
    }

    // Collects request and priority changes in `action` before starting new reads.
    //
    // The highest-priority queued requests then fill the available read slots together. Reads
    // already submitted and worker decodes can continue during the callback. Batches can nest
    // or overlap on several threads. New reads start when the last callback returns, or at the
    // next [[Prism.Streaming.Loader.pump]] for a manual loader. The callback must return without
    // waiting for a read from this loader.
    mtd batch(action: func||())
    {
        if .ownsBatch()
        {
            action()
            return
        }

        scope
        {
            .lock()
            defer .unlock()
            .readBatches += 1
        }

        action()

        var batch: ScheduledLoads
        scope
        {
            .lock()
            defer .unlock()
            .readBatches -= 1
            .advance(ref batch)
        }

        .submitLoads(#move batch)
    }

    // Runs `action` when an asynchronous loader can grant immediate access to its requests.
    //
    // Returns false without running `action` when the loader is busy or lacks a submission
    // worker. [[Prism.Streaming.LoaderOptions.submitOnWorker]] enables this worker for native,
    // automatic loaders. The worker starts requests queued in `action`, including when `action`
    // fails. The callback may pump, inspect delivered data and enqueue requests. It must return
    // promptly and may neither wait on a load nor call `tryBatch` recursively on this loader.
    mtd tryBatch(action: func||() fail)->bool fail
        where ends any ReadDispatcher.batches
    {
        let dispatcher = .dispatcher
        if not dispatcher or not .mutex.tryLock()
        {
            return false
        }

        .batchOwner.store(Env.Process.currentThreadId())
        .batchAdvance = false
        .readBatches  += 1
        defer
        {
            .readBatches -= 1
            let advance = .batchAdvance
            .batchOwner.store(0)
            .mutex.unlock()
            if advance
            {
                var reads: Array!{*Read}
                .queueDispatch(unwrap dispatcher, #move reads, advance: true)
            }
        }

        try action()
        return true
    }

    // Releases the caller's handle.
    //
    // When it was the last handle on its load, the load is cancelled: a queued load is dropped at
    // once, a read or decode in flight finishes, then its memory is freed and nothing is
    // delivered, and a ready load frees its data. Releasing a released handle does nothing.
    mtd release(request: Request)
        where ends .freeTickets
    {
        var batch: ScheduledLoads
        scope
        {
            .lock()
            defer .unlock()
            .dropTicket(request)
            .advance(ref batch)
        }

        .submitLoads(#move batch)
    }

    // Changes the priority of the caller's handle; the load takes the highest priority of its
    // holders and of the requests that depend on it.
    //
    // A queued load moves in the read order, and a load waiting to decode in the decode order.
    mtd setPriority(request: Request, priority: f32)
    {
        var batch: ScheduledLoads
        scope
        {
            .lock()
            defer .unlock()
            if not .ticketOf(request)
            {
                return
            }

            .updateTicketPriority(request.index, priority)
            .advance(ref batch)
        }

        .submitLoads(#move batch)
    }

    // Returns where the load of a handle is.
    mtd state(request: Request)->RequestState
    {
        .lock()
        defer .unlock()
        let entry = .entryOf(request)
        return entry ? .stateFor(entry, request) : .Released
    }

    // Keeps a ready load alive through another holder, returning an empty handle if unavailable.
    // The returned handle needs release and does not receive another ready notification.
    mtd retainReady(request: Request)->Request
        where ends .tickets
    {
        .lock()
        defer .unlock()
        let ticket = .ticketOf(request)
        if not ticket or .stateFor(unwrap ticket.entry, request) != .Ready
        {
            return {}
        }

        let result = .addTicket(unwrap ticket.entry, ticket.priority, false)
        .tickets[result.index - 1].delivered = true
        return result
    }

    // Returns the data of a ready load, empty otherwise.
    //
    // The data stays valid until the handle is released.
    mtd data(request: Request)->[..] const u8
    {
        .lock()
        defer .unlock()
        let entry = .entryOf(request)
        if not entry or .stateFor(entry, request) != .Ready
        {
            return ""
        }

        return resultOf(entry)
    }

    // Associates publication with the physical load of a ready ticket. The result
    // keeps its trace identity and asset name even if publication releases the ticket.
    internal mtd readyProfile(request: Request, name: string)->ReadProfile
        where result from me or name
    {
        if not request.isValid() or not (.profileCapture?.isRecording() orelse false)
        {
            return {}
        }

        .lock()
        defer .unlock()
        let entry = .entryOf(request)
        return entry and .stateFor(entry, request) == .Ready ? entry.read.beginProfile(name) : ReadProfile{}
    }

    // Returns the bounds prepared for one part of a ready mesh delivery, valid until the request is released.
    internal mtd meshDrawBounds(request: Request, part = 0_u64)->maybe *const WorldBox
    {
        .lock()
        defer .unlock()
        let entry = .entryOf(request)
        if entry and .stateFor(entry, request) == .Ready and part < entry.drawBounds.count
        {
            return ref entry.drawBounds[part]
        }

        return null
    }

    // Copies the receipt from a ready decode independently of its payload and ticket.
    internal mtd publication(request: Request)->Cook.Publication
    {
        .lock()
        defer .unlock()
        let entry = .entryOf(request)
        if entry and .stateFor(entry, request) == .Ready
        {
            return entry.publication
        }

        return {}
    }

    // Returns why a load failed, including the cause of a failed dependency, or empty otherwise.
    // The message stays valid until the handle is released.
    mtd error(request: Request)->string
    {
        .lock()
        defer .unlock()
        let entry = .entryOf(request)
        return entry ? entry.error.toString() : ""
    }

    // The failed request keeps the message alive until released.
    internal mtd requestFailure(request: Request)->struct {kind: RequestFailureKind, message: string}
    {
        .lock()
        defer .unlock()
        if let entry = .entryOf(request) where .stateFor(entry, request) == .Failed
        {
            if .tickets[request.index - 1].otherSource
            {
                return {.OtherSource, ""}
            }

            return {entry.failureKind, entry.error.toString()}
        }

        return {.None, ""}
    }

    // A source cook must not hold its workspace while its first input
    // cannot even enter staging. An idle loader admits one oversized read.
    internal mtd canStageSource(bytes: u64)->bool
    {
        .lock()
        defer .unlock()
        let shared = .sharedStaging
        let charged = shared ? StagingArena.capacityFor(bytes) : bytes
        return .hasStagingRoom(charged) and (not shared or shared.admits(charged))
    }

    // Whether the loader's own budget admits a read of `charged` bytes now. One larger than the
    // whole budget starts over it, as [[StagingBudget.isOversized]] tells.
    mtd const hasStagingRoom(charged: u64)->bool
    {
        let used  = .statistics.stagingBytes
        let limit = .options.stagingBudget
        return not used or charged <= limit - Math.min(used, limit) or (charged > limit and used <= limit)
    }

    // Leave room for normal reads while lookups await consumption by the renderer.
    internal mtd const lookupStagingRoom(used: u64)->u64
    {
        let local = .options.stagingBudget
        let limit = Math.min(local, .sharedStaging?.limit orelse local) / 8
        return limit - Math.min(limit, used)
    }

    internal mtd reserveSourceOutput(entry: *LoadEntry, bytes: u64)->bool
    {
        .lock()
        defer .unlock()
        let room = .options.stagingBudget - Math.min(.options.stagingBudget, .statistics.stagingBytes)
        if entry.cancelled.isRaised() or entry.charged or not bytes or bytes > room
        {
            return false
        }

        let budget = .sharedStaging
        if budget and not budget.tryReserveSpare(bytes)
        {
            return false
        }

        .chargeStaging(entry, bytes, reserved: budget != null)
        return true
    }

    // Returns the counters of the loader.
    mtd stats()->LoaderStats
    {
        .lock()
        defer .unlock()
        return .lockedStats()
    }

    private mtd lockedStats()->LoaderStats
    {
        var result = .statistics
        result.stagingCapacity = .staging.heldBytes
        result.batches         = .batchesSent.load()
        return result
    }

    // A worker can be idle with results still waiting for the owner's next pump.
    // Keep the previous sample and retry later if the worker owns the queue.
    internal mtd needsService(sample: maybe *LoaderStats = null)->bool
    {
        if not .ownsBatch() and not .mutex.tryLock()
        {
            return true
        }

        defer .unlock()
        if sample
        {
            deref sample = .lockedStats()
        }

        return .statistics.queued or .statistics.reading or .statistics.waiting or .statistics.decoding or
               not .delivery.isEmpty()
    }

    // A refused upload can hold staging that would otherwise let an independent read start.
    internal mtd holdsStalledReadStaging(request: Request)->bool
    {
        .lock()
        defer .unlock()
        let entry = .entryOf(request)
        if not entry or entry.state != .Ready or not entry.charged
        {
            return false
        }

        if let budget = .sharedStaging where budget.peerWaiting(unwrap .dispatcher)
        {
            return true
        }

        let next = .nextRead()
        if not next or .readsInFlight or .decodesInFlight
        {
            return false
        }

        let room = .options.stagingBudget - Math.min(.statistics.stagingBytes, .options.stagingBudget)
        return .readStaging(next).charged > room and not .fittingRead(room, next)
    }

    // Lets an inactive owner release free staging blocks. In-flight reads and decodes
    // return their own blocks on completion, using the same retention setting.
    internal mtd setStagingReuse(enabled: bool)
    {
        .lock()
        defer .unlock()
        .stagingReuse = enabled
        if not enabled
        {
            .staging.trim(0)
        }
    }

    internal mtd grantPeerStagingProgress()
    {
        if let budget = .sharedStaging
        {
            budget.grantPeerProgress(unwrap .dispatcher)
        }
    }

    // Returns whether no load is queued, read or decoded.
    //
    // Every request is then ready, failed or released.
    mtd isIdle()->bool
    {
        .lock()
        defer .unlock()
        return .statistics.queued == 0 and
               .readsInFlight == 0 and
               .decodesInFlight == 0 and
               .statistics.waiting == 0
    }

    // Advances the loads and appends to `delivered` every handle whose load became ready or
    // failed since the last pump, most urgent first.
    //
    // This is the only place loads are delivered, on the thread of the caller. In manual mode it is
    // also the only place they advance: it harvests the completed reads, runs the decodes on the
    // calling thread and starts the next reads.
    mtd pump(delivered: *Array!{Request})->void
        where ends delivered
        => .pumpReady(delivered, Swag.U64.Max)

    // Advances the loads as in pump, but leaves excess completions queued for the next call.
    internal mtd pumpReady(delivered: *Array!{Request}, limit: u64)
        where ends delivered
    {
        if .options.manual
        {
            .harvest()
            .runDecodes()
        }
        else
        {
            .scheduleMemoryDecodes()
        }

        var batch: Array!{*Read}
        scope
        {
            .lock()
            defer .unlock()
            .startReads(ref batch)
            for _ in Math.min(limit, .delivery.count)
            {
                let index = .delivery[0]
                .removeHeap(ref .delivery, index)
                let ticket = ref .tickets[index - 1]
                ticket.delivered = true
                delivered.add({index, ticket.generation})
            }
        }

        .submit(batch)
    }

    // Waits until the load of a handle is ready or failed, helping the runtime pool meanwhile.
    //
    // For callers that need a resource now, such as a thumbnail or a test. The load is still
    // delivered by the next pump. In manual mode it pumps, appending nothing, until then.
    mtd waitFor(request: Request)
    {
        let loader = me
        let done   = func|loader, request|()->bool => loader.requestSettled(request)

        if .options.manual
        {
            while not done()
            {
                // Sample before admission so a concurrent release cannot be missed.
                let revision = .manualRevision.load()
                let memory   = Cook.processCookMemoryVersion()
                .harvest()
                .runDecodes(request)
                var batch: Array!{*Read}
                scope
                {
                    .mutex.lock()
                    defer .mutex.unlock()
                    .startReads(ref batch)
                }

                .submit(batch)
                if not done()
                {
                    discard .manualParked.add(1)
                    helpUntil(func|loader, revision, memory|()->bool
                              => loader.manualRevision.load() != revision or loader.hasCompletions() or loader.cookMemoryChanged(memory))
                    discard .manualParked.sub(1)
                }
            }

            return
        }

        while not done()
        {
            let memory = Cook.processCookMemoryVersion()
            .scheduleMemoryDecodes()
            // A worker can park after a memory release and still own its work slot until it exits.
            let reconsider = Time.monotonicMilliseconds() + 2
            helpUntil(func|loader, request, memory, reconsider|()->bool
                      => loader.requestSettled(request) or loader.cookMemoryChanged(memory) or
                         (loader.memoryWaitCount.load() != 0 and Time.monotonicMilliseconds() >= reconsider))
        }
    }
}

private impl Loader
{
    mtd requestSettled(request: Request)->bool
    {
        let state = .state(request)
        return state == .Ready or state == .Failed or state == .Released
    }

    mtd const ownsBatch()->bool
    {
        let owner = .batchOwner.load()
        return owner != 0 and owner == Env.Process.currentThreadId()
    }

    mtd lock()
    {
        if not .ownsBatch()
        {
            .mutex.lock()
        }
    }

    mtd unlock()
    {
        if not .ownsBatch()
        {
            .mutex.unlock()
        }
    }

    // Starts the reads the limits allow, unless the loader advances only when pumped.
    mtd advance(batch: *ScheduledLoads)
    {
        if .batchOwner.load()
        {
            .batchAdvance = true
            return
        }

        if .options.manual
        {
            discard .manualRevision.add(1)
            return
        }

        .reserveDecodes(ref batch.decodes)
        .startReads(ref batch.reads)
    }

    // A file replaced after lookup may still draw, but its bytes no longer match the other readers' key.
    mtd const stateFor(entry: *const LoadEntry, request: Request)->RequestState
    {
        if entry.state == .Ready and entry.sourceChanged and .tickets[request.index - 1].otherSource
        {
            return .Failed
        }

        return entry.state
    }

    mtd joinEntry(entry: *LoadEntry, priority: f32)->Request
    {
        .statistics.coalesced += 1
        let result = .addTicket(entry, priority, false)
        .tickets[result.index - 1].otherSource = entry.keyedByContent
        if entry.state == .Ready or entry.state == .Failed
        {
            .queueDelivery(result.index)
        }

        .updatePriority(entry)
        return result
    }

    // Joins the load of the same key, or creates one; the lock is held.
    mtd addRequest(desc: RequestDesc, destination: [..] u8, released: maybe func||(), retryFailed: bool, content: maybe *const Hash.Md5.Digest)->Request
    {
        if content
        {
            if let found = .contents.tryFind(deref content)
            {
                return .joinEntry(found.value, desc.priority)
            }
        }
        else if desc.key
        {
            if let found = .keys.tryFind(desc.key)
            {
                let entry = found.value
                if retryFailed and
                   entry.state == .Failed and
                   (entry.failureKind == .Read or entry.failureKind == .DependencyRead)
                {
                    .keys.remove(entry.key)
                    entry.key = 0
                }
                else
                {
                    if let release = released
                    {
                        release()
                    }

                    return .joinEntry(entry, desc.priority)
                }
            }
        }

        let entry = .newEntry()
        entry.source                   = desc.source
        entry.decode                   = desc.decode
        entry.meshBounds               = desc.meshBounds
        // A request waiting for its own dependencies cannot hold the only serial admission.
        entry.serialRead               = desc.serialRead and desc.size != 0 and desc.after.count == 0
        entry.cookMemory               = desc.cookMemory
        entry.decodeFile               = desc.decodeFile
        entry.read.profileAsset        = desc.profileAsset
        entry.profileStage             = desc.profileStage
        entry.read.profileType         = desc.profileType
        entry.read.stampFile           = desc.stampFile
        entry.read.transientFile       = desc.transientFile
        entry.key                      = content ? 0 : desc.key
        entry.state                    = .Queued
        entry.priority                 = desc.priority
        entry.sequence                 = .sequence
        entry.read.resource            = String.from(desc.resource)
        entry.read.offset              = desc.offset
        entry.read.size                = desc.size
        entry.read.codec               = desc.codec
        entry.read.profileCapture      = .profileCapture
        entry.read.profileLoadId       = 0
        entry.read.outputSize          = desc.codec == .None ? desc.size : desc.outputSize
        entry.read.destination         = destination
        entry.read.borrowedDestination = destination.count != 0
        entry.read.verifyBorrowedChunks = desc.verifyBorrowedChunks
        entry.releaseDestination       = released
        entry.skipped                  = desc.skipped
        entry.parameters.add(desc.parameters)
        if let queued = desc.queued
        {
            queued()
        }

        .sequence += 1
        let result = .addTicket(entry, desc.priority, false)
        if content
        {
            entry.content        = deref content
            entry.keyedByContent = true
            .contents.add(entry.content, entry)
        }
        else if desc.key
        {
            .keys.add(desc.key, entry)
        }

        var failure: RequestFailureKind
        var message = "a request it depends on failed or was released"
        for dependency in desc.after
        {
            let slot   = .reserveTicket()
            let target = .entryOf(dependency)
            if not target
            {
                .freeTickets.add(slot)
                if failure == .None
                {
                    failure = .Dependency
                }

                continue
            }

            let ticket = .bindTicket(slot, target, desc.priority, true)
            entry.dependencies.add(ticket.index)
            .tickets[ticket.index - 1].dependentIndex = target.dependents.count
            target.dependents.add({entry, ticket.index})
            if target.state == .Failed and failure == .None
            {
                failure = dependencyFailure(target.failureKind)
                if not target.error.isEmpty()
                {
                    message = target.error.toString()
                }
            }

            .updatePriority(target)
        }

        if desc.size
        {
            if let source = desc.source
            {
                if source is Pack.Source as pack
                {
                    pack.holdPendingRead()
                    entry.pendingPack = pack
                    entry.packStaging  = pack.readStaging(ref entry.read)
                }
            }

            .statistics.queued += 1
            .pushHeap(.readHeap(entry), entry)
        }
        else
        {
            // Nothing to read: the entry waits for its dependencies, then decodes.
            entry.state         = .Waiting
            entry.heapIndex     = Swag.U64.Max
            .statistics.waiting += 1
            if failure == .None and .dependenciesReady(entry)
            {
                .pushHeap(ref .decodeQueue, entry)
            }
        }

        if failure != .None
        {
            .failEntry(entry, message, failure)
        }

        return result
    }

    // Called under the loader lock after publishing results and dropping their dependencies.
    mtd noteDrained()
    {
        if .closing and .readsInFlight == 0 and .decodesInFlight == 0
        {
            .drained.raise()
        }
    }

    mtd const hasCompletions()->bool => .completions.pending.loadAcquire() != 0

    // Returns an unused entry, reusing a freed one whose decode unit has finished.
    mtd newEntry()->*LoadEntry
    {
        var index = 0_u64
        while index < .retiring.count
        {
            if .retiring[index].work.isPending()
            {
                index += 1
                continue
            }

            .freeEntries.add(.retiring[index])
            .retiring.removeAt(index)
        }

        var entry: *LoadEntry
        if .freeEntries.count
        {
            entry = .freeEntries.popBack()
        }
        else
        {
            entry = Memory.new!{LoadEntry}()
            .entries.add(entry)
            if .entries.count == 1
            {
                // The queue wakes the loader on the pushing thread, unless the loader is manual.
                let loader = me
                if not .options.manual
                {
                    .completions.notify = func|loader|() { loader.harvest() }
                }
            }
        }

        entry.live = true
        entry.cancelled.reset()
        entry.read.owner = cast(*void, entry)
        return entry
    }

    mtd addTicket(entry: *LoadEntry, priority: f32, byDependent: bool)->Request
    {
        let index = .reserveTicket()
        return .bindTicket(index, entry, priority, byDependent)
    }

    // Takes an unused ticket slot.
    mtd reserveTicket()->u32
    {
        if .freeTickets.count
        {
            return .freeTickets.popBack()
        }

        .tickets.add(Ticket{})
        return cast(u32, .tickets.count)
    }

    // Makes the ticket slot `index` a claim on `entry`.
    mtd bindTicket(index: u32, entry: *LoadEntry, priority: f32, byDependent: bool)->Request
    {
        with let ticket = ref .tickets[index - 1]
        {
            .entry       = entry
            .priority    = priority
            .byDependent = byDependent
            .otherSource = false
            .delivered   = false
            .generation  += 1
        }

        .pushHeap(ref entry.tickets, LoadHolder{index})
        return {index, .tickets[index - 1].generation}
    }

    mtd ticketOf(request: Request)->maybe *Ticket
    {
        if not request.index or request.index > .tickets.count
        {
            return null
        }

        let ticket = ref .tickets[request.index - 1]
        if ticket.generation != request.generation or not ticket.entry
        {
            return null
        }

        return ticket
    }

    mtd entryOf(request: Request)->maybe *LoadEntry
    {
        let ticket = .ticketOf(request)
        return ticket ? ticket.entry : null
    }

    // Removes a ticket from its entry, cancelling the entry when it was the last one.
    mtd dropTicket(request: Request)
    {
        let ticket = .ticketOf(request)
        if not ticket
        {
            return
        }

        if ticket.deliveryIndex != Swag.U64.Max
        {
            .removeHeap(ref .delivery, request.index)
        }

        let entry = unwrap ticket.entry
        if ticket.byDependent
        {
            let last = entry.dependents.popBack()
            if last.ticket != request.index
            {
                let position = ticket.dependentIndex
                entry.dependents[position] = last
                .tickets[last.ticket - 1].dependentIndex = position
            }
        }

        .removeHeap(ref entry.tickets, LoadHolder{request.index})
        ticket.entry = null
        .freeTickets.add(request.index)

        if entry.tickets.count
        {
            .updatePriority(entry)
            return
        }

        .cancelEntry(entry)
    }

    // Drops an entry no ticket holds: at once when no stage of it is in flight, else at the end
    // of that stage.
    mtd cancelEntry(entry: *LoadEntry)
    {
        discard entry.cancelled.raise()
        if entry.keyedByContent
        {
            .contents.remove(entry.content)
            entry.keyedByContent = false
        }

        if entry.key
        {
            .keys.remove(entry.key)
            entry.key = 0
        }

        switch entry.state
        {
        case .Queued:
            .removeHeap(.readHeap(entry), entry)
            .statistics.queued    -= 1
            .statistics.cancelled += 1
            .freeEntry(entry)

        case .Waiting:
            .removeWaitingDecode(entry)
            .statistics.waiting   -= 1
            .statistics.cancelled += 1
            .freeEntry(entry)

        case .Ready, .Failed:
            .statistics.ready -= 1
            .freeEntry(entry)

        default:

            // Reading or decoding: the end of the stage frees it.
            break
        }
    }

    // Returns the claim of a read that left the loader without reaching its source.
    mtd releasePendingPack(entry: *LoadEntry)
    {
        if let pack = entry.pendingPack
        {
            entry.pendingPack = null
            pack.releasePendingReads(1)
        }
    }

    // Frees the memory of an entry and its claims on its dependencies, and recycles it.
    mtd freeEntry(entry: *LoadEntry)
    {
        .releaseSerialRead(entry)
        if let skipped = entry.skipped
        {
            skipped(.None)
        }

        entry.skipped = null
        let charged = entry.charged
        .chargeStaging(entry, 0, reserved: true)
        .releaseStaged(entry)
        entry.output.free()
        entry.drawBounds.free()
        entry.publication = {}
        entry.cookMemory  = {}
        entry.decodeFile  = {}
        entry.parameters.free()
        entry.read.resource.clear()
        entry.read.profileAsset.clear()
        entry.read.destination         = []
        entry.read.borrowedDestination = false
        if let released = entry.releaseDestination
        {
            released()
        }

        entry.releaseDestination   = null
        entry.read.decompressed    = false
        entry.read.checkInPlace    = false
        entry.read.failed          = false
        entry.sourceSubmitted      = false
        entry.sourceChanged        = false
        entry.read.error.clear()
        entry.read.stored.free()
        entry.read.chunks.free()
        entry.packStaging = {}
        .updateSharedStaging(charged, 0)
        entry.error.clear()
        entry.failOnRead  = false
        entry.failureKind = .None
        entry.decode      = null
        .releasePendingPack(entry)
        entry.source      = null
        entry.dependents.clear()
        entry.live       = false
        entry.generation += 1
        .retiring.add(entry)
        .releaseDependencies(entry)
    }

    // Sets the staging bytes an entry holds to `bytes`.
    mtd chargeStaging(entry: *LoadEntry, bytes: u64, reserved = false)
    {
        .statistics.stagingBytes = .statistics.stagingBytes - entry.charged + bytes
        if not reserved
        {
            .updateSharedStaging(entry.charged, bytes)
        }

        entry.charged = bytes
        .statistics.peakStagingBytes = Math.max(.statistics.peakStagingBytes, .statistics.stagingBytes)
        .trimStaging()
    }

    mtd updateSharedStaging(before, after: u64)
    {
        if let budget = .sharedStaging where before != after
        {
            if after < before
            {
                if let dispatcher = .dispatcher where budget.peerWaiting(dispatcher)
                {
                    .staging.trim(0)
                }
            }

            budget.change(.stagingOwner, before, after, .statistics.stagingBytes)
        }
    }

    // Returns the staging memory of an entry to the arena.
    mtd releaseStaged(entry: *LoadEntry)
    {
        .staging.give(entry.staged)
        entry.staged       = {}
        entry.resultStaged = false
        .trimStaging()
    }

    // Releases the free staging blocks that do not fit in the budget beside the bytes held, so
    // that the loader never keeps more than its budget for reads to come.
    mtd trimStaging()
    {
        let budget = .stagingReuse ? .options.stagingBudget : 0
        .staging.trim(budget - Math.min(budget, .statistics.stagingBytes))
    }

    // Returns the data a ready entry delivers.
    func resultOf(entry: *LoadEntry)->[..] const u8
    {
        if entry.releaseDestination
        {
            return entry.read.destination[0 until entry.read.outputSize]
        }

        return entry.resultStaged ? entry.staged.bytes(entry.read.outputSize) : entry.output.toSlice()
    }

    mtd updateTicketPriority(index: u32, priority: f32)
    {
        let ticket = ref .tickets[index - 1]
        if ticket.priority == priority
        {
            return
        }

        let entry = unwrap ticket.entry
        ticket.priority = priority
        .fixHeap(ref entry.tickets, LoadHolder{index})
        if ticket.deliveryIndex != Swag.U64.Max
        {
            .fixHeap(ref .delivery, index)
        }

        .updatePriority(entry)
    }

    // Propagates a change in the highest priority to the entry's queues and dependencies.
    mtd updatePriority(entry: *LoadEntry)
    {
        let priority = Math.max(Swag.F32.Min, .tickets[entry.tickets[0].index - 1].priority)
        if priority == entry.priority
        {
            return
        }

        entry.priority = priority
        if entry.state == .Queued
        {
            .fixHeap(.readHeap(entry), entry)
        }
        else if entry.state == .Waiting and entry.heapIndex != Swag.U64.Max
        {
            .fixHeap(ref .decodeQueue, entry)
        }

        for index in entry.dependencies where .tickets[index - 1].entry
        {
            .updateTicketPriority(index, priority)
        }
    }

    func dependencyFailure(kind: RequestFailureKind)->RequestFailureKind
        => kind == .Read or kind == .DependencyRead ? .DependencyRead : .Dependency

    // Fails an entry and the entries that depend on it.
    mtd failEntry(entry: *LoadEntry, message: string, kind: RequestFailureKind)
    {
        switch entry.state
        {
        case .Queued:
            .removeHeap(.readHeap(entry), entry)
            .statistics.queued -= 1

        case .Waiting:
            .removeWaitingDecode(entry)
            .statistics.waiting -= 1

        case .Reading:
            entry.failOnRead = true
            if entry.failureKind == .None
            {
                entry.error       = String.from(message)
                entry.failureKind = kind
            }

            return

        default:
            return
        }

        .finishFailed(entry, message, kind)
    }

    // Records the failure of an entry no stage of which is in flight.
    mtd finishFailed(entry: *LoadEntry, message: string, kind: RequestFailureKind)
    {
        .releaseSerialRead(entry)
        if entry.failureKind == .None
        {
            entry.error       = String.from(message)
            entry.failureKind = kind
        }

        entry.state = .Failed
        if let skipped = entry.skipped
        {
            skipped(entry.failureKind)
        }

        entry.skipped = null
        .releasePendingPack(entry)
        entry.read.stored.free()
        entry.read.chunks.free()
        .releaseStaged(entry)
        entry.output.free()
        .chargeStaging(entry, 0)
        .statistics.failed += 1
        .statistics.ready  += 1
        .releaseDependencies(entry)
        .deliver(entry)
        if not entry.dependents.isEmpty()
        {
            // Failing the last dependent can release this entry and its message.
            let dependents = entry.dependents
            let cause      = entry.error
            let dependency = dependencyFailure(entry.failureKind)
            for dependent in dependents
            {
                .failEntry(dependent.entry, cause.isEmpty() ? "a request it depends on failed" : cause.toString(), dependency)
            }
        }
    }

    // Queues the delivery of every caller's ticket of an entry.
    mtd deliver(entry: *LoadEntry)
    {
        for holder in entry.tickets where not .tickets[holder.index - 1].byDependent
        {
            .queueDelivery(holder.index)
        }
    }

    mtd queueDelivery(index: u32)
    {
        let ticket = ref .tickets[index - 1]
        if not ticket.delivered and ticket.deliveryIndex == Swag.U64.Max
        {
            .pushHeap(ref .delivery, index)
        }
    }

    // Returns whether every dependency of an entry is ready.
    mtd const dependenciesReady(entry: *LoadEntry)->bool
    {
        for index in entry.dependencies
        {
            let target = .tickets[index - 1].entry
            if not target or target.state != .Ready
            {
                return false
            }
        }

        return true
    }

    mtd readHeap(entry: *const LoadEntry)->*Array!{*LoadEntry}
        => entry.serialRead ? ref .serialReadQueue : ref .readQueue

    // Compares the eligible heap heads in the same priority order as ordinary reads.
    mtd const nextRead()->maybe *LoadEntry
    {
        let first = .readQueue.count ? .readQueue[0] : null
        if not .serialRead and .serialReadQueue.count
        {
            let serial = .serialReadQueue[0]
            if not first or .isBefore(serial, first)
            {
                return serial
            }
        }

        return first
    }

    mtd releaseSerialRead(entry: *const LoadEntry)
    {
        if entry == .serialRead
        {
            .serialRead = null
        }
    }

    // Takes the queued entries that fit the limits, most urgent first, into a batch of reads.
    mtd startReads(batch: *Array!{*Read})
    {
        if .closing or .readBatches
        {
            return
        }

        while .readsInFlight < .options.maxReadsInFlight
        {
            let head = .nextRead()
            if not head
            {
                break
            }

            var entry: *LoadEntry = head
            let used  = .statistics.stagingBytes
            let room  = .options.stagingBudget - Math.min(used, .options.stagingBudget)
            if not .hasStagingRoom(.readStaging(entry).charged)
            {
                // Check the head again after each admission. Limit the search under the loader
                // lock to nearby heap entries when the head cannot fit.
                let fitting = .fittingRead(room, entry)
                if not fitting
                {
                    if let dispatcher = .dispatcher where dispatcher.stagingWait.isRaised()
                    {
                        .sharedStaging?.withdraw(dispatcher)
                    }

                    break
                }

                entry = fitting
            }

            if .startRead(entry, batch)
            {
                continue
            }

            // A peer may hold the large read out while a smaller one still fits.
            let sharedRoom = (unwrap .sharedStaging).room()
            let fitting = .fittingRead(Math.min(sharedRoom, used ? room : Swag.U64.Max), entry)
            if not fitting or not .startRead(fitting, batch)
            {
                break
            }
        }

        if not .nextRead()
        {
            if let dispatcher = .dispatcher where dispatcher.stagingWait.isRaised()
            {
                .sharedStaging?.withdraw(dispatcher)
            }
        }

        // Data held for requests that depend on it is not released before they complete: when
        // nothing is in flight to free memory, a request linked by a dependency starts beyond the
        // budget if it fits beside the other data, so that the chain completes. Data its owners
        // hold still stops it, as it stops every read, until they release some.
        if .statistics.queued and
           .readsInFlight == 0 and
           .decodesInFlight == 0 and
           .statistics.stagingBytes
        {
            var chosen: maybe *LoadEntry
            for queue in [ref .readQueue, ref .serialReadQueue]
            {
                if queue == ref .serialReadQueue and .serialRead
                {
                    break
                }

                for entry in queue.toSlice() where entry.dependents.count or (entry.dependencies.count and .dependenciesReady(entry))
                {
                    if not chosen or .isBefore(entry, chosen)
                    {
                        chosen = entry
                    }
                }
            }

            if chosen
            {
                var forDependents = 0_u64
                for entry in .entries where entry.live and entry.dependents.count
                {
                    forDependents += entry.charged
                }

                let others = .statistics.stagingBytes - forDependents
                let room   = .options.stagingBudget - Math.min(others, .options.stagingBudget)
                if not others or .readStaging(chosen).charged <= room
                {
                    discard .startRead(chosen, batch, dependency: true)
                }
            }
        }
    }

    // Finds the most urgent eligible read that fits near the front of either heap.
    mtd const fittingRead(room: u64, blocked: *const LoadEntry)->maybe *LoadEntry
    {
        if not room
        {
            return null
        }

        const SearchLimit = 32_u64
        var chosen: maybe *LoadEntry
        for queue in [ref .readQueue, ref .serialReadQueue]
        {
            if queue == ref .serialReadQueue and .serialRead
            {
                break
            }

            for index in Math.min(queue.count, SearchLimit)
            {
                let entry = queue[index]
                if entry != blocked and (not chosen or .isBefore(entry, chosen)) and .readStaging(entry).charged <= room
                {
                    chosen = entry
                }
            }
        }

        return chosen
    }

    // CPU inflation keeps the compressed block while allocating the output. Reserve both
    // size classes at read admission so a decode can always finish beside other held data.
    mtd const readStaging(entry: *const LoadEntry)->struct {received, charged: u64}
    {
        let read = ref entry.read
        let sourceInflates = read.codec != .None and (unwrap entry.source).decompresses(read.codec)
        if not sourceInflates and read.codec == .Zstd
        {
            let input  = StagingArena.capacityFor(read.size)
            let output = StagingArena.capacityFor(read.outputSize)
            return {read.size, Cook.addWorkingBytes(input, output, 1)}
        }

        if not sourceInflates and entry.packStaging.reading
        {
            return {read.size, Cook.addWorkingBytes(packDestinationBytes(entry), entry.packStaging.reading, 1)}
        }

        // All loaders sharing the allowance reserve the actual arena block before allocation.
        let received = sourceInflates ? read.outputSize : read.size
        let charged  = .sharedStaging and not read.borrowedDestination ? StagingArena.capacityFor(received) : received
        return {received, charged}
    }

    func packDestinationBytes(entry: *const LoadEntry)->u64
        => entry.read.borrowedDestination ? entry.read.size : StagingArena.capacityFor(entry.read.size)

    // Moves a queued entry to the reading state and adds its read to a batch.
    mtd startRead(entry: *LoadEntry, batch: *Array!{*Read}, dependency = false)->bool
    {
        let staging = .readStaging(entry)
        let budget  = .sharedStaging
        if budget and not budget.reserve(unwrap .dispatcher, .stagingOwner, staging.charged, dependency)
        {
            return false
        }

        .removeHeap(.readHeap(entry), entry)
        if entry.serialRead
        {
            .serialRead = entry
        }

        if not entry.releaseDestination
        {
            entry.staged = .staging.take(Math.max(staging.received, 1))
            entry.read.destination = entry.staged.bytes(entry.staged.capacity)
        }

        .chargeStaging(entry, staging.charged, reserved: budget != null)
        entry.state         = .Reading
        .statistics.queued  -= 1
        .statistics.reading += 1
        .readsInFlight      += 1
        batch.add(ref entry.read)
        return true
    }

    // Source and scheduler calls can run callbacks inline, which reserve more loads. Submit without the loader lock, and one
    // batch after the other.
    mtd submitLoads(batch: #move ScheduledLoads, dispatchLock: maybe *ProfileInterval = null)
    {
        if not batch.reads.count
        {
            if let dispatcher = .dispatcher where dispatcher.stagingWait.isRaised()
            {
                .queueDispatch(dispatcher, Array!{*Read}{})
            }

            if not batch.decodes.count
            {
                return
            }
        }

        let thread = Env.Process.currentThreadId()
        scope
        {
            .lock()
            defer .unlock()
            for ref outer in .submissions where outer.thread == thread
            {
                outer.waiting.add(#move batch)
                return
            }

            .submissions.add({thread: thread})
        }

        .submit(#move batch.reads, dispatchLock)
        .submitDecodes(batch.decodes.toSlice())
        for
        {
            var batches: Array!{ScheduledLoads}
            scope
            {
                .lock()
                defer .unlock()
                for ref own, index in .submissions where own.thread == thread
                {
                    if own.waiting.isEmpty()
                    {
                        .submissions.removeAt(index)
                        return
                    }

                    batches = #move own.waiting
                    break
                }
            }

            for ref next in batches
            {
                .submit(#move next.reads)
                .submitDecodes(next.decodes.toSlice())
            }
        }
    }

    // Selected reads count as in flight even while they wait for source submission. A source
    // must live until every read given to it by a loader has completed.
    mtd submit(batch: #move Array!{*Read}, dispatchLock: maybe *ProfileInterval = null)
    {
        if not batch.count
        {
            return
        }

        if let dispatcher = .dispatcher
        {
            .queueDispatch(dispatcher, #move batch, lockWait: dispatchLock)
            return
        }

        .sendReads(#move batch)
    }

    mtd queueDispatch(dispatcher: *ReadDispatcher, batch: #move Array!{*Read}, advance = false, lockWait: maybe *ProfileInterval = null)
    {
        scope
        {
            let waiting = lockWait ? snapshotNow() : 0
            dispatcher.mutex.lock()
            defer dispatcher.mutex.unlock()
            lockWait?.finish(waiting)
            dispatcher.advance = dispatcher.advance or advance
            if batch.count
            {
                dispatcher.batches.add(#move batch)
            }

            if not dispatcher.started
            {
                dispatcher.started = true
                let loader = me
                dispatcher.work.submit(func|loader|() { loader.dispatchReads() }, executor: ref dispatcher.executor)
            }
        }

        dispatcher.ready.wake()
    }

    mtd dispatchReads()
    {
        let dispatcher = unwrap .dispatcher
        var pending: Array!{Array!{*Read}}
        for
        {
            var advance: bool
            scope
            {
                dispatcher.mutex.lock()
                defer dispatcher.mutex.unlock()
                if dispatcher.batches.isEmpty() and not dispatcher.advance and not dispatcher.stopping
                {
                    let capture = .profileCapture
                    let waiting = capture?.beginWait("Wait for streaming requests") orelse 0
                    while dispatcher.batches.isEmpty() and
                          not dispatcher.advance and
                          not dispatcher.stopping
                    {
                        dispatcher.ready.wait(ref dispatcher.mutex)
                    }

                    if waiting
                    {
                        capture!.endWait(waiting)
                    }
                }

                if dispatcher.stopping and dispatcher.batches.isEmpty()
                {
                    return
                }

                swap(ref pending, ref dispatcher.batches)
                advance = dispatcher.advance
                dispatcher.advance = false
            }

            let span = .profileCapture?.beginWork("Dispatch streaming reads") orelse ProfileWork{}
            defer span.finish()
            for ref batch in pending
            {
                .sendReads(#move deref batch)
            }

            pending.clear()
            if advance
            {
                var batch: ScheduledLoads
                scope
                {
                    .mutex.lock()
                    defer .mutex.unlock()
                    .advance(ref batch)
                }

                .sendReads(#move batch.reads)
                .submitDecodes(batch.decodes.toSlice())
            }
        }
    }

    // Gives selected reads to their sources, one batch per source, outside the loader lock.
    mtd sendReads(batch: #move Array!{*Read})
    {
        var remaining = #move batch
        while remaining.count
        {
            let source = unwrap (cast(*LoadEntry, unwrap remaining[0].owner)).source
            var group, others, cancelled: Array!{*Read}
            for read in remaining
            {
                let entry = cast(*LoadEntry, unwrap read.owner)
                if entry.source != source
                {
                    others.add(read)
                    continue
                }

                entry.pendingPack = null
                if entry.cancelled.isRaised()
                {
                    cancelled.add(read)
                    continue
                }

                entry.sourceSubmitted = true
                group.add(read)
            }

            // Harvest skipped reads through the normal completion accounting.
            .completions.push(cancelled.toSlice())
            if group.count
            {
                discard .batchesSent.add(1)
                source.submit(group.toSlice(), ref .completions)
            }

            // Completions can be harvested inline. Keep the pack alive until submit returns.
            if source is Pack.Source as pack
            {
                pack.releasePendingReads(cast(u32, group.count + cancelled.count))
            }

            remaining = #move others
        }
    }

    // Takes the completed reads and moves their entries to the next stage.
    mtd harvest()
    {
        var reads: Array!{*Read}
        .completions.take(ref reads)
        var batch: ScheduledLoads
        scope
        {
            .mutex.lock()
            defer .mutex.unlock()
            for read in reads
            {
                let entry = cast(*LoadEntry, unwrap read.owner)
                .readsInFlight      -= 1
                .statistics.reading -= 1
                if entry.sourceSubmitted
                {
                    .statistics.bytesRead += read.size
                }

                if entry.cancelled.isRaised()
                {
                    .statistics.cancelled += 1
                    .freeEntry(entry)
                    continue
                }

                if read.failed or entry.failOnRead
                {
                    entry.state         = .Waiting
                    .statistics.waiting += 1
                    .failEntry(entry, read.error.toString(), .Read)
                    continue
                }

                // A pack no longer needs its I/O block once the stored bytes reach the loader.
                if entry.packStaging.reading
                {
                    .chargeStaging(entry, Cook.addWorkingBytes(packDestinationBytes(entry), entry.packStaging.decoding, 1))
                }
                else if read.chunks.count
                {
                    .chargeStaging(entry, entry.charged + read.stored.count)
                }

                entry.state         = .Waiting
                entry.heapIndex     = Swag.U64.Max
                .statistics.waiting += 1
                if not .dependenciesReady(entry)
                {
                    continue
                }

                // Bytes with nothing to check, decode or inflate are the data as they land: no task runs.
                if not entry.decode and entry.meshBounds == .None and
                   not entry.read.chunks.count and
                   (entry.read.codec == .None or entry.read.decompressed)
                {
                    .statistics.waiting -= 1
                    entry.resultStaged  = true
                    .finishReady(entry)
                }
                else
                {
                    .pushHeap(ref .decodeQueue, entry)
                }
            }

            if .options.manual and reads.count
            {
                discard .manualRevision.add(1)
            }

            .reserveDecodes(ref batch.decodes)
            .startReads(ref batch.reads)
            .noteDrained()
        }

        .submitLoads(#move batch)
    }

    // This predicate also runs under the runtime scheduler's lock. Only read the counters.
    mtd const cookMemoryChanged(revision: u64)->bool
        => .memoryWaitCount.load() != 0 and Cook.processCookMemoryVersion() != revision

    // The owner can advance parked decodes even while no worker has a result to deliver.
    mtd scheduleMemoryDecodes()
    {
        if not .memoryWaitCount.load()
        {
            return
        }

        var batch: ScheduledLoads
        scope
        {
            .lock()
            defer .unlock()
            .reserveDecodes(ref batch.decodes)
        }

        .submitLoads(#move batch)
    }

    mtd removeMemoryWait(entry: *LoadEntry)
    {
        let index = entry.memoryWaitIndex
        let last  = .memoryWaits.popBack()
        if index < .memoryWaits.count
        {
            .memoryWaits[index] = last
            last.memoryWaitIndex = index
        }

        entry.memoryWaitIndex = Swag.U64.Max
        discard .memoryWaitCount.sub(1)
    }

    mtd removeWaitingDecode(entry: *LoadEntry)
    {
        if entry.heapIndex != Swag.U64.Max
        {
            .removeHeap(ref .decodeQueue, entry)
        }
        else if entry.memoryWaitIndex != Swag.U64.Max
        {
            .removeMemoryWait(entry)
        }
    }

    // Returns eligible requests to the ordinary priority queue. Leave other reads and decodes
    // free to run while the process has no workspace for these requests.
    mtd resumeMemoryDecodes()
    {
        if .memoryWaits.isEmpty()
        {
            return
        }

        let revision = Cook.processCookMemoryVersion()
        var index = 0_u64
        while index < .memoryWaits.count
        {
            let entry = .memoryWaits[index]
            if entry.memoryRevision == revision or entry.work.isPending()
            {
                index += 1
                continue
            }

            .removeMemoryWait(entry)
            .pushHeap(ref .decodeQueue, entry)
        }
    }

    // Reserves available decode slots in priority order while the loader lock is held.
    mtd reserveDecodes(entries: *Array!{*LoadEntry})
    {
        if .options.manual or .closing
        {
            return
        }

        .resumeMemoryDecodes()
        while .decodeQueue.count and .decodesInFlight < .options.maxDecodesInFlight
        {
            entries.add(.takeDecode())
        }
    }

    mtd submitDecodes(entries: [..] *LoadEntry)
    {
        let loader = me
        for entry in entries
        {
            var executor: maybe *Executor
            if let dispatcher = .dispatcher where dispatcher.decoderCount
            {
                executor = ref dispatcher.decoders[entry.decodeWorker]
            }

            entry.work.submit(func|loader, entry|() { loader.decodeEntry(entry) }, .options.decodePriority, executor)
        }
    }

    // Moves the most urgent entry ready to decode to the decoding state.
    mtd takeDecode()->*LoadEntry
    {
        let entry = .decodeQueue[0]
        .removeHeap(ref .decodeQueue, entry)
        entry.state          = .Decoding
        .statistics.waiting  -= 1
        .statistics.decoding += 1
        .decodesInFlight     += 1
        if let dispatcher = .dispatcher where dispatcher.decoderCount
        {
            let open = ((1_u32 << dispatcher.decoderCount) - 1) & ~dispatcher.decoderBusy
            Swag.assert(open != 0, "a reserved decode needs a free worker")
            entry.decodeWorker     = Math.trailingZeros(open)
            dispatcher.decoderBusy |= 1_u32 << entry.decodeWorker
        }

        return entry
    }

    // Runs manual decodes on the calling thread, stopping once the supplied request is settled.
    mtd runDecodes(untilRequest: Request = {})
    {
        for
        {
            var entry: *LoadEntry
            scope
            {
                .mutex.lock()
                defer .mutex.unlock()
                .resumeMemoryDecodes()
                if not .decodeQueue.count or .decodesInFlight >= .options.maxDecodesInFlight
                {
                    return
                }

                if untilRequest.isValid()
                {
                    let target = .entryOf(untilRequest)
                    if not target or target.state == .Ready or target.state == .Failed
                    {
                        return
                    }
                }

                entry = .takeDecode()
            }

            .decodeEntry(entry)
        }
    }

    // Decompresses and decodes an entry, then records its outcome.
    mtd decodeEntry(entry: *LoadEntry)
    {
        let span = .profileCapture ? entry.read.profileWork(.profileCapture, entry.profileStage) : ProfileWork{}
        var asset: String
        if span.capture
        {
            asset = not entry.read.profileAsset.isEmpty() ? entry.read.profileAsset.toString() : entry.read.resource.toString()
        }

        let readBytes = entry.read.size
        let assetType = entry.read.profileType
        var profile   = TextureVerificationProfile{enabled: span.capture != null and
                                                            assetType == .Texture and
                                                            entry.read.borrowedDestination and
                                                            entry.read.chunks.count != 0}
        var inflated: StagingBlock
        var context:  DecodeContext
        var drawBounds: Array!{WorldBox}
        context.entry           = entry
        context.loader          = me
        context.cookMemory      = entry.cookMemory
        context.parameters      = entry.parameters.toSlice()
        context.profile.enabled = span.capture != null
        defer profile.finish(ref span, asset, readBytes, assetType, context.profile.entries.toSlice())
        var failure: String
        if not entry.cancelled.isRaised()
        {
            let inflates = entry.read.codec == .Zstd and not entry.read.decompressed
            scope
            {
                let waiting = profile.now()
                .mutex.lock()
                defer .mutex.unlock()
                profile.prepareLock.finish(waiting)
                for index in entry.dependencies
                {
                    context.dependencies.add(resultOf(unwrap .tickets[index - 1].entry))
                }

                if inflates
                {
                    inflated = .staging.take(Math.max(entry.read.outputSize, 1))
                }
            }

            let received = entry.read.decompressed ? entry.read.outputSize : entry.read.size
            var input: [..] const u8 = entry.read.destination[0 until received]
            var error: Swag.Error
            catch
            {
                if entry.read.chunks.count
                {
                    let checking = profile.now()
                    defer profile.chunks.finish(checking)
                    try entry.read.unpackChunks(profile.enabled ? ref profile.hashTicks : null)
                }
                else if inflates
                {
                    let written = try Compress.Zstd.decompressInto(inflated.bytes(entry.read.outputSize), input)
                    if written != entry.read.outputSize
                    {
                        fail Errors.InvalidFormatError{"the decompressed range does not have its declared size"}
                    }

                    input = inflated.bytes(written)
                }
                else if entry.read.codec != .None and not entry.read.decompressed
                {
                    fail Errors.UnsupportedFormatError{"the range is stored in a codec only a platform storage stack decompresses"}
                }

                context.input = input
                if let decode = entry.decode
                {
                    entry.skipped = null
                    try decode(ref context)
                }

                if entry.meshBounds != .None and not entry.cancelled.isRaised() and not context.retryMemory
                {
                    let geometry = entry.decode ? context.output.toSlice() : input
                    drawBounds = catch deliveryDrawBounds(geometry, entry.meshBounds) orelse Array!{WorldBox}{}
                }
            } into error
            if not error.isEmpty()
            {
                failure = String.from(Errors.message(error.value()))
            }
        }

        var batch: ScheduledLoads
        scope
        {
            let waiting = profile.now()
            .mutex.lock()
            defer .mutex.unlock()
            profile.finishLock.finish(waiting)
            let publishing = profile.now()
            .decodesInFlight     -= 1
            .statistics.decoding -= 1
            if let dispatcher = .dispatcher where entry.decodeWorker < dispatcher.decoderCount
            {
                dispatcher.decoderBusy &= ~(1_u32 << entry.decodeWorker)
                entry.decodeWorker     = Swag.U32.Max
            }

            if entry.cancelled.isRaised()
            {
                context.output.free()
                .staging.give(inflated)
                .statistics.cancelled += 1
                .freeEntry(entry)
            }
            else if not failure.isEmpty()
            {
                context.output.free()
                .staging.give(inflated)
                .finishFailed(entry, failure, context.sourceReadInvalid ? .Read : .Decode)
            }
            else if context.retryMemory
            {
                Swag.assert(entry.read.codec == .None and not entry.read.chunks.count and context.output.isEmpty())
                if entry.packStaging.reading
                {
                    .chargeStaging(entry, packDestinationBytes(entry))
                }

                entry.state           = .Waiting
                entry.memoryRevision  = context.memoryRevision
                entry.memoryWaitIndex = .memoryWaits.count
                .memoryWaits.add(entry)
                discard .memoryWaitCount.add(1)
                .statistics.waiting += 1
            }
            else
            {
                // Without a decode, the bytes read, or inflated, are the data: they stay in staging.
                if entry.decode
                {
                    .staging.give(inflated)
                    .releaseStaged(entry)
                    entry.output        = #move context.output
                    entry.publication   = #move context.publication
                    // The decode has released its workspace: only the delivery and the packs it queued
                    // keep the charge, so the next cooks need not wait for a frame to publish this one.
                    if let charge = context.cookMemory.getMutable()
                    {
                        charge.shrink(Math.max(entry.output.capacity + context.packBytes, 1))
                    }

                    entry.cookMemory    = #move context.cookMemory
                    entry.sourceChanged = context.sourceChanged
                    .chargeStaging(entry, entry.output.count)
                }
                else if inflated.memory
                {
                    .releaseStaged(entry)
                    entry.staged       = inflated
                    entry.resultStaged = true
                    .chargeStaging(entry, inflated.capacity)
                }
                else
                {
                    entry.resultStaged = entry.staged.memory != null
                    let retained = entry.packStaging.reading ? packDestinationBytes(entry) : entry.read.outputSize
                    .chargeStaging(entry, .sharedStaging and entry.resultStaged ? entry.staged.capacity : retained)
                }

                entry.drawBounds = #move drawBounds
                .finishReady(entry)
            }

            if .options.manual
            {
                discard .manualRevision.add(1)
            }

            profile.publish.finish(publishing)
            let scheduling = profile.now()
            .reserveDecodes(ref batch.decodes)
            .startReads(ref batch.reads)
            .noteDrained()
            profile.schedule.finish(scheduling)
        }

        if batch.reads.count or batch.decodes.count
        {
            let submitting = profile.now()
            .submitLoads(#move batch, profile.enabled ? ref profile.dispatchLock : null)
            profile.submit.finish(submitting)
        }
    }

    // Records that an entry is ready, queues the decodes it unblocks and drops its claims on its
    // dependencies, whose data it no longer needs.
    mtd finishReady(entry: *LoadEntry)
    {
        .releaseSerialRead(entry)
        entry.state           = .Ready
        .statistics.ready     += 1
        .statistics.completed += 1
        .deliver(entry)
        for link in entry.dependents
        {
            let dependent = link.entry
            if dependent.state == .Waiting and dependent.heapIndex == Swag.U64.Max and .dependenciesReady(dependent)
            {
                .pushHeap(ref .decodeQueue, dependent)
            }
        }

        .releaseDependencies(entry)
    }

    internal mtd releaseDecodeRanges(entry: *LoadEntry)
    {
        .mutex.lock()
        defer .mutex.unlock()
        let alreadyFree = .staging.freeBytes
        .releaseDependencies(entry)
        .staging.trim(alreadyFree)
    }

    // Detaches the entry before dropping the tickets that kept its dependencies alive.
    mtd releaseDependencies(entry: *LoadEntry)
    {
        let dependencies = #move entry.dependencies
        for index in dependencies
        {
            let ticket = ref .tickets[index - 1]
            if ticket.entry
            {
                .dropTicket({index, ticket.generation})
            }
        }
    }

    // Returns whether `a` is more urgent than `b`.
    mtd const isBefore(a, b: *LoadEntry)->bool => a.priority != b.priority ? a.priority > b.priority : a.sequence < b.sequence

    mtd const isBefore(a, b: u32)->bool
    {
        let first = .tickets[a - 1].priority
        let other = .tickets[b - 1].priority
        return first != other ? first > other : a < b
    }

    mtd const isBefore(a, b: LoadHolder)->bool => .isBefore(a.index, b.index)

    mtd const heapIndex(entry: *LoadEntry)->u64 => entry.heapIndex
    mtd const heapIndex(index: u32)->u64 => .tickets[index - 1].deliveryIndex
    mtd const heapIndex(holder: LoadHolder)->u64 => .tickets[holder.index - 1].holderIndex

    mtd setHeapIndex(entry: *LoadEntry, index: u64) { entry.heapIndex = index }
    mtd setHeapIndex(ticket: u32, index: u64) { .tickets[ticket - 1].deliveryIndex = index }
    mtd setHeapIndex(holder: LoadHolder, index: u64) { .tickets[holder.index - 1].holderIndex = index }

    mtd pushHeap!{T}(heap: *Array!{T}, entry: T)
    {
        .setHeapIndex(entry, heap.count)
        heap.add(entry)
        .siftUp(heap, .heapIndex(entry))
    }

    mtd removeHeap!{T}(heap: *Array!{T}, entry: T)
    {
        let index = .heapIndex(entry)
        let last  = heap.popBack()
        .setHeapIndex(entry, Swag.U64.Max)
        if last == entry
        {
            return
        }

        (deref heap)[index] = last
        .setHeapIndex(last, index)
        .siftUp(heap, index)
        .siftDown(heap, .heapIndex(last))
    }

    mtd fixHeap!{T}(heap: *Array!{T}, entry: T)
    {
        .siftUp(heap, .heapIndex(entry))
        .siftDown(heap, .heapIndex(entry))
    }

    mtd siftUp!{T}(heap: *Array!{T}, start: u64)
    {
        var index = start
        while index
        {
            let parent = (index - 1) / 2
            if not .isBefore((deref heap)[index], (deref heap)[parent])
            {
                break
            }

            .swapHeap(heap, index, parent)
            index = parent
        }
    }

    mtd siftDown!{T}(heap: *Array!{T}, start: u64)
    {
        var index = start
        for
        {
            var best  = index
            let left  = index * 2 + 1
            let right = left + 1
            if left < heap.count and .isBefore((deref heap)[left], (deref heap)[best])
            {
                best = left
            }

            if right < heap.count and .isBefore((deref heap)[right], (deref heap)[best])
            {
                best = right
            }

            if best == index
            {
                break
            }

            .swapHeap(heap, index, best)
            index = best
        }
    }

    mtd swapHeap!{T}(heap: *Array!{T}, a, b: u64)
    {
        let first = (deref heap)[a]
        (deref heap)[a] = (deref heap)[b]
        (deref heap)[b] = first
        .setHeapIndex((deref heap)[a], a)
        .setHeapIndex(first, b)
    }
}
