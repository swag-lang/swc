#global internal

using Core, Core.Math, Core.Math.Geometry

impl Shading.CutView
{
    // Returns the record of `view` for the hierarchy of mesh `mesh`.
    func of(view: MeshClusterView, mesh: u32)->Shading.CutView
    {
        return {planes: planesOf(view.frustum), model: numbersOf(view.transform), depth: numbersOf(view.depth), eye: numbersOf(view.eye),
                pixels: view.pixels, scale: view.scale, error: view.error, mesh: mesh,
                flags: (view.shadow ? Shadow : 0) | (view.resident ? Resident : 0) | (view.adaptive ? Adaptive : 0)}
    }
}

// The indirect draws of one bucket in the cut buffer.
struct ClusterCutBucket
{
    using draws: Shading.CutBucket
    meshRecord:  u32      // Word of the arguments of its mesh task draw: a task workgroup per 32 draws.
    cameraInstances: bool     // Camera instances have no caster offset array.
    instanced:   bool     // Whether its draws take the same indices, from one command that counts them as its instances.
}

impl ClusterCutBucket
{
    // Words that each draw takes: its slot and its offset, after its arguments unless one command draws them all.
    mtd const entryWords()->u64 => .instanced ? (.cameraInstances ? 1 : 2) : GpuClusterCut.ArgumentWords + 2
}

// The cut of cluster hierarchies on the GPU for the frames of one view (std.prism.012): the rule
// of [[MeshClusterDag.cut]], [[MeshClusterDag.drawn]] and [[MeshClusterDag.demand]] for every
// instance and view of a frame in one compute pass, `shaders/clustercut.swg`, over the tables
// of [[ClusterCutTables]].
//
// The pass works on one queue of (view, group) entries shared by every view (std.prism.098): a
// setup resolves each view and queues its root, waves expand the queue level by level, then
// passes over the whole queue raise the values, remove what the resident cut cannot refine and
// list the clusters each cut draws. Each step is an indirect dispatch of one invocation per entry
// it works on, so a view of many groups spreads over as many workgroups as many views do
// ([[Shading.ClusterCutStep]]).
//
// Each frame slot has the views of its frame and the table of its buckets, written by the CPU in
// upload memory, and a cut buffer in device memory: the length of the drawn list, the length of
// the list of clusters the second phase of occlusion tests, and spare words,
// the indices of the wanted cut of each view, the demand of each cluster of every mesh when a
// resident view asks for clusters, the count of draws of each bucket, the arguments of the mesh
// task draw of each bucket (a task workgroup per 32 draws), the value of each group for
// each view then whether its resident cut refines it, the drawn list, a pair (view, cluster) per
// cluster a view without `Draw` draws, then the indexed indirect arguments and instance slots
// of each bucket. With occlusion, a bounded list of (view, cluster) pairs for the second
// phase follows the buckets. The header, the wanted indices and the demand are copied to a readback buffer of
// the slot, which the CPU reads once the slot's work completes ([[GpuClusterCut.feedback]]).
//
// With occlusion ([[ClusterOcclusion]]), the cut of a view that draws keeps for the first phase
// the clusters in view that were visible in the frame before, and lists clusters for the
// second phase ([[ClusterOcclusionPass]]) as room allows. A cluster with no room draws in the
// first phase. The second phase tests the listed clusters against
// the depth pyramid of the first and appends those it finds visible that the first phase did not
// draw to their bucket and to its second list, the buckets after the first ones. The visibility
// of each view lies in a buffer that persists across frames: the instance slot and mesh of the
// view and the stamp of the frame that wrote them, then one bit per cluster of the mesh. A view
// reads its bits only when that header names the same instance and mesh in the frame before, and
// keeps every cluster in view for the first phase otherwise: the history decides only how much
// the first phase draws, never what the frame shows.
//
// The traversal of a seeded camera view that draws also tests the
// reach of each group that asks to be refined against the depth (std.prism.135), so that a
// hidden hierarchy stops its descent at its first groups: the first phase leaves hidden the
// groups the frame before found hidden, from a bit per group after the bits of the clusters, and
// the second phase ([[recordOcclusion]]) tests them again against the pyramid, descends those that
// show and draws what they reach. A hidden group stays refined and draws nothing, so the cut
// outside its reach is the one a full traversal makes, and the frame shows the same pixels.
//
// Camera views keep their cluster cut even when groups are hidden. There is no need to
// traverse the hidden subtree to compare its triangle count with a classic level.
struct GpuClusterCut
{
    frames:    Array!{ClusterCutFrame}     // One per frame slot.
    buffer:    ClusterCutBuffer     // The cut buffer. The GPU alone reads and writes it, one frame after the other: the frame slots share it.
    current:   u32
    pipelines: [ClusterCutTables.ModeCount] PipelineHandle         // Those of the tables.
    constants: Shading.ClusterCutPush     // Of the current frame.

    demand:         Array!{MeshClusterDemand}     // Read back for the next streaming batch.
    demandView:     StreamingDemandView
    demandRevision: u64

    visibility:           BufferHandle     // The visibility of the views of the last frame that occluded.
    visibilityDescriptor: Descriptor
    visibilityCapacity:   u64             // Words.
    classicHistory:       BufferHandle     // One packed generation and classic level per camera draw.
    classicDescriptor:    Descriptor
    classicCapacity:      u64             // Words.
    classicStride:        u32             // Allocated words per slot. Zero after a view restart.
    classicActive:        bool            // Whether this frame reads and writes the history.
    stamp:                u32             // Of the last frame that occluded.
    frameCount:           u32             // Frames prepared, which stamp the groups their traversal visits.
    seeded:               bool            // Whether the current frame's instance culling seeds views ([[ClusterSeeding]]).
    levels:               u32             // Waves of the traversal of the current frame: the most levels of a hierarchy.
    resident:             bool            // Whether a view of the current frame asks for the resident cut.
    visited:              u32             // Groups the traversal of the last frame read back visited, over every view: the work of the cut.
    facingAway:           u32             // Clusters in view the normal cones of its views left out.
    widest:               u32             // The most workgroups a step of that frame dispatched.
    viewPasses:           u32             // Whether that frame finished its resident cuts with a workgroup per view.
    gates:                bool            // Whether the current frame gates seeded casters ([[ClusterSeeding.feedbackWords]]).
    hides:                bool            // Whether the traversal of the current frame tests the reach of groups against the depth.
    groupOcclusion:       bool = true     // Whether frames that occlude test the reach of groups against the depth; off only to measure what it saves.
    cameraGates:          bool = true     // Whether the camera's seeded views decide between their clusters and their classic level; off, they always draw their clusters, as a primitive without classic levels does.
}

// The camera of a frame as the cut reads it: where the eye is and how the camera projects, for the
// normal cones, its transform to clip, for the depth pyramid and the views the instance culling
// seeds, and how the views of the hierarchies measure their error ([[MeshClusterView]]).
struct ClusterCutCamera
{
    eye:            Vector3
    perspective:    bool
    direction:      Vector3       // Of view, for an orthographic projection.
    viewProjection: Matrix4x4     // For row vectors.
    lodEye:         Vector3       // Point the views measure distances from.
    pixels:         f32           // Pixels a unit at a distance of one covers.
    error:          f32           // Pixels the error of a drawn cluster may cover.
    hysteresis:     f32           // Fraction of the classic level's error tolerance reserved for coarsening.
}

