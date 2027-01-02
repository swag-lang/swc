#global public

using Core, Core.Math, Swag

// Counters of the primitives a [[Prism.Renderer]] streams from their files
// ([[Prism.ImportOptions.deferMeshBuffers]]).
struct MeshStreamingStats
{
    public
    {
        primitives:       u32     // Primitives the renderer streams.
        active:           u32     // Primitives currently allowed to load and reside.
        resident:         u32     // Of them, those with geometry on the GPU: they are drawn.
        failed:           u32     // Those that stopped on an error: they are not drawn.
        cooked:           u32     // Active primitives streamed by level of detail from a cooked pack.
        levels:           u32     // Levels of detail of the cooked primitives, resident or not.
        residentLevels:   u32     // Of them, those on the GPU.
        regions:          u32     // Clusters of the hierarchies of dense cooked primitives, every level, resident or not.
        residentRegions:  u32     // Of them, those on the GPU.
        pendingRegions:   u32     // Demanded clusters without residency, including those still awaiting admission or a transfer.
        pendingPacks:     u32     // Cooked meshes whose cache write has not yet been acknowledged by streaming.
        loadedRegions:    u32     // Clusters written to the GPU since the upload.
        releasedRegions:  u32     // Clusters dropped since the upload, because no view needed them or the memory budget gave their bytes to others.
        drawnRegions:     u32     // Cluster draws of the last camera, including instances.
        bytes:            u64     // Bytes of vertex streams and indices written for them since the upload.
        mappedPageUploadBytes: u64 // Bytes queued for GPU copies from raw reads into mapped upload buffers.
        residentBytes:    u64     // Bytes of resident vertex streams and indices, including geometry uploaded with the scene.
        drawnTriangles:   u64     // Triangles the camera's draws of the last frame held, every primitive included, both levels of a crossfade.
        shadowTriangles:  u64     // Triangles the casters of every shadow view of the last frame held.
        fading:           u32     // Draws of the last frame in a crossfade between two levels: each drew twice.
        evicted:          u32     // Levels dropped since the upload because the memory budget needed their bytes.
        released:         u32     // Levels dropped since the upload because the screen no longer needed them.
        memoryBudget:     u64     // Geometry bytes the residency plan budgets ([[Prism.Renderer.setMeshMemoryBudget]]).
        proxies:          u32     // Primitives the traced scene holds through their proxy level ([[Prism.GlobalIlluminationSettings.proxyError]]).
        stagedProxies:    u32     // Proxies resident and waiting for the next batched update of the traced scene.
        proxyBytes:       u64     // Bytes of the levels finer than the coarsest that the memory budget holds whatever the view, for the proxies.
        tracedTriangles:  u64     // Triangles the traced scene holds, every primitive included.
        tracedBytes:      u64     // Bytes of its hierarchies, vertices and triangles on the GPU.
        tracedUpdates:    u32     // Batched updates that added or removed proxies since the upload.
        tracedUpdateTime: u64     // Microseconds of CPU those updates took.
        loader:           Streaming.LoaderStats     // Counters of the loader that reads and decodes them.
    }
}

// Head of the data the decode of a streamed primitive delivers, followed by its first stream,
// its second stream and its indices, each starting on a multiple of 16 bytes. A cooked level of
// detail is stored the same way.
internal struct StreamedGeometry
{
    vertexCount: u64
    extraCount:  u64     // Floats of the second stream.
    indexCount:  u64     // Triangle indices.
    extraSets:   u32
    hasColors:   bool
    flatNormals: bool
    padding:     u16         // Written as zero, ignored when reading older packs.
    center:      Vector3     // Center of the box of the positions.
    texelScales: [4] f32     // Units per local unit of each UV set. Older payloads zero the last two values.
    tailPadding: u32
}

#assert(#sizeof(StreamedGeometry) == 64)

// The device buffers of a complete geometry or of a transfer still filling them.
internal struct GeometryBuffers
{
    vertices: BufferHandle
    extras:   BufferHandle
    indices:  BufferHandle
    bytes:    u64
}

internal impl GeometryBuffers
{
    mtd release(device: IDevice)
    {
        device.destroyBuffer(.vertices)
        device.destroyBuffer(.extras)
        device.destroyBuffer(.indices)
        deref me = {}
    }
}

// One large geometry being written over several frames. The loader keeps its bytes until
// the renderer publishes the buffers or releases the request.
internal struct MeshTransfer
{
    device:   maybe IDevice
    request:  Streaming.Request
    level:    u32
    buffers:  GeometryBuffers
    progress: u64
    sequence: u64     // Last captured Vulkan transfer that can still use these buffers.
}

// A cancelled upload whose memory stays charged until its transfer has finished.
internal struct GeometryUploadRetirement
{
    sequence: u64
    bytes:    u64
    page:     ClusterPagePlace
    whole:    bool
}

internal impl MeshTransfer
{
    mtd const matches(request: Streaming.Request, level: u32)->bool => .request == request and .level == level
    mtd const wholeBytes()->u64 => .level == MeshStreaming.Whole ? .buffers.bytes : 0

    mtd release()
    {
        if let device = .device
        {
            .buffers.release(device)
        }

        deref me = {}
    }

    // Writes disjoint ranges of the three buffers. All stream sizes and offsets are
    // multiples of four, including those of a transfer that resumed after a budget change.
    mtd write(geometry: GeometryView, room: u64, spent: *u64, transferred: *u64) fail
    {
        let device  = unwrap .device
        let vulkan  = catch cast(maybe *VulkanDevice, device) orelse null
        let streams = geometry.streams()
        let targets = [.buffers.vertices, .buffers.extras, .buffers.indices]
        var base    = 0_u64
        var left    = room & ~3_u64
        for stream, index in streams
        {
            if .progress < base + stream.count and left
            {
                let first   = .progress - base
                let pending = stream.count - first
                // A tiny write can still use a suballocation when there is no new commitment room.
                let staging = vulkan ? Math.max(vulkan.bufferUploadRoom() & ~3_u64, 4) : Swag.U64.Max
                let size    = Math.min(Math.min(left, pending), staging)
                try device.writeBuffer(targets[index], first, stream[first until first + size])
                .progress         += size
                deref spent       += size
                deref transferred += size
                left              -= size
                if size != pending
                {
                    break
                }
            }

            base += stream.count
        }
    }
}

