#global internal

using Core

// Names a resource of a [[RenderGraph]] frame; the zero value names nothing.
struct GraphResource
{
    id: u32
}

impl GraphResource
{
    mtd const isValid()->bool => .id != 0
}

// Names a pass of a [[RenderGraph]] frame.
struct GraphPass
{
    id: u32
}

// Work a pass of a [[RenderGraph]] does, which decides the shader stages of its accesses.
enum GraphPassKind
{
    Graphics     // Draws, between passes of the command list.
    Compute      // Dispatches.
    Copy         // Copies only.
}

// How a pass of a [[RenderGraph]] uses a resource.
//
// Each usage needs one [[Prism.ResourceState]]; the graph moves the resource between them.
enum GraphUsage
{
    Sampled               // A target's color images, or a texture, sampled by shaders.
    ColorTarget           // A target drawn into: its color and depth images; or a texture drawn into by a texture pass.
    DepthRead             // A target's depth image, tested or sampled without writes.
    StorageRead           // A buffer read as storage, or a storage texture loaded by shaders.
    StorageWrite          // A buffer, or a storage texture, read and written by shaders.
    IndirectArgument      // A buffer of indirect draw or dispatch arguments.
    VertexInput           // A buffer of vertex attributes or indices.
    UniformRead           // A buffer of constants.
    CopySource            // A resource read by a copy.
    CopyDest              // A resource written by a copy.
    DepthTarget           // A depth texture drawn into by a depth pass.
    AccelerationInput     // A buffer of vertices, indices or instances read by an acceleration structure build.
    AccelerationBuild     // An acceleration structure built or updated.
    AccelerationRead      // An acceleration structure traced by ray queries, or a bottom level read by the build of a top level.
}

impl GraphUsage
{
    // Reports whether the usage writes the resource.
    func isWrite(me)->bool => me == .ColorTarget or
                              me == .StorageWrite or
                              me == .CopyDest or
                              me == .DepthTarget or
                              me == .AccelerationBuild
}

// Records the GPU work of one pass of a [[RenderGraph]].
//
// A pass learns the physical resources it declared from the graph, and records into its own
// command list. Passes are recorded by parallel jobs: `record` may run on any worker thread at the
// same time as the other passes of the frame, so it reads the frame's shared data and writes only
// its own state and `commands`. The graph has already recorded the barriers the pass needs before
// it: a pass records no barrier for the resources it declared.
//
// A pass whose work is a sequence of items, such as draws, declares their number with
// [[RenderGraph.splitPass]], and the graph may then record it as several parts, each into its own
// list, from parallel jobs; the device runs the lists of one pass as one pass
// ([[Prism.CommandList.declareSuspended]]). Each part records the begin of the pass, the state its
// items need, the items of its range in order, and the end of the pass: every part begins the pass
// with the same command, and records nothing outside it.
interface IRenderPass
{
    // Records the pass into `commands`, after the barriers that precede it: the items of `items`,
    // all the items of a pass that is not split.
    mtd record(graph: *const RenderGraph, commands: *CommandList, items: GraphItems)
}

// A range of the items of a pass: `count` items from item `first`.
struct GraphItems
{
    first: u32
    count: u32
}

// Kind of resource a [[RenderGraph]] frame declares.
enum GraphResourceKind
{
    Target
    Buffer
    Texture     // A texture: of the caller, transient, or an image of a history.
    AccelerationStructure     // An acceleration structure of the caller.
}

// One resource declared for the frame.
struct GraphResourceEntry
{
    name:         string     // Name for diagnostics.
    kind:         GraphResourceKind
    desc:         TargetDesc             // Description of a transient target.
    textureDesc:  TextureDesc            // Description of a transient texture.
    bufferDesc:   BufferDesc             // Description of a transient buffer.
    physical:     TargetHandle           // Target used this frame: the imported one, or one of the pool.
    buffer:       BufferHandle           // Buffer used this frame: the imported one, or one of the pool.
    texture:      TextureHandle          // Texture used this frame: the imported one, one of the pool, or an image of a history.
    structure:    AccelerationStructureHandle     // Imported acceleration structure.
    imported:     bool                   // Whether the resource belongs to the caller and outlives the frame.
    transient:    bool                   // Whether the graph gives it a pooled resource for the frame.
    descriptors:  bool                   // Whether a transient target asks for bindless descriptors.
    pooled:       u32                    // One more than the pool entry it holds this frame.
    history:      u32                    // One more than the history whose image it is.
    previous:     bool                   // Whether it is the image of a history that the previous frame wrote.
    discardFirst: bool                   // Whether its first barrier of the frame may discard its content.
    written:      bool                   // Whether a pass declared so far writes it.
    needed:       bool                   // Whether a live pass, or the caller, uses its content.
    lastAccess:   u32                    // One past the latest declared access, for linking uses within a pass.
    nextRelease:  u32                    // One past the next transient released after the same pass.
    importState:  ResourceState          // State an imported resource enters and leaves the frame in.
    state:        GraphState             // State while the frame's barriers are computed.
    lastPass:     u32                    // One more than the last live pass whose barriers used it.
    firstLive:    u32                    // One more than the first live pass that uses a transient resource.
    lastLive:     u32                    // One more than the last live pass that uses a transient resource.
    queues:       u32                    // One bit per queue its live passes run on.
    memory:       MemoryRequirements     // Memory a transient resource takes in a heap.
    heap:         u32                    // One more than the heap a placed resource takes a range of.
    offset:       u64                    // Offset of a placed resource in its heap.
    aliased:      bool                   // Whether the range of a placed resource held another resource before.
    touched:      u32                    // Images the barriers of the frame moved: one for color, two for depth.
}

// State of one resource as the barriers of the frame leave it.
struct GraphState
{
    main:   ResourceState     // Only image of a buffer or texture, or color image of a target.
    depth:  ResourceState     // Depth image of a target.
    stages: ShaderStages      // Stages of a shader state of `main`.
    queue:  QueueKind         // Queue that last used the resource.
}

// One pass declared for the frame.
struct GraphPassEntry
{
    name:         string
    kind:         GraphPassKind
    queue:        QueueKind
    firstAccess:  u32     // First entry of the pass in `accesses`.
    accessCount:  u32
    firstWrite:   u32     // First entry of the pass in `writes`.
    writeCount:   u32
    firstBinding: u32     // First entry of the pass in `bindings`.
    bindingCount: u32
    firstRelease: u32      // One past the first transient released after the pass.
    live:         bool     // Whether the pass contributes to an imported resource.
    firstBarrier: u32      // First barrier recorded before the pass, in `barriers`.
    barrierCount: u32
    firstPost:    u32      // One past the first barrier after the pass, zero when absent.
    lastPost:     u32      // One past the last barrier after the pass.
    query:        u32      // One more than the first of the two queries timing the pass, zero when untimed.
    statistics:   u32      // One more than the first pipeline statistics query, zero when disabled.
    signal:       bool     // End the submission here to release work on another queue.
    split:        bool     // Whether the pass may be recorded in parts, by ranges of its items.
    items:        u32      // Items of the pass.
    firstList:    u32      // First command list of the pass, in `lists`.
    listCount:    u32      // Command lists of the pass: its parts.
    maxItems:     u32      // Hard bound per list, zero to use the adaptive split alone.
    firstPart:    u32      // Number of the first part of the pass among the parts of the execution, for its records.
    firstBound:   u32      // First item bound of its parts, in `bounds`: `listCount + 1` positions.
    cost:         u32      // One more than the index of the measured cost of the pass in `balance`, zero when unmeasured.
}

// One resource a pass uses.
struct GraphAccess
{
    resource: u32     // Index in `resources`.
    usage:    GraphUsage
    next:     u32     // Next access to this resource in this pass, or zero.
}

// A barrier recorded after a pass: the release of a queue transfer, or the return of an imported
// resource to the state it entered the frame in.
struct GraphPostBarrier
{
    barrier: Barrier
    next:    u32     // One past the next barrier for the same pass, or zero.
}

// A pass that must wait for a pass of another queue.
struct GraphWait
{
    pass:     u32
    producer: u32
}

// Bindless descriptors the graph keeps for one of its textures, buffers or targets.
struct GraphDescriptors
{
    sampled: Descriptor             // Texture, or color image zero of a sampled target.
    colors:  [3] Descriptor         // Color images one and above of a sampled target.
    depth:   Descriptor             // Depth image of a target with sampled depth.
    buffer:  Descriptor             // Storage buffer.
    storage: Array!{Descriptor}     // Each level of a storage texture.
}

impl GraphDescriptors
{
    // Writes the descriptors of `texture` into the tables of `device`.
    mtd ofTexture(device: IDevice, texture: TextureHandle, desc: TextureDesc) fail
    {
        .sampled = try device.createTextureDescriptor(texture)
        if desc.storage
        {
            var full = 1_u32
            while (Math.max(Math.max(desc.width, desc.height), desc.dimension == .Texture3D ? desc.depth : 1) >> full) != 0
            {
                full += 1
            }

            let levels = desc.levels ? Math.min(desc.levels, full) : (desc.mipmaps ? full : 1)
            for level in levels
            {
                .storage.add(try device.createStorageTextureDescriptor(texture, level))
            }
        }
    }

    // Writes the descriptors of the images of a sampled `target` into the tables of `device`.
    mtd ofTarget(device: IDevice, target: TargetHandle, desc: TargetDesc) fail
    {
        if desc.sampled
        {
            .sampled = try device.createTargetDescriptor(target)
            for color in 1 until desc.colorCount
            {
                .colors[color - 1] = try device.createTargetColorDescriptor(target, color)
            }
        }

        if desc.sampledDepth
        {
            .depth = try device.createTargetDepthDescriptor(target)
        }
    }

    // Releases every descriptor.
    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.sampled)
        for color in .colors
        {
            device.destroyDescriptor(color)
        }

        device.destroyDescriptor(.depth)
        device.destroyDescriptor(.buffer)
        for descriptor in .storage
        {
            device.destroyDescriptor(descriptor)
        }

        .storage.clear()
        .sampled = {}
        .depth   = {}
        .buffer  = {}
        .colors  = [{}, {}, {}]
    }
}

