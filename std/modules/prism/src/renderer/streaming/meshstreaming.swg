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

// The vertex streams of a primitive, as the renderer writes them: the first stream, the second
// one with further coordinate sets and colors, and the indices.
internal struct GeometryView
{
    vertices:    [..] const Vertex = []
    extras:      [..] const f32    = []
    indices:     [..] const u32    = []
    extraSets:   u32      // Coordinate sets after the first in `extras`.
    hasColors:   bool     // Whether `extras` holds a color per vertex.
    flatNormals: bool     // Whether the primitive has no normals of its own, and is shaded flat.
}

internal impl GeometryView
{
    mtd const streams()->[3] [..] const u8
    {
        return [Swag.makeSlice(cast([*] const u8, .vertices.buffer), .vertices.count * #sizeof(Vertex)),
                Swag.makeSlice(cast([*] const u8, .extras.buffer), .extras.count * #sizeof(f32)),
                Swag.makeSlice(cast([*] const u8, .indices.buffer), .indices.count * #sizeof(u32))]
    }

    mtd const byteCount()->u64 => .vertices.count * #sizeof(Vertex) + .extras.count * #sizeof(f32) + .indices.count * #sizeof(u32)

    // Bounds of the vertices actually delivered to the GPU.
    mtd const drawBounds()->WorldBox
    {
        var bounds: Bounds
        for vertex in .vertices
        {
            bounds.add(vertex.position)
        }

        return WorldBox.from(bounds)
    }
}

// The vertex streams built from a scene primitive, which own their arrays.
internal struct GeometryStreams
{
    vertices:    Array!{Vertex}
    extras:      Array!{f32}
    extraSets:   u32
    hasColors:   bool
    flatNormals: bool
}

internal impl GeometryStreams
{
    // Builds the streams of `primitive`, computing the normals it lacks.
    func build(primitive: *const Primitive)->GeometryStreams
    {
        var result: #returntype
        result.vertices = buildVertices(primitive)
        let (extras, extraSets, hasColors) = buildExtras(primitive)
        result.extras      = #move extras
        result.extraSets   = extraSets
        result.hasColors   = hasColors
        result.flatNormals = primitive.normals.count != primitive.positions.count
        return result
    }

    // Returns the streams with `indices`, for [[Prism.Renderer.writeGeometry]].
    mtd const view(indices: [..] const u32)->GeometryView
        where result from me or indices
    {
        var result: #returntype
        result.vertices    = .vertices.toSlice()
        result.extras      = .extras.toSlice()
        result.indices     = indices
        result.extraSets   = .extraSets
        result.hasColors   = .hasColors
        result.flatNormals = .flatNormals
        return result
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
    planScratch:     MeshPlanScratch
    evicted:         u32                           // Levels dropped for the memory budget since the upload.
    released:        u32                           // Levels dropped as finer than the screen needs since the upload.
    visible:         u32                           // Camera demand at the previous sample.
    missing:         u32                           // No drawable geometry.
    coarse:          u32                           // Classic resident level exceeds the camera error.
    residentRegions: u32                           // Clusters currently on the GPU.
    loadedRegions:   u32                           // Clusters written since the upload.
    releasedRegions: u32                           // Clusters dropped since the upload.
    hasClusters:     bool                          // At least one pack supplies a cluster hierarchy.
    clusterRevision: u64                           // Changes when a primitive's cluster hierarchy is read or the streaming is cleared.
    newClusterHeaders: Array!{u32}                 // Hierarchies installed since the GPU topology was last published.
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

    // Most frame budgets one slow frame writes.
    const MaxUploadPace = 4.0_f64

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
        result.loader   = loaderOf(scheduler != null)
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
    func loaderOf(submitOnWorker: bool)->Streaming.Loader => Streaming.Loader.create({maxReadsInFlight: 32,
                                                                                      decodePriority: .Normal,
                                                                                      submitOnWorker: submitOnWorker},
                                                                                     "Mesh Loader",
                                                                                     decodeWorkers: submitOnWorker ? Math.clamp(Hardware.processorCount() / 2, 1_u32, 8_u32) : 0)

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
        .clear()
        Memory.delete(.planner)
    }

    // Releases every request and forgets the primitives; the loads stop where they are.
    mtd clear()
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

        // Signal abandonment before joining the decodes and releasing their files and packs.
        .loader.abandon()
        .loader.stop()
        .pageUploads.reclaimCharges()
        let capture = .loader.profileCapture
        .loader = loaderOf(.planner != null)
        .loader.profileCapture = capture
        if let scheduler = .planner?.scheduler
        {
            .loader.shareStagingBudget(ref scheduler.stagingBudget)
        }
        for pack in .retiredPacks
        {
            Memory.delete(pack)
        }

        .retiredPacks.clear()
        for ref streamed in .meshes
        {
            if streamed.uploadSequence
            {
                streamed.uploadBuffers.release(unwrap .transferDevice)
            }

            Memory.delete(streamed.pack)
            if not streamed.terrainFile.hasValue()
            {
                Memory.delete(streamed.file)
            }
            Memory.delete(streamed.eager)
        }

        .meshes.clear()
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

    // Reports whether a load of a primitive may look for its pack in the cache.
    mtd const canCook(streamed: *const StreamedMesh)->bool
    {
        let terrain = streamed.file?.terrain orelse false
        return .cache != null and not terrain and (not streamed.backing or streamed.cook.paged)
    }

    // Requests what a primitive reads first. `stamps` are those of a burst of such calls.
    mtd begin(index: u32, stamps: maybe *Cook.SourceStampRequests = null)
    {
        let streamed = ref .meshes[index]
        if streamed.limitedCook
        {
            streamed.limitedCook = false
            streamed.packless    = false
        }

        if streamed.pack and not streamed.reopen and not streamed.packless
        {
            if not streamed.localCook or File.exists(streamed.cookPath)
            {
                streamed.stage = .Levels
                .updateLevels(index)
                return
            }

            // A dormant mesh can still hold the index of a file evicted by another scene.
            .retireLevelPack(streamed)
        }

        if not streamed.cook.enabled
        {
            .loadWhole(index, false)
            return
        }

        if streamed.eagerIndices
        {
            .lookupEagerMesh(index)
            return
        }

        // Hashes the ranges unless the source index knows them, then finds the key in the tiers.
        streamed.stage     = .Header
        streamed.looking   = true
        streamed.requested = .coarsePriority(streamed)
        .forget(streamed.head)
        .releaseLookupRead(streamed)
        let source: Streaming.ISource = streamed.backing orelse .source
        let resource = streamed.backing ? WorldPack.Resource : ""
        let recipe   = MeshCook.recipe(unwrap streamed.file, streamed.cook.paged, streamed.cook.rawPages)
        var retain = false
        if let backing = streamed.backing where .onDemand and not streamed.reopen
        {
            if backing is Streaming.Pack.Source as pack
            {
                retain = .admitLookupRead(streamed, pack)
            }
        }

        streamed.head = (unwrap .cache).requestLookup(ref .loader, source, recipe, streamed.requested, streamed.profileName, .Mesh,
                                                      includeDigests: true, stamps: stamps, packedResource: resource, fileRanges: not streamed.backing,
                                                      allowEncodedShared: true, packedRead: retain ? ref streamed.lookupRead : null)
        .owners.add(streamed.head.id(), index)
    }

    // Limit the destinations that a lookup can hold across delivery to the renderer.
    // The loader still charges the reads and the pack's temporary buffers normally.
    mtd admitLookupRead(mesh: *StreamedMesh, pack: *const Streaming.Pack.Source)->bool
    {
        let file = unwrap mesh.file
        if file.ranges.count != 1
        {
            return false
        }

        let range = ref file.ranges[0]
        let room  = .loader.lookupStagingRoom(.lookupBytes)
        if not range.size or range.size > room or range.isEncoded()
        {
            return false
        }

        let read = Streaming.Read{resource: String.from(WorldPack.Resource), offset: range.offset, size: range.size, outputSize: range.size}
        let size = Streaming.StagingArena.capacityFor(range.size)
        let cost = Cook.addWorkingBytes(size, pack.readStaging(ref read).reading, 1)
        if cost > room
        {
            return false
        }

        mesh.lookupBytes = cost
        .lookupBytes += cost
        return true
    }

    mtd releaseLookupRead(mesh: *StreamedMesh)
    {
        if mesh.lookupRead.isValid()
        {
            .loader.release(mesh.lookupRead)
            mesh.lookupRead = {}
        }

        .lookupBytes -= mesh.lookupBytes
        mesh.lookupBytes = 0
    }

    // Takes the lookup of the pack of a primitive: reads the index of the pack found, or cooks
    // the primitive, or reads it whole without cooking when nothing is cooked on demand.
    mtd readLookup(index: u32)
    {
        let streamed = ref .meshes[index]
        streamed.looking = false
        var result: Cook.StreamedLookup
        let data = .loader.data(streamed.head)
        if streamed.eagerIndices
        {
            result.lookup = catch Cook.Lookup.decode(data) orelse Cook.Lookup{}
        }
        else
        {
            result = catch Cook.StreamedLookup.decode(data) orelse Cook.StreamedLookup{}
        }

        let lookup = ref result.lookup
        if not lookup.key.isEmpty()
        {
            streamed.cook.key = lookup.key
        }

        streamed.cookDigests = #move result.digests
        if lookup.isHit()
        {
            .releaseLookupRead(streamed)
            // A cook may have published the pack over a file the source still holds open.
            streamed.cookPath  = lookup.path
            streamed.localCook = (unwrap .cache).lookupUsesLocalFile(lookup)
            .source.reopen(streamed.cookPath)
            .requestHead(index, Streaming.Pack.Alignment)
            return
        }

        if streamed.reopen
        {
            .keepCookedLevels(index)
            return
        }

        // A primitive read without cooking is delivered whole, without levels.
        let cooking = .onDemand and not lookup.key.isEmpty()
        streamed.cook.enabled = cooking
        let retained = streamed.lookupRead
        streamed.lookupRead = {}
        defer if retained.isValid()
        {
            .loader.release(retained)
        }

        .stop(index)
        .loadWhole(index, cooking, retained: retained)
    }

    // Keep the drawable levels when the new pack cannot be reopened. A later
    // plan can still request detail from the source without polling the cache.
    mtd keepCookedLevels(index: u32)
    {
        let streamed = ref .meshes[index]
        .stop(index)
        streamed.reopen   = false
        streamed.packless = true
        streamed.stage    = .Resident
        if not .onDemand or not streamed.file
        {
            // Recovery needs both permission to cook and a source that can be read again.
            streamed.awaitingClusters = false
            streamed.limitedCook      = true
        }

        if streamed.awaitingClusters
        {
            streamed.awaitingClusters = false
            .loadWhole(index, true)
        }
    }

    // Requests the first `size` bytes of the pack of a primitive; the index of a mesh pack fits
    // in the first chunk boundary.
    mtd requestHead(index: u32, size: u64)
    {
        let streamed = ref .meshes[index]
        .forget(streamed.head)
        streamed.requested = .coarsePriority(streamed)
        let cache = .cache
        let source: Streaming.ISource = .source
        let files = cache ? cache.packFiles(streamed.cookPath, source) : source
        streamed.head      = .loader.request({source: files,
                                              resource: streamed.cookPath.toString(),
                                              size: size,
                                              priority: streamed.requested,
                                              profileAsset: streamed.profileName, profileType: .Mesh})
        .owners.add(streamed.head.id(), index)
    }

    // Requests the ranges of a primitive, then the decode of its streams from them; the decode
    // cooks its levels when `cooking`.
    mtd loadWhole(index: u32, cooking: bool, retry = false, retained: Streaming.Request = {})
    {
        let streamed = ref .meshes[index]
        streamed.requested    = .coarsePriority(streamed)
        streamed.wholeCooking = cooking
        streamed.retriedRead  = retry
        if streamed.eagerIndices
        {
            .loadEagerMesh(index, cooking)
            return
        }

        let file    = unwrap streamed.file
        let files: Streaming.ISource = .source
        let backing = streamed.backing
        let source  = backing orelse files
        var cook    = streamed.cook
        if streamed.packless
        {
            // A failed reopen needs an independent delivery with every in-memory cut.
            cook.enabled = false
        }

        let cache = .cache
        let busy  = Cook.holdsProcessCookMemory()
        let limit = cache ? cache.cookMemoryLimit() : Cook.cookHeadroom(.decodeBudget)
        var bytes = cooking ? MeshCook.workingBytes(file, cook.paged) : MeshCook.decodeBytes(file)

        // A simultaneous cook can temporarily lower headroom. Retry through the existing
        // demand queue when its charge is released, rather than settle for less detail.
        let configured = cache ? cache.options.cookMemoryBudget : .decodeBudget
        if bytes > limit and bytes <= configured and busy
        {
            streamed.stage = .Whole
            .waitForCook(streamed, true)
            return
        }

        var limited = false
        if cooking and bytes > limit and cook.paged
        {
            // The fallback is temporary. Its output never enters the full hierarchy key.
            cook.paged   = false
            cook.enabled = false
            limited      = true
            bytes        = MeshCook.workingBytes(file, false)
        }

        if bytes > limit
        {
            if not backing and .loadPreview(index, file, limit, cooking)
            {
                return
            }

            .waitForCook(streamed, false)
            streamed.stage = .Failed
            cache?.noteLimitedMeshCook()
            reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
            let error = Format.toString("Need %, budget %", Format.byteSize(bytes), Format.byteSize(limit))
            reportViewMeshLoadFailure(.activity, streamed.profileName.toString(), error.toString(), generation: .cookGeneration)
            return
        }

        let verify = cooking and
                     not limited and
                     not streamed.packless and
                     not cook.key.isEmpty() and
                     streamed.cookDigests.count == file.ranges.count

        // Join by recipe before scheduling the ranges. Physical reads still use their own locations.
        let share = verify and not retry and not backing
        .forget(streamed.request)
        streamed.request = {}
        streamed.stage   = .Whole
        if share
        {
            let joined = .loader.joinContent(cook.key.digest, streamed.requested)
            if joined.isValid()
            {
                .waitForCook(streamed, false)
                streamed.request = joined
                .owners.add(joined.id(), index)
                return
            }
        }

        let reuse = verify and file.ranges.count == 1 and retained.isValid()
        if not reuse and file.ranges.count and not .loader.canStageSource(file.ranges[0].size)
        {
            .waitForCook(streamed, true)
            return
        }

        let cookMemory = .reserveDecode(bytes)
        .waitForCook(streamed, not cookMemory.hasValue())
        if streamed.waitingCook
        {
            return
        }

        streamed.limitedCook = limited
        if limited
        {
            cache?.noteLimitedMeshCook()
        }

        var ranges: Array!{Streaming.Request}
        ranges.reserve(file.ranges.count)
        for ref range, number in file.ranges
        {
            if reuse
            {
                ranges.add(retained)
                continue
            }

            var key = range.key()
            if verify
            {
                key = Hash.xxHash64(streamed.cookDigests[number], key ^ 0x1B3C_E645_C2AD_AFE3)
                key = key ? key : 1
            }

            var decode: maybe func||(*Streaming.DecodeContext) fail
            if range.isEncoded()
            {
                decode = func|range, verify|(context: *Streaming.DecodeContext) fail
                {
                    context.output = try range.decode(context.input)
                    if verify
                    {
                        context.output.add(Hash.Md5.compute(context.input))
                    }
                }
            }

            let desc = Streaming.RequestDesc{source: source,
                                             resource: backing ? WorldPack.Resource : range.path.toString(),
                                             offset: range.offset,
                                             size: range.size,
                                             priority: streamed.requested,
                                             key: key,
                                             decode: decode, decodeFile: streamed.terrainFile,
                                             profileAsset: streamed.profileName, profileType: .Mesh, cookMemory: cookMemory,
                                             transientFile: verify and not backing}
            if retry and not backing
            {
                .source.reopen(range.path.toString())
            }

            ranges.add(retry ? .loader.retryRead(desc) : .loader.request(desc))
        }

        var desc = Streaming.RequestDesc{priority: streamed.requested, after: ranges.toSlice(), profileAsset: streamed.profileName,
                                         profileType: .Mesh, cookMemory: cookMemory, decodeFile: streamed.terrainFile}
        if .prepareBounds
        {
            desc.meshBounds = cooking ? .Cooked : .Geometry
        }

        if cooking
        {
            // The cache belongs to the renderer, which waits for every decode.
            let cache    = unwrap .cache
            let activity = .activity
            let generation = .cookGeneration
            trackViewCook(ref desc, activity, .Meshes, retry, generation)
            desc.decode = func|file, cook, cache, activity, generation, verify, limited|(context: *Streaming.DecodeContext) fail
            {
                reportViewActivity(activity, .Meshes, generation: generation)
                reportViewCook(activity, .Meshes, .Started, generation: generation)
                defer #fail reportViewCook(activity, .Meshes, context.isCancelled() ? .Cancelled : .Failed, generation: generation)
                let cooked = try decodeCookedMesh(context, file, cook, cache, verify)
                if context.isCancelled()
                {
                    reportViewCook(activity, .Meshes, .Cancelled, generation: generation)
                    return
                }

                reportViewCook(activity, .Meshes, cooked and not limited ? .Finished : .Failed, generation: generation)
                if limited
                {
                    reportViewMeshLoadFailure(activity, "Meshes", "Low RAM: classic LODs until reload", generation: generation)
                }
            }
        }
        else
        {
            desc.decode = func|file|(context: *Streaming.DecodeContext) fail
            {
                try decodeGeometry(context, file)
            }
        }

        streamed.request = share ? .loader.requestContent(desc, cook.key.digest) : .loader.request(desc)
        .owners.add(streamed.request.id(), index)

        // The decode holds its ranges until it has read them. The lookup's caller
        // releases the retained tickets even if the cook could not be admitted.
        for request in ranges where request != retained
        {
            .loader.release(request)
        }
    }

    mtd reserveDecode(bytes: u64)->Shared!{Cook.MemoryCharge}
    {
        if let cache = .cache
        {
            return cache.reserveCookMemory(bytes)
        }

        return Cook.reserveProcessCookMemory(bytes, .decodeBudget)
    }

    // Schedules temporary geometry without filling the whole-source loader
    // or publishing a degraded result under the key of the full mesh.
    mtd loadPreview(index: u32, file: *const PrimitiveFile, limit: u64, cooking: bool)->bool
    {
        let grid = meshPreviewGrid(file, limit)
        let bytes = meshPreviewBytes(file, grid)
        if not bytes or bytes > limit
        {
            return false
        }

        let streamed = ref .meshes[index]
        let memory = .reserveDecode(bytes)
        .waitForCook(streamed, not memory.hasValue())
        if streamed.waitingCook
        {
            streamed.stage = .Whole
            return true
        }

        .forget(streamed.request)
        streamed.stage = .Whole
        streamed.limitedCook = true
        let activity = .activity
        let generation = .cookGeneration
        let asset = file.terrain ? "Terrain" : streamed.profileName.toString()
        .cache?.noteLimitedMeshCook()
        var desc = Streaming.RequestDesc{priority: streamed.requested, cookMemory: memory, decodeFile: streamed.terrainFile,
                                         profileAsset: asset, profileType: .Mesh}
        if .prepareBounds
        {
            desc.meshBounds = cooking ? .Cooked : .Geometry
        }

        trackViewCook(ref desc, activity, .Meshes, false, generation)
        desc.decode = func|file, activity, generation, asset, cooking, grid|(context: *Streaming.DecodeContext) fail
        {
            reportViewActivity(activity, .Meshes, generation: generation)
            reportViewCook(activity, .Meshes, .Started, generation: generation)
            defer #fail reportViewCook(activity, .Meshes, context.isCancelled() ? .Cancelled : .Failed, generation: generation)
            try decodeMeshPreview(context, file, cooking, grid)
            reportViewCook(activity, .Meshes, .Failed, generation: generation)
            reportViewMeshLoadFailure(activity, asset, "Low RAM: coarse until reload", generation: generation)
        }

        streamed.request = .loader.request(desc)
        .owners.add(streamed.request.id(), index)
        return true
    }

    // Retires the buffers of a cancelled delivery or of an unfinished incremental upload.
    mtd retireGeometry(mesh: maybe *StreamedMesh, request: Streaming.Request)
    {
        for transfer in [ref .transfer, ref .baseTransfer] where transfer.request == request
        {
            if transfer.sequence
            {
                let bytes = transfer.buffers.bytes
                .reservedBytes += bytes
                .reservedWholeBytes += transfer.wholeBytes()
                .retiredUploads.add({sequence: transfer.sequence, bytes: bytes, whole: transfer.level == Whole})
            }

            transfer.release()
        }

        if mesh and mesh.uploadSequence and mesh.uploadRequest == request
        {
            .retiredUploads.add({sequence: mesh.uploadSequence, bytes: mesh.uploadBuffers.bytes,
                                 whole: mesh.uploadLevel == Whole})
            mesh.uploadBuffers.release(unwrap .transferDevice)
            mesh.uploadRequest  = {}
            mesh.uploadSequence = 0
        }
    }

    // Releases a request a primitive holds, and forgets its owner.
    mtd forget(request: Streaming.Request)
        where ends .loader
    {
        if request.isValid()
        {
            let owner = .owners.tryFind(request.id())
            .retireGeometry(owner ? ref .meshes[owner.value] : null, request)
            .owners.remove(request.id())
            .loader.release(request)
        }
    }

    mtd clearUploadRetry(index: u32)
    {
        let streamed = ref .meshes[index]
        let position = streamed.uploadRetry
        if not position
        {
            return
        }

        let last = .retryUploads.popBack()
        if position <= .retryUploads.count
        {
            .retryUploads[position - 1] = last
            .meshes[last.mesh].uploadRetry = position
        }

        streamed.uploadRetry = 0
    }

    // Releases every load of a primitive that is not resident. A queued delivery keeps its old
    // request handle and is skipped when the frame sees that the primitive no longer holds it.
    //
    // The loads leave in one batch, so none of them starts a read of another that is about to leave.
    mtd stop(index: u32)
    {
        let streaming = me
        .trackPublication(ref .meshes[index], {})
        .loader.batch(func|streaming, index|() { streaming.releaseLoads(index) })
    }

    mtd waitForCook(streamed: *StreamedMesh, waiting: bool)
    {
        if streamed.waitingCook == waiting
        {
            return
        }

        streamed.waitingCook = waiting
        .pendingCooks = waiting ? .pendingCooks + 1 : .pendingCooks - 1
    }

    mtd releaseLoads(index: u32)
        where ends .loader
    {
        let streamed = ref .meshes[index]
        .clearUploadRetry(index)
        .waitForCook(streamed, false)
        .forget(streamed.head)
        .forget(streamed.request)
        .releaseLookupRead(streamed)
        streamed.head          = {}
        streamed.preparingHead = {}
        streamed.request       = {}
        for ref level in streamed.levels
        {
            .forget(level.request)
            level.request   = {}
            level.ready     = false
            level.cutTicket = 0
        }

        for ref cluster in streamed.clusters.clusters where cluster.request.isValid()
        {
            .loader.release(cluster.request)
            cluster.request = {}
        }
    }

    mtd trackPublication(mesh: *StreamedMesh, publication: Cook.Publication)
    {
        if mesh.publication.state() != .Unqueued
        {
            .pendingPacks -= 1
        }

        mesh.publication = publication
        if publication.state() != .Unqueued
        {
            .pendingPacks += 1
        }
    }

    // Returns whether the receipt still controls how this mesh can request detail.
    mtd followPublication(index: u32)->bool
    {
        let mesh  = ref .meshes[index]
        let state = mesh.publication.state()
        if state == .Unqueued or state == .Pending
        {
            return state == .Pending
        }

        .trackPublication(mesh, {})
        if state == .CacheFull or state == .Failed
        {
            if mesh.awaitingClusters or (unwrap .cache).canReopenPublication()
            {
                mesh.awaitingClusters = false
                reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
                let message = state == .CacheFull ? "Cache full: keeping resident LODs" :
                                                   "Cook not saved: keeping LODs"
                reportViewMeshLoadFailure(.activity, mesh.profileName.toString(), message, generation: .cookGeneration)
            }

            .keepCookedLevels(index)
            return true
        }

        if mesh.cook.paged
        {
            mesh.reopen = true
            .begin(index)
            return true
        }

        return false
    }

    // Cooks a primitive again from its ranges, when its pack is missing or is not the one it needs.
    // The ranges are used as they are when nothing is cooked on demand.
    mtd recook(index: u32)
    {
        let streamed = ref .meshes[index]
        streamed.cook.enabled = streamed.cook.enabled and .onDemand
        .stop(index)
        .loadWhole(index, streamed.cook.enabled)
    }

    // Cooks a primitive again when the pack it read is not one it can use, unless the pack is the
    // one its own cook just published: then it keeps the levels that cook delivered, so that a cook
    // whose pack cannot be read again is not repeated without end.
    mtd rejectPack(index: u32)
    {
        let streamed = ref .meshes[index]
        if streamed.localCook
        {
            let promoted = Cook.promotedPackPath(streamed.cookPath)
            if not promoted.isEmpty()
            {
                streamed.cookPath = promoted
                .source.reopen(streamed.cookPath)
                .requestHead(index, Streaming.Pack.Alignment)
                return
            }
        }

        if .keepEvictedLevels(index)
        {
            return
        }

        if .meshes[index].reopen
        {
            .keepCookedLevels(index)
        }
        else
        {
            .recook(index)
        }
    }

    // Falls back to the classic levels after cluster `cluster` failed to load as `request`. A read can fail for a moment only: the
    // clusters are read again after some plans, more after each failure, and no more after [[ClusterRetries]] of them.
    mtd clusterReadFailed(mesh: *StreamedMesh, cluster: u32, request: Streaming.Request)
    {
        mesh.clustersFailed = true
        mesh.clusterRetry   = 0
        if .loader.requestFailure(request).kind != .Read or mesh.clusterFailures >= ClusterRetries
        {
            return
        }

        mesh.clusterRetry    = .plans + (ClusterRetryPlans << mesh.clusterFailures)
        mesh.clusterFailures += 1
        mesh.clusterFailed   = cluster
        .clusterRetries      = true
    }

    // Lets the meshes whose wait is over read their clusters again.
    mtd retryClusters()
    {
        if not .clusterRetries
        {
            return
        }

        .clusterRetries = false
        for index in .active.items
        {
            let mesh = ref .meshes[index]
            if not mesh.clusterRetry
            {
                continue
            }

            if .plans < mesh.clusterRetry
            {
                .clusterRetries = true
                continue
            }

            mesh.clusterRetry = 0
            if mesh.pack and mesh.cuts
            {
                mesh.clustersFailed = false
                if not mesh.cookPath.isEmpty()
                {
                    .source.reopen(mesh.cookPath)
                }
            }
        }
    }

    // Keep an already drawable mesh when disk eviction removes the rest of its detail.
    // Future demand can cook file-backed levels in memory without displacing another pack.
    mtd keepEvictedLevels(index: u32)->bool
    {
        let streamed = ref .meshes[index]
        if not streamed.localCook or
           streamed.cookPath.isEmpty() or
           (not streamed.whole and streamed.resident >= streamed.levels.count) or
           File.exists(streamed.cookPath)
        {
            return false
        }

        streamed.awaitingClusters = false
        .keepCookedLevels(index)
        .retireLevelPack(streamed)
        reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
        reportViewMeshLoadFailure(.activity, streamed.profileName, "Cook evicted: keeping LODs", generation: .cookGeneration)
        return true
    }

    // Transfers a ready prefix to the worker or prepares it inline on a synchronous device.
    mtd readHeader(index: u32)
    {
        let mesh = ref .meshes[index]
        let indices = mesh.eagerIndices ? mesh.eagerIndices : cast(u32, mesh.file!.indexCount)
        let request = mesh.head
        var header = MeshPackHeader{mesh: index, request: request, path: mesh.cookPath, localCook: mesh.localCook,
                                    cook: mesh.cook, indexCount: indices}
        if let planner = .planner
        {
            .owners.remove(request.id())
            mesh.head = {}
            mesh.preparingHead = request
            planner.headers.waiting.add(#move header)
            return
        }

        let cache = .cache
        let source: Streaming.ISource = .source
        let files = cache ? cache.packFiles(header.path, source) : source
        header.prepare(ref .loader, files)
        .forget(request)
        mesh.head = {}
        .installHeader(ref header)
    }

    mtd installHeader(header: *MeshPackHeader)
    {
        let index = header.mesh
        let mesh  = ref .meshes[index]
        if header.prefixSize
        {
            .requestHead(index, header.prefixSize)
            return
        }

        if not header.pack
        {
            .rejectPack(index)
            return
        }

        Memory.delete(mesh.eager)
        mesh.eager = null

        // The layout can change when a warm pack replaces an earlier cooked fallback.
        if header.levels.count != mesh.levels.count
        {
            mesh.resident     = cast(u32, header.levels.count)
            mesh.recentLevels = {}
        }
        else
        {
            // These allocations survive the new header. Keep their measured costs.
            for level in mesh.resident until header.levels.count
            {
                header.levels[level].bytes = mesh.levels[level].bytes
            }
        }

        mesh.proxy         = proxyLevelOf(header.levels.toSlice(), mesh.proxyBound)
        mesh.target        = Math.min(mesh.resident, mesh.proxy)
        mesh.reopen        = false
        mesh.cuts          = not header.clusters.isEmpty()
        mesh.levelRevision += 1
        mesh.levels        = #move header.levels
        .retireLevelPack(mesh)
        mesh.pack   = header.pack
        header.pack = null
        if mesh.cuts and mesh.clusters.isEmpty()
        {
            mesh.clusters    = #move header.clusters
            mesh.rootBytes   = mesh.clusters.groups[mesh.clusters.root()].poolBytes
            .hasClusters     = true
            .clusterRevision += 1
            .newClusterHeaders.add(index)

            // The first classic detail request uses the new hierarchy's visibility.
            mesh.scale = 0
        }
        else if not mesh.clusters.isEmpty()
        {
            // The clusters on the GPU keep the hierarchy they came with: only a pack that holds the same one can feed it, and
            // such a pack, just read and checked, makes up for the failure of an earlier one.
            mesh.clustersFailed  = not mesh.cuts or not mesh.clusters.isSame(ref header.clusters)
            mesh.clusterRetry    = 0
            mesh.clusterFailures = 0
        }

        mesh.awaitingClusters = false
        mesh.stage = .Levels
        if let planner = .planner
        {
            planner.residencyRevision += 1
        }

        // The rotating demand slice may skip this mesh on the last service
        // step. Issue its first drawable level while the header is live.
        if mesh.resident == mesh.levels.count
        {
            .updateLevels(index, baseOnly: true)
        }
    }

    // Returns whether the streaming still owes work to the render thread or its loader.
    mtd const hasServiceWork()->bool
        => .pageUploads.chargedBytes or
           .loader.needsService() or
           .pendingPacks or
           .pendingCooks or
           .clusterFeedbackPending or
           .retirementPending or
           not .ready.isEmpty() or
           not .retryUploads.isEmpty() or
           .hasPendingPackRetirement() or
           not .retiredUploads.isEmpty()

    mtd const hasPendingPackRetirement()->bool
    {
        return not .retiredPacks.isEmpty() or (.planner?.retireWork.isPending() orelse false)
    }

    // Takes one pack whose loader requests and callbacks have drained.
    mtd takeIdleRetiredPack(borrowed: maybe *Streaming.Pack.Source = null)->maybe *Streaming.Pack.Source
    {
        for pack, index in .retiredPacks where pack != borrowed and pack.isIdle()
        {
            .retiredPacks.removeAt(index)
            return pack
        }

        return null
    }

    // Releases the source of the old pack after its outstanding reads.
    mtd retireLevelPack(streamed: *StreamedMesh)
        where .retiredPacks keeps streamed
        where ends .retiredPacks
    {
        if let pack = streamed.pack
        {
            if .planner or not pack.isIdle()
            {
                .retiredPacks.add(pack)
            }
            else
            {
                Memory.delete(pack)
            }

            streamed.pack = null
        }
    }

    // Retries the classic level from the source ranges. Keep the old source while its resident
    // cluster cut is still drawable. The replacement pack is published atomically.
    mtd levelsFailed(index: u32)
        where ends .retiredPacks
    {
        if .keepEvictedLevels(index)
        {
            return
        }

        let streamed = ref .meshes[index]
        if not .onDemand and (streamed.whole or streamed.resident < streamed.levels.count)
        {
            // The source has no simplified levels to draw in their place, and nothing may cook them.
            .keepCookedLevels(index)
            reportViewCook(.activity, .Meshes, .Unavailable, generation: .cookGeneration)
            reportViewMeshLoadFailure(.activity, streamed.profileName, "Unreadable LOD: keeping resident", generation: .cookGeneration)
            return
        }

        if not .onDemand
        {
            .retireLevelPack(streamed)
            .recook(index)
            return
        }

        .stop(index)
        if not streamed.cuts or streamed.clustersFailed
        {
            .retireLevelPack(streamed)
        }

        .loadWhole(index, true)
    }

    // Takes a load the loader delivered: an index to read, a level or a whole geometry to write.
    mtd deliver(request: Streaming.Request)
    {
        let owner = .owners.tryFind(request.id())
        if not owner
        {
            return
        }

        let index    = owner.value
        let streamed = ref .meshes[index]
        let ready    = .loader.state(request) == .Ready
        if request == streamed.head
        {
            if streamed.looking
            {
                if ready
                {
                    .readLookup(index)
                }
                else
                {
                    streamed.looking = false
                    if streamed.reopen
                    {
                        .keepCookedLevels(index)
                    }
                    else
                    {
                        // A lookup that failed has no key to publish under.
                        streamed.cook.enabled = false
                        .stop(index)
                        .loadWhole(index, false)
                    }
                }

                return
            }

            if ready
            {
                if let planner = .planner where planner.headers.waiting.count >= MeshHeaderQueue.MaxWaiting
                {
                    planner.headers.deferred.pushBack(request)
                    return
                }

                .readHeader(index)
            }
            else
            {
                .rejectPack(index)
            }

            return
        }

        if request == streamed.request
        {
            if streamed.eagerIndices
            {
                .finishEagerMesh(index, request, ready)
                return
            }

            if ready
            {
                .ready.add(MeshDelivery{index, Whole, request})
            }
            else
            {
                .failedWhole(index, request)
            }

            return
        }

        for ref level, number in streamed.levels where level.request == request and not level.ready
        {
            if not ready
            {
                .levelsFailed(index)
                return
            }

            if streamed.cuts
            {
                // The pack's page ranges describe I/O, not the vertex, attribute and index
                // buffers of the merged cut. Learn the latter even if admission refuses it.
                catch
                {
                    let geometry = try geometryOf(.loader.data(request))
                    .recordLevelCost(streamed, cast(u32, number), geometry.view.byteCount())
                }
            }

            level.ready = true
            .ready.add(MeshDelivery{index, cast(u32, number), request})
            return
        }
    }

    mtd recordLevelCost(mesh: *StreamedMesh, level: u32, bytes: u64)
    {
        if mesh.levels[level].bytes == bytes
        {
            return
        }

        mesh.levels[level].bytes = bytes
        mesh.levelRevision += 1
        if let planner = .planner
        {
            planner.residencyRevision += 1
        }
    }

    // A seeded GPU cut can cover the mesh before the classic merge arrives.
    // Ignore residency words from a hierarchy that has since been replaced.
    mtd const hasDrawableBase(index: u32, tables: *const ClusterCutTables)->bool
    {
        let mesh = ref .meshes[index]
        if mesh.whole or mesh.resident < mesh.levels.count
        {
            return true
        }

        return not mesh.cameraBaseMissing and
               not mesh.clustersFailed and
               not mesh.clusters.isEmpty() and
               tables.revision == .clusterRevision and
               index < tables.meshes.count and
               tables.meshes[index].groupCount == mesh.clusters.groups.count and
               tables.isResident(index, mesh.clusters.root())
    }

    // Records how a camera's draw path handled a primitive without classic buffers.
    mtd noteCameraBase(primitive: u32, drawable: bool)
    {
        if primitive < .byPrimitive.count and .byPrimitive[primitive] != NotStreamed
        {
            let mesh = ref .meshes[.byPrimitive[primitive]]
            mesh.cameraPageDrawn = mesh.cameraPageDrawn or drawable
            mesh.cameraBaseMissing = mesh.cameraBaseMissing or not drawable
        }
    }

    mtd resetCameraDemand(primitives: [..] const GpuPrimitive = [])
    {
        .visible = 0
        .missing = 0
        .coarse  = 0
        for index in .active.items
        {
            let streamed = ref .meshes[index]
            if streamed.seen
            {
                .visible += 1

                // A new header can describe different levels while the previous buffers still draw.
                let indexed = streamed.primitive < primitives.count and primitives[streamed.primitive].indexCount != 0
                let classic = streamed.whole or streamed.resident < streamed.levels.count
                let paged   = streamed.cameraPageDrawn and not streamed.cameraBaseMissing
                if not indexed and not classic and not paged
                {
                    .missing += 1
                }
                else if streamed.resident and
                        streamed.resident < streamed.levels.count and
                        streamed.levels[streamed.resident].error * streamed.scale > .levelError
                {
                    .coarse += 1
                }
            }

            streamed.scale    = 0
            streamed.coverage = 0
            streamed.seen     = false
            streamed.cameraPageDrawn = false
            streamed.cameraBaseMissing = false
        }
    }

    mtd addInstanceDemand(primitive: u64, sample: CullDemand, weight: f32, paged: bool)
    {
        let index = .byPrimitive[primitive]
        if index != NotStreamed
        {
            let mesh = ref .meshes[index]
            mesh.coverage = Math.min(mesh.coverage + sample.coverage * weight, 1)
            // Keep visibility and priority, but let the cut report the pages
            // and any actual classic fallback. Images still use the full sample.
            if not paged
            {
                mesh.scale = Math.max(mesh.scale, sample.scale)
            }

            mesh.seen     = true
        }
    }

    mtd restoreCameraDemand(planner: *const MeshPlanner)
    {
        for index in .active.items
        {
            let mesh = ref .meshes[index]
            mesh.seen     = false
            mesh.scale    = 0
            mesh.coverage = 0
        }

        for sample in planner.cameraDemand where .active.positions[sample.mesh]
        {
            let mesh = ref .meshes[sample.mesh]
            mesh.seen     = true
            mesh.scale    = sample.scale
            mesh.coverage = sample.coverage
        }
    }

    mtd const hasPreviousClusterDemand()->bool
    {
        return .liveWanted < .liveClusters.count and (.retiringCount != 0 or .retirementPlan != .plans)
    }

    mtd trackCluster(load: MeshClusterLoad, cluster: *MeshCluster)
        where ends .liveClusters
    {
        Swag.assert(cluster.liveIndex == 0)
        .liveClusters.add(load)
        cluster.liveIndex = cast(u32, .liveClusters.count)
        .liveWanted += cast(u64, cluster.isWanted(.plans))
    }

    mtd untrackCluster(cluster: *MeshCluster)
    {
        if not cluster.liveIndex
        {
            return
        }

        var position = cast(u64, cluster.liveIndex - 1)
        if position < .retiringCount
        {
            // Keep every unvisited page in the prefix even when another plan drops a page.
            .retiringCount -= 1
            .moveLiveCluster(.retiringCount, position)
            position = .retiringCount
        }

        .moveLiveCluster(.liveClusters.count - 1, position)
        .liveClusters.resize(.liveClusters.count - 1)
        .liveWanted -= cast(u64, cluster.isWanted(.plans))
        cluster.liveIndex = 0
    }

    private mtd moveLiveCluster(source, destination: u64)
    {
        if source == destination
        {
            return
        }

        let load = .liveClusters[source]
        .liveClusters[destination] = load
        .meshes[load.mesh].clusters.clusters[load.cluster].liveIndex = cast(u32, destination + 1)
    }

    mtd resetClusterDemand()
        where ends .clusterDemand
    {
        // Old demand is invalidated as a batch. Only pages with resources need a
        // subsequent retirement pass. Cold pages require no individual reset.
        .matchingClusterDemand = 0
        .matchedClusterCapture = 0
        if let planner = .planner
        {
            let capture = ref planner.clusters
            capture.freezeDemand(ref .clusterDemand, .plans)
            if capture.running and not capture.work.isPending() and capture.order.isEmpty()
            {
                .matchedClusterCapture = capture.captureSerial
            }
        }

        .clusterDemand.clear()
        .liveWanted = 0
        .plans += 1
        .retryClusters()

        // Shadow views stream beside the clusters the camera measures.
        .addClusterDemand(.shadowClusters.toSlice())
        .shadowClusters.clear()
    }

    // Returns a time or count limit of one frame, `amount` at the target frame rate.
    mtd const slice(amount: u64)->u64 => cast(u64, cast(f64, amount) * .pace)

    // Adds `demands` to the clusters the plan to come needs.
    mtd addClusterDemand(demands: [..] const MeshClusterDemand)
        where ends .clusterDemand
    {
        for demand in demands where .meshes[demand.mesh].stage != .Dormant
        {
            .wantCluster(demand.mesh, demand.cluster, demand.priority)
        }
    }

    mtd wantCluster(mesh, number: u32, priority: f32)
        where ends .clusterDemand
    {
        let cluster = ref .meshes[mesh].clusters.clusters[number]
        if not cluster.isWanted(.plans)
        {
            .keepCluster({mesh, number}, cluster, Math.max(priority, 0))
        }
        else if priority > cluster.priority
        {
            let entry = ref .clusterDemand[cluster.demandIndex]
            .matchingClusterDemand -= cast(u64, entry.matchesPlan)
            cluster.priority = priority
            entry.priority = priority
            entry.matchesPlan = .matchesClusterDemand(cluster.demandIndex, entry)
            .matchingClusterDemand += cast(u64, entry.matchesPlan)
            if let planner = .planner
            {
                let capture = ref planner.clusters
                if capture.captureCount and capture.captureBatch == .plans and
                   capture.frozenDemand.isEmpty() and cluster.demandIndex < capture.captureCount
                {
                    capture.captureDirty = true
                }
            }
        }

        cluster.needed = .plans
    }

    mtd keepCluster(load: MeshClusterLoad, cluster: *MeshCluster, priority = 0_f32)
        where ends .clusterDemand
    {
        var demand = load
        demand.priority = priority
        cluster.demandIndex = cast(u32, .clusterDemand.count)
        demand.matchesPlan = .matchesClusterDemand(cluster.demandIndex, ref demand)
        .clusterDemand.add(demand)
        .matchingClusterDemand += cast(u64, demand.matchesPlan)
        .liveWanted += cast(u64, cluster.liveIndex != 0)
        cluster.wantedBatch = cast(u64, .plans) + 1
        cluster.priority    = priority
    }

    private mtd const matchesClusterDemand(position: u32, demand: *const MeshClusterLoad)->bool
    {
        if not .matchedClusterCapture
        {
            return false
        }

        let planner = ref (unwrap .planner).clusters
        if not planner.running or planner.captureSerial != .matchedClusterCapture or position >= planner.entries.count
        {
            return false
        }

        let known = ref planner.entries[position]
        let same = known.load.mesh == demand.mesh and known.load.cluster == demand.cluster and known.load.priority == demand.priority
        if not same
        {
            return false
        }

        let mesh = ref .meshes[demand.mesh]
        let cluster = ref mesh.clusters.clusters[demand.cluster]
        return eligibleCluster(mesh, cluster) == (known.bytes != Swag.U64.Max)
    }

    // Reports whether a view needs a cluster the plans have not read yet: only its demand, renewed
    // by every draw, holds its place.
    mtd const awaitsClusterReads()->bool
    {
        for load in .clusterDemand
        {
            let cluster = ref .meshes[load.mesh].clusters.clusters[load.cluster]
            if cluster.priority > 0 and
               not cluster.resident and
               not cluster.request.isValid() and
               cluster.uploadSequence == 0
            {
                return true
            }
        }

        return false
    }

    // Keep the last draws until after planning, so a fading level can survive a view change.
    // Renew recent classic caster demand between draws of retained atlas views or cached pages.
    mtd resetDrawDemand(holdCasters, holdPagedCasters: bool)
    {
        for index in .active.items
        {
            let streamed = ref .meshes[index]
            let atlas    = holdCasters ? streamed.casters.held(.plans) : 0
            let paged    = holdPagedCasters ? streamed.pagedCasters.held(.plans) : 0
            streamed.shadow = Math.max(atlas, paged)
            streamed.drawn  = NoLevel
        }
    }

    // Returns how much the screen needs a primitive: the log2 of the share of the screen its
    // draws covered, and of its caller's priority.
    mtd const need(streamed: *const StreamedMesh)->f32 => meshNeed!{StreamedMesh}(streamed)

    // Urgency of the first data of a primitive.
    mtd const coarsePriority(streamed: *const StreamedMesh)->f32
    {
        let boost = streamed.handoffRefs ? StreamingUpload.HandoffReadBoost : 0
        let need = .need(streamed)
        if streamed.eagerIndices and streamed.resident >= streamed.levels.count and streamed.eagerPlacements > 1 and streamed.priority > 0
        {
            // Coverage saturates at one screen. A single base can still
            // supply many more placements than a less frequent mesh.
            return CoarsePriority + need + boost + Math.log2(cast(f32, streamed.eagerPlacements))
        }

        return CoarsePriority + need + boost
    }

    mtd const levelPriority(streamed: *const StreamedMesh, level: u32)->f32
    {
        if level + 1 == streamed.levels.count
        {
            return .coarsePriority(streamed)
        }

        return meshLevelPriority!{StreamedMesh}(streamed, level, .levelError, .shadowError)
    }

    mtd const wantedLevel(streamed: *const StreamedMesh)->u32 => wantedMeshLevel!{StreamedMesh}(streamed, .levelError, .shadowError)

    mtd plan(budget: u64)
        where ends .planScratch.keys
        where ends .planScratch.steps
    {
        .clusterBudget = .planScratch.planMeshes!{StreamedMesh}(.meshes.toSlice(), .active.items.toSlice(), budget, .wholeBytes, .levelError, .shadowError)
        .neededBytes   = .planScratch.needed
    }

    // Requests the levels the plan gives a primitive and it does not hold, coarsest first, at the
    // priorities of its current need; releases the loads of those finer, delivered or not. A
    // primitive that kept only some of the levels it cooked reads its pack again for the others.
    mtd updateLevels(index: u32, baseOnly = false)
    {
        if .followPublication(index)
        {
            return
        }

        let streamed = ref .meshes[index]
        if streamed.stage == .Resident and streamed.limitedCook
        {
            return
        }

        if streamed.stage == .Resident and streamed.levels.count
        {
            if streamed.target >= streamed.resident
            {
                streamed.sourceGoal = NoLevel
            }
            else if streamed.priority <= 0
            {
                // Paused: its finer levels wait for a positive priority.
                return
            }
            else if streamed.packless
            {
                // Retry only on a new demand. In particular a refused GPU
                // allocation must not start another source cook each frame.
                if streamed.sourceGoal != streamed.target
                {
                    streamed.sourceGoal = streamed.target
                    .loadWhole(index, true)
                }
            }
            else if not streamed.pack
            {
                streamed.reopen = true
                .begin(index)
            }

            return
        }

        if streamed.stage != .Levels or streamed.levels.isEmpty()
        {
            return
        }

        let resident = Math.min(streamed.resident, cast(u32, streamed.levels.count))

        // A ready read is not a drawable level. Advance only after publication,
        // even when a traced proxy needs the entire chain.
        let advance = resident and (baseOnly or streamed.target < resident)
        let first = advance ? resident - 1 : resident
        let retryLevel = streamed.uploadRetry ? .retryUploads[streamed.uploadRetry - 1].level : NoLevel
        if streamed.uploadRetry and (retryLevel < first or retryLevel >= resident)
        {
            .clearUploadRetry(index)
        }

        for level in first
        {
            let slot = ref streamed.levels[level]
            .forget(slot.request)
            slot.request   = {}
            slot.ready     = false
            slot.cutTicket = 0
        }

        for offset in reversed(resident - first)
        {
            let level = first + cast(u32, offset)
            if streamed.uploadRetry and level == retryLevel
            {
                break
            }

            let slot  = ref streamed.levels[level]
            if slot.ready
            {
                continue
            }

            let priority = .levelPriority(streamed, level)
            if not slot.request.isValid()
            {
                if let planner = .planner where streamed.cuts and not baseOnly and
                                                level + 1 < streamed.levels.count and
                                                streamed.clusters.clusters.count > MeshCutRequests.InlinePages
                {
                    if not slot.cutTicket
                    {
                        slot.cutTicket = planner.cuts.enqueue(index, level)
                        if not slot.cutTicket
                        {
                            planner.requestsToVisit = .active.items.count
                        }
                    }

                    // Build coarser cuts first while leaving the other meshes their turn.
                    break
                }

                slot.priority = priority
                if streamed.cuts
                {
                    slot.request = .requestCut(streamed, slot.threshold, priority)
                }
                else
                {
                    slot.request = .loader.request({source: unwrap streamed.pack,
                                                    resource: MeshCook.Resource,
                                                    offset: slot.part.offset,
                                                    size: slot.part.size,
                                                    priority: priority, meshBounds: .prepareBounds ? .Geometry : .None,
                                                    profileAsset: streamed.profileName, profileType: .Mesh})
                }

                .owners.add(slot.request.id(), index)
            }
            else if Math.abs(priority - slot.priority) > PriorityStep
            {
                slot.priority = priority
                .loader.setPriority(slot.request, priority)
            }
        }
    }

    // Requests a cut inline on synchronous devices and for small cuts.
    mtd requestCut(streamed: *const StreamedMesh, threshold, priority: f32)->Streaming.Request
        where ends .loader
    {
        let dag = ref streamed.clusters
        return requestMeshCut(ref .loader, unwrap streamed.pack, dag.groups.toSlice(), dag.clusters.toSlice(),
                              threshold, priority, streamed.profileName, .prepareBounds)
    }

    // Follows the demand the last frame measured: requests the levels each primitive needs, and
    // gives the first loads of the others the priority of their coverage.
    mtd followDemand()
    {
        for index in .active.items
        {
            .followDemandOf(index)
        }
    }

    mtd followDemandOf(index: u32)
    {
        let streamed = ref .meshes[index]
        switch streamed.stage
        {
        case .Levels, .Resident:
            .updateLevels(index)

        case .Header, .Whole:
            if streamed.waitingCook
            {
                .loadWhole(index, streamed.wholeCooking, retry: streamed.retriedRead)
                return
            }

            let priority = .coarsePriority(streamed)
            let request  = streamed.stage == .Header ? streamed.head : streamed.request
            if request.isValid() and Math.abs(priority - streamed.requested) > PriorityStep
            {
                streamed.requested = priority
                .loader.setPriority(request, priority)
            }

        default:
            break
        }
    }

    // A read can recover without another activation. Failures after the decode starts are final.
    mtd failedWhole(index: u32, request: Streaming.Request)
    {
        let streamed = ref .meshes[index]
        let failure  = .loader.requestFailure(request)
        let retry    = not streamed.retriedRead and (failure.kind == .DependencyRead or failure.kind == .OtherSource)
        reportViewMeshLoadFailure(.activity, streamed.profileName.toString(), retry ? "" : failure.message, generation: .cookGeneration)
        .stop(index)
        if retry
        {
            .loadWhole(index, streamed.wholeCooking, retry: true)
            return
        }

        streamed.stage = .Failed
    }

    // Changes the priority of one streamed primitive, applying it to its pending requests.
    mtd setPriority(index: u32, priority: f32)
    {
        let streamed = ref .meshes[index]
        streamed.priority = priority
        switch streamed.stage
        {
        case .Header, .Whole, .Levels:
            if priority <= 0
            {
                .stop(index)
                streamed.stage = .Paused
            }

        case .Paused:
            if priority > 0
            {
                .begin(index)
            }

        default:
            break
        }

        .followDemandOf(index)
    }

    mtd stats()->MeshStreamingStats
    {
        var result: #returntype
        result.primitives   = cast(u32, .meshes.count)
        result.active       = cast(u32, .active.items.count)
        result.pendingPacks = .pendingPacks
        for index in .active.items
        {
            let streamed = ref .meshes[index]
            result.regions += cast(u32, streamed.clusters.clusters.count)
            if streamed.whole or streamed.resident < streamed.levels.count
            {
                result.resident += 1
            }

            if streamed.stage == .Failed
            {
                result.failed += 1
            }

            if streamed.levels.count
            {
                result.cooked         += 1
                result.levels         += cast(u32, streamed.levels.count)
                result.residentLevels += cast(u32, streamed.levels.count) - streamed.resident
                let coarsest = cast(u32, streamed.levels.count - 1)
                for level in Math.min(streamed.proxy, coarsest) until coarsest
                {
                    result.proxyBytes += streamed.levels[level].bytes
                }
            }
        }

        for load in .clusterDemand
        {
            let cluster = ref .meshes[load.mesh].clusters.clusters[load.cluster]
            if not cluster.resident and (cluster.priority > 0 or cluster.request.isValid() or cluster.uploadSequence != 0)
            {
                result.pendingRegions += 1
            }
        }

        result.residentRegions = .residentRegions
        result.loadedRegions   = .loadedRegions
        result.releasedRegions = .releasedRegions
        result.bytes           = .bytes
        result.mappedPageUploadBytes = .mappedPageUploadBytes
        result.evicted         = .evicted
        result.released        = .released
        result.loader          = .loader.stats()
        return result
    }
}

// Requests the selected groups' pages, then the decode that joins those pages into a classic level.
internal func requestMeshCut(loader: *Streaming.Loader, pack: *Streaming.Pack.Source,
                             groups: [..] const MeshClusterGroup, clusters: [..] const MeshCluster,
                             threshold, priority: f32, asset: string, prepareBounds = false)->Streaming.Request
    where ends loader
{
    var drawn: Array!{u32}
    ClusterLevel.clustersOf(groups, clusters, threshold, ref drawn)
    var reads: Array!{Streaming.Request}
    reads.reserve(drawn.count)
    for cluster in drawn
    {
        reads.add(requestMeshCluster(loader, pack, ref clusters[cluster], priority, asset))
    }

    let distant = prepareBounds and groups.count and drawn.count and drawn.count == groups[groups.count - 1].childCount and
                  drawn[0] == groups[groups.count - 1].firstChild
    let merge = func|distant|(context: *Streaming.DecodeContext) fail
    {
        var parts: Array!{#type [..] const u8}
        parts.reserve(context.dependencyCount())
        for part in context.dependencyCount()
        {
            parts.add(context.dependency(part))
        }

        try ClusterLevel.merge(ref context.output, parts.toSlice(), distant)
    }

    let result = loader.request({priority: priority, after: reads.toSlice(), decode: merge, profileAsset: asset,
                                 profileType: .Mesh, meshBounds: prepareBounds ? .Geometry : .None})

    // The merge holds the clusters until it has read them.
    for request in reads
    {
        loader.release(request)
    }

    return result
}

// Returns the level of `levels`, finest first, that the traced scene takes for a primitive whose
// level errors may reach `bound` local units: the coarsest whose error is below it, level zero
// when none is. The coarsest level when `bound` is negative: nothing is traced.
internal func proxyLevelOf(levels: [..] const StreamedMeshLevel, bound: f32)->u32
{
    var level = cast(u32, levels.count - 1)
    if bound < 0
    {
        return level
    }

    while level and levels[level].error >= bound
    {
        level -= 1
    }

    return level
}

// Rounds `size` up to a multiple of 16 bytes, where each part of the streamed geometry starts.
internal func aligned(size: u64)->u64 => (size + 15) & ~15_u64

// Appends `view` to `output` as streamed geometry under `head`, whose counts it sets.
// With a local vertex map the indices already address that map. Gather both
// streams directly into the final allocation in first-use order.
internal func encodeGeometry(output: *Array!{u8}, head: StreamedGeometry, view: GeometryView, vertexOf: [..] const u32 = [])
{
    var counted = head
    let stride  = vertexOf.count ? view.extras.count / view.vertices.count : 0
    counted.vertexCount = vertexOf.count ? vertexOf.count : view.vertices.count
    counted.extraCount  = vertexOf.count ? vertexOf.count * stride : view.extras.count
    counted.indexCount  = view.indices.count
    counted.padding     = 0
    counted.tailPadding = 0

    let base        = output.count
    let vertexBytes = counted.vertexCount * #sizeof(Vertex)
    let extraBytes  = counted.extraCount * #sizeof(f32)
    let indexBytes  = view.indices.count * #sizeof(u32)
    let vertexStart = aligned(#sizeof(StreamedGeometry))
    let extraStart  = aligned(vertexStart + vertexBytes)
    let indexStart  = aligned(extraStart + extraBytes)
    let size        = indexStart + indexBytes
    if size >= 65536 and size <= Swag.U32.Max
    {
        // The streams overwrite the entire record except its alignment gaps.
        let start = output.emplaceAddress(cast(u32, size))
        Memory.set(start + vertexStart + vertexBytes, 0, extraStart - vertexStart - vertexBytes)
        Memory.set(start + extraStart + extraBytes, 0, indexStart - extraStart - extraBytes)
    }
    else
    {
        output.resize(base + size)
    }

    let bytes = output.storage() + base
    Memory.copy(bytes, ref counted, #sizeof(StreamedGeometry))
    if vertexOf.count
    {
        let strideBytes = stride * #sizeof(f32)
        for vertex, local in vertexOf
        {
            Memory.copy(bytes + vertexStart + local * #sizeof(Vertex), ref view.vertices[vertex], #sizeof(Vertex))
            if stride
            {
                Memory.copy(bytes + extraStart + local * strideBytes, ref view.extras[vertex * stride], strideBytes)
            }
        }
    }
    else
    {
        Memory.copy(bytes + vertexStart, view.vertices.buffer, vertexBytes)
        Memory.copy(bytes + extraStart, view.extras.buffer, extraBytes)
    }

    Memory.copy(bytes + indexStart, view.indices.buffer, indexBytes)
}

// Builds the vertex streams of a deferred primitive from the decoded bytes of its ranges, the
// dependencies of the decode in the order of the file's ranges.
internal func decodeGeometry(context: *Streaming.DecodeContext, file: *const PrimitiveFile) fail
{
    var ranges: Array!{#type [..] const u8}
    ranges.reserve(context.dependencyCount())
    for index in context.dependencyCount()
    {
        ranges.add(context.dependency(index))
    }

    var head: StreamedGeometry
    var streams: GeometryStreams
    var indices: Array!{u32}
    scope
    {
        var primitive = try file.decodeRanges(ranges.toSlice(), context.cancellationFlag())
        ranges.clear()
        context.releaseSourceRanges()
        if context.isCancelled()
        {
            return
        }

        streams = GeometryStreams.build(ref primitive)
        head    = geometryHead(ref primitive, streams)
        indices = #move primitive.indices
    }

    encodeGeometry(ref context.output, head, streams.view(indices.toSlice()))
}

// Returns the streams the decode of a streamed primitive delivered in `data`, and their head.
internal func geometryOf(data: [..] const u8)->struct {head: StreamedGeometry, view: GeometryView} fail
{
    var result: #returntype
    if data.count < #sizeof(StreamedGeometry)
    {
        fail Errors.InvalidFormatError{"a streamed primitive delivered no geometry"}
    }

    Memory.copy(ref result.head, data.buffer, #sizeof(StreamedGeometry))
    let head = result.head
    if head.vertexCount > data.count / #sizeof(Vertex) or
       head.extraCount > data.count / #sizeof(f32) or
       head.indexCount > data.count / #sizeof(u32)
    {
        fail Errors.InvalidFormatError{"a streamed primitive delivered fewer vertex or index bytes than it declares"}
    }

    let vertexStart = aligned(#sizeof(StreamedGeometry))
    let extraStart  = aligned(vertexStart + head.vertexCount * #sizeof(Vertex))
    let indexStart  = aligned(extraStart + head.extraCount * #sizeof(f32))
    if indexStart + head.indexCount * #sizeof(u32) > data.count
    {
        fail Errors.InvalidFormatError{"a streamed primitive delivered less geometry than it declares"}
    }

    result.view.vertices    = Swag.makeSlice(cast([*] const Vertex, data.buffer + vertexStart), head.vertexCount)
    result.view.extras      = Swag.makeSlice(cast([*] const f32, data.buffer + extraStart), head.extraCount)
    result.view.indices     = Swag.makeSlice(cast([*] const u32, data.buffer + indexStart), head.indexCount)
    result.view.extraSets   = head.extraSets
    result.view.hasColors   = head.hasColors
    result.view.flatNormals = head.flatNormals
    return result
}

// Prepares one box per delivered vertex stream, in the same order as the cooked levels.
internal func deliveryDrawBounds(bytes: [..] const u8, input: Streaming.MeshBoundsInput)->Array!{WorldBox} fail
{
    var result: #returntype
    if input == .Cooked
    {
        let cooked = try cookedLevelsOf(bytes)
        result.reserve(cooked.parts.count)
        for part in cooked.parts
        {
            result.add((try geometryOf(part)).view.drawBounds())
        }
    }
    else
    {
        result.add((try geometryOf(bytes)).view.drawBounds())
    }

    return result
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
    // progresses. The default is 16 MiB.
    mtd setMeshUploadBudget(bytes: u64)
    {
        .meshUploadBudget = bytes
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
    // read. Zero draws the finest level of every primitive. The default is one pixel.
    mtd setMeshLevelError(pixels: f32)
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
    // The default is one texel. The pages of the virtual shadow maps are drawn again.
    mtd setMeshShadowLevelError(texels: f32)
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
                .meshStreaming.pageUploads.budget = 4 * 1024 * 1024
                if let scheduler = .streamScheduler
                {
                    .meshStreaming.pageUploads.shared = ref scheduler.stagingBudget
                }
            }

            .meshStreaming.untimed  = .fixedFrameSeconds > 0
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

    // Measures, for each streamed primitive a draw of the frame shows, the screen pixels one of
    // its local units covers at the nearest point of its box, and the share of the screen its
    // boxes cover across the outputs in the view batch.
    //
    // The draws whose clusters the GPU's cut of `cut` asks for are measured there instead
    // ([[GpuClusterCut]]).
    //
    // `measures` holds what [[measureDraws]] found for each of the `items`.
    mtd measureMeshDemand(world: *const RenderWorld, items: [..] const DrawItem, measures: [..] const DrawMeasure, viewProjection: Matrix4x4, eye: Vector3, pixels, weight: f32, cut: maybe *GpuCulling = null)
    {
        let streaming = .meshStreaming
        if not streaming
        {
            return
        }

        let planner = .instanceDemand.meshes ? streaming.planner : null
        // Charge refinement to the current frame. The cursor is an offset, never
        // a retained draw: a new camera always measures the current visible set.
        let slice = StreamingFrameBudget.start(cut != null and .streamScheduler != null and not .fixedFrameSeconds, .settings.resolution.targetMs)
        var first = 0_u64
        if cut and .streamScheduler and not .fixedFrameSeconds
        {
            first = cut.nextMeasure < items.count ? cut.nextMeasure : 0
            cut.nextMeasure = 0
        }

        var measured, full = false
        // A missing root is the entire request when the coarsest level exceeds
        // the error. Remember that decision only for this view. A collision
        // merely repeats the measure, and a smaller placement still tests its frustum.
        var roots: [256] u32
        for item, number in items where item.primitive < streaming.byPrimitive.count
        {
            let index = item.primitive < streaming.byPrimitive.count ? streaming.byPrimitive[item.primitive] : MeshStreaming.NotStreamed
            if index == MeshStreaming.NotStreamed
            {
                continue
            }

            let view = measures[number]
            if not view.seen
            {
                continue
            }

            let streamed = ref streaming.meshes[index]
            if planner and not streamed.seen and streaming.active.positions[index]
            {
                planner.cameraDemand.add({mesh: index})
            }

            streamed.coverage = Math.min(streamed.coverage + view.coverage * weight, 1)
            streamed.seen     = true

            // The GPU reports its page demand. A fallback reports its own
            // level, so a successful cut needs no matching classic detail.
            if cut and cut.demanding.contains(item.id())
            {
                continue
            }

            let dag = ref streamed.clusters
            if not streaming.hasClusters or dag.isEmpty()
            {
                streamed.scale = Math.max(streamed.scale, view.scale)
                continue
            }

            let needsRoot = not dag.isGroupResident(dag.root())
            let bucket = index & (roots.count - 1)
            if needsRoot and roots[bucket] == index + 1
            {
                continue
            }

            // Guarantee one cut even when the base pass alone used the slice.
            // Seen and coverage already request the base. Deferral alone is
            // no reason to request the full classic mesh as well.
            if not full and measured and not slice.hasRoom()
            {
                cut!.nextMeasure = number
                full = true
            }

            if full or number < first
            {
                continue
            }

            measured = true
            if not .measureMeshClusters(world, deref item, viewProjection, index, view.scale, eye, pixels)
            {
                streamed.scale = Math.max(streamed.scale, view.scale)
            }
            else if needsRoot
            {
                roots[bucket] = index + 1
            }
        }
    }

    // Fills `streamMeasures` with the [[screenMeasure]] of each of the `items`, on the workers when
    // there are many: a large scene draws hundreds of thousands of instances.
    mtd measureDraws(world: *const RenderWorld, items: [..] const DrawItem, viewProjection: Matrix4x4, eye: Vector3, pixels, screenArea: f32, feedback: maybe *const StreamingOcclusion)
        where ends .streamMeasures
    {
        const Batch = 4096_u64
        .streamMeasures.resize(items.count)
        let renderer = me
        let output   = .streamMeasures.toSlice()
        let depth    = cameraLodDepth(viewProjection)
        func measure(renderer: *const Renderer, world: *const RenderWorld, items: [..] const DrawItem, output: [..] DrawMeasure, eye: Vector3, depth: Vector4, pixels, screenArea: f32, feedback: maybe *const StreamingOcclusion)
        {
            for item, number in items
            {
                output[number] = renderer.screenMeasure(world, item.instance, item.primitive, eye, depth, pixels, screenArea, feedback)
            }
        }

        if items.count <= Batch
        {
            measure(renderer, world, items, output, eye, depth, pixels, screenArea, feedback)
            return
        }

        var view = DrawMeasureView{renderer, world, items, output, eye, depth, pixels, screenArea, feedback}
        parallel for |ref view| batch in (items.count + Batch - 1) / Batch
        {
            let first = batch * Batch
            let last  = Math.min(first + Batch, view.items.count)
            measure(view.renderer, view.world, view.items[first until last], view.output[first until last], view.eye, view.depth, view.pixels, view.screenArea, view.feedback)
        }
    }

    // Returns, for primitive `primitive` drawn by instance `instance`, the screen pixels one
    // local unit covers at the nearest point of its box and the share of the screen its box
    // covers, for a view where a unit at a distance of one covers `pixels`; not seen when it has
    // no box.
    mtd const screenMeasure(world: *const RenderWorld, instance, primitive: u32, eye: Vector3, depth: Vector4, pixels, screenArea: f32, feedback: maybe *const StreamingOcclusion = null)->DrawMeasure
    {
        var result: #returntype
        let transform = world.transforms[instance]
        var box       = world.boxes[instance]
        if not world.isDeformed(instance)
        {
            box = world.windBox(world.primitiveBoxes[primitive], instance).transformed(transform)
        }

        if box.isEmpty()
        {
            return result
        }

        if feedback and feedback.occludes(box)
        {
            return {hidden: true}
        }

        let radius   = box.extent.length()
        let distance = (box.center - eye).length()
        let nearest  = Math.max(lodDistance(box.center - eye, box.extent, depth), 0.0001)
        let span     = pixels * radius / Math.max(distance, radius)
        result.scale    = pixels * largestScale(transform) / nearest
        result.coverage = Math.min(Math.ConstF32.Pi * span * span / screenArea, 1)
        result.seen     = true
        return result
    }

    // Returns the entries of `meshLevels` that the camera's draw of primitive `primitive` by
    // instance `instance` shows, `NoLevel` for a primitive without levels: the level its
    // crossfade state holds ([[LevelFades]]), and the one it fades toward. Records the finest one
    // for the plan of the next frame.
    mtd cameraLevels(world: *const RenderWorld, instance, primitive: u32, advance = true)->LevelChoice
    {
        let gpu = ref .primitives[primitive]
        if not gpu.levelCount
        {
            return {level: NoLevel}
        }

        // Before the first measure, the finest resident level.
        let levels     = .meshLevels.toSlice()[gpu.levelFirst until gpu.levelFirst + gpu.levelCount]
        let scale      = .lodPixels > 0 ? .screenMeasure(world, instance, primitive, .lodEye, .lodDepth, .lodPixels, 1).scale : Swag.F32.Inf
        let key        = (cast(u64, instance) << 32) | primitive
        let generation = world.generations[instance]
        var result: LevelChoice
        if advance
        {
            result = .levelFades.advance(key, levels, gpu.levelResident, scale, .meshLevelError, generation)
            .noteDrawnLevel(primitive, result.next != NoLevel ? Math.min(result.level, result.next) : result.level)
        }
        else if let found = .levelFades.transitions.tryFind(key) where found.value.generation == generation and
                                                                       found.value.shown >= gpu.levelResident and
                                                                       found.value.target >= gpu.levelResident and
                                                                       found.value.shown < gpu.levelCount and
                                                                       found.value.target < gpu.levelCount
        {
            result = LevelFades.choiceOf(ref found.value)
        }
        else
        {
            result.level = coarsestWithin(levels, gpu.levelResident, scale, .meshLevelError)
        }

        let last = ref levels[gpu.levelCount - 1]
        if result.next == NoLevel and result.level + 1 == gpu.levelCount and last.distantCount and
           .meshLevelError > 0 and last.distantError * scale <= .meshLevelError
        {
            result.level += 1
        }

        result.level += gpu.levelFirst
        if result.next != NoLevel
        {
            result.next += gpu.levelFirst
        }

        return result
    }

    // Returns the entry of `meshLevels` a caster of primitive `primitive` by instance `instance`
    // draws in shadow view `view`, `NoLevel` for a primitive without levels, and how far it moves
    // away from the light: its level is chosen from the size of the view's texels at the caster,
    // with the rule of the camera and the error of [[Prism.Renderer.setMeshShadowLevelError]], and
    // switched rather than faded; the caster moves by the error of that level, in world units.
    mtd shadowLevel(world: *const RenderWorld, view: *const ShadowView, instance, primitive: u32)->struct {level: u32, offset: f32}
    {
        var result: #returntype
        result.level = NoLevel
        let gpu = ref .primitives[primitive]
        if not gpu.levelCount
        {
            return result
        }

        let measure = .shadowMeasure(world, view, instance, primitive)
        let levels  = .meshLevels.toSlice()[gpu.levelFirst until gpu.levelFirst + gpu.levelCount]
        let level   = coarsestWithin(levels, gpu.levelResident, measure.texels, .meshShadowError)
        result.level  = gpu.levelFirst + level
        result.offset = .casterOffsets ? levels[level].error * measure.worldScale : 0

        // The levels shadows ask for stream beside the camera's.
        if let streaming = .meshStreaming
        {
            if primitive < streaming.byPrimitive.count and streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed
            {
                let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
                streamed.noteCasterDemand(measure.texels, streaming.plans, view.paged)
            }
        }

        .noteDrawnLevel(primitive, level)
        return result
    }

    // Returns the texels of shadow view `view` one local unit of primitive `primitive` drawn by
    // instance `instance` covers at the point of its box nearest the light, and the largest
    // scale of the instance's transform. The size of a texel depends on the light and the caster,
    // and on the camera only through how near it comes to the view's receivers
    // ([[ShadowView.texelLimit]]), so the level a caster draws does not change as the camera turns.
    mtd const shadowMeasure(world: *const RenderWorld, view: *const ShadowView, instance, primitive: u32)->struct {texels: f32, worldScale: f32}
    {
        var result: #returntype
        let transform = world.transforms[instance]
        result.worldScale = largestScale(transform)
        var box = world.boxes[instance]
        if not world.isDeformed(instance)
        {
            box = world.windBox(world.primitiveBoxes[primitive], instance).transformed(transform)
        }

        if box.isEmpty()
        {
            return result
        }

        let texels = shadowTexels(view)
        let alongW = Vector3{texels.depth.x, texels.depth.y, texels.depth.z}
        let w      = Math.max(alongW.dot(box.center) + texels.depth.w - box.extent.length() * alongW.length(), 0.0001)
        result.texels = texels.pixels / w * result.worldScale
        return result
    }

    // Returns the texels of shadow view `view` a world unit covers where the clip w is one, at most
    // those the screen resolves at its receivers ([[ShadowView.texelLimit]]), and the
    // clip w of a world point `p` as `dot(p, depth.xyz) + depth.w`: one for an orthographic view.
    func shadowTexels(view: *const ShadowView)->struct {pixels: f32, depth: Vector4}
    {
        // With row vectors, clip x, y and w grow along the first, second and fourth columns.
        let m      = view.viewProjection.m
        let alongX = Vector3{m[0, 0], m[1, 0], m[2, 0]}.length()
        let alongY = Vector3{m[0, 1], m[1, 1], m[2, 1]}.length()
        let alongW = Vector3{m[0, 3], m[1, 3], m[2, 3]}
        let focal  = Math.max(alongX, alongY)

        // Perspective division adds -ndc * dw to the projected displacement.
        // The two image axes are orthogonal to depth and |ndc| <= sqrt(2)
        // inside a tile. The same bound reduces to focal for a cascade.
        var pixels = 0.5 * cast(f32, view.tile.size) * Math.sqrt(focal * focal + 2 * alongW.dot(alongW))
        if view.texelLimit > 0
        {
            pixels = Math.min(pixels, view.texelLimit)
        }

        if view.paged
        {
            pixels /= view.casterScale
        }

        return {pixels, {m[0, 3], m[1, 3], m[2, 3], m[3, 3]}}
    }

    // Records that a draw or a caster of the frame drew level `level` of primitive `primitive`.
    mtd noteDrawnLevel(primitive, level: u32)
    {
        if let streaming = .meshStreaming
        {
            if primitive < streaming.byPrimitive.count and streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed
            {
                let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
                streamed.drawn = Math.min(streamed.drawn, level)
            }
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

    // Releases the buffers of level entry `slot` and the storage entries made for them. A level
    // without bytes shares the buffers of another, the first cluster of its page, which owns them:
    // it only forgets them.
    mtd releaseLevel(slot: *GpuMeshLevel)
    {
        slot.visibility.release(.device)
        if slot.bytes
        {
            .device.destroyBuffer(slot.vertices)
            .device.destroyBuffer(slot.extras)
            .device.destroyBuffer(slot.indices)
            .meshLevelBytes -= slot.bytes
        }

        slot.distantCount = 0
        slot.vertices = {}
        slot.extras   = {}
        slot.indices  = {}
        slot.bytes    = 0
    }

    // Reports whether geometry no view asks for may leave to make room for others.
    mtd const isMeshMemoryTight()->bool => .meshAdmissionBytes() > .meshMemoryBudget - .meshMemoryBudget / 8

    // Returns resident geometry bytes, including scene uploads, streamed whole meshes and levels.
    mtd const meshResidentBytes()->u64
    {
        let whole = .meshStreaming ? .meshStreaming.wholeBytes : 0
        return .eagerMeshBytes + .meshLevelBytes + whole
    }

    // Counts the resident geometry and the space already promised to transfers.
    mtd const meshAdmissionBytes()->u64
    {
        let resident = .meshResidentBytes()
        if let streaming = .meshStreaming
        {
            return resident + streaming.reservedBytes + streaming.transfer.buffers.bytes + streaming.baseTransfer.buffers.bytes
        }

        return resident
    }

    // Page payload already counts in admission. The pool also commits memory for unused runs.
    mtd const meshCommittedBytes()->u64
    {
        return .meshAdmissionBytes() + (.clusterPages.totalCommittedBytes() - .clusterPages.payloadBytes)
    }

    mtd const clusterPoolLimit(allowance: u64)->u64
    {
        let other = .meshAdmissionBytes() - .clusterPages.payloadBytes
        return Math.min(allowance, .meshMemoryBudget - Math.min(.meshMemoryBudget, other))
    }

    mtd const meshUploadFits(bytes: u64, committed = false)->bool
    {
        let used = committed ? .meshCommittedBytes() : .meshAdmissionBytes()
        return used <= .meshMemoryBudget and bytes <= .meshMemoryBudget - used
    }

    // A transfer cancelled before submission still holds its allocation while the worker may use it.
    mtd collectRetiredMeshUploads(streaming: *MeshStreaming, device: *VulkanDevice)
    {
        var kept = 0_u64
        for upload in streaming.retiredUploads
        {
            if not device.streamDone(upload.sequence)
            {
                streaming.retiredUploads[kept] = upload
                kept += 1
                continue
            }

            if upload.page.chunk != ClusterPagePool.NoChunk
            {
                .clusterPages.release(.device, upload.page)
            }

            streaming.reservedBytes -= upload.bytes
            streaming.reservedWholeBytes -= upload.whole ? upload.bytes : 0
        }

        streaming.retiredUploads.resize(kept)
    }

    // Drops the resident levels of each primitive finer than the level its plan gives it, its
    // finest ones first: those the screen no longer needs (released), and those whose memory
    // the budget gives to levels more needed (evicted). The coarsest level is never dropped.
    mtd dropMeshLevels(streaming: *MeshStreaming)
    {
        for index in streaming.active.items
        {
            .dropMeshLevelsOf(streaming, ref streaming.meshes[index])
        }
    }

    mtd dropMeshLevelsOf(streaming: *MeshStreaming, streamed: *StreamedMesh)
    {
        if not streamed.levels.count or streamed.resident >= streamed.target
        {
            return
        }

        let gpu = ref .primitives[streamed.primitive]
        if gpu.levelCount != streamed.levels.count
        {
            return
        }

        if streamed.target == gpu.levelCount and .meshLevels[gpu.levelFirst + gpu.levelCount - 1].distantCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + gpu.levelCount])
        }

        for level in streamed.resident until streamed.target
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + level])
            if level < streamed.needed
            {
                streaming.released += 1
            }
            else
            {
                streaming.evicted += 1
            }
        }

        gpu.levelResident = streamed.target
        gpu.indexCount    = .meshLevels[gpu.levelFirst + streamed.target].indexCount
        streamed.resident = streamed.target
    }

    // Releases the classic levels of the primitive and withdraws it from the traced scene.
    // The packed pages have their own residency.
    mtd releaseLevels(primitive: u32, keepTraced = false)
        where ends .rayScene
    {
        if not keepTraced and .rayScene.uploaded and primitive < .rayScene.spans.count
        {
            .rayScene.withdraw(primitive)
        }

        let gpu = ref .primitives[primitive]
        if gpu.levelCount and .meshLevels[gpu.levelFirst + gpu.levelCount - 1].distantCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + gpu.levelCount])
        }

        for level in gpu.levelCount
        {
            .releaseLevel(ref .meshLevels[gpu.levelFirst + level])
        }

        gpu.levelCount    = 0
        gpu.levelResident = 0
        gpu.indexCount    = 0
    }

    // Room for the next operation, allowing one small upload with very small budgets.
    mtd const meshUploadRoom(spent: u64)->u64
    {
        let budget = .meshFrameUpload()
        return spent ? budget - Math.min(spent, budget) : Math.max(budget, MeshStreaming.MinUploadBytes)
    }

    // Bytes of geometry this frame writes. A slow frame writes more, within what the staging
    // memory of a few frames holds, or a scene that draws slowly would also load slowly.
    mtd const meshFrameUpload()->u64
    {
        let pace = .meshStreaming ? Math.min(.meshStreaming.pace, MeshStreaming.MaxUploadPace) : 1
        return cast(u64, cast(f64, .meshUploadBudget) * pace)
    }

    // What the cluster pages count as already written after `spent` bytes of levels. A level larger
    // than the budget fills several whole frames, and a large scene has one waiting at all times:
    // a quarter of each frame stays for the pages, which hold their staging memory until then.
    mtd const meshPageSpent(spent: u64)->u64
    {
        let budget = .meshFrameUpload()
        return Math.min(spent, budget - budget / 4)
    }

    // Writes a geometry now if it fits. A geometry larger than an empty frame's budget
    // can reserve the transfer slot, then uses whatever room subsequent frames leave it.
    mtd uploadMeshGeometry(streaming: *MeshStreaming, delivery: MeshDelivery, level: u32, view: GeometryView, spent: *u64, urgent = false)->GeometryBuffers fail
        where streaming keeps me
        where ends streaming
    {
        let mesh = ref streaming.meshes[delivery.mesh]
        if mesh.uploadSequence
        {
            let device = expect cast(*VulkanDevice, .device)
            if mesh.uploadRequest == delivery.request and mesh.uploadLevel == level
            {
                if not device.streamDone(mesh.uploadSequence)
                {
                    return {}
                }

                let buffers = mesh.uploadBuffers
                streaming.reservedBytes -= buffers.bytes
                streaming.reservedWholeBytes -= level == MeshStreaming.Whole ? buffers.bytes : 0
                mesh.uploadBuffers  = {}
                mesh.uploadSequence = 0
                mesh.uploadRequest  = {}
                return buffers
            }

            streaming.retireGeometry(mesh, mesh.uploadRequest)
        }

        let room = .meshUploadRoom(deref spent)
        if room < 4
        {
            return {}
        }

        // A delivery keeps its buffers if its priority changes while the upload is partial.
        var transfer = ref streaming.transfer
        if streaming.baseTransfer.matches(delivery.request, level) or
           (urgent and transfer.request.isValid() and not transfer.matches(delivery.request, level))
        {
            transfer = ref streaming.baseTransfer
        }

        let continuing = transfer.matches(delivery.request, level)
        let bytes      = view.byteCount()
        let partial    = continuing or bytes > room
        if partial and not continuing and
           (bytes <= .meshUploadRoom(0) or transfer.request.isValid())
        {
            return {}
        }

        var vulkan: maybe *VulkanDevice
        if .device is VulkanDevice as device where device.capturesTransfers()
        {
            if not device.canQueueStreamTransfer()
            {
                return {}
            }

            vulkan = device
            try keepStreamRead(device, ref streaming.loader, delivery.request)
        }

        var buffers: GeometryBuffers
        if not partial
        {
            var written = 0_u64
            defer
            {
                deref spent     += written
                streaming.bytes += written
            }

            buffers = try .createGeometry(view, written: ref written)
        }
        else
        {
            if not continuing
            {
                transfer.buffers = try .createGeometry(view, initialize: false)
                transfer.device  = .device
                transfer.request = delivery.request
                transfer.level   = level
            }

            if vulkan
            {
                transfer.sequence = vulkan.transferSequence()
            }

            catch transfer.write(view, room, spent, ref streaming.bytes) as error
            {
                if not transfer.progress and Gpu.isMemoryExhaustion(error)
                {
                    transfer.release()
                }

                fail error
            }
            if transfer.progress != transfer.buffers.bytes
            {
                return {}
            }

            buffers        = transfer.buffers
            deref transfer = {}
        }

        if vulkan
        {
            streaming.transferDevice = .device
            mesh.uploadBuffers       = buffers
            mesh.uploadRequest       = delivery.request
            mesh.uploadLevel         = level
            mesh.uploadSequence      = vulkan.transferSequence()
            streaming.reservedBytes += buffers.bytes
            streaming.reservedWholeBytes += level == MeshStreaming.Whole ? buffers.bytes : 0
            return {}
        }

        return buffers
    }

    // A level already filling its buffers spends no new bytes. If the budget shrinks, keep
    // the request for a later attempt and let its old buffers retire before spending their bytes.
    private mtd admitMeshRefinement(streaming: *MeshStreaming, mesh: *StreamedMesh, delivery: MeshDelivery, level: u32, bytes: u64)->bool
    {
        if streaming.transfer.matches(delivery.request, level) or
           streaming.baseTransfer.matches(delivery.request, level) or
           (mesh.uploadSequence and mesh.uploadRequest == delivery.request and mesh.uploadLevel == level)
        {
            if .meshUploadFits(0, committed: true)
            {
                return true
            }

            streaming.retireGeometry(mesh, delivery.request)
            return false
        }

        return .meshUploadFits(bytes, committed: true)
    }

    // Writes a ready level, a whole geometry, or the next levels of a cold cook. A partial
    // transfer keeps its request and only publishes complete levels, coarsest first.
    mtd writeDelivery(streaming: *MeshStreaming, delivery: MeshDelivery, spent: *u64, baseOnly: bool, urgent = false) fail
    {
        if .meshUploadRoom(deref spent) < 4
        {
            return
        }

        let streamed = ref streaming.meshes[delivery.mesh]
        if delivery.level != MeshStreaming.Whole
        {
            let slot     = ref streamed.levels[delivery.level]
            let data = streaming.loader.data(slot.request)
            let geometry = try geometryOf(data)
            if delivery.level < streamed.proxy and
               ((streaming.planner and delivery.level < streamed.target) or
                not .admitMeshRefinement(streaming, streamed, delivery, delivery.level, geometry.view.byteCount()))
            {
                return
            }

            var upload = geometry.view
            var deviation = 0_f32
            if streaming.prepareBounds and not streamed.clusters.isEmpty() and delivery.level + 1 == streamed.levels.count
            {
                let start = cast(u64, upload.indices.buffer) - cast(u64, data.buffer)
                let end = start + upload.indices.count * #sizeof(u32)
                if data.count > end + #sizeof(f32)
                {
                    Memory.copy(ref deviation, data.buffer + data.count - #sizeof(f32), #sizeof(f32))
                    upload.indices = Swag.makeSlice(upload.indices.buffer, (data.count - start - #sizeof(f32)) / #sizeof(u32))
                }
            }

            let buffers = try .uploadMeshGeometry(streaming, delivery, delivery.level, upload, spent, urgent)
            if buffers.vertices.isValid()
            {
                let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(slot.request) : null
                let profile = streaming.loader.readyProfile(slot.request, "Publish streamed mesh level")
                .publishMeshLevel(streamed, delivery.level, geometry.view, geometry.head, buffers, bounds, ref streaming.loader, slot.request)
                let gpu = ref .primitives[streamed.primitive]
                let base = ref .meshLevels[gpu.levelFirst + delivery.level]
                base.distantCount = cast(u32, upload.indices.count - geometry.view.indices.count)
                base.distantError = base.error + deviation
                if base.distantCount and gpu.levelCapacity > gpu.levelCount
                {
                    .meshLevels[gpu.levelFirst + gpu.levelCount] = GpuMeshLevel{vertices: base.vertices, extras: base.extras, indices: base.indices,
                        indexCount: base.distantCount, firstIndex: base.indexCount, error: base.distantError, drawBounds: base.drawBounds}
                }
                else
                {
                    base.distantCount = 0
                }
                profile.finish()
                streaming.forget(slot.request)
                slot.request = {}
                slot.ready   = false
            }

            return
        }

        let data = streaming.loader.data(streamed.request)
        if not streamed.cook.enabled
        {
            let geometry = try geometryOf(data)
            let buffers  = try .uploadMeshGeometry(streaming, delivery, MeshStreaming.Whole, geometry.view, spent, urgent)
            if not buffers.vertices.isValid()
            {
                return
            }

            .primitives[streamed.primitive].center = geometry.head.center
            if .imageStreaming and streamed.primitive < .imageStreaming.texelScales.count
            {
                .imageStreaming.texelScales[streamed.primitive] = geometry.head.texelScales
            }

            let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(delivery.request) : null
            let profile = streaming.loader.readyProfile(delivery.request, "Publish streamed mesh")
            .publishGeometry(streamed.primitive, geometry.view, buffers, bounds)
            profile.finish()
            if streamed.scatterAnchorQuads
            {
                let side = cast(u64, streamed.scatterAnchorQuads) + 1
                let samples = geometry.view.vertices[until side * side]
                streamed.scatterAnchorHeights.resize(samples.count)
                for vertex, index in samples
                {
                    streamed.scatterAnchorHeights[index] = vertex.position.y
                }
            }

            if streamed.proxyBound >= 0 and .rayScene.uploaded
            {
                .rayScene.stage(streamed.primitive, geometry.view, 0, streamed.proxyBound, ref streaming.loader, delivery.request)
            }

            streamed.wholeBytes  = buffers.bytes
            streaming.wholeBytes += buffers.bytes
            streamed.whole       = true
        }
        else
        {
            let cooked = try cookedLevelsOf(data)
            if streamed.cookedDelivery != delivery.request
            {
                // Keep the old level layout drawable while the replacement base is in flight.
                let base     = cast(u32, cooked.levels.count - 1)
                let geometry = try geometryOf(cooked.parts[0])
                let buffers  = try .uploadMeshGeometry(streaming, delivery, base, geometry.view, spent, urgent)
                if not buffers.vertices.isValid()
                {
                    return
                }

                var levels: Array!{StreamedMeshLevel}
                for part in cooked.levels.count
                {
                    let level = cooked.levels[cooked.levels.count - 1 - part]
                    levels.add(StreamedMeshLevel{error: level.error, indexCount: level.indexCount, bytes: level.bytes})
                }

                .releaseLevels(streamed.primitive, keepTraced: streamed.proxyBound >= 0)
                streamed.proxy          = proxyLevelOf(levels.toSlice(), streamed.proxyBound)
                streamed.traced         = false
                streamed.levelRevision  += 1
                streamed.levels         = #move levels
                streamed.recentLevels   = {}
                streamed.resident       = cast(u32, streamed.levels.count)
                streamed.cookedDelivery = delivery.request
                let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(delivery.request) : null
                let profile = streaming.loader.readyProfile(delivery.request, "Publish streamed mesh level")
                .publishMeshLevel(streamed, base, geometry.view, geometry.head, buffers, bounds, ref streaming.loader, delivery.request)
                profile.finish()
            }

            streamed.awaitingClusters = cooked.pagedPack and not streamed.packless
            let wanted = streaming.wantedLevel(streamed)
            for level in reversed(streamed.resident)
            {
                let part = cooked.levels.count - 1 - level
                if part >= cooked.parts.count or
                   (level < streamed.proxy and (baseOnly or .streamTrim != .None or streamed.awaitingClusters or level < wanted))
                {
                    break
                }

                if .meshUploadRoom(deref spent) < 4
                {
                    return
                }

                let geometry = try geometryOf(cooked.parts[part])
                if level < streamed.proxy and not .admitMeshRefinement(streaming, streamed, delivery, cast(u32, level), geometry.view.byteCount())
                {
                    break
                }

                var failure: Swag.Error
                let buffers = catch .uploadMeshGeometry(streaming, delivery, cast(u32, level), geometry.view, spent) into failure orelse GeometryBuffers{}
                if not failure.isEmpty()
                {
                    let error = unwrap failure.value()
                    if level < streamed.proxy and Gpu.isMemoryExhaustion(error)
                    {
                        break
                    }

                    fail error
                }

                if not buffers.vertices.isValid()
                {
                    return
                }

                let bounds = streaming.prepareBounds ? streaming.loader.meshDrawBounds(delivery.request, part) : null
                let profile = streaming.loader.readyProfile(delivery.request, "Publish streamed mesh level")
                .publishMeshLevel(streamed, cast(u32, level), geometry.view, geometry.head, buffers, bounds, ref streaming.loader, delivery.request)
                profile.finish()
            }
        }

        let publication = streaming.loader.publication(delivery.request)
        streamed.stage = .Resident
        streaming.forget(streamed.request)
        streamed.request = {}
        if streamed.cook.enabled and not streamed.packless
        {
            if publication.state() != .Unqueued
            {
                streaming.trackPublication(streamed, publication)
                discard streaming.followPublication(delivery.mesh)
            }
            else if not streamed.pack
            {
                streaming.keepCookedLevels(delivery.mesh)
            }
        }
    }

    mtd const meshUploadHeadroom()->u64
    {
        return .meshMemoryBudget - Math.min(.meshCommittedBytes(), .meshMemoryBudget)
    }

    mtd const meshDeviceHeadroom()->u64
    {
        if .device is VulkanDevice as device
        {
            return device.availableMemory()
        }

        let budget = .deviceMemory.localBudget()
        return budget - Math.min(.deviceMemory.localUsage(), budget)
    }

    // Let queued reads use the staging of a refused destination. The source or pack can replay
    // this load when device or mesh headroom grows. Eager cook input cannot be reopened here.
    mtd releaseBlockedMeshDelivery(streaming: *MeshStreaming, delivery: MeshDelivery, error: any)
    {
        let mesh = ref streaming.meshes[delivery.mesh]
        if mesh.uploadRetry or
           (delivery.level == MeshStreaming.Whole and (not mesh.file or mesh.eagerIndices)) or
           not streaming.loader.holdsStalledReadStaging(delivery.request)
        {
            return
        }

        var retry = MeshUploadRetry{delivery.mesh, delivery.level, .meshUploadHeadroom(), .meshDeviceHeadroom()}
        retry.heapMask = Gpu.allocationFailureHeaps(error) & ((1_u32 << .deviceMemory.heapCount) - 1)
        for heap, index in .deviceMemory.heaps[until .deviceMemory.heapCount] where retry.heapMask & (1_u32 << cast(u32, index))
        {
            retry.heapRoom[index] = meshHeapRoom(heap)
        }

        streaming.retryUploads.add(retry)
        mesh.uploadRetry = cast(u32, streaming.retryUploads.count)
        streaming.forget(delivery.request)
        if delivery.level == MeshStreaming.Whole
        {
            mesh.request = {}
        }
        else
        {
            let slot = ref mesh.levels[delivery.level]
            slot.request = {}
            slot.ready   = false
        }
    }

    private func meshHeapRoom(heap: Gpu.DeviceMemoryHeap)->u64 => heap.budget - Math.min(heap.budget, heap.usage)

    private mtd const hasMeshRetryRoom(retry: *const MeshUploadRetry, meshRoom, deviceRoom: u64)->bool
    {
        if retry.heapMask
        {
            for heap, index in .deviceMemory.heaps[until .deviceMemory.heapCount] where retry.heapMask & (1_u32 << cast(u32, index))
            {
                if meshHeapRoom(heap) > retry.heapRoom[index]
                {
                    return true
                }
            }

            // Measured room on another heap cannot satisfy this allocation.
            if .deviceMemory.measured
            {
                return false
            }
        }

        return meshRoom > retry.meshRoom or deviceRoom > retry.deviceRoom
    }

    mtd retryBlockedMeshUploads(streaming: *MeshStreaming)
    {
        if streaming.retryUploads.isEmpty()
        {
            return
        }

        // A release can make a read eligible during the previous batch. Let that read take
        // its place before a larger retry can consume the staging budget again.
        let loads = streaming.loader.stats()
        if loads.queued and not loads.reading and not loads.decoding
        {
            return
        }

        let meshRoom   = .meshUploadHeadroom()
        let deviceRoom = .meshDeviceHeadroom()
        for _ in Math.min(streaming.retryUploads.count, 16)
        {
            streaming.nextUploadRetry %= streaming.retryUploads.count
            let retry = ref streaming.retryUploads[streaming.nextUploadRetry]
            if not .hasMeshRetryRoom(retry, meshRoom, deviceRoom)
            {
                streaming.nextUploadRetry += 1
                continue
            }

            let meshIndex = retry.mesh
            let level     = retry.level
            streaming.clearUploadRetry(meshIndex)
            let mesh = ref streaming.meshes[meshIndex]
            if level == MeshStreaming.Whole and mesh.stage == .Whole and not mesh.request.isValid()
            {
                streaming.loadWhole(meshIndex, mesh.wholeCooking, retry: mesh.retriedRead)
            }
            else
            {
                streaming.updateLevels(meshIndex)
            }

            // One return to the loader leaves headroom for independent work and gives it a new sample.
            return
        }
    }

    // Eager geometry takes its share before the classic planner budgets the streamed levels.
    mtd const meshPlanBudget()->u64 => .meshMemoryBudget - Math.min(.meshMemoryBudget, .eagerMeshBytes)

    // Collects ready mesh deliveries and drops levels outside the current plan.
    #[Swag.Discardable]
    mtd prepareMeshUploads(streaming: *MeshStreaming, trim: bool)->bool
    {
        .retryBlockedMeshUploads(streaming)
        let memoryBudget = trim ? 0_u64 : .meshPlanBudget()
        if let planner = streaming.planner
        {
            return .prepareMeshPlan(streaming, planner, memoryBudget)
        }

        streaming.loader.batch(func|streaming, memoryBudget|()
        {
            streaming.delivered.clear()
            streaming.loader.pump(ref streaming.delivered)
            for request in streaming.delivered
            {
                streaming.deliver(request)
            }

            streaming.plan(memoryBudget)
            streaming.followDemand()
        })

        .dropMeshLevels(streaming)
        if let pack = streaming.takeIdleRetiredPack()
        {
            Memory.delete(pack)
        }

        return true
    }

    mtd const pendingMeshUpload(delivery: MeshDelivery)->bool
    {
        let streamed = ref (unwrap .meshStreaming).meshes[delivery.mesh]
        if delivery.level == MeshStreaming.Whole
        {
            return streamed.request == delivery.request
        }

        return delivery.level < streamed.levels.count and streamed.levels[delivery.level].request == delivery.request
    }
}