// The GPU copy of one level of detail of a cooked primitive.
internal struct GpuMeshLevel
{
    vertices:   BufferHandle
    extras:     BufferHandle
    indices:    BufferHandle
    indexCount: u32
    firstIndex: u32      // Its first index in `indices`.
    page:       u32      // For a packed cluster page, its corner address in the page pool ([[ClusterPagePlace.corner]]): the vertex offset of its draws.
    storage:    u32      // For a packed cluster page, the storage entry of the words of its chunk.
    packed:     bool     // Whether it is a cluster page of the page pool ([[ClusterPagePool]]): `vertices` and `indices` are the words of its chunk.
    error:      f32      // How far its surface may lie from level zero, in the primitive's local units.
    bytes:      u64      // Bytes of its buffers.
    drawBounds: WorldBox
    distantCount: u32
    distantError: f32
    cone:       Vector4     // Normal cone of a cluster ([[CookedCluster.cone]]); a zero axis for none.
    visibility: VisibilityStorage     // Storage entries of its buffers, once a visibility-buffer resolve shaded a draw of it.
}

// Where a streamed primitive stands.
internal enum StreamedMeshStage
{
    Header       // The index of its cooked pack is read.
    Whole        // Its ranges are read and decoded whole, and cooked when it has a cook.
    Levels       // Its levels of detail are read from its pack, as the frames need them.
    Resident     // Its geometry, or every level it cooked, is on the GPU: nothing more loads.
    Paused       // Not wanted: its loads are released.
    Dormant      // The engine released its loads and resident geometry.
    Failed       // It could not be read or decoded.
}

// One level of detail of a streamed primitive.
internal struct StreamedMeshLevel
{
    part:       Streaming.Pack.Range     // Where its part lies in the resource of the pack.
    threshold:  f32     // For a primitive whose levels are cuts of its hierarchy, the cut it is ([[ClusterLevel]]).
    error:      f32     // How far its surface may lie from level zero, in local units.
    indexCount: u32
    bytes:      u64      // Planned GPU bytes, measured from the geometry once a cut is decoded.
    request:    Streaming.Request     // Its load, while it is requested and not resident.
    priority:   f32      // Priority its load was last given.
    ready:      bool     // Whether its load delivered it and it waits for a frame.
    cutTicket:  u64      // Identifies asynchronous construction of this cut request.
}

// The texels the casters of a primitive needed over the recent plans, which a retained shadow
// view no longer measures: the largest over one or two periods, so that the demand of a caster
// that left or shrank ends.
internal struct CasterDemand
{
    current:  f32     // Largest over the period `period`,
    previous: f32     // and over the one before it.
    period:   u32
}

internal impl CasterDemand
{
    // Plans of a period, longer than a view is retained and its feedback takes to come back.
    const Plans = ShadowView.RetainedPlans + 16

    // Adds a caster that needed `texels` at plan `plan`.
    mtd add(texels: f32, plan: u32)
    {
        let period = plan / Plans
        if period != .period
        {
            .previous = period == .period + 1 ? .current : 0
            .current  = 0
            .period   = period
        }

        .current = Math.max(.current, texels)
    }

    // Returns what the casters need at plan `plan`, zero once none was drawn for a period.
    mtd const held(plan: u32)->f32
    {
        let period = plan / Plans
        return period == .period ? Math.max(.current, .previous) : period == .period + 1 ? .current : 0
    }
}

// A load released to free CPU staging while its destination cannot be allocated.
internal struct MeshUploadRetry
{
    mesh:       u32
    level:      u32
    meshRoom:   u64
    deviceRoom: u64
    heapMask:   u32
    heapRoom:   [Gpu.MaxDeviceMemoryHeaps] u64
}

// What a view shows of a draw, from [[Renderer.screenMeasure]].
struct DrawMeasure
{
    scale:    f32     // Pixels one local unit covers at the nearest point of the box.
    coverage: f32     // Share of the screen the box covers.
    seen:     bool    // Whether the draw has a box.
    hidden:   bool    // The depth snapshot excluded it from demand.
}

// What the workers of [[Renderer.measureDraws]] share.
struct DrawMeasureView
{
    renderer:   *const Renderer
    world:      *const RenderWorld
    items:      [..] const DrawItem
    output:     [..] DrawMeasure
    eye:        Vector3
    depth:      Vector4
    pixels:     f32
    screenArea: f32
    feedback:   maybe *const StreamingOcclusion
}

// One primitive of the scene the renderer streams.
internal struct StreamedMesh
{
    profileName:      String
    primitive:        u32                         // Index in `Renderer.primitives`.
    file:             maybe *PrimitiveFile        // Stable storage borrowed by loader workers.
    terrainFile:      Shared!{PrimitiveFile}     // Holds a terrain descriptor also owned by in-flight loads.
    scatterAnchorQuads:   u32                       // Terrain lattice width when coarse scatter needs samples.
    scatterAnchorHeights: Array!{f32}               // Heights of the resident base lattice.
    eager:            maybe *EagerMeshCook        // Admitted input, transferred to the cold cook request.
    eagerIndices:     u32                         // Original index count of a decoded source.
    eagerPlacements:  u64                         // Repetitions of that geometry until its first level arrives.
    eagerBudgetLimited: bool                     // The original geometry fit, but the cook workspace did not.
    backing:          maybe Streaming.ISource     // Mounted world pack, when the ranges are relative to its GLB.
    cook:             MeshCook                    // How it is cooked into a pack of levels of detail.
    cookDigests:      Array!{Hash.Md5.Digest}     // Source generation of each range in the cook lookup.
    lookupRead:       Streaming.Request    // A verified packed range held until the lookup completes.
    lookupBytes:      u64
    cookPath:         String                      // File of its pack, once a lookup found it.
    localCook:        bool                        // The cooked pack is read from the local cache.
    looking:          bool                        // Whether `head` is the lookup of its pack.
    stage:            StreamedMeshStage
    preparingHead:    Streaming.Request     // Identity of a header owned by the preparation worker.
    head:             Streaming.Request     // The first bytes of its pack, while they are read.
    request:          Streaming.Request     // Its whole geometry, decoded or cooked.
    limitedCook:      bool                  // Draws its temporary fallback until a fresh activation.
    waitingCook:      bool                  // No source requests hold data while admission waits.
    wholeCooking:     bool                  // Whether this request cooks the geometry.
    retriedRead:      bool                  // The whole load already retried a source failure.
    uploadRequest:    Streaming.Request
    uploadBuffers:    GeometryBuffers
    uploadSequence:   u64
    uploadLevel:      u32
    uploadRetry:      u32                              // One-based position in MeshStreaming.retryUploads.
    cookedDelivery:   Streaming.Request                // Cooked delivery whose levels already have a GPU range.
    publication:      Cook.Publication                 // Local cache write for that delivery.
    pack:             maybe *Streaming.Pack.Source     // The pack its levels are read from.
    levelRevision:    u64                              // Changes if the layout behind a pending plan is replaced.
    levels:           Array!{StreamedMeshLevel}        // Levels of detail, finest first, once known.
    resident:         u32                              // Finest level on the GPU, those coarser all are; `levels.count` for none.
    whole:            bool                             // Whether its whole geometry is on the GPU, without levels.
    wholeBytes:       u64                              // GPU bytes of that whole geometry.
    handoffRefs:      u32                              // Hidden cells waiting for this mesh's first drawable level.
    priority:         f32 = 1                          // Its caller's priority; zero pauses it.
    requested:        f32                              // Priority its whole load or header was last given.
    scale:            f32                              // Maximum screen pixels per local unit in the current view batch.
    shadow:           f32                              // Shadow texels one local unit covers at the nearest point of its casters in the last frame.
    casters:          CasterDemand                     // Recent classic caster demand from shadow atlas views.
    pagedCasters:     CasterDemand                     // Recent classic caster demand from virtual shadow pages.
    coverage:         f32                              // Share of the screen the boxes of its draws covered.
    seen:             bool                             // Whether a camera draw of the current view batch shows it.
    cameraTouched:    bool                             // Listed for the next camera-demand reset.
    cameraPageDrawn:  bool                             // A view could draw this primitive without classic geometry.
    cameraBaseMissing: bool                            // A view needed geometry this primitive could not draw.
    drawn:            u32                              // Finest level a draw or a caster of the last frame drew; `NoLevel` for none.
    target:           u32                              // Finest level the memory plan gives it.
    needed:           u32                              // Finest level the screen needs, or that a draw shows; those finer are released.
    recentLevels:     MeshLevelRetention             // Recently needed classic levels stay resident while the memory holds them.
    reopen:           bool                             // Whether its pack is read again after a cook, for the levels it did not keep.
    packless:         bool                             // No backing pack. Finer levels must come from the source.
    sourceGoal:       u32 = NoLevel                    // Last level requested from the source while the pack was unavailable.
    proxyBound:       f32 = -1                         // Largest error, in local units, of the level the traced scene takes; negative when nothing is traced.
    proxy:            u32 = NoLevel                    // Level the traced scene takes, the coarsest when nothing is traced: it and those coarser stay resident until it has.
    traced:           bool                             // Whether the traced scene took `proxy`: it holds its own geometry, and only views need the level now.
    clusters:         MeshClusterDag                   // Optional cluster hierarchy of a dense primitive.
    topology:         ClusterTopology                  // That hierarchy as the GPU reads it, until the tables take it.
    rootBytes:        u64                              // Pool bytes of the root of `clusters`, zero without one.
    cuts:             bool                             // Whether its levels are cuts of `clusters`, read from the clusters they draw: its pack holds no other.
    awaitingClusters: bool                             // A cold cook uploaded only its fallback before opening its cluster hierarchy.
    clustersFailed:   bool                             // A bad cluster falls back to the classic mesh.
    clusterFailures:    u32                              // Reads of clusters that failed since one of the cluster `clusterFailed` arrived.
    clusterFailed:      u32                              // The last cluster whose read failed.
    clusterRetry:       u32                              // Plan that reads the clusters again, zero for none.
}