// How the instance culling of a frame seeds the camera's views of the hierarchies, and those of the
// shadow views it culls on the GPU (std.prism.098): each instance it keeps of a primitive with a
// seeding appends a seed, its slot, primitive and view, and the cut builds the view of that
// instance itself, so the CPU queues no view per instance or caster.
struct ClusterSeeding
{
    primitives:      [..] const Shading.CutPrimitive = []     // One per primitive of the renderer; none without seeding.
    shadows:         [..] const Shading.CutShadow    = []     // One per shadow view whose casters it seeds, in the order of [[ShadowCulling.ordinals]].
    gates:           [..] const u32 = []                      // The gate record of each primitive whose casters it seeds ([[Shading.CutPrimitive.gates]]).
    feedbackWords:   u64                                      // Words of the feedback of the primitives whose casters it seeds ([[GpuClusterCut.FeedbackWords]]), after the wanted indices of the views.
    runs:            u64                                      // Words that count the room each such primitive reserved in its run of buckets of each seeded shadow view,
    cameraRuns:      u64                                      // then the room each primitive whose camera views are gated reserved in its runs, unmirrored and mirrored.
    seeds:           u64                                      // Seeds the instance culling may append: `gatedSeeds`, then one per instance slot that places each seeded primitive whose camera views are not gated.
    poolWords:       u64                                      // Words of the values of the camera's seeded views: `gatedPool`, then four per group of the hierarchy of each view of a primitive that is not gated.
    gatedSeeds:      u64                                      // Seeds of the gated views, the camera's and the casters': what earlier frames appended ([[GpuCulling.seedRoom]]), or one per instance slot that places each such primitive in its views.
    gatedPool:       u64                                      // Words of the values of the camera's gated views: what earlier frames asked for ([[GpuCulling.cameraPool]]), or four per group of the hierarchy of each.
    casterPoolWords: u64                                      // Words of the values of the seeded casters, from what earlier frames asked for ([[GpuCulling.casterPool]]).
    seedsFull:       u64                                      // What the gated seeds, the gated values and the casters' values would be with room for every instance slot of every seeded view:
    poolFull:        u64                                      // the measured rooms are shares of them, which hold as the views a frame seeds come and go.
    casterPoolFull:  u64
    tests:           u64     // Clusters those views may list for the second phase of occlusion: what earlier frames listed ([[GpuCulling.testRoom]]),
    testsFull:       u64     // and every cluster of every view.
    slots:           u64     // Instance slots of the world,
    slotWords:       u32     // and the words of the visibility of the seeded views of one slot.
    lateTestLimit:   u64 = 8 * 1024 * 1024     // Most words of the late tests ([[GpuClusterCut.lateTestLimit]]).
    visibilityLimit: u64 = Swag.U64.Max     // Most words of that visibility ([[GpuClusterCut.visibilityLimit]]): past them, the cut does not occlude.
    drawTable:       u32     // Buffer table entry of the draw records, where the views read their transforms.
    cullTable:       u32     // Buffer table entry of the culling flags, where the history reads the slot generation.
    classicStride:   u32     // At least the primitive offset plus one of each camera gate that switches levels.
}

// The primitives whose camera views the instance culling of a frame seeds ([[Renderer.refreshClusterSeeds]]),
// and the culling lists that count them as drawn. Each frame slot holds one, decided once its
// frame has drawn, for the frames after it: the residency it reads changes only while a frame
// streams, which no other job then does.
struct ClusterSeedSet
{
    seeds:      Array!{bool}     // Whether the instance culling seeds the views of each primitive.
    count:      u64              // Primitives it seeds.
    primitives: Array!{bool}     // `cullPrimitives` with the seeded primitives,
    meshes:     Array!{bool}     // `cullMeshes` with them,
    revision:   u64              // and the revision of the two lists, never one of `cullRevision`.
    source:     u64              // The `cullRevision` they were built from.
    built:      bool             // Whether the set was decided since its frame slot was created.
}

// How the cut of a frame splits its draws in two phases against the depth pyramid of the first
// ([[GpuClusterCut]]).
struct ClusterOcclusion
{
    occludes:       bool          // Whether the frame splits its draws.
    lateClassic:    bool          // Gated instances may reappear in the second G-buffer pass.
    history:        bool          // Whether the frame before occluded, in the same view.
    viewProjection: Matrix4x4     // The camera's transform to clip, for row vectors.
    width:          u32           // Pixels of the depth the pyramid reduces.
    height:         u32
    sampler:        u32     // Sampler table entry the pyramid is read with.
    buckets:        u32     // Buckets of the first lists; their second lists follow, then the buckets of the shadow views.
}

// The GPU buffer where a cut writes.
struct ClusterCutBuffer
{
    output:     BufferHandle
    descriptor: Descriptor
    capacity:   u64     // Words.
    tailWords:  u64     // Words the last frame kept after its cut ([[GpuClusterCut.reserveTail]]).
    spare:      u32     // Frames in a row that used less than half of a large buffer.
}

// The buffers of the cut of one frame slot.
struct ClusterCutFrame
{
    views:            BufferHandle
    viewsDescriptor:  Descriptor
    viewData:         [..] u32       = []     // The mapped views, then the bucket table.
    used:             u64     // Words of the cut buffer the cut of the current frame fills; the instances culled beside it follow ([[GpuClusterCut.reserveTail]]).
    readback:         BufferHandle
    readbackData:     [..] const u32 = []
    readbackCapacity: u64                               // Words.
    feedbackViews:    u32                               // Views of the last frame recorded in the slot.
    feedbackCasters:  u32                               // Words of the feedback of its seeded casters, after the wanted indices of the views.
    feedbackDemand:   u32                               // Words of the demand of that frame, after them.
    demandActivity:   u64                               // Changes when a streamed hierarchy is deactivated.
    demandRevision:   u64                               // Revision of the tables whose clusters that demand counts.
    demandView:       StreamingDemandView
    demandBatch:      u32                               // Camera batch that submitted this feedback.
    demandRead:       bool
    demandTicket:     SubmitTicket
    pending:          Array!{ClusterGateEntry}          // What that frame decides from its wanted indices.
    casters:          Array!{ClusterCasterFeedback}     // The gated primitives of that frame, casters then camera views, in the order of their feedback.
    casterPoolWords:  u64                               // The words of the value pool of the seeded casters of that frame,
    poolWords:        u64                               // of the value pool of the camera's seeded views,
    seedCapacity:     u64                               // and the seeds the instance culling of that frame could append,
    gatedPool:        u64                               // then the words of that pool and those seeds the gated views could take,
    gatedSeeds:       u64
    casterPoolFull:   u64     // then what the casters' pool and the gated ones would have been with room for every instance slot of every seeded view.
    poolFull:         u64
    seedsFull:        u64
    tests:            u64      // Clusters that frame could list for the second phase of occlusion,
    testsFull:        u64      // and those of every view.
    shadowPlan:       u64      // Plan of the shadow views that it drew, [[ShadowMaps.frame]].
    retainsShadows:   bool     // Whether some shadow views or pages of that frame were not drawn: its casters do not measure the rooms of a whole frame.
}

// A view of a frame that decides, once its wanted indices are read back, whether its instance
// keeps its classic level: its draw and the indices of the classic level within the same error.
struct ClusterGateEntry
{
    key:   ClusterGateKey
    limit: u64
    slot:       u32     // The instance slot of the draw,
    generation: u32     // and its generation then.
}

// What decides between the clusters and the classic level of a draw the CPU queues
// ([[GpuCulling.gate]]): the draw, and for a caster the stable key of its shadow view
// ([[ShadowView.key]]), zero for the camera. The key of a page of a virtual shadow map names its
// light, level and page, so that a decision follows the page whatever its index among the views.
struct ClusterGateKey
{
    draw: u64     // [[DrawItem.id]].
    view: u64
}

// What the last cuts read back of each draw decided. A decision goes with its instance, not with the slot that it leaves, and
// the ones that nothing asks for any more are dropped as the table grows.
struct ClusterGates
{
    items: HashTable!{ClusterGateKey, ClusterGate}
    frame: u64           // Feedbacks read, the age of the decisions.
    limit: u64 = 256     // Decisions held before the next sweep.
}

struct ClusterGate
{
    generation: u32      // Generation of the instance slot.
    draws:      bool     // Whether it draws its clusters.
    used:       u64      // [[ClusterGates.frame]] of its last use.
}

impl ClusterGates
{
    // Feedbacks a decision stays without a use.
    const MaxAge = 1024_u64

    // Returns whether the draw `item` of `world` draws its clusters in the view `view`: it does until a cut decides.
    mtd draws(world: *const RenderWorld, item: DrawItem, view: u64)->bool
    {
        let found = .items.tryFind({item.id(), view})
        if not found or found.value.generation != world.generations[item.instance]
        {
            return true
        }

        found.value.used = .frame
        return found.value.draws
    }