// A transient target, texture or buffer kept between frames.
struct PooledResource
{
    kind:        GraphResourceKind
    desc:        TargetDesc
    textureDesc: TextureDesc
    bufferDesc:  BufferDesc
    handle:      TargetHandle
    texture:     TextureHandle
    buffer:      BufferHandle
    descriptors: GraphDescriptors     // Descriptors of the resource, written once asked for.
    described:   bool                 // Whether `descriptors` are written.
    held:        bool                 // Whether a resource of the current frame uses it.
    lastUsed:    u64                  // Frame that last used it.
    state:       GraphState           // State the last frame left it in.
    heap:        u32                  // One more than the heap it is placed in; zero when it owns its memory.
    offset:      u64                  // Offset in its heap.
    size:        u64                  // Bytes of memory it takes.
}

// A heap the transient resources of one kind and one queue are placed in.
struct GraphHeap
{
    handle:   HeapHandle     // Invalid once destroyed; the slot is reused.
    kind:     HeapKind
    queue:    QueueKind
    size:     u64
    active:   bool     // Whether new placements go in it; a heap too small for a frame is replaced.
    released: bool     // Whether a resource placed in it was destroyed, whose accesses no pooled resource records.
}

// The memory a transient description takes, kept between frames.
struct GraphMemoryEntry
{
    kind:        GraphResourceKind
    desc:        TargetDesc
    textureDesc: TextureDesc
    bufferDesc:  BufferDesc
    memory:      MemoryRequirements
    lastUsed:    u64
}

// A range of a heap that a placed resource takes, while the frame is laid out.
struct GraphSpan
{
    offset: u64
    end:    u64
}

// The two textures of a history, kept between frames: one is written each frame, the other holds
// what the previous frame wrote.
struct GraphHistory
{
    name:        String
    descs:       [2] TextureDesc
    textures:    [2] TextureHandle
    descriptors: [2] GraphDescriptors
    states:      [2] GraphState     // State the last frame left each texture in.
    current:     u32                // Texture written this frame; the other holds the previous frame.
    valid:       bool               // Whether the other texture holds what the previous frame wrote.
    lastUsed:    u64                // Frame that last declared the history.
    resources:   [2] u32            // Resources of the current and previous images in this frame, one more than their index.
}

// A texture of a resized history, destroyed once no frame in flight can read it.
struct RetiredTexture
{
    texture:     TextureHandle
    descriptors: GraphDescriptors
    frame:       u64
}

// The textures whose contents follow one view, including retired sizes still in flight.
#[Swag.NoCopy]
internal struct RenderGraphHistories
{
    histories: Array!{GraphHistory}
    retired:   Array!{RetiredTexture}
    frame:     u64
}

internal impl RenderGraphHistories
{
    mtd reset()
    {
        for ref history in .histories
        {
            history.valid = false
        }
    }

    mtd release(device: IDevice)
    {
        for ref history in .histories
        {
            for i in 2
            {
                history.descriptors[i].release(device)
                device.destroyTexture(history.textures[i])
            }
        }

        for ref retired in .retired
        {
            retired.descriptors.release(device)
            device.destroyTexture(retired.texture)
        }

        .histories.clear()
        .retired.clear()
    }
}

// Orders the GPU passes of one frame from the resources they declare, owns their transient
// targets, textures and buffers and their history textures, and computes the barriers between
// them.
//
// Each frame, the renderer declares resources, imported from the caller, transient, or the images
// of histories, then the passes in the order they run with the usage each makes of each resource,
// and executes the graph with one recorder per pass. Execution drops the passes whose output
// reaches no imported resource or history, gives each transient resource a physical one from a
// pool kept between frames (two resources whose lifetimes do not overlap share one), and computes
// the state every resource must be in for each pass and the [[Prism.Barrier]] values that move it
// there. It then
// records every live pass into its own command list, its barriers first, from parallel
// jobs of a task graph, and submits the lists in order on the device thread, one submission per run
// of passes on the same queue.
//
// A pass runs on a queue. When a resource moves to a pass of another queue, the graph records the
// release of a queue transfer after the last pass that used it, its acquisition before the next
// pass, and makes the submission of that pass wait for the submission of the first. An imported
// resource enters the frame in the state its import names and leaves it in that state again. The
// state of a pooled resource carries over from frame to frame, so its first barrier of a frame
// waits for the accesses of the previous frame; a transient resource never reads the content a
// previous one left, so that barrier discards it.
//
// With [[RenderGraph.aliasing]], transient resources whose lifetimes within the frame do not
// overlap also share memory: the graph lays out the resources of each queue in a heap of buffers
// and a heap of images, larger resources first, each at the lowest offset no resource alive at
// the same time takes, and places a physical resource at that offset. The same frame finds the
// same layout and the same placed resources again. The first barrier of a placed resource in a
// frame discards its content and, when another resource used its range before, waits for every
// earlier access to that memory ([[Prism.Barrier.aliased]]). A resource used on several queues
// keeps memory of its own. [[RenderGraph.memoryStats]] reports what the frame's transient
// resources took.
//
// A pass of many items, declared with [[RenderGraph.splitPass]], is recorded as several parts of
// at least [[RenderGraph.itemsPerList]] items each, from parallel jobs, into consecutive command
// lists that the device runs as one pass: the GPU sees the same draws in the same order, and both
// the recording and the device's translation of the pass spread over the workers. With
// [[RenderGraph.balancing]], a pass measured in earlier frames is instead cut into parts of equal
// cost, as many as the frame needs to keep the workers busy ([[GraphBalance]]), and the parts are
// recorded longest first.
//
// With a profiler, the graph marks its compilation, recording and submission as jobs, and times
// every live pass that does not run on the copy queue with two timestamps: one before the barriers
// that precede the pass, one after those that follow it.
//
// The graph writes the bindless descriptors of the textures and buffers it creates, once per
// pooled resource: a pass reads them during recording with [[RenderGraph.textureDescriptor]],
// [[RenderGraph.storageDescriptor]] and [[RenderGraph.bufferDescriptor]], and those of a transient
// target declared with descriptors through [[RenderGraph.colorDescriptor]] and
// [[RenderGraph.depthDescriptor]].
//
// A history ([[RenderGraph.createHistory]]) is the memory of a temporal technique: two textures
// kept between frames, which the graph swaps each frame. A pass writes the current image, and reads
// the image the previous frame wrote; [[RenderGraph.isHistoryValid]] says whether that image holds
// such content, which it does not on the first frame, after a resize or after
// [[RenderGraph.resetHistories]]. The current image is a result of the frame, like an imported
// resource, so the passes that write it always run.
//
// The graph owns pooled resources and histories of the device it executes on; release them with
// [[RenderGraph.release]] before the device goes.
#[Swag.NoCopy]
struct RenderGraph
{
    resources:     Array!{GraphResourceEntry}
    passes:        Array!{GraphPassEntry}
    accesses:      Array!{GraphAccess}
    writes:        Array!{u32}                    // Resource indices written, grouped by pass.
    bindings:      Array!{u32}                    // Transients and histories to bind, grouped by pass.
    barriers:      Array!{Barrier}                // Barriers before each pass, pass after pass.
    post:          Array!{GraphPostBarrier}       // Barriers after passes, chained in declaration order per pass.
    waits:         Array!{GraphWait}              // Cross-queue dependencies between passes.
    lists:         Array!{CommandList}            // Command lists of the passes, each part of a split pass in its own, kept between frames.
    submitted:     Array!{*const CommandList}     // Lists of one submission.
    waitTickets:   Array!{SubmitTicket}           // Waits of one submission.
    passTickets:   Array!{SubmitTicket}           // Ticket of the submission of each pass.
    tickets:       Array!{SubmitTicket}           // Ticket of each submission of the last execution.
    recordParts:   Array!{{pass, part: u32}}      // Independent pieces to record, indexed like the lists.
    recordOrder:   Array!{u64}                    // Pieces to record, longest predicted first: ticks above 20 bits, piece below.
    recordingJob:  ProfileJob                     // Profile mark of the recording of the execution.
    recordInPlace: bool                           // Whether the execution has one list, which its end records.
    startTicks:    u64                            // Ticks when the execution's lists were laid out.
    bounds:        Array!{u32}                    // Item bounds of the parts of each live pass.
    listTicks:     Array!{u64}                    // Ticks spent recording each list of the execution.
    listTimings:   Array!{ListTiming}             // Ticks the device spent translating each list of the execution.
    records:       GraphRecords                   // Constants the passes write as they record ([[RenderGraph.writeRecord]]).
    writesRecords: bool                           // Whether a pass of the declarations writes records.
    balance:       GraphBalance                   // Costs of the passes, measured over the frames before.
    balanced:      bool                           // Whether a pass of the execution was cut by the balance.
    pool:          Array!{PooledResource}
    poolCreations: u64     // Entries created since construction, including expired entries.
    heaps:         Array!{GraphHeap}
    memoryCache:   Array!{GraphMemoryEntry}     // Memory of the transient descriptions of recent frames.
    placing:       Array!{u32}                  // Placed resources of one heap, while the frame is laid out.
    spans:         Array!{GraphSpan}            // Ranges taken at the same time as the resource being placed.
    counted:       HashSet!{u32}                // Pooled resources whose memory the statistics counted.
    stats:         TransientMemoryStats         // Memory of the transient resources of the last execution.
    using history: RenderGraphHistories
    poolFrame:     u64                      // One age for every view submitted in the same frame.
    badRead:       u32                      // One more than the first resource read before any write.
    profiler:      maybe *FrameProfiler     // Measures the executions, when set.
    queryPool:     QueryPoolHandle          // Pool of the timestamps of the execution, invalid when untimed.

    statisticsPools: [2] QueryPoolHandle     // Pipeline statistics pools, one per graphics or compute queue.