impl StreamedMesh
{
    // Finest level that has to be resident, whatever the views need. The levels down to the proxy
    // are twice the geometry of the coarsest one: kept for good they would leave the views of a
    // large traced scene no room.
    mtd const base()->u32
    {
        let coarsest = cast(u32, .levels.count - 1)
        return .traced ? coarsest : Math.min(.proxy, coarsest)
    }

    // The next finer level when its read is asked for or it fills its buffers, NoLevel otherwise.
    mtd const arriving()->u32
    {
        let count = cast(u32, .levels.count)
        let next  = Math.min(.resident, count)
        return next and .levels[next - 1].request.isValid() ? next - 1 : NoLevel
    }

    // Finest level a plan keeps when a view that wanted it a moment ago does not ask for it ([[MeshPlanEntry.held]]).
    mtd const held()->u32 => Math.min(.resident, .arriving())
}

internal impl StreamedMesh
{
    // A cached page or atlas view can stop drawing while a requested level is still loading.
    mtd noteCasterDemand(texels: f32, plan: u32, paged: bool)
    {
        .shadow = Math.max(.shadow, texels)
        if paged
        {
            .pagedCasters.add(texels, plan)
        }
        else
        {
            .casters.add(texels, plan)
        }
    }
}

// One delivery waiting for a frame with room in the upload budget: a level of a primitive, or
// all of its geometry.
internal struct MeshDelivery
{
    mesh:    u32     // Index in `MeshStreaming.meshes`.
    level:   u32     // Level delivered, or `MeshStreaming.Whole`.
    request: Streaming.Request
}