    // Keeps the decision of a cut, unless its instance left since.
    mtd keep(world: *const RenderWorld, entry: ClusterGateEntry, draws: bool)
        where ends .items
    {
        if entry.slot < world.slotCount() and world.generations[entry.slot] == entry.generation
        {
            .items.add(entry.key, {entry.generation, draws, .frame})
        }
    }

    // Ends a feedback, and drops the decisions out of use when the table has doubled.
    mtd endFeedback()
        where ends .items
    {
        .frame += 1
        if .items.count <= .limit
        {
            return
        }

        var old: Array!{ClusterGateKey}
        for key, gate in .items where .frame - gate.used > MaxAge
        {
            old.add(key)
        }

        for key in old
        {
            .items.remove(key)
        }

        .limit = Math.max(.items.count * 2, 256)
    }

    mtd clear()
        where ends .items
    {
        .items.clear()
        .limit = 256
    }
}

// A gated primitive of a frame, as its feedback is read back: the primitive, the room of each of
// its cluster buckets in a view that frame gave it, and whether its feedback is that of its camera
// views rather than of its casters.
struct ClusterCasterFeedback
{
    primitive: u32
    room:      u32
    camera:    bool
    stamp:     u64
    resident:  u32
    paged:     bool
}

// A primitive whose casters the cut of a frame seeds in its shadow views
// ([[Renderer.prepareClusterDraws]]).
struct ClusterSeedCaster
{
    mesh:         u32
    primitive:    u32
    pipeline:     u32     // Its paged shadow pipeline, which draws its clusters,
    classic:      u32     // and its shadow pipeline, which draws its classic levels.
    slots:        u64     // Instance slots that place it.
    room:         u32     // Draws its clusters may take across the buckets of a view.
    classicFirst: u32     // Its first bucket in the classic run of a view.
    run:          u32     // First caster of the shared paged depth run.
    drawRoom:     u32     // Combined capacity at that first caster, zero elsewhere.
}

// Pipelines for a primitive's camera passes.
struct CameraPipelines
{
    depth:      u32 = PipelineCache.Missing
    shading:    u32 = PipelineCache.Missing
    gbuffer:    u32 = PipelineCache.Missing
    visibility: u32 = PipelineCache.Missing
    resolve:    u32 = PipelineCache.Missing     // The resolve of the visibility buffer that shades it instead of the forward pass.
    awaited:    u32 = PipelineCache.Missing     // That resolve, in a frame that does not draw into the visibility buffer yet as well.
}

// A seeded primitive whose camera views decide in the frame between its clusters and its classic
// level ([[Renderer.cameraGateOf]]): the instance slots that place it unmirrored and mirrored, the
// pipelines that draw its classic levels for each, and the draws each of its cluster buckets holds
// for those views.
struct ClusterCameraGate
{
    primitive: u32
    ready:     bool
    slots:     [2] u64
    pipelines: [2] CameraPipelines
    room:      u64
}

#assert(#sizeof(Shading.ClusterCutPush) == 31 * 4)
#assert(#sizeof(Shading.ClusterMesh) == ClusterCutTables.MeshWords * 4 and
        #sizeof(Shading.ClusterGroup) == ClusterCutTables.GroupWords * 4 and
        #sizeof(Shading.Cluster) == ClusterCutTables.ClusterWords * 4)