    // Fewest items a part of a split pass records: a pass splits into `items / itemsPerList`
    // parts, and one of fewer items stays whole. Zero records every pass whole. With `balancing`,
    // this only applies to a pass the graph has not measured yet.
    itemsPerList: u32

    // Whether transient resources whose lifetimes do not overlap share the memory of a heap;
    // [[Prism.RenderSettings.aliasTransients]] sets it for the frames of a renderer.
    aliasing: bool

    // Whether a measured split pass is cut into parts of balanced cost ([[GraphBalance]]) rather
    // than into parts of `itemsPerList` items.
    balancing: bool
}

impl RenderGraph
{
    // Frames a pooled target stays alive unused, enough for a few frames in flight.
    const RetainFrames = 3_u64

    // Bytes a heap's size is a multiple of, so that a slightly larger frame reuses it.
    const HeapGranularity = 1024_u64 * 1024

    mtd opDrop()
    {
        Swag.assert(.pool.isEmpty() and .histories.isEmpty() and .retired.isEmpty(), "release the render graph's resources before dropping it")
    }

    // Destroys every pooled resource and every history on `device`.
    mtd release(device: IDevice)
    {
        for ref pooled in .pool
        {
            destroyPooled(device, pooled)
        }

        for heap in .heaps
        {
            device.destroyHeap(heap.handle)
        }

        .pool.clear()
        .heaps.clear()
        .memoryCache.clear()
        .history.release(device)
        .records.release(device)
    }

    // Starts the declarations of a new frame, forgetting those of the previous one.
    mtd begin()
    {
        .advancePool()
        .beginView()
    }

    internal mtd advancePool()
    {
        .poolFrame += 1
    }

    internal mtd beginView()
    {
        .writesRecords = false
        for ref history in .histories
        {
            history.resources = [0, 0]
        }

        .resources.clear()
        .passes.clear()
        .accesses.clear()
        .writes.clear()
        .bindings.clear()
        .barriers.clear()
        .post.clear()
        .waits.clear()
        .badRead       = 0
        .history.frame += 1
    }