// Reads the primitives of a scene that the importer left in their files, decodes them into
// vertex streams on loader workers, and holds them until a frame writes them (std.prism.024).
//
// With a cook cache, each primitive is cooked once into a pack of levels of detail
// ([[MeshCook]]): the first run reads and decodes its ranges, simplifies the levels on a worker,
// writes the pack and uploads every level; later runs read the index of the pack, then the
// coarsest level, then each finer level the screen asks for, as the frames measure them. Without
// one, a primitive is read and drawn whole. The pack of a dense static primitive holds its
// cluster hierarchy alone: its levels are cuts of it, each read as the clusters it draws and
// merged on a loader worker ([[ClusterLevel]]).
internal struct MeshStreaming
{
    activity:        maybe *ViewActivityLog
    cookGeneration:  u64
    loader:          Streaming.Loader
    localFiles:      Streaming.FileSource
    late source:     *Streaming.FileSource
    retiredPacks:    Array!{*Streaming.Pack.Source}
    pendingPacks:    u32
    pendingCooks:    u32
    lookupBytes:     u64     // Staging reserved for pack lookups that can hand a read to the cook.
    cache:           maybe *Cook.Cache     // Where primitives are cooked; null for none. Borrowed from the renderer.
    prepareBounds:  bool
    decodeBudget:    u64 = Cook.DefaultMemoryBudget     // Workspace limit when there is no cook cache.
    onDemand:        bool     // Whether a primitive missing from the cache is cooked, or read whole without cooking.
    untimed:         bool     // Count and byte limits alone bound a frame (FramePacing.Fixed).
    meshes:          Array!{StreamedMesh}
    active:          StreamingIndices
    cameraTouched:   Array!{u32}     // Meshes whose camera demand or base flags changed.
    owners:          HashTable!{u64, u32}     // Streamed primitive of each held request, by request id.
    ready:           Array!{MeshDelivery}     // Deliveries not yet written.
    retryUploads:    Array!{MeshUploadRetry}
    nextUploadRetry: u64
    transferDevice:  maybe IDevice
    pageUploads:     MappedUploadPool
    mappedPageUploadBytes: u64
    transfer:        MeshTransfer     // A large delivery reserves its buffers across frames.
    baseTransfer:    MeshTransfer     // A visible base can continue while another delivery holds the first slot.
    reservedBytes:   u64              // Submitted or retiring geometry that is not counted as resident.
    reservedWholeBytes:   u64              // Of those bytes, primitives uploaded whole.
    retiredUploads:  Array!{GeometryUploadRetirement}
    delivered:       Array!{Streaming.Request}
    byPrimitive:     Array!{u32}     // Streamed primitive of each renderer primitive, `NotStreamed` for the others.
    bytes:           u64             // Bytes of geometry written since the upload.
    wholeBytes:      u64             // Bytes of the buffers of the primitives written whole, without levels.
    levelError:      f32 = 1         // Screen pixels a level's error may cover where it is drawn.
    shadowError:     f32 = 1         // Shadow texels a caster's level error may cover.
    shadowScale:     ClusterShadowScale     // How much coarser the pages of the virtual shadow maps cut their casters.
    planner:         maybe *MeshPlanner
    retirement:      Swag.Work                     // Ends the loads of a scene the renderer no longer draws ([[MeshStreaming.retire]]).
    planScratch:     MeshPlanScratch
    evicted:         u32                           // Levels dropped for the memory budget since the upload.
    released:        u32                           // Levels dropped as finer than the screen needs since the upload.
    visible:         u32                           // Camera demand at the previous sample.
    missing:         u32                           // No drawable geometry.
    missingWaiting:  u32                           // Of those, held back until the cooks leave them memory.
    missingFailed:   u32                           // Of those, that could not be loaded.
    coarse:          u32                           // Classic resident level exceeds the camera error.
    residentRegions: u32                           // Clusters currently on the GPU.
    loadedRegions:   u32                           // Clusters written since the upload.
    releasedRegions: u32                           // Clusters dropped since the upload.
    hasClusters:     bool                          // At least one pack supplies a cluster hierarchy.
    cutsOnGpu:       bool                          // Whether the device can cut a hierarchy: a header is then packed where it is read.
    clusterRevision: u64                           // Changes when a primitive's cluster hierarchy is read or the streaming is cleared.
    newClusterHeaders: Array!{u32}                 // Hierarchies installed since the GPU topology was last published.
    headerClusterNs:   f64                         // Time that the last publication of hierarchies took per cluster; zero before the first.
    clusterActivity: u64                           // Invalidates delayed GPU demand when a cell retires pages.
    clusterFeedbackPending: bool                  // Readback consumed by service and not yet captured in a residency plan.
    pace:            f64 = 1                       // How much a slow frame stretches the time slices ([[StreamingFrameBudget.paceOf]]).
    clusterDemand:   Array!{MeshClusterLoad}       // Clusters the views of the last batch need.
    matchingClusterDemand: u64                    // Rows identical to a finished plan with no pending work.
    matchedClusterCapture: u32                    // Capture whose rows the current batch matches.
    shadowClusters:  Array!{MeshClusterDemand}     // Clusters the shadow views of the last frame need, for the next plan.
    liveClusters:    Array!{MeshClusterLoad}       // Pages with a read, transfer or allocation.
    liveWanted:      u64                           // Live pages already wanted or retained this demand batch.
    retiringCount:   u64                           // Prefix of live pages left in the current scan.
    retirementPlan:  u32                           // Demand batch when the scan began.
    retirementPending: bool                       // A bounded pass left older pages to service.
    clusterBudget:   u64                           // Bytes the classic level plan leaves for clusters.
    neededBytes:     u64                           // Bytes of the levels and roots every plan keeps, besides `wholeBytes`.
    plans:           u32                           // Plans of cluster demand since the upload.
    clusterRetries:  bool                          // Whether some mesh waits to read its clusters again.
    retention:       u32 = RetainedPlans           // Plans a resident cluster no view needs stays resident.
}

// One level finer than the coarsest of a primitive, as the memory plan weighs it.
internal struct MeshPlanStep
{
    mesh:  u32     // Index in `MeshStreaming.meshes`.
    level: u32
}

internal impl MeshStreaming
{
    // Level of a delivery of a primitive's whole geometry.
    const Whole = Swag.U32.Max

    // The first upload can use one small batch even when its budget requests less.
    const MinUploadBytes = 128 * 1024_u64

    // Marks a renderer primitive that does not stream.
    const NotStreamed = Swag.U32.Max

    // Returns whether a traced primitive still waits for its proxy level: the traced scene then
    // batches the proxies that arrived.
    mtd proxiesComing()->bool
    {
        for index in .active.items where .meshes[index].proxyBound >= 0
        {
            let streamed = ref .meshes[index]
            switch streamed.stage
            {
            case .Header, .Whole:
                return true

            case .Levels, .Resident:
                if not streamed.whole and not streamed.traced and streamed.resident > streamed.proxy
                {
                    return true
                }

            default:
                break
            }
        }

        return false
    }

    // Plans a resident cluster, or a resident level of detail, stays resident after the last whose views needed it, unless the
    // memory budget needs its bytes: a view moving back and forth reads it once.
    const RetainedPlans = 120_u32

    // Plans before the clusters of a mesh are read again after a failure, doubled each time, and how many times they are.
    const ClusterRetryPlans = 32_u32
    const ClusterRetries    = 3_u32

    // Urgency of the first data of a primitive: the index of its pack, its coarsest level, or its
    // whole geometry, above every finer level.
    const CoarsePriority = 64_f32

    // Urgency of the levels between the coarsest one of a primitive and its proxy, below the
    // coarsest, in powers of two.
    const ProxyLag = 1_f32

    // Need of a primitive no draw of the last frame showed, and of one paused.
    const UnseenNeed = -32_f32
    const PausedNeed = -64_f32

    // Smallest coverage and error, in screen shares and pixels, that priorities tell apart.
    const MinMeasure = 1.0 / 1048576.0

    // Change of priority, in powers of two, below which a load keeps the one it was given.
    const PriorityStep = 0.25_f32

    func create(cache: maybe *Cook.Cache, onDemand: bool, scheduler: maybe *StreamingScheduler = null,
                decodeBudget: u64 = Cook.DefaultMemoryBudget, prepareBounds = false)->*MeshStreaming
        where result from nothing
    {
        let result = Memory.new!{MeshStreaming}()
        if not scheduler
        {
            result.localFiles = Streaming.FileSource.create()
        }

        result.source   = scheduler ? ref scheduler.files : ref result.localFiles
        result.loader   = loaderOf(not Swag.jit())
        result.loader.profileCapture = scheduler?.profileCapture
        result.cache    = cache
        result.onDemand = onDemand
        result.decodeBudget  = decodeBudget
        result.prepareBounds = prepareBounds
        if cache
        {
            result.source.readsCookPacks()
        }

        if scheduler
        {
            result.loader.shareStagingBudget(ref scheduler.stagingBudget)
            result.planner = Memory.new!{MeshPlanner}()
            result.planner.scheduler = scheduler

            // Bulk pack validation must leave the residency planner free to admit ready assets.
            result.planner.headers.executor.start("Prism Mesh Headers")
        }

        return result
    }