impl GpuClusterCut
{
    // Words of the cut buffer before the wanted indices of each view.
    const HeaderWords = cast(u32, #sizeof(Shading.CutHeader) / #sizeof(u32))

    // Words of the indexed indirect arguments of one draw.
    const ArgumentWords = 5_u32

    // Words of the arguments of a mesh task draw.
    const MeshTaskWords = 3_u32

    // Words of the visibility of a view before its bits: instance slot, mesh and stamp.
    const VisibilityHeader = 3_u64

    // A late test holds a view and a cluster. This optional list leaves space for the parts of the cut
    // that have to fit in the same binding.
    const LateTestWords = 2_u64

    // Late tests of a frame before one counted them.
    const StartTests = 65536_u64

    // Returns the most words of the late tests: a part of the memory of the device, and 32 MiB at least.
    func lateTestLimit(memory: DeviceMemory)->u64 => memory.share(32 * 1024 * 1024, GatedPoolShare) / #sizeof(u32)

    private func fittingLateTests(requested, base, limitWords: u64, budget = Swag.U64.Max)->u64
    {
        let room = limitWords - Math.min(base, limitWords)
        return Math.min(requested, Math.min(room, budget) / LateTestWords)
    }

    const GroupSize = 64_u32

    // Both dimensions fit the Vulkan minimum. The shader checks the tail.
    private func dispatchEntries(commands: *CommandList, entries: u32)
    {
        const Row = 65535_u32
        let groups = (entries + GroupSize - 1) / GroupSize
        commands.dispatch(Math.min(groups, Row), (groups + Row - 1) / Row)
    }

    // Words of a view per group of its hierarchy: the value, whether the resident cut refines it,
    // the stamp of the frame that visited it, and its place in the visited list.
    const ViewGroupWords = 4_u64

    // Parts of the memory of the device that one pool of gated values takes at most.
    const GatedPoolShare = 128_u64

    // Parts of the memory of the device that the visibility of the views takes at most.
    const VisibilityShare = 16_u64

    // Returns the most words of the visibility of the views. It holds the clusters of the largest
    // seeded mesh for every instance slot of the world: a world of millions of slots would take
    // gigabytes, for a history that only saves the draws of hidden clusters.
    func visibilityLimit(memory: DeviceMemory)->u64
        => memory.heapCount ? memory.localSize() / VisibilityShare / #sizeof(u32) : Swag.U64.Max

    // Reports whether `queued` words of the views the CPU queues, and `slotWords` words of each of
    // `slots` instance slots, hold in `limit` words.
    func visibilityFits(queued, slots: u64, slotWords: u32, limit: u64)->bool
        => queued <= limit and (not slotWords or slots <= (limit - queued) / slotWords)

    // A view needs its header and separate bitsets for clusters and groups.
    func keepsHistory(offset, clusters, groups, stride: u32)->bool
        => cast(u64, offset) + VisibilityHeader + (cast(u64, clusters) + 31) / 32 + (cast(u64, groups) + 31) / 32 <= stride

    // Returns the most words of a pool of gated values: the camera's or the casters'. A view that
    // finds no room there draws its classic level, while a buffer that holds every group of every
    // instance of a forest would not fit in the memory of the device.
    func gatedPoolLimit(memory: DeviceMemory)->u64
        => memory.heapCount ? memory.share(4 * 1024 * 1024, GatedPoolShare) / #sizeof(u32) : Swag.U64.Max

    // Returns the most seeds of the gated views: their resolved records take twice the room of a pool
    // of gated values. An instance that finds no seed draws its classic level, while a record for
    // every instance of a forest in every view would take gigabytes before a frame measures them.
    func gatedSeedLimit(memory: DeviceMemory)->u64
        => memory.heapCount ? gatedPoolLimit(memory) * 2 / ResolvedWords : Swag.U64.Max

    // Returns the words of the cut buffer that a view the CPU queues takes: the values of its
    // groups, their places in the queue, its resolved record, and its clusters in a bucket.
    func queuedViewWords(groups, clusters: u64)->u64
        => groups * (ViewGroupWords + 2) + ResolvedWords + clusters * (ArgumentWords + 2)

    // Header words of the cut buffer that count the groups the traversal of every view visited,
    // the clusters in view their normal cones left out, the most workgroups a step dispatched,
    // and the frames whose resident cuts needed a workgroup per view.
    const VisitedWord = #offsetof(Shading.CutHeader.visited) / #sizeof(u32)
    const TestedWord  = #offsetof(Shading.CutHeader.tested) / #sizeof(u32)
    const AwayWord    = #offsetof(Shading.CutHeader.faced) / #sizeof(u32)
    const WidestWord  = #offsetof(Shading.CutHeader.widest) / #sizeof(u32)
    const PassesWord  = #offsetof(Shading.CutHeader.converged) / #sizeof(u32)

    // Header words that count the words of the value pool the seeded casters asked for, the seeds
    // the instance culling appended for gated views and the words of the value pool the camera's
    // gated views asked for, room or not, and the views that fell back to a classic level when no
    // seed was available. The high bit records whether any such view cast shadows.
    const CasterPoolWord = #offsetof(Shading.CutHeader.casterPool) / #sizeof(u32)
    const SeedsWord      = #offsetof(Shading.CutHeader.gatedSeeds) / #sizeof(u32)
    const CameraPoolWord = #offsetof(Shading.CutHeader.gatedPool) / #sizeof(u32)
    const UnseededWord   = #offsetof(Shading.CutHeader.unseeded) / #sizeof(u32)
    const ShadowFallback = 0x8000_0000_u32

    // Header words that count the groups left hidden at the end of the frame, whose descent the
    // traversal skipped, and the groups the first phase left hidden that the second descended.
    const HiddenWord  = #offsetof(Shading.CutHeader.hiddenGroups) / #sizeof(u32)
    const RevivedWord = #offsetof(Shading.CutHeader.revivedGroups) / #sizeof(u32)

    // Gated camera views that left groups hidden.
    const HiddenViewsWord = #offsetof(Shading.CutWork.decided) / #sizeof(u32)

    // Words of the work block before the seeds: the counters of the queue, of the seeds and values
    // the gated views asked for, and the arguments of the indirect dispatches of the steps (see
    // `shaders/clustercut.swg`), then the words of a seed: its slot, primitive and view.
    const SeedHeader = #sizeof(Shading.CutWork) / #sizeof(u32)
    const SeedWords  = #sizeof(Shading.CutSeed) / #sizeof(u32)

    // Words of the work block where the arguments of the indirect dispatches start: of the setup,
    // of a wave, of a dispatch over the whole queue, of a residency pass, of a workgroup per
    // view, and of the late cluster tests.
    const SetupArgs    = #offsetof(Shading.CutWork.setup) / #sizeof(u32)
    const WaveArgs     = #offsetof(Shading.CutWork.wave) / #sizeof(u32)
    const QueueArgs    = #offsetof(Shading.CutWork.whole) / #sizeof(u32)
    const PassArgs     = #offsetof(Shading.CutWork.residency) / #sizeof(u32)
    const ConvergeArgs = #offsetof(Shading.CutWork.converge) / #sizeof(u32)
    const LateTestArgs = #offsetof(Shading.CutWork.lateTests) / #sizeof(u32)

    // Marks a step of one workgroup.
    const OneGroup = Swag.U64.Max

    // Residency passes over the whole queue before the cuts that still remove a group finish with a
    // workgroup per view.
    const ResidencyPasses = 3_u32

    // Words of the record of a view the setup resolves: that of [[Shading.CutView]], then the
    // length of its list of visited groups, its visibility, whether it is valid, then for a seeded
    // caster its gate record, its limit, its wanted indices, the clusters its resident cut draws,
    // its shadow view, its classic level, texels, choice, hidden flag and cone.
    const ResolvedWords = cast(u64, Shading.ResolvedWords)

    // Words of the feedback of a gated primitive.
    const FeedbackWords = #sizeof(Shading.CutFeedback) / #sizeof(u32)

    // Bits every stamp of a visit carries, which no value or index of the cut buffer does.
    const StampBits = 0xC000_0000_u32

    // Returns the readback of the last frame recorded in slot `slot`, whose work is complete: the
    // header, the wanted indices of each of its views, the feedback of the primitives whose casters
    // it seeded ([[GpuClusterCut.FeedbackWords]]), then the demand of each cluster of every mesh of the tables, when a view asked for clusters:
    // zero for a cluster no view needs, the largest value of its group across the views that need
    // it otherwise, as the bits of an `f32`.
    mtd feedback(device: IDevice, slot: u32)->[..] const u32 fail
    {
        if slot >= .frames.count or not (.frames[slot].feedbackViews or .frames[slot].feedbackCasters or .frames[slot].feedbackDemand)
        {
            return []
        }

        let frame = ref .frames[slot]
        let words = cast(u64, HeaderWords) + frame.feedbackViews + frame.feedbackCasters + frame.feedbackDemand
        try device.invalidateBuffer(frame.readback, 0, words * #sizeof(u32))
        return frame.readbackData[0 until words]
    }

    // Writes `views` and the buckets `buckets` into the frame slot `slot`, whose work is complete,
    // places the values of their groups, the drawn list and the draws of each bucket in its cut
    // buffer, and sets the constants of the dispatch. A bucket gives its capacity; the call fills
    // the rest.
    //
    // With `occlusion.occludes`, the first `occlusion.buckets` buckets are those of the first
    // lists, then as many for their second lists, in the same order, then those of the shadow
    // views, which do not occlude.
    //
    // Each bucket holds, after the instance slot of each draw, the distance its caster moves away
    // from the light, which the shadow views read ([[ShadowClusterBucket]]).
    //
    // With `seeding`, the instance culling of the frame appends seeds to the cut buffer before the
    // cut ([[ClusterSeeding]]): the cut then resolves a view per seed after the views, and the
    // seeded views draw into the buckets their primitive and shadow view name. `camera` is the
    // frame's.
    mtd prepare(device: IDevice, tables: *ClusterCutTables, slot: u32, views: [..] const Shading.CutView, buckets: [..] ClusterCutBucket, occlusion: ClusterOcclusion = {}, seeding: ClusterSeeding = {}, camera: ClusterCutCamera = {}) fail
    {
        let limit = GpuCullBuffer.wordLimit(device)
        for required in [seeding.feedbackWords, seeding.runs, seeding.cameraRuns, seeding.seeds, seeding.poolWords, seeding.casterPoolWords] where required > limit
        {
            fail Errors.OverflowError{"the seeded cluster cut exceeds the storage binding"}
        }

        // The views, the bucket table, the visibility of each view, the camera, the seeding of each
        // primitive, then the seeded shadow views.
        let seeds       = seeding.primitives.count != 0
        let viewWords   = views.count * (#sizeof(Shading.CutView) / #sizeof(u32))
        let tableWords  = viewWords + buckets.count * (#sizeof(Shading.CutBucket) / #sizeof(u32))
        let frameWords  = tableWords + views.count
        let seedTable   = frameWords + #sizeof(Shading.CutFrame) / #sizeof(u32)
        let shadowTable = seedTable + seeding.primitives.count * (#sizeof(Shading.CutPrimitive) / #sizeof(u32))
        let gateTable   = shadowTable + seeding.shadows.count * (#sizeof(Shading.CutShadow) / #sizeof(u32))
        let inputWords  = gateTable + seeding.gates.count
        let inputCapacity = try GpuCullBuffer.grownWords(inputWords, limit)

        // The demand of the clusters of every mesh follows the wanted indices, when a view asks
        // for clusters, then the counts of the buckets and the arguments of their mesh task
        // draws; the reset zeroes them all.
        var asks = seeds
        for view in views where (view.flags & Shading.CutView.Resident) and not (view.flags & Shading.CutView.Measure)
        {
            asks = true
            break
        }

        var demands = 0_u64
        var bases: Array!{u32}
        if asks
        {
            for mesh in tables.meshes
            {
                bases.add(cast(u32, demands))
                demands += mesh.clusterCount
            }
        }

        // The wanted indices of each view, then the feedback of the seeded casters, then the
        // demand, the bucket counts, their mesh task arguments, the room the seeded casters
        // reserved in each run, and the command of each instanced bucket, which the reset zeroes.
        let gated    = cast(u64, HeaderWords) + views.count
        let wanted   = gated + seeding.feedbackWords
        let counts   = wanted + demands
        let meshes   = counts + buckets.count
        let runs     = meshes + buckets.count * MeshTaskWords
        let shared   = runs + seeding.runs + seeding.cameraRuns
        var commons  = 0_u64
        for bucket in buckets where bucket.instanced
        {
            commons += ArgumentWords
        }

        let values   = shared + commons
        var groups   = 0_u64
        var pairs    = 0_u64
        var tests    = 0_u64
        var seedBits = 0_u64
        var resident = seeds
        for view in views
        {
            let mesh = tables.meshes[view.mesh]
            groups += mesh.groupCount
            if not (view.flags & (Shading.CutView.Draw | Shading.CutView.Measure))
            {
                pairs += mesh.clusterCount
            }

            if occlusion.occludes and (view.flags & Shading.CutView.Draw) and not (view.flags & Shading.CutView.Shadow)
            {
                let count = cast(u64, mesh.clusterCount)
                seedBits += VisibilityHeader + (count + 31) / 32
                tests    += count
            }

            resident = resident or (view.flags & Shading.CutView.Resident) != 0
        }

        // The work block, its seeds and the values of the seeded views follow those of the views,
        // which the reset zeroes; the traversal reads no value of a seeded view it has not
        // written. Then the record of each view the setup resolves, and the queue, which holds
        // every group of every view once, and when the traversal hides groups, every group of the
        // camera's seeded views a second time, for those the second phase descends again.
        let resetWords = values + groups * ViewGroupWords
        let seedBase   = resetWords
        let pool       = seedBase + SeedHeader + seeding.seeds * SeedWords
        let casterPool = pool + seeding.poolWords
        let resolved   = casterPool + seeding.casterPoolWords
        let queue      = resolved + (views.count + seeding.seeds) * ResolvedWords
        let baseQueue = groups + (seeding.poolWords + seeding.casterPoolWords) / ViewGroupWords
        let secondFirst = occlusion.occludes ? cast(u64, occlusion.buckets) : 0
        let secondEnd   = secondFirst * 2
        var firstWords  = 0_u64
        var secondWords = 0_u64
        for bucket, index in buckets
        {
            let entries = bucket.capacity * bucket.entryWords()
            if index >= secondFirst and index < secondEnd
            {
                secondWords += entries
            }
            else
            {
                firstWords += entries
            }
        }

        // The second phase may be omitted without dropping any draw. Keep the
        // second buckets' table entries so the shadow bucket indices stay valid.
        let mandatory = queue + baseQueue * 2 + pairs * 2 + firstWords
        // Instance visibility can still reject whole subtrees when per-cluster history
        // does not fit. Keep the CPU views and omit the seeded bitsets and their queues.
        let room = Math.min(limit, seeding.visibilityLimit)
        var stride = seeding.slotWords
        if seeds and occlusion.lateClassic and not visibilityFits(seedBits, seeding.slots, stride, room)
        {
            stride = 0
        }

        let revisits = seeds and stride and .groupOcclusion ? seeding.poolWords / ViewGroupWords : 0
        let extra = revisits * 2 + secondWords
        let fits = visibilityFits(seedBits, seeding.slots, stride, room)
        let occludes  = occlusion.occludes and fits and extra <= limit - Math.min(mandatory, limit)
        let hides          = occludes and seeds and stride and .groupOcclusion
        let queueSize      = baseQueue + (occludes ? revisits : 0)
        let listBase       = queue + queueSize * 2
        let testBase       = mandatory + (occludes ? extra : 0)
        tests = occludes ? fittingLateTests(Math.min(tests, seeding.lateTestLimit) + (stride ? Math.min(seeding.tests, seeding.lateTestLimit) : 0), testBase, limit, seeding.lateTestLimit) : 0
        let words = testBase + tests * LateTestWords
        let outputCapacity = try GpuCullBuffer.grownWords(words, limit)
        if occludes
        {
            try .reserveVisibility(device, seedBits + seeding.slots * stride, room)
            .stamp += occlusion.history ? 1 : 2
        }

        .classicActive = false
        if seeding.seeds and camera.hysteresis > 0 and seeding.classicStride and seeding.slots
        {
            .classicActive = try .reserveClassicHistory(device, seeding.slots, seeding.classicStride, limit)
        }

        if .frames.count <= slot
        {
            .frames.resize(slot + 1)
        }

        let frame = ref .frames[slot]
        if frame.viewData.count < inputWords
        {
            frame.releaseViews(device)
            frame.views = try device.createBuffer(BufferDesc{size: inputCapacity * #sizeof(u32), usage: .Storage, memory: .Upload}, [])
            frame.viewsDescriptor = try device.createBufferDescriptor(frame.views, 0, 0)
            var bytes = try device.mapBuffer(frame.views)
            frame.viewData = Swag.makeSlice(cast([*] u32, bytes.buffer), inputCapacity)
        }

        var refine     = values
        var visibility = 0_u64
        let records = Swag.makeSlice(cast([*] Shading.CutView, frame.viewData.buffer), views.count)
        for view, index in views
        {
            let mesh = tables.meshes[view.mesh]
            records[index]        = view
            records[index].values = cast(u32, refine)
            records[index].demand = Shading.CutNone
            if demands and (view.flags & Shading.CutView.Resident) and not (view.flags & Shading.CutView.Measure)
            {
                records[index].demand = cast(u32, wanted + bases[view.mesh])
            }

            refine += cast(u64, mesh.groupCount) * ViewGroupWords
            if occludes and (view.flags & Shading.CutView.Draw) and not (view.flags & Shading.CutView.Shadow)
            {
                frame.viewData[tableWords + index] = cast(u32, visibility)
                visibility += VisibilityHeader + (cast(u64, mesh.clusterCount) + 31) / 32
            }
            else if occludes
            {
                frame.viewData[tableWords + index] = 0
            }
        }

        let table = Swag.makeSlice(cast([*] Shading.CutBucket, frame.viewData.buffer + viewWords), buckets.count)
        var commands = listBase + pairs * 2
        var common   = shared
        for ref bucket, index in buckets
        {
            let capacity = not occludes and index >= secondFirst and index < secondEnd ? 0_u64 : bucket.capacity
            bucket.count          = cast(u32, counts + index)
            bucket.meshRecord     = cast(u32, meshes + index * MeshTaskWords)
            bucket.commands       = cast(u32, commands)
            bucket.slots          = cast(u32, commands + capacity * ArgumentWords)
            if bucket.instanced
            {
                bucket.commands = cast(u32, common)
                bucket.count    = cast(u32, common + 1)
                bucket.slots    = cast(u32, commands)
                common          += ArgumentWords
            }

            commands              += capacity * bucket.entryWords()
            table[index]          = bucket.draws
            table[index].capacity = cast(u32, capacity)
        }

        // The camera, then the seeding of each primitive with the demand of its mesh.
        deref cast(*Shading.CutFrame, frame.viewData.buffer + frameWords) = {
            eye: numbersOf(camera.eye),
            isPerspective: camera.perspective ? 1 : 0,
            direction: numbersOf(camera.direction),
            toClip: numbersOf(camera.viewProjection),
            lodEye: numbersOf(camera.lodEye),
            pixels: camera.pixels,
            error: camera.error,
            pool: cast(u32, pool),
            poolWords: cast(u32, seeding.poolWords),
            seedBits: cast(u32, seedBits),
            seedSlot: stride,
            lateClassic: occludes and occlusion.lateClassic ? occlusion.buckets : 0,
            shadows: cast(u32, shadowTable),
            resolved: cast(u32, resolved),
            queue: cast(u32, queue),
            queueSize: cast(u32, queueSize),
            casterPool: cast(u32, casterPool),
            casterWords: cast(u32, seeding.casterPoolWords),
            cameraRuns: cast(u32, runs + seeding.runs),
            primitives: cast(u32, seedTable),
            buckets: cast(u32, viewWords),
            gatedSeeds: cast(u32, seeding.gatedSeeds),
            gatedPool: cast(u32, seeding.gatedPool),
            cosine: clusterLodDepth(camera.viewProjection).w,
            classicHistory: .classicDescriptor.index,
            classicStride: .classicActive ? .classicStride : 0,
            cullTable: seeding.cullTable,
            hysteresis: camera.hysteresis}

        let seeded = Swag.makeSlice(cast([*] Shading.CutPrimitive, frame.viewData.buffer + seedTable), seeding.primitives.count)
        let gates  = frame.viewData[gateTable until inputWords]
        for word, index in seeding.gates
        {
            gates[index] = word
        }

        // A gate record names its feedback among the feedback words; the cut writes it in the
        // cut buffer. The values come from `seeding`: reading the mapped upload memory back is slow.
        for primitive, index in seeding.primitives
        {
            seeded[index] = primitive
            if primitive.mesh != Shading.CutNone
            {
                seeded[index].demand = cast(u32, wanted + bases[primitive.mesh])
                let mesh = tables.meshes[primitive.mesh]
                if not keepsHistory(primitive.visibility, mesh.clusterCount, mesh.groupCount, stride)
                {
                    seeded[index].visibility = Shading.CutNone
                }
            }

            for gate, kind in primitive.gates where gate != Shading.CutNone
            {
                seeded[index].gates[kind] = cast(u32, gateTable + gate)
                let source = cast(*const Shading.CutGate, ref seeding.gates[gate])
                cast(*Shading.CutGate, ref gates[gate]).feedback = source.feedback + cast(u32, gated)
            }
        }

        let shadows = Swag.makeSlice(cast([*] Shading.CutShadow, frame.viewData.buffer + shadowTable), seeding.shadows.count)
        for shadow, index in seeding.shadows
        {
            shadows[index]      = shadow
            shadows[index].runs = shadow.runs + cast(u32, runs)
        }

        // A buffer created anew holds no stamp of this frame only once its values are zeroed.
        // A large buffer that the frames stopped filling, as after the load of a scene, gives its
        // memory back to the streamed geometry.
        var fresh = false
        if .buffer.isSpare(words)
        {
            .buffer.release(device)
        }

        .buffer.tailWords = 0
        if .buffer.capacity < words
        {
            .buffer.release(device)
            .buffer.output     = try device.createBuffer(BufferDesc{size: outputCapacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            .buffer.descriptor = try device.createBufferDescriptor(.buffer.output, 0, 0)
            .buffer.capacity   = outputCapacity
            fresh                  = true
        }

        if frame.readbackCapacity < counts
        {
            frame.releaseReadback(device)
            let capacity = Math.max(counts + counts / 2, 256)
            frame.readback = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .CopyDest, memory: .Readback}, [])
            let bytes = try device.mapBuffer(frame.readback)
            frame.readbackData     = Swag.makeSlice(cast([*] const u32, bytes.buffer), capacity)
            frame.readbackCapacity = capacity
        }

        try device.flushBuffer(frame.views, 0, inputWords * #sizeof(u32))
        try tables.preparePipelines(device)
        .frameCount           += 1
        frame.used            = words
        .pipelines            = tables.pipelines
        .current              = slot
        .seeded               = seeds
        .levels               = tables.levels
        .resident             = resident
        .gates                = seeding.feedbackWords != 0
        .hides                = hides
        frame.feedbackViews   = cast(u32, views.count)
        frame.feedbackCasters = cast(u32, seeding.feedbackWords)
        frame.feedbackDemand  = cast(u32, demands)
        frame.demandBatch     = 0
        frame.demandRead      = false
        frame.casterPoolWords = seeding.casterPoolWords
        frame.poolWords       = seeding.poolWords
        frame.seedCapacity    = seeds ? seeding.seeds : 0
        frame.gatedPool       = seeding.gatedPool
        frame.gatedSeeds      = seeds ? seeding.gatedSeeds : 0
        frame.casterPoolFull  = seeding.casterPoolFull
        frame.poolFull        = seeding.poolFull
        frame.seedsFull       = seeding.seedsFull
        frame.tests           = tests
        frame.testsFull       = occludes and stride ? seeding.testsFull : 0
        frame.demandRevision  = tables.revision
        .constants            = {tables: tables.tables.descriptor.index,
                                 residency: tables.residency.descriptor.index,
                                 views: frame.viewsDescriptor.index,
                                 outputs: .buffer.descriptor.index,
                                 viewCount: cast(u32, views.count),
                                 listBase: cast(u32, listBase),
                                 listCapacity: cast(u32, pairs),
                                 bucketTable: cast(u32, viewWords),
                                 resetWords: cast(u32, fresh ? listBase : resetWords),
                                 meshRecords: cast(u32, meshes),
                                 visibilityTable: cast(u32, tableWords),
                                 cutStamp: StampBits | (.frameCount & ~StampBits),
                                 frameTable: cast(u32, frameWords),
                                 drawTable: seeding.drawTable,
                                 seedBase: cast(u32, seedBase),
                                 seedTable: cast(u32, seedTable),
                                 seedCapacity: seeds ? cast(u32, seeding.seeds) : 0}
        if occludes
        {
            let layout = HzbLayout.forCulling(occlusion.width, occlusion.height)
            with let push = ref .constants
            {
                .occlusion    = Shading.ClusterCutPush.HidesClusters | (me.hides ? Shading.ClusterCutPush.HidesGroups : 0)
                .visibility   = me.visibilityDescriptor.index
                push.stamp        = me.stamp
                .testBase     = cast(u32, testBase)
                .testCapacity = cast(u32, tests)
                .bucketCount  = occlusion.buckets
                .sampler      = occlusion.sampler
                push.levels       = layout.levels
                .viewSize     = [occlusion.width, occlusion.height]
                .pyramidSize  = [layout.width, layout.height]
            }
        }
    }

    // Makes the cut buffer of the current frame, once prepared, hold `words` more words after
    // those of the cut, where the frame culls its instances beside the cut ([[GpuCulling]]), and
    // returns the word where they start. A buffer that grows is created anew: the frame fills it
    // whole.
    mtd reserveTail(device: IDevice, words: u64)->u64 fail
    {
        let frame     = ref .frames[.current]
        let limit     = GpuCullBuffer.wordLimit(device)
        let mandatory = frame.used - cast(u64, .constants.testCapacity) * LateTestWords
        let room      = limit - Math.min(mandatory, limit)
        if words > room
        {
            fail Errors.OverflowError{Errors.mkString(Format.toString("the culling tail needs % words and the cut leaves %", words, room))}
        }

        let tests    = fittingLateTests(.constants.testCapacity, mandatory + words, limit)
        let base     = mandatory + tests * LateTestWords
        let required = base + words
        let capacity = try GpuCullBuffer.grownWords(required, limit)
        if .buffer.capacity < required
        {
            .buffer.release(device)
            .buffer.output     = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            .buffer.descriptor = try device.createBufferDescriptor(.buffer.output, 0, 0)
            .buffer.capacity   = capacity
            .constants.outputs = .buffer.descriptor.index
            .constants.resetWords = .constants.listBase
        }

        .constants.testCapacity = cast(u32, tests)
        frame.used      = base
        .buffer.tailWords = words
        return base
    }

    // Makes the visibility of the views hold at least `words` words. Words created anew hold
    // nothing a view relies on: a header they happen to match only changes what the first phase
    // draws. A cut none of whose views keeps a word still gets a buffer, which the frame declares
    // to its graph: the first frames of a streamed scene occlude before any cluster is drawn.
    mtd reserveVisibility(device: IDevice, words, room: u64) fail
    {
        if .visibility.isValid() and .visibilityCapacity >= words
        {
            return
        }

        let capacity = try GpuCullBuffer.grownWords(words, Math.max(room, 1))
        .releaseVisibility(device)
        .visibility           = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage}, [])
        .visibilityDescriptor = try device.createBufferDescriptor(.visibility, 0, 0)
        .visibilityCapacity   = capacity
    }

    mtd releaseVisibility(device: IDevice)
    {
        if .visibility.isValid()
        {
            device.destroyDescriptor(.visibilityDescriptor)
            device.destroyBuffer(.visibility)
        }

        .visibility           = {}
        .visibilityDescriptor = {}
        .visibilityCapacity   = 0
    }

    // Keep an unchanged stride when fewer primitives need history. A new stride changes every
    // slot's address, so it starts with a fresh zeroed buffer.
    mtd reserveClassicHistory(device: IDevice, slots: u64, stride: u32, limit: u64)->bool fail
    {
        #assert(MeshCook.MaxLevels <= 255)
        let retained = Math.max(.classicStride, stride)
        let row      = slots <= limit / retained ? retained : stride
        if slots > limit / row
        {
            return false
        }

        let words = slots * row
        if .classicStride == row and .classicCapacity >= words
        {
            return true
        }

        let capacity = try GpuCullBuffer.grownWords(words, limit)
        let buffer   = try device.createBuffer({size: capacity * #sizeof(u32), usage: .Storage}, [])
        defer #fail device.destroyBuffer(buffer)
        let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
        .releaseClassicHistory(device)
        .classicHistory    = buffer
        .classicDescriptor = descriptor
        .classicCapacity   = capacity
        .classicStride     = row
        return true
    }

    mtd releaseClassicHistory(device: IDevice)
    {
        if .classicHistory.isValid()
        {
            device.destroyDescriptor(.classicDescriptor)
            device.destroyBuffer(.classicHistory)
        }

        .classicHistory    = {}
        .classicDescriptor = {}
        .classicCapacity   = 0
        .classicStride     = 0
        .classicActive     = false
    }

    // Records the second phase of the current frame, with the cut buffer and the visibility in the
    // `ShaderWrite` state: when the traversal hides groups, the test of their reach against the
    // depth pyramid of texture table entry `pyramid` and the descent of those that show, then the
    // copy of the wanted indices and the demand to the readback buffer of the slot again; then the
    // test of the clusters the cut listed against the pyramid.
    mtd const recordOcclusion(commands: *CommandList, pyramid: u32)
        where ends commands.barrierData
        where ends commands.commands
    {
        if not .constants.viewCount and not .seeded
        {
            return
        }

        var constants = .constants
        constants.pyramid = pyramid
        if .hides
        {
            .recordHidden(commands, constants)
        }

        if not constants.testCapacity
        {
            return
        }

        .barrierSteps(commands)
        commands.setPipeline(.pipelines[ClusterCutTables.TestMode])
        .dispatchStep(commands, constants, LateTestArgs)
    }

    // Records the part of the second phase that tests the groups the traversal could leave hidden
    // and descends those that show, as [[recordTraversal]] does over its own part of the queue,
    // with `constants`, which name the pyramid.
    mtd const recordHidden(commands: *CommandList, constants: Shading.ClusterCutPush)
        where ends commands.barrierData
        where ends commands.commands
    {
        let frame = ref .frames[.current]
        .recordLateStep(commands, constants, .Phase, 0, OneGroup)
        .recordLateStep(commands, constants, .Test, 0, QueueArgs)
        for _ in .levels
        {
            .recordLateStep(commands, constants, .WaveArgs, 0, OneGroup)
            .recordLateStep(commands, constants, .Expand, 0, WaveArgs)
        }

        .recordLateStep(commands, constants, .PhaseArgs, 0, OneGroup)
        for level in .levels
        {
            .recordLateStep(commands, constants, .Raise, level, QueueArgs)
        }

        .recordLateStep(commands, constants, .Resident, 0, QueueArgs)
        if .resident
        {
            for pass in ResidencyPasses
            {
                .recordLateStep(commands, constants, .PassArgs, pass == 0 ? 1 : 0, OneGroup)
                .recordLateStep(commands, constants, .Remove, 0, PassArgs)
            }

            .recordLateStep(commands, constants, .ViewArgs, 0, OneGroup)
            .recordLateStep(commands, constants, .Converge, 0, ConvergeArgs)
        }

        .recordLateStep(commands, constants, .Clear, 0, QueueArgs)
        .recordLateStep(commands, constants, .Emit, 0, QueueArgs)
        commands.barrier(Barrier.ofBuffer(.buffer.output, .ShaderWrite, .CopySource))
        commands.copyBuffer(.buffer.output, 0, frame.readback, 0, (cast(u64, HeaderWords) + frame.feedbackViews + frame.feedbackCasters + frame.feedbackDemand) * #sizeof(u32))
        commands.barrier(Barrier.ofBuffer(.buffer.output, .CopySource, .ShaderWrite))
    }

    // Records step `step` of the second phase with argument `argument`, from `constants`, as
    // [[recordStep]] records a step of the first; the visibility the steps before wrote is visible
    // too.
    mtd const recordLateStep(commands: *CommandList, constants: Shading.ClusterCutPush, step: Shading.ClusterCutStep, argument: u32, arguments: u64)
        where ends commands.barrierData
        where ends commands.commands
    {
        .barrierSteps(commands)
        var stepped = constants
        commands.setPipeline(.pipelines[ClusterCutTables.modeOf(step)])
        stepped.step = cast(u32, step) | Shading.ClusterCutPush.SecondPhase | (argument << 8)
        .dispatchStep(commands, stepped, arguments)
    }

    // Makes what the steps before wrote to the cut buffer and the visibility visible to the next.
    mtd const barrierSteps(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        for buffer in [.buffer.output, .visibility]
        {
            var barrier = Barrier.ofBuffer(buffer, .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }
    }

    // Records the cut of the current frame, its cut buffer in the `ShaderWrite` state: the reset of
    // its counters, the steps of the cut, then the copy of the wanted indices and the demand to the
    // readback buffer of the slot. The cut buffer is left in the `ShaderWrite` state.
    // A frame whose instance culling seeds views records the reset before it and the rest after it
    // ([[recordReset]], [[recordTraversal]]).
    mtd const record(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        .recordReset(commands)
        var barrier = Barrier.ofBuffer(.output(), .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)
        .recordTraversal(commands)
    }

    // Records the reset of the counters of the current frame and of its work block.
    mtd const recordReset(commands: *CommandList)
        where ends commands.commands
    {
        if not .constants.viewCount and not .seeded
        {
            return
        }

        let words = Math.max(.constants.resetWords, .constants.seedBase + cast(u32, SeedHeader))
        commands.setPipeline(.pipelines[ClusterCutTables.ResetMode])
        commands.setPushConstants(.constants)
        dispatchEntries(commands, words)
    }

    // Records the cut of the current frame once its counters are reset and its seeds appended: the
    // setup of every view, a wave per level of the hierarchies, the raise of the values level by
    // level, the residency passes, and the clusters each cut draws, each step an indirect dispatch
    // over the queue the steps before filled ([[Shading.ClusterCutStep]]); then the copy of the wanted
    // indices and the demand to the readback buffer of the slot.
    mtd const recordTraversal(commands: *CommandList)
        where ends commands.barrierData
        where ends commands.commands
    {
        if not .constants.viewCount and not .seeded
        {
            return
        }

        let frame = ref .frames[.current]
        .recordStep(commands, .Setup, 0, SetupArgs)
        for _ in .levels
        {
            .recordStep(commands, .WaveArgs, 0, OneGroup)
            .recordStep(commands, .Expand, 0, WaveArgs)
        }

        .recordStep(commands, .QueueArgs, 0, OneGroup)
        for level in .levels
        {
            .recordStep(commands, .Raise, level, QueueArgs)
        }

        .recordStep(commands, .Resident, 0, QueueArgs)
        if .resident
        {
            for pass in ResidencyPasses
            {
                .recordStep(commands, .PassArgs, pass == 0 ? 1 : 0, OneGroup)
                .recordStep(commands, .Remove, 0, PassArgs)
            }

            .recordStep(commands, .ViewArgs, 0, OneGroup)
            .recordStep(commands, .Converge, 0, ConvergeArgs)
        }

        .recordStep(commands, .Emit, 0, QueueArgs)
        if .gates
        {
            .recordStep(commands, .Gate, 0, SetupArgs)
            .recordStep(commands, .GatedEmit, 0, QueueArgs)
        }

        // The gated emit reads the visibility bits of the frame before, which the clear then
        // gives way to the second phase's and prepares its dispatch over the listed tests.
        if .constants.occlusion
        {
            .recordStep(commands, .Clear, 0, QueueArgs)
        }

        commands.barrier(Barrier.ofBuffer(.buffer.output, .ShaderWrite, .CopySource))
        commands.copyBuffer(.buffer.output, 0, frame.readback, 0, (cast(u64, HeaderWords) + frame.feedbackViews + frame.feedbackCasters + frame.feedbackDemand) * #sizeof(u32))
        commands.barrier(Barrier.ofBuffer(.buffer.output, .CopySource, .ShaderWrite))
    }

    // Records step `step` of the cut with argument `argument`, once what the steps before wrote is
    // visible: one workgroup with `OneGroup`, an indirect dispatch whose arguments lie at word
    // `arguments` of the work block otherwise.
    mtd const recordStep(commands: *CommandList, step: Shading.ClusterCutStep, argument: u32, arguments: u64)
        where ends commands.barrierData
        where ends commands.commands
    {
        let output  = .buffer.output
        var barrier = Barrier.ofBuffer(output, .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)

        var constants = .constants
        commands.setPipeline(.pipelines[ClusterCutTables.modeOf(step)])
        constants.step = cast(u32, step) | (argument << 8)
        .dispatchStep(commands, constants, arguments)
    }

    // Dispatches a step with `constants`: one workgroup with `OneGroup`, an indirect dispatch
    // whose arguments lie at word `arguments` of the work block otherwise.
    mtd const dispatchStep(commands: *CommandList, constants: Shading.ClusterCutPush, arguments: u64)
        where ends commands.barrierData
        where ends commands.commands
    {
        commands.setPushConstants(constants)
        if arguments == OneGroup
        {
            commands.dispatch(1)
            return
        }

        let output = .buffer.output
        commands.barrier(Barrier.ofBuffer(output, .ShaderWrite, .IndirectArgument))
        commands.dispatchIndirect(output, (cast(u64, constants.seedBase) + arguments) * #sizeof(u32))
        commands.barrier(Barrier.ofBuffer(output, .IndirectArgument, .ShaderWrite))
    }

    // Returns the cut buffer of the current frame.
    mtd const output()->BufferHandle => .buffer.output

    // Returns the word of the cut buffer of the current frame where the values of the groups of its
    // view `view` start; whether its resident cut refines each group follows them.
    mtd const refineOf(view: u64)->u32
    {
        let views = cast([*] const Shading.CutView, .frames[.current].viewData.buffer)
        return views[view].values
    }

    mtd release(device: IDevice)
        where ends .frames
    {
        for ref frame in .frames
        {
            frame.releaseViews(device)
            frame.releaseReadback(device)
        }

        .frames.clear()
        .buffer.release(device)
        .demand.clear()

        for ref pipeline in .pipelines
        {
            deref pipeline = {}
        }

        .constants = {}
        .releaseVisibility(device)
        .releaseClassicHistory(device)
    }
}

impl ClusterCutBuffer
{
    const SpareFrames = 32_u32     // Frames in a row that must leave a cut buffer half empty before it shrinks.

    // Counts one more frame whose cut takes `words` words, and reports whether the cut buffer has
    // been large and less than half used, its tail included, for `SpareFrames` frames in a row.
    mtd isSpare(words: u64)->bool
    {
        let used  = words + .tailWords
        let large = .capacity > GpuCullBuffer.GrowthWords * 2 and .capacity / 2 > used
        .spare = large ? .spare + 1 : 0
        return .spare >= SpareFrames
    }

    mtd release(device: IDevice)
    {
        .spare = 0
        if .output.isValid()
        {
            device.destroyDescriptor(.descriptor)
            device.destroyBuffer(.output)
        }

        .output     = {}
        .descriptor = {}
        .capacity   = 0
    }
}

impl ClusterCutFrame
{
    mtd clearFeedback()
    {
        .pending.clear()
        .casters.clear()
        .feedbackViews   = 0
        .feedbackCasters = 0
        .feedbackDemand  = 0
    }

    mtd releaseViews(device: IDevice)
    {
        if .views.isValid()
        {
            device.destroyDescriptor(.viewsDescriptor)
            device.destroyBuffer(.views)
        }

        .views           = {}
        .viewsDescriptor = {}
        .viewData        = []
    }

    mtd releaseReadback(device: IDevice)
    {
        device.destroyBuffer(.readback)
        .readback         = {}
        .readbackData     = []
        .readbackCapacity = 0
        .feedbackViews    = 0
        .feedbackCasters  = 0
        .feedbackDemand   = 0
    }
}

// A camera draw of a dense primitive whose cut the GPU makes this frame.
struct ClusterCutItem
{
    item:     DrawItem
    mirrored: bool
    limit:    u64     // Indices of the classic level within the same error, two thirds of them.
    shadow:   u32 = NoShadow     // The shadow view whose caster it is, `NoShadow` for the camera,
    pipeline: u32 = PipelineCache.Missing     // with the caster's shadow pipeline,
    viewKey:  u64     // and the stable key of that view ([[ShadowView.key]]).
}

impl ClusterCutItem
{
    // Marks the camera's draws.
    const NoShadow = Swag.U32.Max

    // Returns the key of the decision between the clusters and the classic level of the draw
    // ([[GpuCulling.gate]]): its identifier, with the stable key of its shadow view for a caster.
    mtd const gateKey()->ClusterGateKey => {.item.id(), .shadow == NoShadow ? 0 : .viewKey}
}

// The casters of a shadow view drawn from a bucket of the GPU cut ([[Renderer.queueShadowClusterCut]]):
// one indexed indirect draw with a count, from the pool chunk `chunk`, with the shadow pipeline
// of the primitive. After the instance slot of each draw, the bucket holds the distance its
// caster moves away from the light, the error of the cluster's level in world units. A bucket of
// the classic level `level` holds the seeded casters that draw that level instead of their
// clusters ([[ClusterSeeding]]), the instances of one draw of its indices with the primitive's
// shadow pipeline.
struct ShadowClusterBucket
{
    pageBin:      u32 = NoLevel     // Word of its compact draw list within a page slot, when binned.
    view:         u32     // The shadow view.
    primitive:    u32
    pipeline:     u32     // Its shadow pipeline.
    chunk:        u32
    position:     u32               // Word of the cut buffer where the instance slots of its draws start.
    arguments:    u32               // Word of their indexed arguments.
    count:        u32               // Word of the count of its draws,
    capacity:     u32               // and the most draws it holds.
    meshRecord:   u32 = 0           // Word of the arguments of its mesh task draw.
    meshPipeline: u32 = PipelineCache.Missing     // In `Renderer.meshPipelines`, when its clusters draw through the mesh stages,
    meshBuffers:  [3] u32           // with the storage entry of the words of the chunk, then two unused words.
    level:        u32 = NoLevel     // Entry of `Renderer.meshLevels` a bucket of a classic level draws, `NoLevel` for clusters.
}

impl ShadowClusterBucket
{
    // Whether one command draws every caster of the bucket, its instances ([[ClusterCutBucket]]).
    mtd const isInstanced()->bool => .count == .arguments + 1

    // A compact instance run holds one indexed command and two parallel
    // arrays, the draw slots and the corresponding caster offsets.
    mtd const binWords()->u64
    {
        let count = cast(u64, .capacity)
        if .meshPipeline != PipelineCache.Missing
        {
            return 4 + count
        }

        return .isInstanced() ? 5 + count * 2 : 4 + count * 5
    }
}

// The pass that cuts the hierarchies of the frame on the GPU ([[GpuClusterCut]]), before the
// passes that draw the clusters it selects. A frame whose instance culling seeds views records it
// in two passes around the instance culling: the reset of the cut buffer, then the traversal.
struct ClusterCutPass
{
    cut:        maybe *const GpuClusterCut
    output:     GraphResource     // The cut buffer, imported.
    visibility: GraphResource     // The visibility of the views, imported, with occlusion.
    readback:   GraphResource     // The feedback buffer, also written by the late traversal when it revisits hidden groups.
    stage:      ClusterCutStage
}

enum ClusterCutStage
{
    Whole         // The reset, then the traversal.
    Reset         // The reset alone, before the instance culling seeds views.
    Traversal     // The traversal alone, once the views are seeded.
}

// The second phase of the occlusion of the cut ([[GpuClusterCut.recordOcclusion]]), once the depth
// pyramid of the first phase is built.
struct ClusterOcclusionPass
{
    cut:     maybe *const GpuClusterCut
    pyramid: GraphResource
}

impl IRenderPass for ClusterOcclusionPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if let cut = .cut
        {
            cut.recordOcclusion(commands, graph.textureDescriptor(.pyramid).index)
        }
    }
}

impl IRenderPass for ClusterCutPass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        if let cut = .cut
        {
            switch .stage
            {
            case .Whole:     cut.record(commands)
            case .Reset:     cut.recordReset(commands)
            case .Traversal: cut.recordTraversal(commands)
            }
        }
    }
}

// Pads `words` to whole elements of four words and returns them as elements.
func elementsOf(words: *Array!{u32})->[..] const Vector4
{
    while words.count % 4
    {
        words.add(0)
    }

    return Swag.makeSlice(cast([*] const Vector4, words.toSlice().buffer), words.count / 4)
}