    // Declares the caller's `target`, whose content is the frame's result.
    //
    // Its color image enters the frame in `state` and leaves it in that state, and its depth
    // image in `DepthWrite`.
    mtd importTarget(name: string, target: TargetHandle, state: ResourceState = .ColorTarget)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Target, physical: target, imported: true, written: true, importState: state})
        return {cast(u32, .resources.count)}
    }

    // Declares the caller's `buffer`, which enters and leaves the frame in `state`.
    mtd importBuffer(name: string, buffer: BufferHandle, state: ResourceState = .AnyRead)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Buffer, buffer: buffer, imported: true, written: true, importState: state})
        return {cast(u32, .resources.count)}
    }

    // Declares the caller's `texture`, whose content outlives the frame, and which enters and leaves
    // the frame in `state`.
    //
    // It is how persistent data that passes update in place, such as the irradiance atlas of
    // probes or a cache of radiance, enters the graph: the passes that write it always run.
    mtd importTexture(name: string, texture: TextureHandle, state: ResourceState)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Texture, texture: texture, imported: true, written: true, importState: state})
        return {cast(u32, .resources.count)}
    }

    // Declares the caller's acceleration structure, which enters and leaves the frame in `state`.
    mtd importAccelerationStructure(name: string, structure: AccelerationStructureHandle, state: ResourceState = .AccelerationRead)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .AccelerationStructure, structure: structure, imported: true, written: true, importState: state})
        return {cast(u32, .resources.count)}
    }

    // Declares a renderable texture of the caller that passes draw into and read.
    //
    // Unlike an imported target, the texture is not a result of the frame: a pass that writes it
    // runs only when a later live pass reads it, and its content does not outlive the frame. It
    // is how a pass hands a mip-chained texture, such as the copy of the opaque scene that
    // transmission refracts, to the passes after it.
    mtd importTexture(name: string, texture: TextureHandle)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Texture, texture: texture, discardFirst: true})
        return {cast(u32, .resources.count)}
    }

    // Declares a target that lives within the frame, created or reused by the graph.
    //
    // With `descriptors`, the graph also writes bindless descriptors of its sampled images, read
    // with [[RenderGraph.textureDescriptor]], [[RenderGraph.colorDescriptor]] and
    // [[RenderGraph.depthDescriptor]].
    mtd createTarget(name: string, desc: TargetDesc, descriptors: bool = false)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Target, desc: desc, transient: true, descriptors: descriptors, discardFirst: true})
        return {cast(u32, .resources.count)}
    }

    // Declares a texture that lives within the frame, created or reused by the graph, with its
    // sampled descriptor and, for a storage texture, one storage descriptor per level.
    mtd createTexture(name: string, desc: TextureDesc)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Texture, textureDesc: desc, transient: true, discardFirst: true})
        return {cast(u32, .resources.count)}
    }

    // Declares a buffer of device memory that lives within the frame, created or reused by the
    // graph, with its descriptor when it has the `Storage` usage.
    mtd createBuffer(name: string, desc: BufferDesc)->GraphResource
    {
        .resources.add(GraphResourceEntry{name: name, kind: .Buffer, bufferDesc: desc, transient: true, discardFirst: true})
        return {cast(u32, .resources.count)}
    }

    // Declares the two images of the history `name` this frame: `current`, which passes write
    // this frame, and `previous`, which holds what the last frame wrote into its own current image.
    //
    // The graph keeps the two textures of a history between frames and swaps them after each
    // frame whose passes wrote the current image. Declaring a history with another description,
    // as after a resize, replaces its textures, and its previous image holds nothing until a frame
    // writes it. The current image starts each frame with undefined content. A history that no
    // frame declares for a few frames is destroyed.
    mtd createHistory(name: string, desc: TextureDesc)->{current: GraphResource, previous: GraphResource}
        => .declareHistory(name, desc, keepPreviousSize: false)

    // Keeps the previous image at its original size for passes that reproject in UV space.
    mtd createReprojectedHistory(name: string, desc: TextureDesc)->{current: GraphResource, previous: GraphResource}
        => .declareHistory(name, desc, keepPreviousSize: true)

    private mtd declareHistory(name: string, desc: TextureDesc, keepPreviousSize: bool)->{current: GraphResource, previous: GraphResource}
    {
        var index = .histories.count
        for history, i in .histories where history.name == name
        {
            index = i
            break
        }

        if index == .histories.count
        {
            .histories.add(GraphHistory{name: String.from(name), descs: [desc, desc]})
        }

        let history        = ref .histories[index]
        let previous       = 1 - history.current
        var previousLayout = history.descs[previous]
        if keepPreviousSize
        {
            previousLayout.width  = desc.width
            previousLayout.height = desc.height
        }

        history.valid = history.valid and sameTexture(previousLayout, desc)
        for i in 2 where not (history.valid and i == previous) and not sameTexture(history.descs[i], desc)
        {
            if history.textures[i].isValid()
            {
                .retired.add(RetiredTexture{texture: history.textures[i], descriptors: #move history.descriptors[i], frame: .history.frame})
                history.textures[i]    = {}
                history.descriptors[i] = {}
            }

            history.descs[i] = desc
        }

        Swag.assert(history.resources[0] == 0, "a history is declared twice in one frame")
        history.lastUsed = .history.frame
        let id = cast(u32, index) + 1
        .resources.add(GraphResourceEntry{name: name, kind: .Texture, textureDesc: desc, history: id, needed: true, discardFirst: true})
        .resources.add(GraphResourceEntry{name: name, kind: .Texture, textureDesc: history.descs[previous], history: id, previous: true, written: true, discardFirst: not history.valid})
        history.resources = [cast(u32, .resources.count) - 1, cast(u32, .resources.count)]
        return {{history.resources[0]}, {history.resources[1]}}
    }

    // Reports whether the previous image of a history, declared by [[RenderGraph.createHistory]],
    // holds what the previous frame wrote; when it does not, a temporal pass starts its
    // accumulation over instead of reading it.
    mtd const isHistoryValid(resource: GraphResource)->bool
    {
        let entry = .resources[resource.id - 1]
        Swag.assert(entry.history != 0, "the resource is not the image of a history")
        return .histories[entry.history - 1].valid
    }

    // Forgets the content of every history, as after a cut of the camera: the next frame finds
    // their previous images invalid.
    mtd resetHistories() => .history.reset()

    // Declares a pass of `kind` on `queue`, which runs after the passes declared before it.
    mtd addPass(name: string, kind: GraphPassKind = .Graphics, queue: QueueKind = .Graphics)->GraphPass
    {
        Swag.assert(queue != .Transfer or kind == .Copy, "only copy passes run on the transfer queue")
        .passes.add(GraphPassEntry{name: name, kind: kind, queue: queue,
                                   firstAccess: cast(u32, .accesses.count), firstWrite: cast(u32, .writes.count),
                                   firstBinding: cast(u32, .bindings.count)})
        return {cast(u32, .passes.count)}
    }

    // Declares that the work of `pass` is `itemCount` items its recorder can record by ranges, so
    // that the graph may split it into parts recorded and translated in parallel; see
    // [[IRenderPass]].
    mtd splitPass(pass: GraphPass, itemCount: u32, maxItems: u32 = 0)
    {
        let entry = ref .passes[pass.id - 1]
        entry.split    = true
        entry.items    = itemCount
        entry.maxItems = maxItems
    }

    // Declares that `pass` reads the content of `resource`: samples a target or a texture, reads a
    // buffer as storage, or traces an acceleration structure.
    //
    // A pass that reads and writes one target loads its content to draw over it.
    mtd read(pass: GraphPass, resource: GraphResource)
    {
        var usage = GraphUsage.Sampled
        switch .resources[resource.id - 1].kind
        {
        case .Buffer: usage = .StorageRead
        case .AccelerationStructure: usage = .AccelerationRead
        default:      break
        }

        .use(pass, resource, usage)
    }

    // Declares that `pass` writes `resource`: draws into a target or a texture, writes a buffer or,
    // from a compute pass, a texture as storage, or builds an acceleration structure.
    mtd write(pass: GraphPass, resource: GraphResource)
    {
        var usage = GraphUsage.ColorTarget
        switch .resources[resource.id - 1].kind
        {
        case .Buffer:  usage = .StorageWrite
        case .AccelerationStructure: usage = .AccelerationBuild
        case .Texture: usage = .passes[pass.id - 1].kind == .Compute ? .StorageWrite : .ColorTarget
        default:       break
        }

        .use(pass, resource, usage)
    }

    // Declares that `pass` uses `resource` as `usage`.
    mtd use(pass: GraphPass, resource: GraphResource, usage: GraphUsage)
    {
        Swag.assert(pass.id == .passes.count, "declare the accesses of a pass right after the pass")
        Swag.assert(resource.isValid() and resource.id <= .resources.count, "the resource is not declared")
        let current = .passes.backPtr()
        let entry   = ref .resources[resource.id - 1]
        if usage.isWrite()
        {
            entry.written = true
            .writes.add(resource.id - 1)
            current.writeCount += 1
        }
        else if not entry.written and not .badRead
        {
            .badRead = resource.id
        }

        // Preserve declaration order for diagnostics and combine only related accesses
        // when computing barriers. A pass with N distinct inputs now visits N uses.
        let index = cast(u32, .accesses.count)
        if entry.lastAccess > current.firstAccess
        {
            .accesses[entry.lastAccess - 1].next = index
        }
        else if entry.transient or entry.history
        {
            .bindings.add(resource.id - 1)
            current.bindingCount += 1
        }

        entry.lastAccess = index + 1
        .accesses.add(GraphAccess{resource.id - 1, usage, 0})
        current.accessCount += 1
    }

    // Returns the physical target of `resource` during [[RenderGraph.execute]].
    mtd const target(resource: GraphResource)->TargetHandle => .resources[resource.id - 1].physical

    // Returns the buffer of `resource`: the imported one, or during [[RenderGraph.execute]] the
    // pooled one.
    mtd const buffer(resource: GraphResource)->BufferHandle => .resources[resource.id - 1].buffer

    // Returns the texture of `resource`: the imported one, or during [[RenderGraph.execute]] the
    // pooled one or the image of its history.
    mtd const texture(resource: GraphResource)->TextureHandle => .resources[resource.id - 1].texture

    // Declares that passes of the frame write records, so that the execution gives each list
    // its record slots.
    mtd reserveRecords()
    {
        .writesRecords = true
    }

    // Writes `value` into a record of `commands`, the list a pass records into during
    // [[RenderGraph.execute]], and returns the buffer table entry through which its shaders read
    // the record: a storage buffer that holds it at offset zero.
    //
    // A record carries the constants that every draw of a pass reads and push constants cannot
    // hold, at most [[GraphRecords.RecordBytes]] bytes; each part of a pass writes at most
    // [[GraphRecords.RecordsPerPart]] of them, once the declarations called
    // [[RenderGraph.reserveRecords]]. The record stays valid until the submissions of the
    // execution are complete.
    mtd const writeRecord!{T}(commands: *const CommandList, value: T)->u32
    {
        let list = (cast(u64, commands) - cast(u64, .lists.buffer)) / #sizeof(CommandList)
        Swag.assert(list < .lists.count and ref .lists[list] == commands, "a record is written into a list the graph records")
        return .records.write(list, value)
    }

    // Returns the acceleration structure of `resource`.
    mtd const accelerationStructure(resource: GraphResource)->AccelerationStructureHandle => .resources[resource.id - 1].structure

    // Returns the sampled descriptor of a texture the graph created, or of color image zero of a
    // transient target declared with descriptors, during [[RenderGraph.execute]]; the zero
    // descriptor for a resource of the caller.
    mtd const textureDescriptor(resource: GraphResource)->Descriptor
    {
        let descriptors = .descriptorsOf(resource)
        return descriptors ? descriptors.sampled : {}
    }

    // Returns the descriptor of color image `color` of a transient target declared with
    // descriptors.
    mtd const colorDescriptor(resource: GraphResource, color: u32)->Descriptor
    {
        let descriptors = .descriptorsOf(resource)
        if not descriptors
        {
            return {}
        }

        return color == 0 ? descriptors.sampled : descriptors.colors[color - 1]
    }

    // Returns the descriptor of the depth image of a transient target declared with descriptors
    // and created with `sampledDepth`.
    mtd const depthDescriptor(resource: GraphResource)->Descriptor
    {
        let descriptors = .descriptorsOf(resource)
        return descriptors ? descriptors.depth : {}
    }

    // Returns the storage descriptor of level `level` of a storage texture the graph created.
    mtd const storageDescriptor(resource: GraphResource, level: u32 = 0)->Descriptor
    {
        let descriptors = .descriptorsOf(resource)
        return descriptors and level < descriptors.storage.count ? descriptors.storage[level] : {}
    }

    // Returns the descriptor of a storage buffer the graph created.
    mtd const bufferDescriptor(resource: GraphResource)->Descriptor
    {
        let descriptors = .descriptorsOf(resource)
        return descriptors ? descriptors.buffer : {}
    }

    // Reports whether the pass `pass` ran in the last execution.
    mtd const isLive(pass: GraphPass)->bool => .passes[pass.id - 1].live

    // Returns the barriers recorded before `pass` in the last execution.
    mtd const barriersBefore(pass: GraphPass)->[..] const Barrier
    {
        let entry = .passes[pass.id - 1]
        return .barriers.toSlice()[entry.firstBarrier until entry.firstBarrier + entry.barrierCount]
    }

    // Returns the ticket of each submission of the last execution, in order.
    mtd const submissions()->[..] const SubmitTicket => .tickets.toSlice()

    // Runs the declared frame on `device`, recording pass `i` with `recorders[i]`.
    //
    // Fails when a pass reads a transient resource that no earlier pass writes, or when the
    // device fails to create a target or to run a pass.
    mtd execute(device: IDevice, recorders: [..] const IRenderPass) fail
    {
        let pieces = try .beginExecution(device, recorders)
        .recordPieces(pieces, recorders)
        try .endExecution(device, recorders)
    }

    // Records the first `count` pieces of the execution in parallel, and returns once they are
    // recorded.
    mtd recordPieces(count: u64, recorders: [..] const IRenderPass)
    {
        if not count
        {
            return
        }

        // Join only this frame's pieces. Helping the shared scheduler here can decode or cook an
        // unrelated asset on the render thread.
        let graph = me
        parallel for |graph, recorders| index in count
        {
            graph.recordPiece(index, recorders)
        }
    }

    // Compiles the declared frame for `device` and lays out its command lists, then returns the
    // number of pieces to record with [[RenderGraph.recordPiece]], any thread each, before
    // [[RenderGraph.endExecution]]; zero when the frame has one list, which that call records.
    //
    // Fails as [[RenderGraph.execute]] does.
    mtd beginExecution(device: IDevice, recorders: [..] const IRenderPass)->u64 fail
    {
        Swag.assert(recorders.count == .passes.count, "give one recorder per declared pass")
        .tickets.clear()
        let compiling = .beginJob("compile graph")
        .selectQueues(device.features())
        try .cullPasses()
        try .compile(device)
        .startTicks = Time.monotonicTicks()
        let listCount = .layoutLists()
        try .reserveProfileQueries(device)
        var parts = 0_u32
        if .writesRecords
        {
            for ref passEntry in .passes where passEntry.live
            {
                passEntry.firstPart = parts
                parts += Math.max(passEntry.listCount, 1)
            }
        }

        try .records.begin(device, parts, listCount)
        .endJob(compiling)

        // Every live pass records into its own lists, one per part.
        if .lists.count < listCount
        {
            .lists.resize(listCount)
        }

        .recordingJob  = .beginJob("record")
        .recordInPlace = listCount <= 1
        return .recordInPlace ? 0 : .recordParts.count
    }

    // Records piece `index` of the execution begun by [[RenderGraph.beginExecution]], longest
    // predicted first. Pieces record in parallel, each into its own list.
    mtd recordPiece(index: u64, recorders: [..] const IRenderPass)
    {
        let part = ref .recordParts[.recordOrder[index] & 0xF_FFFF]
        .recordPart(part.pass, part.part, recorders[part.pass], .recordingJob)
    }

    // Submits the execution whose pieces are recorded, after recording the passes of a frame of one
    // list, then keeps the histories and trims the pool.
    //
    // Fails when the device fails to run a pass.
    mtd endExecution(device: IDevice, recorders: [..] const IRenderPass) fail
    {
        if .recordInPlace
        {
            for passEntry, index in .passes where passEntry.live
            {
                .recordPart(index, 0, recorders[index], .recordingJob)
            }
        }

        .endJob(.recordingJob)

        let submitting = .beginJob("submit")
        try .records.flush(device)
        try .submit(device)
        .records.finish(.tickets.toSlice())
        .endJob(submitting)
        .learnCosts(Time.monotonicTicks() - .startTicks)
        .swapHistories()
        .trimPool(device)
    }

    // Returns the number of targets, textures and buffers the pool holds.
    mtd const pooledCount()->u64 => .pool.count

    // Returns the memory the transient resources of the last execution took.
    mtd const memoryStats()->TransientMemoryStats => .stats

    // Returns the number of heaps the graph keeps for placed resources.
    mtd const heapCount()->u64
    {
        var result = 0_u64
        for heap in .heaps where heap.handle.isValid()
        {
            result += 1
        }

        return result
    }

    // Returns the number of histories the graph keeps.
    mtd const historyCount()->u64 => .histories.count
}

private impl RenderGraph
{
    // Work for unavailable queues shares graphics barriers and submissions with graphics passes.
    mtd selectQueues(features: DeviceFeatures)
    {
        for ref pass in .passes
        {
            if (pass.queue == .Compute and not features.asyncCompute) or
               (pass.queue == .Transfer and not features.transferQueue)
            {
                pass.queue = .Graphics
            }
        }
    }

    // Keeps only the passes whose writes reach an imported resource, walking back from the last.
    mtd cullPasses() fail
    {
        if .badRead
        {
            let name = .resources[.badRead - 1].name
            fail Errors.BadParameterError{Errors.mkString(Format.toString("the render graph reads '%' before any pass writes it", name))}
        }

        for ref resource in .resources
        {
            resource.needed = resource.imported or (resource.history and not resource.previous)
        }

        for index in reversed(.passes.count)
        {
            let pass = ref .passes[index]
            pass.live         = false
            pass.firstRelease = 0
            for write in pass.firstWrite until pass.firstWrite + pass.writeCount
            {
                if .resources[.writes[write]].needed
                {
                    pass.live = true
                    break
                }
            }

            if not pass.live
            {
                continue
            }

            for i in pass.firstAccess until pass.firstAccess + pass.accessCount
            {
                let resourceIndex = .accesses[i].resource
                let resource      = ref .resources[resourceIndex]
                if resource.needed
                {
                    continue
                }

                resource.needed = true
                if resource.transient
                {
                    // This is the last live use: the graph is walking the passes backward.
                    resource.nextRelease = pass.firstRelease
                    pass.firstRelease    = resourceIndex + 1
                }
            }
        }
    }

    // Walks the live passes in order: gives each needed transient target a pooled target at its
    // first use, computes the barriers each pass needs, and returns each transient target to the
    // pool after its last use, with the state it leaves it in, so that later resources reuse it.
    mtd compile(device: IDevice) fail
    {
        for ref pooled in .pool
        {
            pooled.held = false
        }

        for ref resource in .resources
        {
            resource.lastPass = 0
            resource.touched  = 0
            if resource.imported
            {
                resource.state = {main: resource.importState, depth: .DepthWrite}
            }
        }

        try .layoutMemory(device)

        for ref passEntry, passIndex in .passes
        {
            passEntry.firstBarrier = cast(u32, .barriers.count)
            passEntry.barrierCount = 0
            if not passEntry.live
            {
                continue
            }

            for binding in passEntry.firstBinding until passEntry.firstBinding + passEntry.bindingCount
            {
                let resource = ref .resources[.bindings[binding]]
                if resource.history and not resource.texture.isValid()
                {
                    try .bindHistory(device, resource)
                }
                else if resource.transient and not resource.pooled
                {
                    var entry: u32
                    if resource.heap
                    {
                        entry = try .acquirePlaced(device, resource, passEntry.queue)
                    }
                    else
                    {
                        entry = try .acquire(device, resource, passEntry.queue)
                    }

                    let pooled = .pool[entry]
                    resource.pooled   = entry + 1
                    resource.physical = pooled.handle
                    resource.texture  = pooled.texture
                    resource.buffer   = pooled.buffer
                    resource.state    = pooled.state
                }
            }

            .passBarriers(cast(u32, passIndex))
            passEntry.barrierCount = cast(u32, .barriers.count) - passEntry.firstBarrier

            var released = passEntry.firstRelease
            while released
            {
                let resource = ref .resources[released - 1]
                let pooled   = ref .pool[resource.pooled - 1]
                pooled.held  = false
                pooled.state = resource.state
                released     = resource.nextRelease
            }
        }

        .countMemory()

        // Histories keep the state the frame leaves their textures in.
        for resource in .resources where resource.history and resource.texture.isValid()
        {
            let history = ref .histories[resource.history - 1]
            history.states[resource.previous ? 1 - history.current : history.current] = resource.state
        }

        // Imported resources leave the frame in the state they entered it in.
        for ref resource in .resources where resource.imported and resource.lastPass
        {
            let pass  = resource.lastPass - 1
            let queue = .passes[pass].queue
            if resource.state.main != resource.importState
            {
                var barrier = .barrierOf(resource, .Color, resource.state.main, resource.importState)
                barrier.beforeStages = resource.state.stages
                barrier.fromQueue    = queue
                barrier.toQueue      = queue
                .addPostBarrier(pass, barrier)
            }

            if resource.kind == .Target and resource.state.depth != .DepthWrite
            {
                var barrier = .barrierOf(resource, .Depth, resource.state.depth, .DepthWrite)
                barrier.fromQueue = queue
                barrier.toQueue   = queue
                .addPostBarrier(pass, barrier)
            }
        }
    }

    // Queue releases and imported resource restores can arrive out of pass order.
    mtd addPostBarrier(pass: u32, barrier: Barrier)
    {
        let entry = ref .passes[pass]
        .post.add(GraphPostBarrier{barrier: barrier})
        let index = cast(u32, .post.count)
        if entry.lastPost
        {
            .post[entry.lastPost - 1].next = index
        }
        else
        {
            entry.firstPost = index
        }

        entry.lastPost = index
    }

    // Returns a barrier on the image `aspect` of `resource`.
    func barrierOf(resource: *const GraphResourceEntry, aspect: TargetAspect, before, after: ResourceState)->Barrier
    {
        switch resource.kind
        {
        case .Buffer:  return Barrier.ofBuffer(resource.buffer, before, after)
        case .Texture: return Barrier.ofTexture(resource.texture, before, after)
        case .AccelerationStructure: return Barrier.ofAccelerationStructure(resource.structure, before, after)
        case .Target:  return Barrier.ofTarget(resource.physical, aspect, before, after)
        }
    }

    // Appends the barriers that move every resource of pass `pass` into the states it needs.
    mtd passBarriers(pass: u32)
    {
        let passEntry = .passes[pass]
        var stages    = ShaderStages.All
        switch passEntry.kind
        {
        case .Graphics: stages = .Vertex | .Fragment
        case .Compute:  stages = .Compute
        case .Copy:     stages = .All
        }

        for i in passEntry.firstAccess until passEntry.firstAccess + passEntry.accessCount
        {
            let access   = ref .accesses[i]
            let resource = ref .resources[access.resource]
            if resource.lastPass == pass + 1
            {
                continue     // Every usage of the pass was combined at its first access.
            }

            if not access.next and (access.usage == .Sampled or access.usage == .StorageRead)
            {
                .transition(resource, .Color, .ShaderRead, stages, pass)
            }
            else
            {
                let need = .neededStates(i)
                if need.usesMain
                {
                    let shaderState = need.main == .ShaderRead or
                                      need.main == .ShaderWrite or
                                      need.main == .UniformRead or
                                      need.main == .AccelerationRead
                    .transition(resource, .Color, need.main, shaderState ? stages : .All, pass)
                }

                // Only a target has a depth image; a texture drawn into has its color image alone.
                if need.usesDepth and resource.kind == .Target
                {
                    .transition(resource, .Depth, need.depth, .All, pass)
                }
            }

            resource.lastPass    = pass + 1
            resource.state.queue = passEntry.queue
        }
    }

    // Combines the uses of one resource in declaration order, starting at its first access.
    mtd const neededStates(first: u32)->{usesMain: bool, main: ResourceState, usesDepth: bool, depth: ResourceState}
    {
        var colorTarget, depthRead, write: bool
        var reads: u32     // One bit per read state asked for.
        var main = ResourceState.Undefined
        var j    = first
        while true
        {
            var read = ResourceState.Undefined
            switch .accesses[j].usage
            {
            case .ColorTarget:
                colorTarget = true

            case .DepthRead:
                depthRead = true

            case .StorageWrite:
                main  = .ShaderWrite
                write = true

            case .CopyDest:
                main  = .CopyDest
                write = true

            case .DepthTarget:
                main  = .DepthWrite
                write = true

            case .AccelerationBuild:
                main  = .AccelerationWrite
                write = true

            case .AccelerationRead:
                read = .AccelerationRead

            case .AccelerationInput:
                read = .AccelerationInput

            case .Sampled, .StorageRead:
                read = .ShaderRead

            case .IndirectArgument:
                read = .IndirectArgument

            case .VertexInput:
                read = .VertexInput

            case .UniformRead:
                read = .UniformRead

            case .CopySource:
                read = .CopySource
            }

            if read != .Undefined and not write
            {
                reads |= 1_u32 << cast(u32, read)
                main  = Math.countOnes(reads) > 1 ? .AnyRead : read
            }

            j = .accesses[j].next
            if not j
            {
                break
            }
        }

        // Drawing into a target loads what it holds, so a read of it in the same pass is that
        // load, never a sample.
        var result: #returntype
        result.depth = .DepthWrite
        if colorTarget
        {
            result = {true, .ColorTarget, true, .DepthWrite}
        }
        else
        {
            result.usesMain  = main != .Undefined
            result.main      = main
            result.usesDepth = depthRead
            result.depth     = .DepthRead
        }

        return result
    }

    // Moves one image of `resource` into `state` for pass `pass`, when that needs a barrier.
    //
    // A state that lets the GPU write needs a barrier even when it does not change, to order the
    // write after the previous accesses; so does a read by stages the last barrier did not make
    // the content visible to, and a use on another queue.
    mtd transition(resource: *GraphResourceEntry, aspect: TargetAspect, state: ResourceState, stages: ShaderStages, pass: u32)
    {
        let current   = aspect == .Depth ? resource.state.depth : resource.state.main
        let seen      = aspect == .Depth ? ShaderStages.All : resource.state.stages
        let queue     = .passes[pass].queue
        let firstUse  = resource.lastPass == 0
        let usedQueue = firstUse ? queue : resource.state.queue
        if current == state and not state.isWrite() and covers(seen, stages) and usedQueue == queue
        {
            return
        }

        var barrier = .barrierOf(resource, aspect, current, state)
        barrier.beforeStages = seen
        barrier.afterStages  = stages

        // A transient resource never reads what the previous user of its pooled resource left,
        // nor the current image of a history what it held two frames ago. The first barrier of
        // each image of a placed resource also waits for the resources that used its range.
        let image = aspect == .Depth ? 2_u32 : 1_u32
        let fresh = (resource.touched & image) == 0
        resource.touched       |= image
        barrier.discardContent = fresh and resource.discardFirst
        barrier.aliased        = fresh and resource.aliased
        if usedQueue != queue
        {
            // Released after the last pass of the other queue, acquired here, and this
            // submission waits for that one.
            barrier.fromQueue = usedQueue
            barrier.toQueue   = queue
            .addPostBarrier(resource.lastPass - 1, barrier)
            .waits.add(GraphWait{pass, resource.lastPass - 1})
        }

        .barriers.add(barrier)
        if aspect == .Depth
        {
            resource.state.depth = state
        }
        else if current == state and not state.isWrite()
        {
            resource.state.stages = cast(ShaderStages, cast(u32, seen) | cast(u32, stages))
        }
        else
        {
            resource.state.main   = state
            resource.state.stages = stages
        }
    }

    // Reports whether content made visible to the stages `seen` is visible to `wanted`.
    func covers(seen, wanted: ShaderStages)->bool
    {
        if seen == .All
        {
            return true
        }

        return wanted != .All and (cast(u32, seen) & cast(u32, wanted)) == cast(u32, wanted)
    }

    // Gives each live pass its command lists, consecutive in pass order: one, or one per part of
    // a split pass, with the item bounds of its parts. Returns the number of lists.
    mtd layoutLists()->u64
    {
        // The predicted cost of the whole frame sets the size of a balanced part.
        .balance.begin(.passes.toSlice())
        var total = 0.0_f64
        for ref passEntry, index in .passes where passEntry.live
        {
            passEntry.cost = .balance.costOf(.balance.keys[index]) + 1
            let cost = .balance.costs[passEntry.cost - 1]
            total += cost.known ? cost.predict(Math.max(passEntry.items, 1)) : 0
        }

        let target = .balance.partTicks(total)
        .balanced = false
        var result = 0_u32
        .recordParts.clear()
        .recordOrder.clear()
        .bounds.clear()
        for ref passEntry, index in .passes
        {
            passEntry.firstList  = result
            passEntry.listCount  = 0
            passEntry.firstBound = cast(u32, .bounds.count)
            if not passEntry.live
            {
                passEntry.cost = 0
                continue
            }

            let cost     = .balance.costs[passEntry.cost - 1]
            let balanced = .balancing and cost.known and passEntry.split and .itemsPerList
            passEntry.listCount = 1
            if balanced
            {
                .balanced = true
                passEntry.listCount = GraphBalance.parts(ref .balance.costs[passEntry.cost - 1], passEntry.items, target)
            }
            else if passEntry.split and .itemsPerList
            {
                passEntry.listCount = Math.max(passEntry.items / .itemsPerList, 1)
            }

            // Equal spans guarantee the bound even if previous measurements
            // predicted very little work in part of the range.
            if passEntry.maxItems and passEntry.items
            {
                let minimum = 1 + (passEntry.items - 1) / passEntry.maxItems
                passEntry.listCount = Math.max(passEntry.listCount, minimum)
            }

            if balanced and not passEntry.maxItems
            {
                cost.cut(passEntry.items, passEntry.listCount, ref .bounds)
            }
            else
            {
                // Item bounds at `part * items / parts`, in 64 bits: parts differ by one item at most.
                for part in passEntry.listCount + 1
                {
                    .bounds.add(cast(u32, cast(u64, part) * passEntry.items / passEntry.listCount))
                }
            }

            // The longest predicted parts are recorded first; items stand for ticks before any measure.
            for part in passEntry.listCount
            {
                let begin = .bounds[passEntry.firstBound + part]
                let count = .bounds[passEntry.firstBound + part + 1] - begin
                let ticks = cost.known ? cast(u64, cost.predict(count)) : count
                .recordOrder.add((Math.min(ticks, 0xFFF_FFFF_FFFF_u64) << 20) | .recordParts.count)
                .recordParts.add({cast(u32, index), cast(u32, part)})
            }

            result += passEntry.listCount
        }

        Swag.assert(.recordParts.count < 1 << 20, "record fewer than 2^20 parts")
        .recordOrder.sortReverse()
        .listTicks.clear()
        .listTicks.resize(result)
        .listTimings.clear()
        .listTimings.resize(result)
        return result
    }

    // Folds the measured time of every list of the execution into the cost of its pass, and the
    // `ticks` that recording and submitting took into the tuning of the balance.
    mtd learnCosts(ticks: u64)
    {
        if .balanced
        {
            .balance.tuner.measure(cast(f64, ticks))
        }

        for passEntry in .passes where passEntry.cost
        {
            var samples: [GraphBalance.Buckets] GraphCostSample
            var spent = 0_u64
            let cost  = ref .balance.costs[passEntry.cost - 1]
            for part in passEntry.listCount
            {
                let list = passEntry.firstList + part
                spent += .listTicks[list] + .listTimings[list].ticks()
                GraphPassCost.measure(samples,
                                      Math.max(passEntry.items, 1),
                                      .bounds[passEntry.firstBound + part],
                                      Math.max(.bounds[passEntry.firstBound + part + 1], 1),
                                      .lists[list].commands.count)
            }

            cost.fold(samples, spent)
        }
    }

    // Records part `part` of pass `index` into its list: the first part starts with the
    // timestamp and the barriers before the pass, the last part ends with the barriers after it
    // and the closing timestamp. Marks the recording as a job of `parent`.
    mtd recordPart(index: u64, part: u32, recorder: IRenderPass, parent: ProfileJob)
    {
        let entry = .passes[index]
        let list  = ref .lists[entry.firstList + part]
        .records.startPart(entry.firstList + part, entry.firstPart + part)
        let first = part == 0
        let last  = part + 1 == entry.listCount
        let job   = .beginJob(entry.name, parent)
        let start = Time.monotonicTicks()
        list.clear()
        list.passName = entry.name
        if not first
        {
            list.declareResumed()
        }

        if not last
        {
            list.declareSuspended()
        }

        if entry.query and first
        {
            list.resetQueries(.queryPool, entry.query - 1, 2)
            list.writeTimestamp(.queryPool, entry.query - 1)
        }

        if entry.statistics
        {
            let pool = .statisticsPools[cast(u32, entry.queue)]
            list.setPipelineStatisticsQuery(pool, entry.statistics - 1 + part)
        }

        if first
        {
            list.barriers(.barriers.toSlice()[entry.firstBarrier until entry.firstBarrier + entry.barrierCount])
        }

        let begin = .bounds[entry.firstBound + part]
        let end   = .bounds[entry.firstBound + part + 1]
        recorder.record(me, list, {begin, end - begin})

        if last
        {
            var next = entry.firstPost
            while next
            {
                let post = ref .post[next - 1]
                list.barrier(post.barrier)
                next = post.next
            }

            if entry.query
            {
                list.writeTimestamp(.queryPool, entry.query)
            }
        }

        .listTicks[entry.firstList + part] = Time.monotonicTicks() - start
        .endJob(job)
    }

    // Gives each timed pass two timestamps and each measured part its own pipeline statistics query.
    // The copy queue cannot reset timestamps or count pipeline work.
    mtd reserveProfileQueries(device: IDevice) fail
    {
        .queryPool = {}
        Swag.init(ref .statisticsPools, 1)
        for ref passEntry in .passes
        {
            passEntry.query      = 0
            passEntry.statistics = 0
        }

        let profiler = .profiler
        if not profiler
        {
            return
        }

        var timed = 0_u32
        var statisticsCounts: [2] u32
        let measureStatistics = profiler.isPipelineStatisticsEnabled() and device.features().pipelineStatistics
        for passEntry in .passes where passEntry.live and passEntry.queue != .Transfer
        {
            timed += 1
            if measureStatistics
            {
                statisticsCounts[cast(u32, passEntry.queue)] += passEntry.listCount
            }
        }

        .queryPool = try profiler.reserveQueries(device, timed)
        if not .queryPool.isValid()
        {
            return
        }

        for queue, index in [QueueKind.Graphics, .Compute] where statisticsCounts[index]
        {
            .statisticsPools[index] = try profiler.reserveStatistics(device, queue, statisticsCounts[index])
        }

        var query = 0_u32
        var statisticsNext: [2] u32
        for ref passEntry in .passes where passEntry.live and passEntry.queue != .Transfer
        {
            passEntry.query = query + 1
            query += 2

            var measuredParts = 0_u32
            let queue         = cast(u32, passEntry.queue)
            if .statisticsPools[queue].isValid()
            {
                passEntry.statistics  = statisticsNext[queue] + 1
                measuredParts         = passEntry.listCount
                statisticsNext[queue] += measuredParts
            }

            profiler.notePass(passEntry.name, passEntry.queue, statisticsParts: measuredParts)
        }
    }

    // Starts measuring a job of the execution, when a profiler is set.
    mtd beginJob(name: string, parent: ProfileJob = {})->ProfileJob
    {
        if let profiler = .profiler
        {
            return profiler.beginJob(name, parent)
        }

        return {}
    }

    // Ends a job begun by [[RenderGraph.beginJob]].
    mtd endJob(job: ProfileJob)
    {
        if let profiler = .profiler
        {
            profiler.endJob(job)
        }
    }

    // A consumer needs only the latest of its producers on each queue. Signal there so
    // unrelated work later on that queue can overlap the consumer.
    mtd planSignals()
    {
        var ordered: [3, 3] u32     // One past the latest producer required by each consumer queue.
        var index = 0_u64
        while index < .waits.count
        {
            let pass     = .waits[index].pass
            let consumer = cast(u32, .passes[pass].queue)
            var latest: [3] u32
            while index < .waits.count and .waits[index].pass == pass
            {
                let producer = .waits[index].producer
                let queue    = cast(u32, .passes[producer].queue)
                latest[queue] = Math.max(latest[queue], producer + 1)
                index         += 1
            }

            for producer, queue in latest where producer > ordered[consumer, queue]
            {
                .passes[producer - 1].signal = true
                ordered[consumer, queue]     = producer
            }
        }
    }

    // Batch consecutive lists between cross-queue waits and signals.
    mtd submit(device: IDevice) fail
    {
        .passTickets.clear()
        .passTickets.resize(.passes.count)
        .planSignals()
        var ordered: [3, 3] u64     // Producer timeline values each consuming queue already waits on.
        var nextWait = 0_u64
        var index    = 0_u64
        while index < .passes.count
        {
            if not .passes[index].live
            {
                index += 1
                continue
            }

            let queue    = .passes[index].queue
            let consumer = cast(u32, queue)
            .submitted.clear()
            .waitTickets.clear()
            var last = index
            var scan = index
            while scan < .passes.count and (not .passes[scan].live or .passes[scan].queue == queue)
            {
                if .passes[scan].live
                {
                    // The compiler emits waits in consumer pass order. Keep the independent prefix
                    // runnable and put a new timeline wait on the first pass that actually needs it.
                    var latest: [3] SubmitTicket
                    var endWait   = nextWait
                    var needsWait = false
                    while endWait < .waits.count and .waits[endWait].pass == scan
                    {
                        let ticket   = .passTickets[.waits[endWait].producer]
                        let producer = cast(u32, ticket.queue)
                        if ticket.value > ordered[consumer, producer] and ticket.value > latest[producer].value
                        {
                            latest[producer] = ticket
                            needsWait        = true
                        }

                        endWait += 1
                    }

                    if needsWait and scan != index
                    {
                        break
                    }

                    nextWait = endWait
                    for ticket in latest where ticket.isValid()
                    {
                        .waitTickets.add(ticket)
                        ordered[consumer, cast(u32, ticket.queue)] = ticket.value
                    }

                    let passEntry = .passes[scan]
                    for part in passEntry.listCount
                    {
                        .submitted.add(ref .lists[passEntry.firstList + part])
                    }

                    last = scan
                    if passEntry.signal
                    {
                        break
                    }
                }

                scan += 1
            }

            let firstList = .passes[index].firstList
            let timings   = .listTimings.toSlice()[firstList until firstList + .submitted.count]
            let ticket    = try device.submit(SubmitDesc{queue: queue, lists: .submitted.toSlice(), waits: .waitTickets.toSlice(), timings: timings})
            .tickets.add(ticket)
            for pass in index until last + 1
            {
                .passTickets[pass] = ticket
            }

            index = last + 1
        }
    }

    // Returns the memory a transient description takes, from the cache of recent frames or from
    // `device`.
    mtd memoryOf(device: IDevice, resource: *const GraphResourceEntry)->MemoryRequirements fail
    {
        for ref entry in .memoryCache where entry.kind == resource.kind
        {
            var same: bool
            switch resource.kind
            {
            case .Target:  same = sameTarget(entry.desc, resource.desc)
            case .Texture: same = sameTexture(entry.textureDesc, resource.textureDesc)
            case .Buffer:  same = sameBuffer(entry.bufferDesc, resource.bufferDesc)
            default:       break
            }

            if same
            {
                entry.lastUsed = .poolFrame
                return entry.memory
            }
        }

        var memory: MemoryRequirements
        switch resource.kind
        {
        case .Target:  memory = try device.targetMemory(resource.desc)
        case .Texture: memory = try device.textureMemory(resource.textureDesc)
        case .Buffer:  memory = try device.bufferMemory(resource.bufferDesc)
        default:       Swag.assert(false, "the graph measures targets, textures and buffers only")
        }

        .memoryCache.add(GraphMemoryEntry{kind: resource.kind, desc: resource.desc, textureDesc: resource.textureDesc,
                                          bufferDesc: resource.bufferDesc, memory: memory, lastUsed: .poolFrame})
        return memory
    }

    // Finds the lifetime and the memory of every transient resource of the live passes, and, with
    // `aliasing`, lays out in a heap of each queue and kind the resources used on that queue
    // alone: larger first, each at the lowest offset that no resource alive at the same time
    // takes. Creates a heap when the active one is too small for the layout.
    mtd layoutMemory(device: IDevice) fail
    {
        .stats = {}
        for ref resource in .resources
        {
            resource.firstLive = 0
            resource.lastLive  = 0
            resource.queues    = 0
            resource.heap      = 0
            resource.aliased   = false
        }

        for passEntry, passIndex in .passes where passEntry.live
        {
            for binding in passEntry.firstBinding until passEntry.firstBinding + passEntry.bindingCount
            {
                let resource = ref .resources[.bindings[binding]]
                if not resource.transient
                {
                    continue
                }

                if not resource.firstLive
                {
                    resource.firstLive = cast(u32, passIndex) + 1
                }

                resource.lastLive = cast(u32, passIndex) + 1
                resource.queues   |= 1_u32 << cast(u32, passEntry.queue)
            }
        }

        for ref resource in .resources where resource.transient and resource.firstLive
        {
            resource.memory      = try .memoryOf(device, resource)
            .stats.resources     += 1
            .stats.resourceBytes += resource.memory.size
        }

        // The memory alive during each live pass bounds what any layout reaches.
        for passEntry, passIndex in .passes where passEntry.live
        {
            let pass  = cast(u32, passIndex) + 1
            var alive = 0_u64
            for resource in .resources where resource.firstLive and resource.firstLive <= pass and pass <= resource.lastLive
            {
                alive += resource.memory.size
            }

            .stats.peakBytes = Math.max(.stats.peakBytes, alive)
        }

        if not .aliasing
        {
            return
        }

        let queues: [3] QueueKind = [.Graphics, .Compute, .Transfer]
        let kinds:  [2] HeapKind  = [.Buffers, .Images]
        for queue in queues
        {
            for kind in kinds
            {
                .placing.clear()
                for resource, index in .resources
                {
                    if resource.firstLive and
                       resource.memory.placeable and
                       resource.queues == 1_u32 << cast(u32, queue) and
                       (resource.kind == .Buffer) == (kind == .Buffers)
                    {
                        .placing.add(cast(u32, index))
                    }
                }

                if .placing.count
                {
                    try .placeHeap(device, queue, kind)
                }
            }
        }
    }

    // Lays out the resources of `placing` in the active heap of `queue` and `kind`.
    mtd placeHeap(device: IDevice, queue: QueueKind, kind: HeapKind) fail
    {
        // Larger first, then by first use and declaration: the same frame finds the same layout.
        for i in 1 until .placing.count
        {
            let moving = .placing[i]
            var j      = i
            while j > 0 and .placesBefore(moving, .placing[j - 1])
            {
                .placing[j] = .placing[j - 1]
                j -= 1
            }

            .placing[j] = moving
        }

        var extent = 0_u64
        for placed, rank in .placing
        {
            let resource  = ref .resources[placed]
            let alignment = Math.max(resource.memory.alignment, 1)

            // Ranges of the resources placed before it whose lifetimes overlap its own, by offset.
            .spans.clear()
            for before in rank
            {
                let earlier = .resources[.placing[before]]
                if earlier.firstLive <= resource.lastLive and resource.firstLive <= earlier.lastLive
                {
                    var at = .spans.count
                    while at > 0 and .spans[at - 1].offset > earlier.offset
                    {
                        at -= 1
                    }

                    .spans.insertAt(at, GraphSpan{earlier.offset, earlier.offset + earlier.memory.size})
                }
            }

            var offset = 0_u64
            for span in .spans
            {
                let aligned = (offset + alignment - 1) & ~(alignment - 1)
                if aligned + resource.memory.size <= span.offset
                {
                    break
                }

                offset = Math.max(offset, span.end)
            }

            resource.offset = (offset + alignment - 1) & ~(alignment - 1)
            extent = Math.max(extent, resource.offset + resource.memory.size)
        }

        // A heap grows by replacement: the old one goes once no pooled resource is placed in it.
        var active = .heaps.count
        for heap, index in .heaps where heap.handle.isValid() and heap.active and heap.kind == kind and heap.queue == queue
        {
            active = index
        }

        if active == .heaps.count or .heaps[active].size < extent
        {
            if active != .heaps.count
            {
                .heaps[active].active = false
            }

            let size = (extent + HeapGranularity - 1) & ~(HeapGranularity - 1)
            let heap = GraphHeap{handle: try device.createHeap(kind, size), kind: kind, queue: queue, size: size, active: true}
            active = .heaps.count
            for slot, index in .heaps where not slot.handle.isValid()
            {
                active = index
                break
            }

            if active == .heaps.count
            {
                .heaps.add(heap)
            }
            else
            {
                .heaps[active] = heap
            }
        }

        for placed in .placing
        {
            .resources[placed].heap = cast(u32, active) + 1
        }

        .stats.placed         += cast(u32, .placing.count)
        .stats.transientBytes += extent
    }

    // Reports whether resource `a` is laid out before resource `b`.
    mtd const placesBefore(a, b: u32)->bool
    {
        let first  = .resources[a]
        let second = .resources[b]
        if first.memory.size != second.memory.size
        {
            return first.memory.size > second.memory.size
        }

        if first.firstLive != second.firstLive
        {
            return first.firstLive < second.firstLive
        }

        return a < b
    }

    // Returns the index of the pooled resource placed where the layout put `resource`, creating it
    // when none is free there. Notes whether another resource used its range before.
    mtd acquirePlaced(device: IDevice, resource: *GraphResourceEntry, queue: QueueKind)->u32 fail
    {
        var found = Swag.U32.Max
        for pooled, index in .pool where not pooled.held and
                                         pooled.heap == resource.heap and
                                         pooled.offset == resource.offset and
                                         pooled.kind == resource.kind
        {
            var same: bool
            switch resource.kind
            {
            case .Target:  same = sameTarget(pooled.desc, resource.desc)
            case .Texture: same = sameTexture(pooled.textureDesc, resource.textureDesc)
            case .Buffer:  same = sameBuffer(pooled.bufferDesc, resource.bufferDesc)
            default:       break
            }

            if same
            {
                found = cast(u32, index)
                break
            }
        }

        let heap = .heaps[resource.heap - 1]
        if found == Swag.U32.Max
        {
            // A placed resource starts undefined: its first barrier discards what the memory holds.
            var pooled = PooledResource{kind: resource.kind, desc: resource.desc, textureDesc: resource.textureDesc, bufferDesc: resource.bufferDesc,
                                        heap: resource.heap, offset: resource.offset, size: resource.memory.size,
                                        state: {main: .Undefined, depth: .Undefined, queue: queue}}
            switch resource.kind
            {
            case .Target:  pooled.handle = try device.placeTarget(resource.desc, heap.handle, resource.offset)
            case .Texture: pooled.texture = try device.placeTexture(resource.textureDesc, heap.handle, resource.offset)
            case .Buffer:  pooled.buffer = try device.placeBuffer(resource.bufferDesc, heap.handle, resource.offset)
            default:       Swag.assert(false, "the graph places targets, textures and buffers only")
            }

            .pool.add(#move pooled)
            .poolCreations += 1
            found = cast(u32, .pool.count - 1)
        }

        // Any other resource that took part of the range, this frame or an earlier one, may still
        // be accessing it.
        resource.aliased = heap.released
        let end = resource.offset + resource.memory.size
        for other, index in .pool where index != found and other.heap == resource.heap and other.lastUsed
        {
            if other.offset < end and resource.offset < other.offset + other.size
            {
                resource.aliased = true
                break
            }
        }

        try .hold(device, resource, found)
        return found
    }

    // Counts in the statistics the memory of the resources that own theirs, each pooled one once,
    // and the heaps.
    mtd countMemory()
    {
        .counted.clear()
        .counted.reserve(.resources.count)
        for resource in .resources where resource.pooled and not resource.heap and not .counted.contains(resource.pooled)
        {
            discard .counted.add(resource.pooled)
            .stats.transientBytes += resource.memory.size
        }

        for heap in .heaps where heap.handle.isValid()
        {
            .stats.heapBytes += heap.size
        }
    }

    // Reports whether two texture descriptions create the same texture.
    func sameTexture(a, b: TextureDesc)->bool
    {
        return a.width == b.width and
               a.height == b.height and
               a.format == b.format and
               a.mipmaps == b.mipmaps and
               a.dimension == b.dimension and
               a.levels == b.levels and
               a.renderable == b.renderable and
               a.depth == b.depth and
               a.layers == b.layers and
               a.storage == b.storage
    }

    // Reports whether two target descriptions create the same target.
    func sameTarget(a, b: TargetDesc)->bool
    {
        if a.width != b.width or
           a.height != b.height or
           a.samples != b.samples or
           a.format != b.format or
           a.sampled != b.sampled or
           a.colorCount != b.colorCount or
           a.sampledDepth != b.sampledDepth or
           a.resolve.id != b.resolve.id
        {
            return false
        }

        for color in 1 until a.colorCount where a.extraFormats[color - 1] != b.extraFormats[color - 1]
        {
            return false
        }

        return true
    }

    // Reports whether two buffer descriptions create the same buffer.
    func sameBuffer(a, b: BufferDesc)->bool
    {
        return a.size == b.size and
               a.usage == b.usage and
               a.memory == b.memory and
               a.deviceAddress == b.deviceAddress
    }

    // Returns the index of a free pooled resource matching transient `resource`, creating one
    // when none is, with its descriptors when the resource asks for them.
    mtd acquire(device: IDevice, resource: *const GraphResourceEntry, queue: QueueKind)->u32 fail
    {
        var found = Swag.U32.Max

        // On another queue the previous logical lifetime can still be executing.
        for ref pooled, index in .pool where not pooled.held and
                                             not pooled.heap and
                                             pooled.kind == resource.kind and
                                             pooled.state.queue == queue
        {
            var same: bool
            switch resource.kind
            {
            case .Target:  same = sameTarget(pooled.desc, resource.desc)
            case .Texture: same = sameTexture(pooled.textureDesc, resource.textureDesc)
            case .Buffer:  same = sameBuffer(pooled.bufferDesc, resource.bufferDesc)
            default:       break
            }

            if same
            {
                found = cast(u32, index)
                break
            }
        }

        if found == Swag.U32.Max
        {
            // A new resource rests in the state its device creates it in.
            var pooled = PooledResource{kind: resource.kind, desc: resource.desc, textureDesc: resource.textureDesc, bufferDesc: resource.bufferDesc}
            switch resource.kind
            {
            case .Target:
                pooled.handle = try device.createTarget(resource.desc)
                pooled.state  = {main: .ColorTarget, depth: .DepthWrite}

            case .Texture:
                pooled.texture = try device.createTexture(resource.textureDesc, [])
                pooled.state   = {main: .ShaderRead}

            case .Buffer:
                pooled.buffer = try device.createBuffer(resource.bufferDesc, [])
                pooled.state  = {main: resource.bufferDesc.memory == .Readback ? .CopyDest : .AnyRead}

            default:
                Swag.assert(false, "the graph pools targets, textures and buffers only")
            }

            .pool.add(#move pooled)
            .poolCreations += 1
            found = cast(u32, .pool.count - 1)
        }

        try .hold(device, resource, found)
        return found
    }

    // Marks pooled resource `found` as used by `resource` this frame, and writes its descriptors
    // when the resource asks for them.
    mtd hold(device: IDevice, resource: *const GraphResourceEntry, found: u32) fail
    {
        let pooled = ref .pool[found]
        pooled.held     = true
        pooled.lastUsed = .poolFrame
        if not pooled.described and (resource.kind != .Target or resource.descriptors)
        {
            switch resource.kind
            {
            case .Target:
                try pooled.descriptors.ofTarget(device, pooled.handle, pooled.desc)

            case .Texture:
                try pooled.descriptors.ofTexture(device, pooled.texture, pooled.textureDesc)

            case .Buffer:
                if pooled.bufferDesc.usage.has(.Storage)
                {
                    pooled.descriptors.buffer = try device.createBufferDescriptor(pooled.buffer, 0, 0)
                }

            default:
                break
            }

            pooled.described = true
        }
    }

    // Gives the image of a history its texture, creating the textures of the history when it has
    // none, and the state the last frame left that texture in.
    mtd bindHistory(device: IDevice, resource: *GraphResourceEntry) fail
    {
        let history = ref .histories[resource.history - 1]
        for i in 2 where not history.textures[i].isValid()
        {
            history.textures[i] = try device.createTexture(history.descs[i], [])
            history.states[i]   = {main: .ShaderRead}
            try history.descriptors[i].ofTexture(device, history.textures[i], history.descs[i])
        }

        let image = resource.previous ? 1 - history.current : history.current
        resource.texture = history.textures[image]
        resource.state   = history.states[image]
    }

    // Returns the descriptors the graph keeps for `resource`, none for a resource of the caller.
    mtd const descriptorsOf(resource: GraphResource)->maybe *const GraphDescriptors
    {
        let entry = ref .resources[resource.id - 1]
        if entry.history
        {
            let history = ref .histories[entry.history - 1]
            return ref history.descriptors[entry.previous ? 1 - history.current : history.current]
        }

        if entry.pooled and .pool[entry.pooled - 1].described
        {
            return ref .pool[entry.pooled - 1].descriptors
        }

        return null
    }

    // Swaps the images of the histories whose current image a live pass wrote this frame.
    mtd swapHistories()
    {
        for ref history in .histories
        {
            // Keep the allocation across short gaps, but motion and depth only
            // reproject to the immediately preceding frame.
            let id = history.resources[0]
            history.valid = id != 0 and .resources[id - 1].written
            if history.valid
            {
                history.current = 1 - history.current
            }
        }
    }

    // Destroys a pooled resource and its descriptors.
    func destroyPooled(device: IDevice, pooled: *PooledResource)
    {
        pooled.descriptors.release(device)
        device.destroyTarget(pooled.handle)
        device.destroyTexture(pooled.texture)
        device.destroyBuffer(pooled.buffer)
    }

    // Destroys the pooled resources and histories that no recent frame used, such as those of a
    // previous size, and the textures of resized histories once no frame in flight reads them.
    mtd trimPool(device: IDevice)
    {
        var index = 0_u64
        while index < .pool.count
        {
            if .poolFrame - .pool[index].lastUsed >= RetainFrames
            {
                if .pool[index].heap
                {
                    .heaps[.pool[index].heap - 1].released = true
                }

                destroyPooled(device, ref .pool[index])
                .pool.removeAt(index)

                // Removal moves the last pool entry into the vacated slot.
                let moved = .pool.count + 1
                for ref resource in .resources where resource.pooled == moved
                {
                    resource.pooled = cast(u32, index + 1)
                }
            }
            else
            {
                index += 1
            }
        }

        // A replaced heap goes with the last resource placed in it.
        for ref heap, heapIndex in .heaps where heap.handle.isValid() and not heap.active
        {
            var used = false
            for pooled in .pool where pooled.heap == heapIndex + 1
            {
                used = true
                break
            }

            if not used
            {
                device.destroyHeap(heap.handle)
                heap.handle = {}
            }
        }

        index = 0
        while index < .memoryCache.count
        {
            if .poolFrame - .memoryCache[index].lastUsed >= RetainFrames
            {
                .memoryCache.removeAt(index)
            }
            else
            {
                index += 1
            }
        }

        index = 0
        while index < .histories.count
        {
            let history = ref .histories[index]
            if .history.frame - history.lastUsed >= RetainFrames
            {
                for i in 2
                {
                    history.descriptors[i].release(device)
                    device.destroyTexture(history.textures[i])
                }

                .histories.removeAt(index)
            }
            else
            {
                index += 1
            }
        }

        index = 0
        while index < .retired.count
        {
            if .history.frame - .retired[index].frame >= RetainFrames
            {
                .retired[index].descriptors.release(device)
                device.destroyTexture(.retired[index].texture)
                .retired.removeAt(index)
            }
            else
            {
                index += 1
            }
        }
    }
}