    // Keep decode and mesh cooking on dedicated workers for interactive
    // streaming. Frame graphs do not depend on these jobs completing.
    func loaderOf(submitOnWorker: bool)->Streaming.Loader => Streaming.Loader.create({maxReadsInFlight: StreamingScheduler.readsInFlight(),
                                                                                      decodePriority: .Normal,
                                                                                      submitOnWorker: submitOnWorker},
                                                                                     "Mesh Loader",
                                                                                     decodeWorkers: submitOnWorker ? Hardware.processorShare(1, 2) : 0)

    // Waits for the loads in flight, then frees `streaming`.
    func close(streaming: *MeshStreaming)
        where ends streaming
    {
        streaming.clear()
        Memory.delete(streaming)
    }

    // The loader goes first: its decodes read the files of `meshes`.
    mtd opDrop()
    {
        .detach()
        .endLoads()
        Memory.delete(.planner)
    }

    // Gives up the loads of a scene the renderer no longer draws, without waiting for them.
    //
    // A read or a cook in flight borrows this storage until it ends, and a cook can last seconds: a
    // task joins them. Delete the streaming on the device thread once `retirement` is done, because
    // the upload buffers that the loads filled go with it.
    mtd retire()
    {
        .detach()
        .loader.abandon()
        let streaming = me
        .retirement.submit(func|streaming|()
        {
            streaming.endLoads()
            Memory.delete(streaming.planner)
            streaming.planner = null
        },
                           .Background)
    }

    // Takes the place of `previous`, which a new scene retires: the revisions go on, so that nothing
    // measured with the old scene passes for a demand of this one.
    mtd succeed(previous: *const MeshStreaming)
    {
        .levelError      = previous.levelError
        .shadowError     = previous.shadowError
        .pace            = previous.pace
        .plans           = previous.plans
        .retirementPlan  = previous.plans
        .shadowScale     = {changed: previous.plans}
        .clusterRevision = previous.clusterRevision + 1
        .clusterActivity = previous.clusterActivity + 1
    }

    // Ends the planning and releases what the device holds for the loads, on the device thread.
    private mtd detach()
    {
        if let planner = .planner
        {
            planner.work.wait()
            planner.clusters.work.wait()
            planner.retireWork.wait()
            planner.headers.clear()
            planner.cuts.clear(ref .loader)
            planner.clusters.running = false
            planner.clusters.clearCapture()
            planner.clearPlan()
            planner.cameraDemand.clear()
            planner.appliedResidency = planner.residencyRevision
            planner.requestsToVisit = 0
            planner.nextRequest     = 0
            planner.nextDelivery    = 0
            planner.nextUpload      = 0
            planner.nextCleanup     = 0
        }

        .transfer.release()
        .baseTransfer.release()
        for ref streamed in .meshes where streamed.uploadSequence
        {
            streamed.uploadBuffers.release(unwrap .transferDevice)
            streamed.uploadSequence = 0
        }
    }

    // Waits for the loads in flight, then frees their files, their packs and the primitives.
    private mtd endLoads()
    {
        // Signal abandonment before joining the decodes and releasing their files and packs.
        .loader.abandon()
        .loader.stop()
        .pageUploads.reclaimCharges()
        for pack in .retiredPacks
        {
            Memory.delete(pack)
        }

        .retiredPacks.clear()
        for ref streamed in .meshes
        {
            Memory.delete(streamed.pack)
            if not streamed.terrainFile.hasValue()
            {
                Memory.delete(streamed.file)
            }
            Memory.delete(streamed.eager)
        }

        .meshes.clear()
    }

    // Releases every request and forgets the primitives; the loads stop where they are.
    mtd clear()
    {
        .detach()
        .endLoads()
        let capture = .loader.profileCapture
        .loader = loaderOf(not Swag.jit())
        .loader.profileCapture = capture
        if let scheduler = .planner?.scheduler
        {
            .loader.shareStagingBudget(ref scheduler.stagingBudget)
        }

        .cameraTouched.clear()
        .pendingPacks = 0
        .pendingCooks = 0
        .lookupBytes  = 0
        .active.clear()
        .owners.clear()
        .ready.clear()
        .retryUploads.clear()
        .nextUploadRetry = 0
        .byPrimitive.clear()
        .clusterDemand.clear()
        .matchingClusterDemand = 0
        .matchedClusterCapture = 0
        .liveClusters.clear()
        .liveWanted = 0
        .retiringCount  = 0
        .retirementPlan = .plans
        .retirementPending = false
        .shadowClusters.clear()
        .bytes           = 0
        .mappedPageUploadBytes = 0
        .wholeBytes      = 0
        .reservedBytes   = 0
        .reservedWholeBytes   = 0
        .retiredUploads.clear()
        .hasClusters     = false
        .clusterFeedbackPending = false
        .shadowScale     = {changed: .plans}
        .clusterRevision += 1
        .newClusterHeaders.clear()
        .clusterActivity += 1
        .visible         = 0
        .missing         = 0
        .missingWaiting  = 0
        .missingFailed   = 0
        .coarse          = 0
        .residentRegions = 0
        .loadedRegions   = 0
        .releasedRegions = 0
        .evicted         = 0
        .released        = 0
    }

    // Starts loading every streamed primitive, once `meshes` holds them all: the index of its
    // pack when it is cooked, its whole geometry otherwise.
    mtd start(primitiveCount: u64, active: bool = true, firstStream: u64 = 0)
        where ends .active.items
        where ends .active.positions
        where ends .byPrimitive
    {
        let previous = .byPrimitive.count
        .byPrimitive.resize(primitiveCount)
        for primitive in previous until primitiveCount
        {
            .byPrimitive[primitive] = NotStreamed
        }

        var stamps: Cook.SourceStampRequests
        for index in firstStream until .meshes.count
        {
            let streamed = ref .meshes[index]
            streamed.cook.enabled = .canCook(streamed)
            .byPrimitive[streamed.primitive] = cast(u32, index)
            if not active and not streamed.eagerIndices
            {
                streamed.stage = .Dormant
                continue
            }

            .active.add(cast(u32, index))
            .begin(cast(u32, index), ref stamps)
        }
    }
}

impl Renderer
{
    // Returns the counters of the primitives the renderer streams from their files.
    mtd meshStreamingStats()->MeshStreamingStats
    {
        var result: MeshStreamingStats
        if let streaming = .meshStreaming
        {
            result = streaming.stats()
        }

        result.residentBytes = .meshResidentBytes()
        if .rayScene.uploaded
        {
            let traced = .rayScene.stats()
            result.proxies          = traced.proxies
            result.stagedProxies    = traced.staged
            result.tracedTriangles  = traced.triangles
            result.tracedBytes      = traced.bytes
            result.tracedUpdates    = traced.updates
            result.tracedUpdateTime = traced.updateTime
        }

        result.drawnTriangles  = .drawnTriangles
        result.drawnRegions    = .drawnRegions
        result.shadowTriangles = .shadowTriangles
        result.fading          = .levelFades.fading
        result.memoryBudget    = .meshMemoryBudget
        return result
    }

    // Sets the bytes of streamed geometry the renderer writes to the GPU per frame.
    //
    // The renderer ranks ready geometry by demand and spreads large uploads across frames. The first
    // upload may use up to 128 KiB when the configured budget is smaller, so streaming always
    // progresses. By default, a frame writes what the device copies in the share of its time that streaming
    // takes, and 16 MiB at least.
    mtd setMeshUploadBudget(bytes: u64)
    {
        .meshUploadBudget = bytes
        .meshUploadFixed  = true
    }

    // Changes how urgently the primitives of mesh `mesh` of the uploaded scene stream in, among
    // those the renderer streams: the default is one. Their urgency also follows the share of the
    // screen they cover, measured by each frame.
    //
    // Zero means the mesh is not needed: the loads of its primitives not yet resident are
    // released, and those resident stay. A positive priority resumes them. Does nothing for a
    // mesh the renderer does not stream.
    mtd setMeshPriority(mesh: u32, priority: f32)
    {
        let streaming = .meshStreaming
        if not streaming
        {
            return
        }

        for index in .streamedPrimitivesOf(mesh) where index != MeshStreaming.NotStreamed
        {
            streaming.setPriority(index, priority)
        }
    }

    // Sets direct streaming demand for the file-backed primitives of `mesh`.
    //
    // Activation resumes streaming at the priority last set with [[Prism.Renderer.setMeshPriority]].
    // The geometry becomes drawable as its loads finish. When direct demand and all
    // [[Prism.WorldStreaming]] cell references are gone, reads are cancelled, all levels and
    // traced proxies are released, and instances skip drawing. GPU allocations are reclaimed
    // after queued frames finish using them. Call on the renderer's thread between frames.
    // Unknown meshes and geometry decoded at import are ignored.
    mtd setMeshStreamingActive(mesh: u32, active: bool)
    {
        if not .meshStreaming or cast(u64, mesh) + 1 >= .meshFirst.count
        {
            return
        }

        if not .streamOnUpload
        {
            if active
            {
                discard .explicitMeshStreams.add(mesh)
            }
            else
            {
                .explicitMeshStreams.remove(mesh)
            }

            if mesh < .cellMeshRefs.count and .cellMeshRefs[mesh]
            {
                return
            }
        }

        .applyMeshStreamingActive(mesh, active)
    }

    internal mtd applyMeshStreamingActive(mesh: u32, active: bool, stamps: maybe *Cook.SourceStampRequests = null)
    {
        let streaming = .meshStreaming
        if not streaming
        {
            return
        }

        var own: Cook.SourceStampRequests
        let shared = stamps orelse ref own
        for index in .streamedPrimitivesOf(mesh) where index != MeshStreaming.NotStreamed
        {
            let streamed = ref streaming.meshes[index]
            if streamed.eagerIndices
            {
                continue
            }

            if active and streamed.stage == .Dormant
            {
                if streaming.active.items.isEmpty()
                {
                    streaming.loader.setStagingReuse(true)
                }

                streaming.active.add(index)
                if streamed.seen or streamed.scale != 0 or streamed.coverage != 0 or streamed.cameraPageDrawn or streamed.cameraBaseMissing
                {
                    streaming.touchCameraDemand(index)
                }
                if streamed.priority > 0
                {
                    streaming.begin(index, shared)
                }
                else
                {
                    streamed.stage = .Paused
                }
            }
            else if not active and streamed.stage != .Dormant
            {
                streaming.stop(index)
                streaming.active.remove(index)
                if streaming.active.items.isEmpty()
                {
                    streaming.loader.setStagingReuse(false)
                }

                .retireMeshClusters(streaming, index)
                .releaseLevels(streamed.primitive)
                let gpu = ref .primitives[streamed.primitive]
                gpu.visibility.release(.device)
                .device.destroyBuffer(gpu.vertices)
                .device.destroyBuffer(gpu.extras)
                .device.destroyBuffer(gpu.indices)
                gpu.vertices = {}
                gpu.extras   = {}
                gpu.indices  = {}

                streaming.wholeBytes -= streamed.wholeBytes
                streamed.wholeBytes  = 0
                streamed.whole       = false
                streamed.scatterAnchorHeights.free()
                streamed.resident    = cast(u32, streamed.levels.count)
                streamed.target      = Math.min(streamed.proxy, streamed.resident)
                streamed.reopen      = false
                streamed.packless    = false
                streamed.sourceGoal  = NoLevel

                // A pack may be published before the next activation.
                streamed.cook.enabled = streaming.canCook(streamed)
                streamed.scale       = 0
                streamed.shadow      = 0
                streamed.casters     = {}
                streamed.pagedCasters = {}
                streamed.coverage    = 0
                streamed.seen        = false
                streamed.cameraPageDrawn = false
                streamed.cameraBaseMissing = false
                streamed.drawn       = NoLevel
                streamed.recentLevels = {}
                streamed.stage       = .Dormant
            }
        }
    }

    // Sets how many screen pixels the error of a level of detail may cover where a primitive is
    // drawn: each draw of a cooked primitive uses the coarsest level within it among those
    // resident, else its finest resident one, and the levels finer than the screen needs are not
    // read. Zero draws the finest level of every primitive. The error set holds whatever
    // [[Prism.LevelOfDetailSettings.meshError]] says; until then, the renderer follows the settings.
    mtd setMeshLevelError(pixels: f32)
    {
        .meshLevelErrorSet = true
        .applyMeshLevelError(pixels)
    }

    private mtd applyMeshLevelError(pixels: f32)
    {
        .meshLevelError = Math.max(pixels, 0)
        if let streaming = .meshStreaming
        {
            streaming.levelError = .meshLevelError
        }
    }

    // Sets how many texels of a shadow view the error of a level of detail may cover where a
    // primitive casts a shadow: each caster draws the coarsest resident level within it, chosen
    // from the size of the view's texels at the caster, so that its level follows the light and
    // the caster rather than the camera, and does not change as the camera turns. A caster
    // switches levels without a crossfade, and moves away from the light by the error of the
    // level it draws, so that a coarse caster does not shadow the finer surface it stands for.
    // A dense primitive with a cluster hierarchy casts instead the clusters of a cut of it within
    // the same texels, when that cut holds fewer triangles. Zero draws the finest resident level.
    // The error set holds whatever [[Prism.LevelOfDetailSettings.shadowError]] says; until then, the renderer
    // follows the settings. The pages of the virtual shadow maps are drawn again.
    mtd setMeshShadowLevelError(texels: f32)
    {
        .meshShadowErrorSet = true
        .applyMeshShadowError(texels)
    }

    // Takes the errors of the levels of detail from the settings of the frame, unless the host set them.
    internal mtd applyLevelOfDetail()
    {
        if not .meshLevelErrorSet and .meshLevelError != Math.max(.settings.levelOfDetail.meshError, 0)
        {
            .applyMeshLevelError(.settings.levelOfDetail.meshError)
        }

        if not .meshShadowErrorSet and .meshShadowError != Math.max(.settings.levelOfDetail.shadowError, 0)
        {
            .applyMeshShadowError(.settings.levelOfDetail.shadowError)
        }
    }

    private mtd applyMeshShadowError(texels: f32)
    {
        if .meshShadowError != Math.max(texels, 0)
        {
            .shadows.virtual.redrawDrawn()
            for slot in .views where slot.state
            {
                slot.state.shadows.virtual.redrawDrawn()
            }
        }

        .meshShadowError = Math.max(texels, 0)
        if let streaming = .meshStreaming
        {
            streaming.shadowError = .meshShadowError
        }
    }

    // Sets how long a draw crossfades from one level of detail to the next, in `unit`: both
    // levels are drawn, each over its share of the pixels through the same screen dither, the
    // incoming one taking every pixel at the end. Zero switches at once. The default is a
    // quarter of a second.
    mtd setMeshLevelFade(duration: f32, unit: LevelFadeUnit = .Seconds)
    {
        .levelFades.duration = Math.max(duration, 0)
        .levelFades.unit     = unit
        for slot in .views where slot.state
        {
            slot.state.levelFades.duration = .levelFades.duration
            slot.state.levelFades.unit     = unit
        }
    }

    // Sets the hysteresis of the choice of a level of detail: a draw moves to a finer level as
    // soon as its level's error covers more pixels than [[Prism.Renderer.setMeshLevelError]]
    // allows, but to a coarser one only once that level's error covers less than `1 - share` of
    // them, so that a draw near a threshold does not switch back and forth. Clamped to 0 to 0.9;
    // the default is a quarter.
    mtd setMeshLevelHysteresis(share: f32)
    {
        .levelFades.hysteresis = Math.clamp(share, 0, 0.9)
        for slot in .views where slot.state
        {
            slot.state.levelFades.hysteresis = .levelFades.hysteresis
        }
    }

    // Sets the geometry memory budget used when choosing streamed levels of detail.
    //
    // Geometry uploaded with the scene, primitives drawn whole, and required base levels
    // take priority. Finer levels compete for the remaining bytes by screen need, with
    // resident levels weighted twice as heavily. An in-flight upload reserves its eventual
    // geometry bytes. A drawn primitive releases levels finer than the screen needs. When the budget shrinks, the least needed levels are released first and
    // reloaded when the screen needs them and the budget has room. A primitive outside all
    // views keeps its levels until their memory is needed elsewhere. Images have a separate budget
    // ([[Prism.Renderer.setImageMemoryBudget]]). The budget set holds until
    // [[Prism.Renderer.useDeviceMemoryBudgets]]; until then, it follows the memory of the device.
    mtd setMeshMemoryBudget(bytes: u64)
    {
        .meshBudgetPending = .meshBudgetPending or bytes != .meshMemoryBudget
        .meshMemoryBudget  = bytes
        .meshBudgetSet     = true
    }
}

internal impl Renderer
{
    mtd const streamedPrimitivesOf(mesh: u32)->[..] const u32
    {
        let next = cast(u64, mesh) + 1
        if next >= .meshFirst.count
        {
            return []
        }

        return (unwrap .meshStreaming).byPrimitive.toSlice()[.meshFirst[mesh] until .meshFirst[next]]
    }

    // Forgets the streamed primitives of the scene. The frame does not wait for their loads, unless
    // these read the packs of a mounted world, which the caller frees at once.
    mtd releaseMeshStreaming(previous: *MeshStreaming)
    {
        .collectRetiredMeshes()
        if not .streamScheduler or .packFiles
        {
            previous.clear()
            previous.cookGeneration = .cookGeneration
            return
        }

        .meshStreaming = null
        .ensureMeshStreaming().succeed(previous)
        previous.retire()
        .retiredMeshes.add(previous)
    }

    // Frees the streamings of earlier scenes whose loads have ended, on the device thread.
    mtd collectRetiredMeshes(wait = false)
    {
        var index = 0_u64
        while index < .retiredMeshes.count
        {
            let retired = .retiredMeshes[index]
            if not wait and not retired.retirement.isDone()
            {
                index += 1
                continue
            }

            retired.retirement.wait()
            Memory.delete(retired)
            .retiredMeshes.removeAt(index)
        }
    }

    mtd ensureMeshStreaming()->*MeshStreaming
    {
        if not .meshStreaming
        {
            .meshStreaming = MeshStreaming.create(.cooking.meshes ? .cookCache : null,
                                                  .cooking.onDemand,
                                                  .streamingScheduler(),
                                                  .assetDecodeBudget,
                                                  prepareBounds: .device is VulkanDevice)
            if .device is VulkanDevice as device
            {
                .meshStreaming.pageUploads.device = device
                .meshStreaming.pageUploads.least = 4 * 1024 * 1024
                if let scheduler = .streamScheduler
                {
                    .meshStreaming.pageUploads.shared = ref scheduler.stagingBudget
                }
            }

            .meshStreaming.untimed   = .fixedFrameSeconds > 0
            .meshStreaming.cutsOnGpu = .clusterCutFeatures()
            .meshStreaming.activity = .activity
            .meshStreaming.cookGeneration = .cookGeneration
        }

        return .meshStreaming
    }

    // Starts streaming the primitives the importer left in their files: called by `upload` once
    // every primitive is listed, so that each streamed one has its index. When the scene is
    // traced, each takes the proxy level whose error stays below `proxyError` world units where
    // the scene places it largest.
    // Only a consumed catalog supplies its own mutable mesh slice. Uploaded
    // scenes and mounted packs keep ownership of their file ranges. Only the base
    // scene supplies materials that its variants can select.
    mtd startMeshStreaming(scene: *const Scene, bound: f32, primitiveFirst: u32 = 0, backing: maybe Streaming.ISource = null,
                           ownedMeshes: [..] Mesh = [], variantMaterialCount: u32 = 0)
    {
        // The largest scale each mesh is placed at, one for a mesh no node places.
        func meshScales(scene: *const Scene)->Array!{f32}
        {
            var result: #returntype
            result.resize(scene.meshes.count)
            let transforms = scene.worldTransforms()
            for node, index in scene.nodes where node.mesh < scene.meshes.count
            {
                var scale = largestScale(transforms[index])
                if not node.instances.isEmpty()
                {
                    var largest = 0_f32
                    for instance in node.instances
                    {
                        largest = Math.max(largest, Math.max(Math.abs(instance.scale.x), Math.max(Math.abs(instance.scale.y), Math.abs(instance.scale.z))))
                    }

                    scale *= largest
                }

                result[node.mesh] = Math.max(result[node.mesh], scale)
            }

            for ref scale in result where deref scale <= 0
            {
                deref scale = 1
            }

            return result
        }

        // The base upload already added its eager candidates. Appended catalogs
        // only add the file-backed primitives described by this call.
        let first = primitiveFirst != 0 and .meshStreaming ? .meshStreaming.meshes.count : 0
        var scales: Array!{f32}
        if not primitiveFirst and bound >= 0 and .meshStreaming and .meshStreaming.meshes.count
        {
            scales = meshScales(scene)
            var mesh = 0_u64
            for ref decoded in .meshStreaming.meshes where decoded.eagerIndices
            {
                while mesh + 1 < .meshFirst.count and decoded.primitive >= .meshFirst[mesh + 1]
                {
                    mesh += 1
                }

                decoded.proxyBound = bound / scales[mesh]
            }
        }

        var index = primitiveFirst
        for ref mesh, meshIndex in scene.meshes
        {
            for ref primitive, part in mesh.primitives
            {
                if not primitive.deferred.isEmpty()
                {
                    let streaming = .ensureMeshStreaming()
                    if bound >= 0 and scales.isEmpty()
                    {
                        scales = meshScales(scene)
                    }

                    let proxyBound = bound >= 0 ? bound / scales[meshIndex] : -1
                    let paged      = not primitive.deferred.terrain and
                                     primitive.deferred.indexCount / 3 >= MeshPageCook.MinTriangles and
                                     .device.features().storageBuffers and
                                     not mesh.isSkinned() and
                                     not mesh.targetCount() and
                                     canPageMaterials(primitive, .materials.toSlice(), .primitives[index].material, variantMaterialCount)
                    var deferred: PrimitiveFile
                    if ownedMeshes.count
                    {
                        deferred = #move ownedMeshes[meshIndex].primitives[part].deferred
                    }
                    else
                    {
                        deferred = primitive.deferred
                    }

                    var terrainFile: Shared!{PrimitiveFile}
                    var file: *PrimitiveFile
                    if deferred.terrain
                    {
                        terrainFile = Shared!{PrimitiveFile}.create(#move deferred)
                        file = unwrap terrainFile.getMutable()
                    }
                    else
                    {
                        file = Memory.new!{PrimitiveFile}()
                        deref file = #move deferred
                    }

                    var name = mesh.name.isEmpty() ? Format.toString("Mesh %", meshIndex) : mesh.name
                    if mesh.primitives.count > 1
                    {
                        name += Format.toString(" · Part %", part + 1)
                    }

                    streaming.meshes.add(StreamedMesh{profileName: #move name, primitive: index, file: file, terrainFile: #move terrainFile, backing: backing, proxyBound: proxyBound, cook: {paged: paged, rawPages: paged and .cooking.rawMeshPages}})
                }

                index += 1
            }
        }

        if let streaming = .meshStreaming
        {
            streaming.levelError  = .meshLevelError
            streaming.shadowError = .meshShadowError
            streaming.start(.primitives.count, .streamOnUpload, first)
        }
    }

    // Publishes level `level` once all of its geometry has been written.
    mtd publishMeshLevel(streamed: *StreamedMesh, level: u32, geometry: GeometryView, head: StreamedGeometry,
                         buffers: GeometryBuffers, bounds: maybe *const WorldBox = null,
                         loader: maybe *Streaming.Loader = null, request: Streaming.Request = {})
    {
        let count = cast(u32, streamed.levels.count)
        let error = streamed.levels[level].error
        let gpu   = ref .primitives[streamed.primitive]
        if gpu.levelCount != count
        {
            .releaseLevels(streamed.primitive, keepTraced: streamed.proxyBound >= 0)
            let capacity = count + (streamed.clusters.isEmpty() ? 0_u32 : 1_u32)
            if gpu.levelCapacity < capacity
            {
                gpu.levelFirst    = cast(u32, .meshLevels.count)
                gpu.levelCapacity = capacity
                .meshLevels.resize(.meshLevels.count + capacity)
            }

            gpu.levelCount    = count
            gpu.levelResident = count
        }

        let slot = ref .meshLevels[gpu.levelFirst + level]
        if slot.distantCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + level + 1])
        }

        .releaseLevel(slot)
        slot.vertices   = buffers.vertices
        slot.extras     = buffers.extras
        slot.indices    = buffers.indices
        slot.indexCount = cast(u32, geometry.indices.count)
        slot.error      = error
        slot.bytes      = buffers.bytes
        .meshStreaming?.recordLevelCost(streamed, level, buffers.bytes)
        if .device is VulkanDevice
        {
            slot.drawBounds = bounds ? deref bounds : geometry.drawBounds()
        }

        .meshLevelBytes += buffers.bytes

        // The streams of every level are alike: the first one sets the shader key.
        if not gpu.indexCount
        {
            .setStreams(gpu, geometry)
            gpu.center = head.center
        }

        // The proxy enters the traced scene at its next update. A level that a view reads again
        // later is already there.
        if level == streamed.proxy and streamed.proxyBound >= 0 and not streamed.traced and .rayScene.uploaded
        {
            .rayScene.stage(streamed.primitive, geometry, error, loader: loader, request: request)
            streamed.traced = true
        }

        if level < gpu.levelResident
        {
            gpu.levelResident = level
            gpu.indexCount    = slot.indexCount
            if .imageStreaming and streamed.primitive < .imageStreaming.texelScales.count
            {
                .imageStreaming.texelScales[streamed.primitive] = head.texelScales
            }
        }

        streamed.resident = gpu.levelResident
    }

    // Adds the staged proxy levels of the streamed primitives to the traced scene and removes the
    // primitives that left, when their batch is due ([[RayScene.update]]) or no other proxy is on
    // its way, with their bottom levels on a device with ray queries.
    mtd updateTracedScene(budget: StreamingFrameBudget = {}) fail
    {
        if not .rayScene.uploaded
        {
            return
        }

        if .rayStructures.pendingProxies
        {
            let pending = .frameProfiler.beginJob("traced pending proxies")
            try .rayStructures.publishProxies(.device, ref .rayScene, budget)
            .frameProfiler.endJob(pending)
            if .rayStructures.pendingProxies
            {
                return
            }
        }

        let streaming  = .meshStreaming
        let moreComing = func|streaming|()->bool => not streaming or streaming.proxiesComing()
        let updating   = .frameProfiler.beginJob("traced scene update")
        let changed    = try .rayScene.update(.device, moreComing, .streamScheduler != null, .profileCapture, budget)
        .frameProfiler.endJob(updating)
        if not changed or not .rayStructures.isBuilt()
        {
            return
        }

        let publishing = .frameProfiler.beginJob("traced publish proxies")
        try .rayStructures.publishProxies(.device, ref .rayScene, budget)
        .frameProfiler.endJob(publishing)
    }
}
