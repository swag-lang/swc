#global internal

using Core, Core.Math, Core.Math.Geometry

// What the instance culling pass reads of one instance slot, in the draw table ([[DrawTable]]):
// its world box, the mesh it places and how it is drawn, in two four-float elements.
struct CullRecord
{
    center: Vector3
    mesh:   u32 = NoMesh     // Mesh the slot places; `NoMesh` for a free slot.
    extent: Vector3          // Half the edge lengths; negative for an empty box.
    flags:  u32              // `Mirrored`, `Deformed` and `Moving`, then the generation of the slot from bit `GenerationShift`.
}

#assert(#sizeof(CullRecord) == 32)

impl CullRecord
{
    const Mirrored = Shading.SlotMirrored     // The transform mirrors the geometry: the draws take the mirrored pipelines.
    const Deformed = Shading.SlotDeformed     // Deformed or fading slots require individual CPU draws.
    const Moving   = Shading.SlotMoving       // The instance moved since it was added: the shadow views cull it on the CPU, apart from the still casters.

    // First bit of the generation of the slot, whose low bits tell the instance that holds the
    // slot from the one that held it before, for the visibility of the frame before.
    const GenerationShift = 8_u32

    // Returns the record of slot `slot` of `world`.
    func of(world: *const RenderWorld, slot: u64)->CullRecord
    {
        let box   = world.boxes[slot]
        var flags = (world.generations[slot] << GenerationShift) | (world.mirrored[slot] ? Mirrored : 0)
        if world.isDeformed(slot) or world.cellFades[slot] != 0
        {
            flags |= Deformed
        }

        if world.isMoving(slot)
        {
            flags |= Moving
        }

        return {box.center, world.meshes[slot], box.extent, flags}
    }
}

// What the camera culling of a frame leaves to the instance culling pass: the primitives that
// the pass draws for an undeformed instance, and whether the frame culls on the GPU at all.
//
// The renderer decides once per upload which primitives the GPU culls: opaque draws at
// full detail or with a fixed streamed level ([[Renderer.refreshCullEligibility]]). The camera culling of a frame
// that culls on the GPU walks only the slots that place another primitive or are deformed
// ([[CpuCullSlots]]), and keeps only those draws.
struct CullFilter
{
    active:     bool                            // Whether the frame culls the eligible instances on the GPU.
    primitives: [..] const bool = []            // Whether the GPU draws each primitive of an undeformed instance.
    meshes:     [..] const bool = []            // Whether it draws every primitive of each mesh.
    revision:   u64                             // Changes when the two lists do.
    clusters:   bool                            // Whether the frame cuts the camera's cluster hierarchies on the GPU ([[GpuClusterCut]]).
    seeds:      maybe *const ClusterSeedSet     // The primitives whose cut's views the instance culling seeds ([[Renderer.refreshClusterSeeds]]), which the two lists then count as drawn; null when it seeds none.
    hidden:     bool                            // Whether the frame draws no instance at all, on the CPU or on the GPU ([[Prism.RenderSettings.mode]]).
}

// The instance slots whose draws the camera culls on the CPU while the GPU culls the others:
// those of a deformed instance, or of a mesh with a primitive the GPU does not draw.
//
// The set follows the world's change log, so that a frame walks the slots it holds and the
// slots that changed, never every slot. Its order is that of insertion, not of the slots.
struct CpuCullSlots
{
    slots:      Array!{u32}      // The slots of the set.
    position:   Array!{u32}      // Position of each slot in `slots`, or `None`.
    cursor:     ChangeCursor     // Change log of the world, read up to here.
    changes:    Array!{u32}
    revision:   u64      // Revision of the filter the set was built with, zero for none.
    membership: u64      // Changes when a slot joins or leaves the set, or when it is built again.
    moving:     bool     // Whether the set holds the moving instances too, as the shadow views cull them.
}

impl CpuCullSlots
{
    const None = Swag.U32.Max

    // Brings the set up to date with `world` and `filter`, then appends to `items` the draws of
    // its slots that `planes` may see and that the GPU does not draw.
    mtd cull(world: *const RenderWorld, filter: CullFilter, planes: CullPlanes, items: *Array!{DrawItem})
        where ends .changes
        where ends .position
        where ends .slots
        where ends items
    {
        if world.still and not .moving and not world.stillBlocks.isEmpty()
        {
            world.cullStillBlocks(filter, planes, items)
            return
        }

        .refresh(world, filter)
        world.cullSlots(planes, .slots.toSlice(), filter.primitives, items, .moving)
    }

    // Brings the set up to date with `world` and `filter`.
    mtd refresh(world: *const RenderWorld, filter: CullFilter)
        where ends .changes
        where ends .position
        where ends .slots
    {
        let count = world.slotCount()
        if not count
        {
            let cursor = world.changeCursor()
            if .position.count or .slots.count or .revision != filter.revision or .cursor.origin != cursor.origin
            {
                .membership += 1
            }

            .changes.free()
            .position.free()
            .slots.free()
            .revision = filter.revision
            .cursor   = cursor
            return
        }

        .changes.clear()
        if .revision != filter.revision or not world.changedSlots(.cursor, ref .changes)
        {
            .membership += 1
            .slots.clear()
            .position.clear()
            .position.resize(count)
            for ref position in .position
            {
                deref position = None
            }

            for slot in count
            {
                .place(world, filter, cast(u32, slot))
            }
        }
        else
        {
            for slot in .changes
            {
                .place(world, filter, slot)
            }

            // Slots dropped from the end of the world were removed first, which took them out.
            .position.resize(count)
        }

        .revision = filter.revision
        .cursor   = world.changeCursor()
    }

    // Adds slot `slot` to the set when its draws are culled on the CPU, and takes it out
    // otherwise.
    private mtd place(world: *const RenderWorld, filter: CullFilter, slot: u32)
    {
        let count = world.slotCount()
        var wants = false
        if slot < count
        {
            let mesh = world.meshes[slot]
            wants = mesh != NoMesh and
                    (world.isDeformed(slot) or
                     world.cellFades[slot] != 0 or
                     (.moving and world.isMoving(slot)) or
                     mesh >= filter.meshes.count or
                     not filter.meshes[mesh])
        }

        if slot >= .position.count
        {
            let first = .position.count
            .position.resize(slot + 1)
            for index in first until .position.count
            {
                .position[index] = None
            }
        }

        let position = .position[slot]
        if wants and position == None
        {
            .position[slot] = cast(u32, .slots.count)
            .slots.add(slot)
            .membership += 1
        }
        else if not wants and position != None
        {
            // The last slot takes the place of the removed one.
            let last = .slots.back()
            .slots[position] = last
            .position[last]  = position
            .position[slot]  = None
            .slots.removeBack()
            .membership += 1
        }
    }
}

// One draw batch of the instances culled on the GPU: a primitive drawn with one set of
// pipelines, as one indexed indirect draw whose instance count the culling pass writes.
//
// With occlusion, the bucket also has a second list: the instances the second phase found
// visible, which the first phase did not draw, and which a second prepass draws. Its first list
// holds them too, after the first phase's, for the passes that shade.
struct CullBucket
{
    primitive:        u32
    depth:            u32                               // Pipeline cache index in the depth prepass.
    shading:          u32                               // In the opaque forward pass.
    gbuffer:          u32                               // In the G-buffer pass, `PipelineCache.Missing` without one.
    visibility:       u32 = PipelineCache.Missing       // In the visibility pass; none without a visibility buffer.
    resolve:          u32 = PipelineCache.Missing       // In the resolve of the visibility buffer that shades it instead of the forward pass.
    position:         u32                               // Word of the frame's culled buffer where its instances start.
    arguments:        u32                               // Word where its indirect arguments start.
    secondPosition:   u32                               // Word where the instances of its second list start, with occlusion.
    secondArguments:  u32                               // Word where the arguments of its second list start, with occlusion.
    chunk:            u32 = ClusterPagePool.NoChunk     // For clusters the GPU cut, the chunk of the page pool they draw from.
    count:            u32                               // For clusters, the word holding the count of its draws.
    capacity:         u32                               // The most instances or clusters a list of it holds.
    meshRecord:       u32                               // For clusters, the word of the arguments of its mesh task draw.
    secondCount:      u32                               // With occlusion, for clusters, the word holding the count of the draws of its second list,
    secondMeshRecord: u32                               // and the word of their mesh task arguments.
    meshDepth:        u32 = PipelineCache.Missing       // For clusters drawn through the mesh stages, in `Renderer.meshPipelines`, in the depth prepass,
    meshShading:      u32 = PipelineCache.Missing       // in the opaque forward pass,
    meshGBuffer:      u32 = PipelineCache.Missing       // in the G-buffer pass, when the frame has one,
    meshVisibility:   u32 = PipelineCache.Missing       // and in the visibility pass, when the frame has one,
    meshBuffers:      [3] u32                           // with the storage entry of the words of the chunk, then two unused words.
    entry:            u32                               // First identifier of its instances, or of its clusters, among those the visibility buffer names past the CPU draws ([[VisibilityPass]]).
    software:         bool                              // Whether the software rasterization draws its first list instead of the visibility pass ([[VisibilityRaster]]),
    secondSoftware:   bool                              // and its second list instead of the second phase of the visibility pass.
    level:            u32 = NoLevel                     // Entry of `Renderer.meshLevels` when this bucket draws a classic level.
    seededClassic:    bool                              // Seeded instances drawn by one instanced command per phase.
}

// The draws a frame culls on the GPU, as its passes record them ([[FrameDraws]]).
struct CulledDraws
{
    buckets: [..] const CullBucket = []
    buffer:  BufferHandle     // The frame's culled buffer: arguments, then the instance lists.
    entry:   u32     // Its buffer table entry.
    entries: u32     // Entries of the first lists of every bucket, which the second lists repeat.
}

#assert(#sizeof(Shading.InstanceCullPush) == 128)

// The instances of a world culled on the GPU for the opaque passes of a view (std.prism.012).
//
// With [[Prism.RenderSettings.gpuCulling]], each frame of the view sorts the primitives the GPU
// may draw into buckets, one per primitive and mirroring whose pipelines are ready, and writes
// them into the culling input of the frame slot, in upload memory: the indexed indirect
// arguments of each bucket with no instance, the word where its instances start, and the bucket
// of each primitive. A compute pass ([[InstanceCullPass]]) copies the arguments into the culled
// buffer of the slot, in device memory, then tests every slot of the draw table against the view
// frustum, as [[Prism.RenderWorld]] culling does, and appends each visible instance to the list of
// its bucket, counting it in the bucket's arguments. The depth prepass, the G-buffer pass and the
// opaque forward pass draw each bucket as one indirect draw that reads its instances from the
// list, as an instanced draw reads its draw slots ([[DrawSlotTable]]); the CPU records one draw
// a bucket, whatever the number of instances.
//
// Each bucket holds as many entries as the world has live undeformed slots that place its mesh
// with its mirroring, which the draw table counts from the change log. The order of the instances
// within a bucket is that of the GPU's atomics.
//
// With [[Prism.RenderSettings.gpuOcclusion]], the frame culls in two phases against the depth of
// what it draws first, as Nanite does (std.prism.012). The culling pass keeps only the instances
// the view found visible in the frame before, from one visibility word per slot that persists in
// the view's state. The depth prepass, or the G-buffer pass, draws them; a compute pass reduces
// their depth to a pyramid ([[HzbLayout]], `shaders/hzb.swg`) of the farthest depth over each
// square of pixels; then a second culling pass ([[GpuCulling.secondPass]]) tests every instance in the
// frustum against the pyramid, writes the visibility words, and lists the instances it finds
// visible that the first phase did not draw, which a second prepass draws before the shading.
// Since an instance it leaves out lies behind depth drawn in the same frame, the frame draws the
// same pixels as with the frustum alone, whatever the visibility of the frame before: that
// visibility only decides how much the first phase draws. A frame without a history, the first
// one, one after a cut ([[RenderViewState.restart]]), after the words grew, or after a frame that
// did not occlude, keeps every instance in the frustum in the first phase. The pyramid reduces the
// depth the shading is drawn against: the single-sampled G-buffer in the screen-space path, the
// scene's depth, of every sample, in the forward path. A multisampled scene in the screen-space
// path, which draws its depth again after the G-buffer, culls against the frustum alone.
//
// A frame through the visibility buffer (std.prism.028) draws the buckets into it in place of the
// depth prepass: the visibility pass draws the first lists, the pyramid reduces its depth, and a
// second visibility pass draws the second lists. Its texels name an instance of a bucket by the
// position of its entry in the lists ([[VisibilityPass]]).
//
// While images stream, the instances the GPU culls are measured there for the streaming plan:
// the pass raises, for each primitive an instance keeps, the demand the CPU measures of a camera
// draw ([[CullDemand]]), and copies it to a readback buffer of the frame slot, which the frame
// that next takes the slot reads ([[GpuCulling.readDemand]]). The streaming demand of the views
// adds it to that of their CPU draws ([[Renderer.measureCulledDemand]]), a few frames late, as the
// clusters of the cut stream from the demand the cut reads back. In two phases, an instance the
// pyramid hides is measured by neither phase: its images lose its demand, as those of a CPU draw
// that the streaming depth hides do. Against the frustum alone, every instance in the frustum is
// measured, hidden or not, so that its images may keep finer levels than the CPU path keeps.
// The demand a frame reads back is dropped when the primitives or the culling filter changed
// since the frame that measured it.
//
// A frame that also cuts cluster hierarchies on the GPU ([[GpuClusterCut]]) culls its instances
// into the cut buffer, after the cut's words: the buckets of the cut come first, then those of the
// instances, whose entries follow those of the clusters, and whose second lists lie past the
// entries of every first list, so that the passes and the visibility buffer read one culled buffer.
//
// The streamed primitives whose hierarchy the page pool holds are culled here too (std.prism.098):
// each instance the pass keeps appends a seed to the cut, which builds the instance's view and
// draws its clusters into the cut's buckets ([[ClusterSeeding]]), and the pass measures their
// streaming demand, which no CPU draw measures. The cut is then declared in two parts around this
// pass: its reset before, its traversal after ([[Renderer.declareClusterCut]]). The other streamed
// primitives stay CPU draws, which measure their levels and queue their views of the cut.
struct GpuCulling
{
    buffers:    Array!{GpuCullBuffer}      // One per frame slot.
    buckets:    Array!{CullBucket}         // The buckets of the current frame.
    entries:    u32                        // Entries of the first lists, which the second lists repeat.
    current:    u32                        // Frame slot of the current frame.
    pass:       InstanceCullPass           // What the current frame dispatches.
    occludes:   bool                       // Whether the current frame culls in two phases.
    secondPass: InstanceCullPass           // Its second phase.
    pyramid:    Array!{ScreenDispatch}     // The dispatches that build its depth pyramid.

    // The depth pyramid of the current frame, when it builds one: that of its second phase, or the
    // one the task stage of the opaque pass tests the clusters of the CPU cut against
    // ([[Renderer.declareMeshOcclusion]]), with its levels and the width and height of the depth
    // it reduces, 16 bits each.
    depthPyramid:  GraphResource
    pyramidLevels:    u32
    pyramidSize:      u32     // Packed width and height of level zero, each in 16 bits.
    pyramidDepthSize: u32     // Packed width and height of the source depth.

    // The visibility word of each slot in the last frame that occluded, in device memory: the
    // generation bits of the slot's culling flags with the low bit set when the instance was
    // visible, zero otherwise.
    visibility:           BufferHandle
    visibilityDescriptor: Descriptor
    visibilityCapacity:   u64      // Slots the words hold.
    nodeHistoryBase:      u64      // First word of the node visibility the previous pass wrote.
    history:              bool     // Whether the words hold the visibility of the view's frame before.

    // The cut of cluster hierarchies on the GPU, whose buckets replace those of the instances when
    // the frame cuts (std.prism.012).
    clusters:           bool     // Whether the buckets of the current frame are those of the cut.
    cut:                GpuClusterCut
    cutPass:            ClusterCutPass
    cutReset:           ClusterCutPass                       // The reset of the cut, before the instance culling, when it seeds views.
    seeds:              Array!{Shading.CutPrimitive}         // The seeding of each primitive in the current frame ([[ClusterSeeding]]).
    cutOcclusion:       ClusterOcclusionPass                 // The second phase of the cut, when the frame occludes.
    clusterViews:       Array!{Shading.CutView}              // The views the current frame cuts,
    clusterItems:       Array!{ClusterCutItem}               // and the draw of each.
    clusterViewWords:   u64                                  // The words those views take in the cut buffer ([[reserveClusterView]]).
    classicCameraPages: Array!{u8}                           // Mirroring bits for the seeded draws kept classic while their paged passes cook.
    cutsOnGpu:          bool                                 // Whether the current frame cuts its clusters on the GPU, the casters of its shadow views included.
    forceResidentClusters: bool   // Keep drawable pages when a bind limit forces this view onto the CPU.
    cutDeclared:        bool                                 // Whether the graph of the current frame declared the cut.
    shadowBuckets:      Array!{ShadowClusterBucket}          // The buckets of the cut that draw casters, view by view.
    gate:               ClusterGates                     // Whether each draw cut before draws clusters rather than its classic level.
    demanding:          HashTable!{u64, bool}                // The draws whose clusters the last cut asks for, which the CPU does not measure.
    nextMeasure:        u64                                 // Next draw to refine in the view's rolling demand sample.

    // The room of the seeded views in the cut (std.prism.098), from what earlier frames asked
    // for ([[MeasuredRoom]]): the draws each cluster bucket of a primitive holds in a shadow view,
    // and the words of the casters' value pool; the draws each cluster bucket of a primitive holds
    // for the camera, beyond those of its queued views, and the words of the camera's value pool;
    // the seeds the instance culling may append, which bound the views the cut resolves. Before a
    // frame asks, a primitive has room for a few clusters of `startCasters` instances in each
    // shadow view ([[GpuCulling.casterRoomOf]]), and for every cluster of as many instances in the camera. The last
    // frame read back drew `classicCasters` seeded casters at their classic level,
    // `overflowCasters` of them for lack of room, and `classicCameras` of the camera's seeded
    // instances at their classic level, `overflowCameras` of them for lack of room;
    // `overflowSeeds` instances found no seed and selected a resident classic level.
    // `overflows` counts the frames read back that lacked room.
    casterRooms:     Array!{MeasuredRoom}
    casterPool:      MeasuredRoom
    cameraRooms:     Array!{MeasuredRoom}
    cameraPool:      MeasuredRoom
    seedRoom:        MeasuredRoom
    testRoom:        MeasuredRoom     // The clusters that the second phase of occlusion tests again. Past it, a cluster draws in the first phase.
    startCasters:    u32 = 4
    classicCasters:  u32
    overflowCasters: u32
    classicCameras:  u32
    overflowCameras: u32
    overflowSeeds:   u32
    overflows:       u64

    // Streamed draws whose clusters CPU code cut, measured or queued, camera draws and casters
    // alike ([[Renderer.measureMeshClusters]], [[Renderer.shadowMeshClusters]],
    // [[Renderer.queueClusterCut]], [[Renderer.queueShadowClusterCut]]); none in a frame whose
    // instance culling seeds every streamed draw.
    cpuClusterDraws: u64

    occlusionPolicy: OcclusionPolicy     // A delayed sample of whether the stable view hid any geometry.

    instanced:        bool     // Whether the current frame culls instances, beside a cut or alone.
    instanceSecond:   bool     // Whether it culls them in two phases.
    instanceDeclared: bool     // Whether the graph of the current frame declared the instance culling.
    seeded:           bool     // Whether the instance culling of the current frame seeds the cut's views.

    // The streaming demand of each primitive the GPU culled in an earlier frame of the view, read
    // back by the current frame; `measured` is false when that frame measured none for the streamed
    // images and `meshesMeasured` is false when it measured none for streamed meshes.
    demand:              Array!{CullDemand}
    demandReadbackBytes: u64
    measured:            bool
    meshesMeasured:       bool

    demandView:        StreamingDemandView
    sampledDemandView: StreamingDemandView
    demandBatch:       u64
    demandWeight:      f32
    imageDemandSlots:  Array!{u64}     // Material slots overridden by the view that measured demand.
    finalDemandSample: bool            // This batch's readback is complete and available to the device thread.

    treeCulling: bool = true     // Whether the pass tests the hierarchy of boxes over the slots before the slots; off only to measure what it saves.
}

// The streaming demand of one primitive in the instances a frame culled on the GPU, as
// [[Renderer.screenMeasure]] measures a camera draw: the largest number of screen pixels one of its
// local units covers at the nearest point of the box of an instance, and the share of the screen
// those boxes cover, summed.
struct CullDemand
{
    scale:     f32
    coverage:  f32
    primitive: u32
}

// The buffers of one frame slot: the culling input, in upload memory, which the CPU writes, and
// the culled buffer, in device memory, which the pass writes and the draws read as storage and as
// indirect arguments. A copy can read the culled buffer back, as the tests do.
struct GpuCullBuffer
{
    input:            BufferHandle
    inputDescriptor:  Descriptor
    data:             [..] u32 = []     // The mapped input.
    inputCapacity:    u64     // Words.
    output:           BufferHandle
    outputDescriptor: Descriptor
    outputCapacity:   u64

    // The streaming demand of the last frame recorded in the slot.
    readback:           BufferHandle
    readbackDescriptor: Descriptor
    readbackData:       [..] const u32 = []
    readbackCapacity:   u64      // Words.
    demandPrimitives:   u64      // Catalog size for the recorded demand, zero for none.
    compactDemand:      bool
    sampledDemand:      bool
    samples:            Array!{CullDemand}
    sampleBytes:        u64
    measuredCount:      u64
    demandView:         StreamingDemandView
    demandRevision:   u64      // Revision of the culling filter of that frame.
    imageDemand:      bool     // Whether that frame measured for the streamed images,
    meshDemand:       bool     // and for fixed streamed meshes and meshes that seed cluster cuts.
    demandBatch:      u64
    demandTicket:     SubmitTicket
    occlusionReadback: BufferHandle
    occlusionTicket:   SubmitTicket
    occlusionEpoch:    u64

}

impl GpuCulling
{
    mtd const keepsClassicCamera(primitive: u32, mirrors: u8)->bool
    {
        return primitive < .classicCameraPages.count and (.classicCameraPages[primitive] & mirrors) != 0
    }

    // Words of the indirect arguments of one bucket: index count, instance count, first index,
    // vertex offset, first instance.
    const ArgumentWords = 5_u64

    // Invocations of the culling shader in a group.
    const GroupSize = 64_u32

    // Groups of a row of the dispatch of a level of the tree, the least Vulkan allows for a
    // dimension, and the `step` from which the reset folds the count of a level into rows.
    const GroupRow  = cast(u64, Shading.GroupRow)
    const FoldLevel = Shading.FoldLevel

    // Marks a primitive the frame does not draw from the GPU's lists.
    const NoBucket = Swag.U32.Max

    // Marks a primitive of the culling input that the pass measures but does not draw: one the GPU
    // culls whose pipelines are not ready.
    const DemandOnly = Shading.DemandOnly

    // Fewest draws the cluster buckets of a caster hold in each shadow view.
    const LeastCasterRoom = 8_u64

    // Marks a primitive of the culling input whose instances seed the views of the cluster cut
    // ([[ClusterSeeding]]).
    const Seed = Shading.Seed

    // Words of the demand of one primitive in the culled buffer, and the units of its coverage.
    const DemandWords  = cast(u64, Shading.DemandWords)
    const CoverageUnit = Shading.CoverageUnit

    // Returns the draws of the current frame for its passes; none when the frame has no bucket.
    mtd const captured()->CulledDraws
    {
        if .clusters
        {
            return {.buckets.toSlice(), .cut.output(), .cut.buffer.descriptor.index, .entries}
        }

        if .buckets.isEmpty()
        {
            return {}
        }

        let buffer = ref .buffers[.current]
        return {.buckets.toSlice(), buffer.output, buffer.outputDescriptor.index, .entries}
    }

    // Makes the visibility words hold at least `slots` slots. Words created anew hold nothing the
    // first phase may read. A world without slots still gets a buffer, which the frame declares
    // to its graph.
    mtd reserveVisibility(device: IDevice, slots: u64) fail
    {
        if .visibility.isValid() and .visibilityCapacity >= slots
        {
            return
        }

        let capacity = try GpuCullBuffer.grownWords(slots, GpuCullBuffer.wordLimit(device))
        .releaseVisibility(device)
        .visibility           = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .Storage}, [])
        .visibilityDescriptor = try device.createBufferDescriptor(.visibility, 0, 0)
        .visibilityCapacity   = capacity
    }

    // Returns the word of the first node of the tree among the visibility words of `slots` slots:
    // their count rounded up, as `shaders/instancecull.swg` computes it.
    func nodeVisibility(slots: u64)->u64 => (slots + 1023) / 1024 * 1024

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
        .nodeHistoryBase      = 0
        .history              = false
    }

    // Discards obsolete measurements of this view before building the next demand batch.
    mtd updateDemandView(frame: *const CameraFrame, camera: OrbitCamera)
    {
        var view = StreamingDemandView{camera, frame.outputProjection, frame.outputWidth, frame.outputHeight,
                                       frame.explicitCamera, .demandView.generation}
        if not view.matches(ref .demandView)
        {
            view.generation += 1
        }

        .demandView = view
        if not view.matches(ref .sampledDemandView)
        {
            .measured = false
            .meshesMeasured = false
        }
    }

    mtd resetDemandView()
    {
        .demandView.generation += 1
        .measured = false
        .meshesMeasured = false
        .finalDemandSample = false
    }

    mtd resetCulledDraws()
    {
        .buckets.clear()
        .shadowBuckets.clear()
        .occludes         = false
        .history          = false
        .clusters         = false
        .cutDeclared      = false
        .seeded           = false
        .instanced        = false
        .instanceSecond   = false
        .instanceDeclared = false
        .entries          = 0
        .depthPyramid     = {}
    }

    // Reads one completed slot whose culling filter and producing view are still current.
    mtd readDemand(device: IDevice, slot: u32, revision, primitives: u64) fail
        where ends .demand
    {
        .measured      = false
        .meshesMeasured = false
        .demandReadbackBytes = 0
        if slot >= .buffers.count
        {
            return
        }

        let buffer = ref .buffers[slot]
        let count  = buffer.demandPrimitives
        defer buffer.demandPrimitives = 0
        if not count or count != primitives or buffer.demandRevision != revision or
           not .demandView.matches(ref buffer.demandView)
        {
            return
        }

        try buffer.sampleDemand(device)
        swap(ref .demand, ref buffer.samples)
        .demandReadbackBytes = buffer.sampleBytes
        .sampledDemandView = buffer.demandView

        .measured      = buffer.imageDemand
        .meshesMeasured = buffer.meshDemand
    }

    mtd release(device: IDevice)
        where ends .cut.frames
    {
        .occlusionPolicy.reset()
        for ref buffer in .buffers
        {
            buffer.release(device)
        }

        .buffers.clear()
        .buckets.clear()
        .pyramid.clear()
        .occludes       = false
        .instanced      = false
        .instanceSecond = false
        .measured       = false
        .meshesMeasured  = false
        .demand.clear()
        .imageDemandSlots.clear()
        .demandBatch       = 0
        .finalDemandSample = false
        .releaseVisibility(device)
        .cut.release(device)
        .clusters = false
        .clusterViews.clear()
        .clusterItems.clear()
        .gate.clear()
        .demanding.clear()
        .casterRooms.clear()
        .cameraRooms.clear()
        .casterPool = {}
        .cameraPool = {}
        .seedRoom   = {}
        .testRoom   = {}
    }

    // Returns the draws each cluster bucket of primitive `primitive`, of `clusters` clusters, holds
    // in a shadow view whose casters are seeded: what earlier frames asked for, or
    // `LeastCasterRoom` for each of `startCasters` instances before any did. Every view holds that
    // room, so the clusters of a whole mesh would reserve far more than its shadows draw: a caster
    // that finds no room draws its classic level, and its room grows for the next frame.
    mtd const casterRoomOf(primitive: u32, clusters: u64)->u64
    {
        let start = Math.min(clusters, LeastCasterRoom) * .startCasters
        return primitive < .casterRooms.count ? .casterRooms[primitive].of(start) : start
    }

    // Reports whether one more queued view of a mesh of `groups` groups and `clusters` clusters
    // keeps the queued views within `limit` words of the cut buffer, and counts it when it does.
    mtd reserveClusterView(groups, clusters, limit: u64)->bool
    {
        if .clusterViews.isEmpty()
        {
            .clusterViewWords = 0
        }

        let words = GpuClusterCut.queuedViewWords(groups, clusters)
        if words > limit - Math.min(.clusterViewWords, limit)
        {
            return false
        }

        .clusterViewWords += words
        return true
    }

    // Returns the draws each cluster bucket of primitive `primitive` holds for the camera's seeded
    // instances: what earlier frames asked for, or `start` before any did.
    mtd const cameraRoomOf(primitive: u32, start: u64)->u64
    {
        return primitive < .cameraRooms.count ? .cameraRooms[primitive].of(start) : start
    }

    // Returns the room of the cluster buckets of primitive `primitive` in a seeded shadow view,
    // made for it when it has none.
    mtd casterRoom(primitive: u32)->*MeasuredRoom
        where ends .casterRooms
    {
        while .casterRooms.count <= primitive
        {
            .casterRooms.add({})
        }

        return ref .casterRooms[primitive]
    }

    // Returns the room of the cluster buckets of primitive `primitive` for the camera's seeded
    // instances, made for it when it has none.
    mtd cameraRoom(primitive: u32)->*MeasuredRoom
        where ends .cameraRooms
    {
        while .cameraRooms.count <= primitive
        {
            .cameraRooms.add({})
        }

        return ref .cameraRooms[primitive]
    }
}

// A room of the cluster cut measured from what earlier frames asked for (std.prism.098): seeds,
// words of a value pool, or the draws of a run of buckets. A frame that asks for more than the
// room it was given grows the room past what it asked; frames that ask for less than half of it
// `DecayFrames` times in a row shrink it to half again what the last one asked, never below the
// floor its caller names. Between the two, the room stays, so that a demand near a bound does not
// make it switch back and forth.
struct MeasuredRoom
{
    room: u64 = MeasuredRoom.Unmeasured
    low:  u32     // Frames in a row that asked for less than half the room.
}

impl MeasuredRoom
{
    // Marks a room no frame has asked for yet.
    const Unmeasured = Swag.U64.Max

    // Frames in a row that must ask for less than half the room before it shrinks.
    const DecayFrames = 8_u32

    // Returns the room, `start` before a frame asked.
    mtd const of(start: u64)->u64 => .room == Unmeasured ? start : .room

    // Reports whether a frame measured the room.
    mtd const measured()->bool => .room != Unmeasured

    // Takes what a frame given `given` asked for, `asked`, and reports whether it lacked room.
    // The room never shrinks below `floor`.
    mtd observe(asked, given: u64, floor: u64 = 0)->bool => .take(asked, asked > given, given, floor)

    // Parts of a whole in a share ([[ofShare]]).
    const Whole = 65536_u64

    // Returns the room as a share of `full`, the room that holds everything a frame may ask for,
    // which changes with the views it seeds; `start` before a frame asked. Never more than `full`,
    // never none of a room that is not empty.
    mtd const ofShare(full: u64, start: u64 = Swag.U64.Max)->u64
    {
        if .room == Unmeasured
        {
            return Math.min(full, start)
        }

        return Math.min(full, Math.max((full * .room + Whole - 1) / Whole, 1))
    }

    // Takes what a frame given `given` of `full` asked for, `asked`, as a share of `full`
    // ([[ofShare]]), and reports whether it lacked room.
    mtd observeShare(asked, given, full: u64)->bool
    {
        if not full
        {
            return false
        }

        let share = (asked * Whole + full - 1) / full
        return .take(share, asked > given, given * Whole / full, 0)
    }

    // Takes what a frame asked for, `asked`, whether it lacked room, `short`, and the room it was
    // given, `given`, in the units of the room: grows the room past what it asked for when it
    // lacked room, and shrinks it to that when `DecayFrames` frames in a row asked for less than
    // half of it, never below `floor`.
    private mtd take(asked: u64, short: bool, given, floor: u64)->bool
    {
        let grown = asked + asked / 2
        if short
        {
            .room = .room == Unmeasured ? grown : Math.max(.room, grown)
            .low  = 0
            return true
        }

        if .room == Unmeasured
        {
            .room = given
        }

        if asked * 2 >= .room
        {
            .low = 0
            return false
        }

        .low += 1
        if .low >= DecayFrames
        {
            .room = Math.max(grown, floor)
            .low  = 0
        }

        return false
    }
}

impl GpuCullBuffer
{
    mtd const demandOf(primitive: u32, first: u64)->CullDemand
    {
        let scale = cast #bit (f32, .readbackData[first])
        let low   = .readbackData[first + 1]
        let high  = .readbackData[first + 2]
        return {scale, cast(f32, (cast(u64, high) << 32) | cast(u64, low)) / GpuCulling.CoverageUnit, primitive}
    }

    // Reads a completed slot once. Sorting compact records preserves the dense path's order
    // when several primitives contribute coverage to the same texture.
    mtd sampleDemand(device: IDevice) fail
    {
        if .sampledDemand
        {
            return
        }

        .samples.clear()
        if .compactDemand
        {
            try device.invalidateBuffer(.readback, 0, #sizeof(u32))
            let count = cast(u64, .readbackData[0])
            if count > .demandPrimitives
            {
                fail Errors.InvalidFormatError{"invalid compact instance demand count"}
            }

            .sampleBytes = (1 + count * Shading.CompactDemandWords) * #sizeof(u32)
            if count
            {
                try device.invalidateBuffer(.readback, #sizeof(u32), .sampleBytes - #sizeof(u32))
                .samples.reserve(count)
                for index in count
                {
                    let first = 1 + index * Shading.CompactDemandWords
                    .samples.add(.demandOf(.readbackData[first], first + 1))
                }

                .samples.sort(func(a, b: CullDemand)->s32 => a.primitive <=> b.primitive)
            }

            .measuredCount = count
        }
        else
        {
            .sampleBytes = .demandPrimitives * GpuCulling.DemandWords * #sizeof(u32)
            try device.invalidateBuffer(.readback, 0, .sampleBytes)
            .samples.resize(.demandPrimitives)
            .measuredCount = 0
            for ref sample, primitive in .samples
            {
                deref sample = .demandOf(cast(u32, primitive), primitive * GpuCulling.DemandWords)
                .measuredCount += sample.scale > 0 ? 1 : 0
            }
        }

        .sampledDemand = true
    }

    // Returns `inputWords` writable words of the culling input of frame slot `slot` of `buffers`,
    // whose work is complete, and makes its culled buffer hold at least `outputWords` words.
    func reserve(device: IDevice, buffers: *Array!{GpuCullBuffer}, slot: u32, inputWords, outputWords: u64)->[..] u32 fail
        where result from buffers
        where ends buffers
    {
        let limit          = wordLimit(device)
        let inputCapacity  = inputWords ? try grownWords(inputWords, limit) : 0
        let outputCapacity = outputWords ? try grownWords(outputWords, limit) : 0
        if buffers.count <= slot
        {
            buffers.resize(slot + 1)
        }

        let buffer = ref buffers[slot]
        if buffer.inputCapacity < inputWords
        {
            buffer.releaseInput(device)
            buffer.input = try device.createBuffer(BufferDesc{size: inputCapacity * #sizeof(u32), usage: .Storage, memory: .Upload}, [])
            buffer.inputDescriptor = try device.createBufferDescriptor(buffer.input, 0, 0)
            var bytes = try device.mapBuffer(buffer.input)
            buffer.data = Swag.makeSlice(cast([*] u32, bytes.buffer), inputCapacity)
            buffer.inputCapacity = inputCapacity
        }

        if buffer.outputCapacity < outputWords
        {
            buffer.releaseOutput(device)
            buffer.output           = try device.createBuffer(BufferDesc{size: outputCapacity * #sizeof(u32), usage: .Storage | .Indirect | .CopySource}, [])
            buffer.outputDescriptor = try device.createBufferDescriptor(buffer.output, 0, 0)
            buffer.outputCapacity   = outputCapacity
        }

        return buffer.data[0 until inputWords]
    }

    // Both the binding range and the shader's 32-bit word offsets bound the buffer.
    func wordLimit(device: IDevice)->u64
    {
        let bytes = device.features().maxStorageBufferBytes
        return bytes ? Math.min(bytes / #sizeof(u32), cast(u64, Swag.U32.Max)) : Swag.U32.Max
    }

    // Most words of the room that a large buffer leaves, unless a sixteenth of it is more.
    const GrowthWords = 4_u64 * 1024 * 1024

    // Leaves room for a later frame within the range one descriptor names: half of the words, or
    // less for a large buffer, whose half would take hundreds of megabytes.
    func grownWords(words, limit: u64)->u64 fail
    {
        if Math.max(words, 1) > limit
        {
            fail Errors.OverflowError{Errors.mkString(Format.toString("the draw buffer needs % words and the storage binding fits %", words, limit))}
        }

        let room = Math.min(words / 2, Math.max(words / 16, GrowthWords))
        return Math.min(Math.max(words + room, 1024), limit)
    }

    // Makes the slot's readback buffer hold the dense or compact demand.
    mtd reserveReadback(device: IDevice, words: u64, compact: bool) fail
    {
        if .readbackCapacity < words
        {
            .releaseReadback(device)
            let capacity = Math.max(compact ? words : words + words / 2, 256)
            .readback = try device.createBuffer(BufferDesc{size: capacity * #sizeof(u32), usage: .CopyDest | .Storage, memory: .Readback}, [])
            let bytes = try device.mapBuffer(.readback)
            .readbackData     = Swag.makeSlice(cast([*] const u32, bytes.buffer), capacity)
            .readbackCapacity = capacity
        }

        if compact and not .readbackDescriptor.isValid()
        {
            let bytes = Math.min(.readbackCapacity * #sizeof(u32), device.features().maxStorageBufferBytes)
            .readbackDescriptor = try device.createBufferDescriptor(.readback, 0, bytes)
        }

        .sampledDemand = false
        .compactDemand = compact
    }

    mtd release(device: IDevice)
    {
        device.destroyBuffer(.occlusionReadback)
        .occlusionReadback = {}
        .occlusionTicket = {}

        .releaseInput(device)
        .releaseOutput(device)
        .releaseReadback(device)
    }

    mtd releaseReadback(device: IDevice)
    {
        if .readback.isValid()
        {
            device.destroyDescriptor(.readbackDescriptor)
            device.destroyBuffer(.readback)
        }

        .readbackDescriptor = {}
        .readback         = {}
        .readbackData     = []
        .readbackCapacity = 0
        .demandPrimitives = 0
    }

    mtd releaseInput(device: IDevice)
    {
        if .input.isValid()
        {
            device.destroyDescriptor(.inputDescriptor)
            device.destroyBuffer(.input)
        }

        .input           = {}
        .inputDescriptor = {}
        .data            = []
        .inputCapacity   = 0
    }

    mtd releaseOutput(device: IDevice)
    {
        if .output.isValid()
        {
            device.destroyDescriptor(.outputDescriptor)
            device.destroyBuffer(.output)
        }

        .output           = {}
        .outputDescriptor = {}
        .outputCapacity   = 0
    }
}

// The compute pass that culls the instances of a frame into the lists of its buckets
// ([[GpuCulling]]), before the passes that draw them: a dispatch copies the arguments of the
// buckets from the input into the culled buffer and zeroes the streaming demand, then a dispatch
// culls the slots, or with the hierarchy of boxes over the slots ([[InstanceTree]]), one dispatch
// per level tests the children of the nodes the level above kept, from the root down to the
// slots. The second phase of occlusion culls the slots alone, against the depth pyramid, once a
// dispatch zeroes the arguments of the tree's levels again. The last phase copies the demand to
// the readback buffer of the frame slot.
struct InstanceCullPass
{
    pipelines:  [2] PipelineHandle     // The reset, then the culling.
    input:      GraphResource          // The frame's culling input, imported.
    output:     GraphResource          // Its culled buffer, imported.
    visibility: GraphResource          // The visibility words of the view, imported, with occlusion.
    pyramid:    GraphResource          // The depth pyramid the second phase reads.
    buffer:     BufferHandle           // The culled buffer.
    readback:    BufferHandle           // Where the final phase writes demand.
    occlusionReadback: BufferHandle     // One optional result of the second phase.
    compact:     PipelineHandle
    compactTarget: Descriptor
    groups:     u32                    // Without a tree, the workgroups over the slots.
    firstFlat:  u32                    // First slot scanned after the prefix covered by the tree.
    levels:     u32                    // With one, the levels of its nodes,
    leaves:     u32                    // and the nodes of the widest.
    constants:  Shading.InstanceCullPush
}

impl IRenderPass for InstanceCullPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var barrier = Barrier.ofBuffer(.buffer, .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute

        // The first phase copies the arguments and zeroes the demand and the counts of the tests;
        // the second zeroes the arguments of the tree's levels alone.
        var constants = .constants
        var reset     = constants
        reset.slotCount = 0
        reset.demand    = Shading.NoCullDemand
        reset.step      = 0
        if .pyramid.isValid()
        {
            constants.pyramid = graph.textureDescriptor(.pyramid).index
        }
        else
        {
            reset.slotCount = .constants.blocks() * cast(u32, GpuCulling.ArgumentWords)
            reset.demand    = constants.demand
            reset.step      = 1
        }

        // A pass of the shadow views that only seeds the cut has no arguments to copy.
        var words = reset.slotCount + (reset.demand != Shading.NoCullDemand ? reset.demandWords : 0)
        if reset.scratch != Shading.NoCullCounter
        {
            words = Math.max(words, InstanceTree.MaxLevels * 4)
        }

        if words
        {
            commands.setPipeline(.pipelines[0])
            commands.setPushConstants(reset)
            commands.dispatch((words + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize)
            commands.barrier(barrier)
        }

        // The shadow views take one row of groups each, at the root of the tree or over the slots.
        let rows = constants.phase == Shading.InstanceCullPhase.ShadowViews ? constants.viewCount : 1
        commands.setPipeline(.pipelines[1])
        if not .levels
        {
            commands.setPushConstants(constants)
            commands.dispatch(.groups, rows)
        }

        else if .firstFlat < constants.slotCount
        {
            // The flat suffix and the tree append to the same lists without resetting them.
            var tail = constants
            tail.tree = Shading.NoCullTree
            tail.step = .firstFlat
            commands.setPushConstants(tail)
            commands.dispatch((constants.slotCount - .firstFlat + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize, rows)
            commands.barrier(barrier)
        }

        // Each level below the root takes a workgroup per node the level above kept, in rows when
        // the views could keep more nodes than one row of a dispatch holds.
        let folds = cast(u64, .leaves) * rows > GpuCulling.GroupRow
        for index in .levels
        {
            let level = .levels - 1 - index
            constants.step = level
            if index and folds
            {
                reset.step = GpuCulling.FoldLevel + level
                commands.barrier(barrier)
                commands.setPipeline(.pipelines[0])
                commands.setPushConstants(reset)
                commands.dispatch(1)
                commands.setPipeline(.pipelines[1])
            }

            commands.setPushConstants(constants)
            if index == 0
            {
                commands.dispatch(1, rows)
            }
            else
            {
                commands.barrier(barrier)
                commands.barrier(Barrier.ofBuffer(.buffer, .ShaderWrite, .IndirectArgument))
                commands.dispatchIndirect(.buffer, (cast(u64, constants.scratch) + 2 + cast(u64, level) * 4) * #sizeof(u32))
                commands.barrier(Barrier.ofBuffer(.buffer, .IndirectArgument, .ShaderWrite))
            }
        }

        if .readback.isValid()
        {
            if .compact.isValid()
            {
                commands.barrier(Barrier.ofBuffer(.buffer, .ShaderWrite, .ShaderRead))
                commands.barrier(Barrier.ofBuffer(.readback, .Undefined, .ShaderWrite))
                commands.setPipeline(.compact)
                var push = Shading.CompactInstanceDemand{constants.output.descriptor, .compactTarget.index, constants.demand, 0}
                commands.setPushConstants(push)
                commands.dispatch(1)
                commands.barrier(Barrier.ofBuffer(.readback, .ShaderWrite, .ShaderWrite))
                push.primitives = constants.demandWords / Shading.DemandWords
                let groups = (push.primitives + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize
                commands.setPushConstants(push)
                commands.dispatch(Math.min(groups, Shading.GroupRow), (groups + Shading.GroupRow - 1) / Shading.GroupRow)
                commands.barrier(Barrier.ofBuffer(.readback, .ShaderWrite, .HostRead))
                commands.barrier(Barrier.ofBuffer(.buffer, .ShaderRead, .ShaderWrite))
            }
            else
            {
                commands.barrier(Barrier.ofBuffer(.buffer, .ShaderWrite, .CopySource))
                commands.copyBuffer(.buffer, cast(u64, constants.demand) * #sizeof(u32), .readback, 0, cast(u64, constants.demandWords) * #sizeof(u32))
                commands.barrier(Barrier.ofBuffer(.buffer, .CopySource, .ShaderWrite))
            }
        }

        if .occlusionReadback.isValid()
        {
            commands.barrier(Barrier.ofBuffer(.buffer, .ShaderWrite, .CopySource))
            commands.copyBuffer(.buffer, (cast(u64, constants.scratch) - 1) * #sizeof(u32),
                                .occlusionReadback, 0, #sizeof(u32))
            commands.barrier(Barrier.ofBuffer(.buffer, .CopySource, .ShaderWrite))
        }

    }
}

// Returns the pipeline that draws a bucket in `pass`.
private func bucketPipeline(bucket: *const CullBucket, pass: ShadingPass)->u32
{
    switch pass
    {
    case .Depth:      return bucket.depth
    case .GBuffer:    return bucket.gbuffer
    case .Visibility: return bucket.visibility
    default:          return bucket.shading
    }
}

// Records the indirect draws of the buckets `buckets` of `draws` with the pipeline each bucket has
// for `pass`: the depth prepass, the G-buffer pass, the visibility pass or the opaque forward
// pass, which leaves the buckets the visibility buffer resolves. With `second`, the draws read the
// second list of each bucket, which the second phase of occlusion fills.
//
// The visibility pass names each instance by the position of its entry in the lists, after the
// frame's CPU draws ([[VisibilityPass]]).
func recordCulledDraws(renderer: *const Renderer, buckets: [..] const CullBucket, pass: ShadingPass, commands: *CommandList, frameRecord: u32, second = false)
    where ends commands.commands
{
    let draws     = ref renderer.recordedDraws
    var pipeline  = Swag.U32.Max
    var constants = draws.constants
    constants.frame        = frameRecord
    constants.drawSlots    = draws.culled.entry
    constants.levelFade    = 0
    constants.casterOffset = 0

    // The buckets of instances and of classic levels draw first, each with one indexed indirect
    // command: a draw whose count comes from the GPU can leave that count to the indexed indirect
    // draws after it on some drivers (lavapipe), which would draw none of their instances after a
    // bucket of clusters that drew nothing.
    //
    // The GPU decides what each bucket draws, and most of them draw nothing in a frame: a change of
    // pipeline then costs more than the draws. Each round draws the buckets of a pipeline together.
    var order: Array!{u64}
    order.reserve(buckets.count)
    for bucket, index in buckets
    {
        if pass == .Opaque and bucket.resolve != PipelineCache.Missing
        {
            continue
        }

        // The software rasterization draws the lists of a software bucket ([[VisibilityRaster]]).
        if pass == .Visibility and (second ? bucket.secondSoftware : bucket.software)
        {
            continue
        }

        if second and bucket.seededClassic and (pass != .GBuffer or not bucket.secondArguments)
        {
            continue
        }

        let round = bucket.chunk == ClusterPagePool.NoChunk ? 0_u64 : 1_u64
        order.add((round << 63) | (cast(u64, bucketPipeline(bucket, pass)) << 32) | index)
    }

    order.sort()
    for key in order
    {
        let bucket = ref buckets[key & Swag.U32.Max]
        let drawn  = bucketPipeline(bucket, pass)

        // Clusters the mesh stages draw read the cut's draws themselves.
        var meshed = PipelineCache.Missing
        switch pass
        {
        case .Depth:      meshed = bucket.meshDepth
        case .Opaque:     meshed = bucket.meshShading
        case .GBuffer:    meshed = bucket.meshGBuffer
        case .Visibility: meshed = bucket.meshVisibility
        default:          break
        }

        if bucket.chunk != ClusterPagePool.NoChunk and meshed != PipelineCache.Missing
        {
            renderer.meshPipelines.bind(commands, meshed)
            pipeline = Swag.U32.Max
            constants.visibilityDraw = cast(u32, draws.keys.count) + bucket.entry
            recordCutClusters(renderer, bucket, constants, commands, second)
            continue
        }

        if drawn != pipeline
        {
            renderer.pipelines.bind(commands, drawn)
            pipeline = drawn
        }

        // The classic level of the camera's seeded instances that draw it: one instanced draw of
        // its indices, whose instances are places in the slots of the bucket. They draw in the
        // first phase and, in the G-buffer, again for newly exposed instances.
        let gpu = ref renderer.primitives[bucket.primitive]
        if bucket.seededClassic
        {
            let level = ref renderer.meshLevels[bucket.level]
            commands.setVertexBuffer(0, level.vertices, cast(u32, #sizeof(Vertex)))
            if level.extras.isValid()
            {
                commands.setVertexBuffer(1, level.extras, gpu.extraStride)
            }

            commands.setIndexBuffer(level.indices, .U32)
            constants.draw           = second ? bucket.secondPosition : bucket.position
            constants.material       = gpu.material
            constants.visibilityDraw = cast(u32, draws.keys.count) + bucket.entry
            commands.setPushConstants(constants)
            commands.drawIndexedIndirect(draws.culled.buffer, cast(u64, second ? bucket.secondArguments : bucket.arguments) * #sizeof(u32), 1)
            continue
        }

        if bucket.chunk != ClusterPagePool.NoChunk
        {
            // Each cluster is one draw of the indices of its page, from the corner address of the
            // page, whose first instance is its place in the slots of the bucket.
            commands.setIndexBuffer(renderer.clusterPages.chunks[bucket.chunk].words, .U16)

            // A draw of a second list names the place of the cluster in the first list as its
            // first instance, whose slot and identifier it takes.
            constants.draw           = bucket.position
            constants.material       = gpu.material
            constants.visibilityDraw = cast(u32, draws.keys.count) + bucket.entry
            commands.setPushConstants(Shading.PagedPush{forward: constants, pages: [renderer.clusterPages.chunks[bucket.chunk].storage.index, 0, 0, 0]})
            let arguments = cast(u64, second ? bucket.secondArguments : bucket.arguments) * #sizeof(u32)
            let count     = cast(u64, second ? bucket.secondCount : bucket.count) * #sizeof(u32)
            commands.drawIndexedIndirectCount(draws.culled.buffer, arguments, draws.culled.buffer, count, bucket.capacity)
            continue
        }

        let level  = bucket.level == NoLevel ? null : ref renderer.meshLevels[bucket.level]
        let extras = level ? level.extras : gpu.extras
        commands.setVertexBuffer(0, level ? level.vertices : gpu.vertices, cast(u32, #sizeof(Vertex)))
        if extras.isValid()
        {
            commands.setVertexBuffer(1, extras, gpu.extraStride)
        }

        commands.setIndexBuffer(level ? level.indices : gpu.indices, .U32)
        constants.draw           = second ? bucket.secondPosition : bucket.position
        constants.material       = gpu.material
        constants.visibilityDraw = cast(u32, draws.keys.count) + bucket.entry + (second ? draws.culled.entries : 0)
        commands.setPushConstants(constants)
        commands.drawIndexedIndirect(draws.culled.buffer, cast(u64, second ? bucket.secondArguments : bucket.arguments) * #sizeof(u32), 1)
    }
}

// The instance culling of the camera's opaque draws on the GPU ([[GpuCulling]]).
impl Renderer
{
    const SwagLod        = #run swagFile("lod.swg", #include("shaders/lod.swg"))
    const SwagCutRecords = #run swagFile("cutrecords.swg", #include("shaders/cutrecords.swg"))

    const OcclusionPyramidShaders = ShaderSources{compute: #run screenShader("reduceDepth", "hzb.swg", #include("shaders/hzb.swg"), [1]), name: "hzb.comp"}

    private const InstanceCullModes    = 2     // The reset, then the culling.
    private const InstanceCullSwag: [InstanceCullModes] StageSource = #run [instanceCullSwag("resetInstances"), instanceCullSwag("cullInstances")]
    private const CompactDemandShaders = ShaderSources{compute: #run instanceCullSwag("compactInstanceDemand"), name: "instance-demand.comp"}

    func supportsInstanceCulling(features: DeviceFeatures)->bool
    {
        return features.compute and
               features.indirect and
               features.storageBuffers and
               features.maxPushConstantBytes >= #sizeof(Shading.InstanceCullPush)
    }

    // Returns the text of a stage of the culling.
    private func instanceCullSwag(entry: string)->StageSource
    {
        return stageOf(entry, [SwagCommon, SwagCullRecords, SwagLod, SwagCutRecords, swagFile("instancecull.swg", #include("shaders/instancecull.swg"))])
    }

    // Returns the stage of the reset or of the culling.
    func instanceCullShaders(mode: u64)->ShaderSources
    {
        return {compute: InstanceCullSwag[mode], name: "instancecull.comp"}
    }

    func prepareVisibilityPipelines(device: Gpu.IPipelinePreparation, features: DeviceFeatures)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        if not supportsInstanceCulling(features)
        {
            return
        }

        ClusterCutTables.queuePipelines(device)
        for index in InstanceCullModes
        {
            device.prepareCompute({shaders: instanceCullShaders(index), pushConstantBytes: cast(u32, #sizeof(Shading.InstanceCullPush))})
        }

        if features.storageTextures and features.sampledDepth
        {
            device.prepareCompute({shaders: OcclusionPyramidShaders, pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }
    }

    // Returns what the camera culling of a frame with `settings` of a world of `slots` instance
    // slots leaves to the GPU: nothing when the settings or the device do not cull on the GPU,
    // when the frame picks, and when the frame draws through the visibility buffer (std.prism.028)
    // and the lists of the world could hold more entries than its texels name
    // ([[VisibilityPass.MaxCulledIds]]). While images stream, the GPU measures the instances it
    // keeps for their plan ([[GpuCulling]]); while meshes stream, the frame cuts the camera's
    // cluster hierarchies beside them. With `seeding`, a frame that culls and cuts on the GPU
    // seeds the cut's views of the primitives of that set ([[refreshClusterSeeds]]) from the
    // instances it culls: their slots leave the camera's CPU culling.
    mtd const cullFilter(settings: *const RenderSettings, picking: bool, slots: u64, seeding: maybe *const ClusterSeedSet = null)->CullFilter
        where result from me or seeding
    {
        if settings.mode == .Overlays
        {
            return {hidden: true}
        }

        let features     = .device.features()
        let named        = not .visibilityBufferFor(settings) or slots * .cullInstancePrimitives * 2 <= VisibilityPass.MaxCulledIds
        let shadersReady = not .deferredPipelines or .instanceCullReady.isRaised()
        let active       = settings.gpuCulling and
                           shadersReady and
                           not picking and
                           named and
                           supportsInstanceCulling(features) and
                           not .cullPrimitives.isEmpty()
        let clusters = settings.gpuCulling and
                       not picking and
                       .meshStreaming and
                       .meshStreaming.hasClusters and
                       shadersReady and
                       (not .deferredPipelines or .clusterCutReady.isRaised()) and
                       .clusterCutFeatures()
        if seeding and
           active and
           clusters and
           seeding.built and
           seeding.count and
           seeding.source == .cullRevision
        {
            return {active, seeding.primitives.toSlice(), seeding.meshes.toSlice(), seeding.revision, clusters, seeding}
        }

        return {active, .cullPrimitives.toSlice(), .cullMeshes.toSlice(), .cullRevision, clusters}
    }

    // A standalone deferred mesh can have one fixed stream when it will never cook a
    // smaller level. Eligibility survives residency changes so a cold mesh can report demand.
    mtd const cullsFixedStream(primitive: u64)->bool
    {
        if let streaming = .meshStreaming
        {
            if primitive < streaming.byPrimitive.count
            {
                let mesh = streaming.byPrimitive[primitive]
                if mesh != MeshStreaming.NotStreamed
                {
                    let streamed = ref streaming.meshes[mesh]
                    return streamed.file and streamed.file.indexCount and not streamed.file.terrain and
                           not streamed.file.hlod and not streamed.backing and
                           (not streaming.canCook(streamed) or not MeshCook.canSimplify(streamed.file.indexCount))
                }
            }
        }

        return false
    }

    // Decides which primitives may use a full-detail GPU instance bucket for this upload.
    mtd refreshCullEligibility()
        where ends .cullMeshes
        where ends .cullPrimitives
    {
        .cullPrimitives.clear()
        .cullMeshes.clear()
        .cullPrimitives.reserve(.primitives.count)
        .cullMeshes.reserve(.meshFirst.count - 1)
        .cullRevision += 1
        .cullInstancePrimitives = 0
        .cullsFixedStreams      = false
        let streaming = .meshStreaming
        for gpu, index in .primitives
        {
            let streamed = streaming and
                           index < streaming.byPrimitive.count and
                           streaming.byPrimitive[index] != MeshStreaming.NotStreamed
            let fixed = streamed and .cullsFixedStream(index) and not .materials[gpu.material].transparent
            .cullPrimitives.add(fixed or (gpu.indexCount != 0 and
                                          not streamed and
                                          not gpu.levelCount and
                                          not .materials[gpu.material].transparent))
            .cullsFixedStreams = .cullsFixedStreams or fixed
        }

        for mesh in .meshFirst.count - 1
        {
            var every = true
            var drawn = 0_u64
            for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1]
            {
                if .cullPrimitives[primitive]
                {
                    drawn += 1
                }
                else
                {
                    every = false
                }
            }

            .cullMeshes.add(every)
            .cullInstancePrimitives = Math.max(.cullInstancePrimitives, drawn)
        }
    }

    // Reports whether a frame that culls on the GPU, in the screen-space path when `screenSpace`
    // is set, also culls in two phases against the depth it draws first ([[GpuCulling]]): with
    // [[Prism.RenderSettings.gpuOcclusion]], on a device that builds the depth pyramid, when the
    // pyramid can reduce the depth the shading is drawn against: the single-sampled G-buffer, or a
    // scene depth whose sample count shaders may read.
    mtd const occludesFor(screenSpace: bool, sceneSamples: u32)->bool
    {
        let features = .device.features()
        let samples = sceneSamples ? sceneSamples : Math.max(.settings.samples, 1)
        if not .settings.gpuOcclusion or
           not features.storageTextures or
           not features.sampledDepth or
           (.deferredPipelines and not .occlusionPyramidPipeline.isValid())
        {
            return false
        }

        if screenSpace
        {
            return samples == 1
        }

        return samples == 1 or ((samples & (samples - 1)) == 0 and (features.sampledDepthSamples & samples) != 0)
    }

    // Sorts the primitives the GPU draws into the buckets of the frame of frame slot `slot`, and
    // writes the arguments, positions and buckets the culling pass reads into the culling input
    // of the slot, with the frustum of the frame. Leaves no bucket when the frame does not cull on
    // the GPU. The draw table of the frame must be uploaded and the draws prepared, which chose
    // the pipelines' sampling.
    //
    // A frame that cuts cluster hierarchies on the GPU prepares the cut first; its instances are
    // culled into the cut buffer, after the cut's words, and their buckets follow the cut's
    // ([[GpuCulling]]). While images stream, the pass also measures the demand of the instances
    // it keeps, which the frame that next takes the slot reads back.
    mtd prepareCulledDraws(world: *const RenderWorld, frame: *const CameraFrame, slot: u32, screenSpace: bool) fail
    {
        // The visibility words hold the frame before's only when the frame before occluded.
        let culling = ref .gpuCulling
        let history = culling.history
        culling.resetCulledDraws()
        try culling.readDemand(.device, slot, .cullRevision, .primitives.count)
        let table = .drawTable()
        let slots = world.slotCount()
        var visible: Array!{u32}
        if frame.gpuCulling and world.still and not world.stillBlocks.isEmpty() and table.cullRecords.count == slots
        {
            visible.add(table.meshCounts.toSlice())
            world.cameraCounts(CullPlanes.from(frame.viewProjection), ref visible)
        }

        let counts = visible.isEmpty() ? table.meshCounts.toSlice() : visible.toSlice()
        if frame.gpuClusters and slots
        {
            try .prepareClusterDraws(world, frame, slot, screenSpace, history, counts)
        }

        if not frame.gpuCulling or not slots or table.cullRecords.count != slots
        {
            if culling.occlusionPolicy.active
            {
                culling.occlusionPolicy.reset()
            }

            return
        }

        // A bucket holds an entry for every undeformed slot that places its mesh with its
        // mirroring. Its position is relative to the instance lists until they are placed.
        var buckets: Array!{CullBucket}
        var entries = 0_u64
        var mirrors: Array!{bool}
        for mesh in .meshFirst.count - 1
        {
            for mirrored in 2_u32
            {
                let index    = cast(u64, mesh) * 2 + mirrored
                let capacity = index < counts.count ? counts[index] : 0
                if not capacity
                {
                    continue
                }

                for primitive in .meshFirst[mesh] until .meshFirst[mesh + 1] where .cullPrimitives[primitive]
                {
                    let gpu     = ref .primitives[primitive]
                    let level   = gpu.levelCount == 1 ? gpu.levelFirst : NoLevel
                    let indices = level == NoLevel ? gpu.indices : .meshLevels[level].indices
                    if not indices.isValid()
                    {
                        continue
                    }

                    let isStored  = .visibilityWanted and .visibilityStorage(gpu, level) != null
                    let pipelines = try .cameraPipelines(gpu, mirrored == 1, false, false, screenSpace, false, forward: not isStored)
                    if not try .cameraPipelinesReady(gpu, pipelines)
                    {
                        continue
                    }

                    // The resolve shades the bucket as it shades a CPU draw of the primitive.
                    let isResolved = isStored and pipelines.resolve != PipelineCache.Missing and
                                     try .materialPipelineReady(pipelines.resolve, ref .pipelines, optional: true)

                    buckets.add(CullBucket{primitive: primitive,
                                           level: level,
                                           depth: pipelines.depth,
                                           shading: pipelines.shading,
                                           gbuffer: isResolved ? pipelines.gbuffer : try .unrecordedGBuffer(gpu, pipelines, not isStored, mirrored == 1, false, false, false),
                                           visibility: pipelines.visibility,
                                           resolve: isResolved ? pipelines.resolve : PipelineCache.Missing,
                                           position: cast(u32, entries),
                                           capacity: cast(u32, capacity)})
                    mirrors.add(mirrored == 1)
                    entries += capacity
                }
            }
        }

        // Measure streaming demand even before a primitive or its pipeline is resident.
        // Fixed meshes and meshes that seed cuts both use the same GPU feedback.
        let seeding = culling.seeded
        let images  = .imageStreaming and .imageStreaming.active.items.count != 0
        let meshes  = seeding or (.cullsFixedStreams and .meshStreaming and not .meshStreaming.active.items.isEmpty())
        let demands = images or meshes
        if buckets.isEmpty() and not demands
        {
            return
        }

        // The entries of the instances follow those of the clusters the cut draws.
        let clusterEntries = cast(u64, culling.entries)

        // The texels of the visibility buffer name the CPU draws, then the entries of both lists.
        // The culling filter bounds the entries before the camera culls; a frame of more draws
        // than the rest of the names leaves the visibility buffer, the GPU having its instances.
        let total = clusterEntries + entries
        if .visibilityFrame and .drawKeys.count + total + entries > VisibilityPass.MaxIds
        {
            try .leaveVisibilityBuffer()
            for ref bucket in buckets
            {
                bucket.visibility = PipelineCache.Missing
                bucket.resolve    = PipelineCache.Missing
            }
        }

        // The input holds the arguments of each bucket with no instance, the first entry of each,
        // the bucket of each primitive, then the frustum. With occlusion, the second lists follow
        // the first ones, in the arguments and the first entries. The culled buffer holds, from
        // its base, the arguments, the demand, then the instance lists; the second lists start
        // past the entries of every first list, those of the cut's clusters included.
        // Cluster and instance buckets share the second draw pass. If the cut
        // had room for the first phase alone, keep all the camera draws in it.
        let count = cast(u64, buckets.count)
        let arguments = count * GpuCulling.ArgumentWords
        let mapWords = .primitives.count * 2
        let cameraWords = #sizeof(Shading.CullCamera) / #sizeof(u32)
        let demandWords = demands ? .primitives.count * GpuCulling.DemandWords : 0
        let scratchWords = table.tree.scratchWords(1)
        let hierarchy = culling.treeCulling and table.hasHierarchy()
        let nodeBase  = GpuCulling.nodeVisibility(slots)
        let visibilityWords = nodeBase + (hierarchy ? table.tree.nodeCount : 0)
        let limit = GpuCullBuffer.wordLimit(.device)
        // The extra lists and the visibility table are optional for a classic
        // cull. Its first lists can draw the entire frustum within a shorter binding.
        let fitsSecond = (arguments + count) * 2 + mapWords + cameraWords <= limit and
                         arguments * 2 + demandWords + total + entries + scratchWords <= limit and
                         visibilityWords <= limit
        let requested = not buckets.isEmpty() and .occludesFor(screenSpace, frame.samples) and
                        (culling.clusters ? culling.occludes : fitsSecond)
        let policy    = ref culling.occlusionPolicy
        let adaptive  = requested and slots >= OcclusionPolicy.MinSlots and not culling.clusters and not .meshFrame and not .meshStreaming and not .imageStreaming
        try policy.begin(.device, culling.buffers.toSlice(), slot, frame, world, .cullRevision, adaptive)
        let occludes    = requested and policy.occludes()
        let blocks      = occludes ? count * 2 : count
        let lists       = blocks * GpuCulling.ArgumentWords
        let map         = lists + blocks
        let frustum     = map + mapWords
        let inputs      = frustum + cameraWords
        let outputWords = lists + demandWords + entries + (occludes ? total : 0)
        let counted     = outputWords + scratchWords
        let words       = try GpuCullBuffer.reserve(.device, ref culling.buffers, slot, inputs, culling.clusters ? 0 : counted)
        let buffer      = ref culling.buffers[slot]
        culling.current = slot

        var base       = 0_u64
        var output     = buffer.output
        var descriptor = buffer.outputDescriptor.index
        if culling.clusters
        {
            base       = try culling.cut.reserveTail(.device, counted)
            output     = culling.cut.output()
            descriptor = culling.cut.buffer.descriptor.index
        }

        // A primitive the GPU culls without a ready bucket is measured all the same, as the CPU
        // measures its draws.
        // A seeded primitive seeds the cut's views of its instances ([[ClusterSeeding]]).
        for primitive in .primitives.count
        {
            var mark = demands and primitive < .cullPrimitives.count and .cullPrimitives[primitive] ? GpuCulling.DemandOnly : GpuCulling.NoBucket
            if seeding and
               primitive < culling.seeds.count and
               culling.seeds[primitive].mesh != Shading.CutNone
            {
                mark = GpuCulling.Seed
            }

            words[map + primitive * 2]     = mark
            words[map + primitive * 2 + 1] = mark
        }

        func writeArguments(words: [..] u32, block: u64, indexCount: u32)
        {
            let first = block * GpuCulling.ArgumentWords
            words[first]     = indexCount
            words[first + 1] = 0
            words[first + 2] = 0
            words[first + 3] = 0
            words[first + 4] = 0
        }

        let first = base + lists + demandWords
        for ref bucket, index in buckets
        {
            let indexCount = bucket.level == NoLevel ? .primitives[bucket.primitive].indexCount : .meshLevels[bucket.level].indexCount
            bucket.entry     = cast(u32, clusterEntries) + bucket.position
            bucket.position  += cast(u32, first)
            bucket.arguments = cast(u32, base + index * GpuCulling.ArgumentWords)
            writeArguments(words, index, indexCount)
            words[lists + index] = bucket.position
            words[map + cast(u64, bucket.primitive) * 2 + (mirrors[index] ? 1 : 0)] = cast(u32, index)
            if occludes
            {
                let second = count + index
                bucket.secondPosition  = bucket.position + cast(u32, total)
                bucket.secondArguments = cast(u32, base + second * GpuCulling.ArgumentWords)
                writeArguments(words, second, indexCount)
                words[lists + second] = bucket.secondPosition
            }
        }

        culling.buckets.add(buckets.toSlice())
        culling.entries = cast(u32, total)

        // The planes of the camera culling, so that both keep the same instances, then the rows
        // of the transform the passes draw with, which the second phase projects boxes with, then
        // what the demand is measured with, as the streaming measures the camera's draws.
        deref cast(*Shading.CullCamera, ref words[frustum]) = {planes: {planesOf(Frustum3.fromMatrix(frame.viewProjection))},
                                                               toClip: numbersOf(frame.viewProjection), eye: numbersOf(.lodEye), pixels: .lodPixels,
                                                               area: cast(f32, frame.outputWidth) * frame.outputHeight}

        try .device.flushBuffer(buffer.input, 0, inputs * #sizeof(u32))
        try .prepareInstanceCullPipelines(occludes)

        // The demand goes back through the readback buffer of the slot.
        buffer.demandBatch      = 0
        buffer.demandPrimitives = 0
        if demands
        {
            // Small catalogs and mostly visible views use a single copy.
            let compactWords = 1 + .primitives.count * Shading.CompactDemandWords
            let sparse = .primitives.count >= 1024 and
                         (not (culling.measured or culling.meshesMeasured) or buffer.measuredCount <= .primitives.count / 4) and
                         compactWords * #sizeof(u32) <= .device.features().maxStorageBufferBytes
            let compact = sparse and try .prepareCompactInstanceDemand()
            try buffer.reserveReadback(.device, compact ? compactWords : demandWords, compact)
            buffer.demandPrimitives = .primitives.count
            buffer.demandView       = culling.demandView
            buffer.demandRevision   = .cullRevision
            buffer.imageDemand      = images
            buffer.meshDemand       = meshes
        }

        // Words created anew by the reservation hold no visibility. The words of the nodes of the
        // tree follow the room of the slots, which stays in place while a few slots come and go.
        let remembered = occludes and history and culling.visibilityCapacity >= visibilityWords and
                         (not hierarchy or culling.nodeHistoryBase == nodeBase)
        if occludes
        {
            try culling.reserveVisibility(.device, visibilityWords)
            culling.nodeHistoryBase = hierarchy ? nodeBase : 0
        }

        let sample = occludes and policy.due() and counted < buffer.outputCapacity and
                     try buffer.prepareOcclusionReadback(.device)
        if sample
        {
            buffer.occlusionEpoch  = policy.epoch
            buffer.occlusionTicket = {}
            policy.next = policy.age + OcclusionPolicy.Interval
        }

        culling.instanced      = true
        culling.instanceSecond = occludes
        culling.occludes       = culling.occludes or occludes
        with ref culling.pass
        {
            .pipelines = me.instanceCullPipelines
            .buffer    = output
            .readback  = demands and not occludes ? buffer.readback : BufferHandle{}
            .compact   = demands and buffer.compactDemand ? me.compactInstanceDemandPipeline : PipelineHandle{}
            .compactTarget = buffer.readbackDescriptor
            .pyramid   = {}
            .groups    = cast(u32, (slots + GpuCulling.GroupSize - 1) / GpuCulling.GroupSize)
            .firstFlat = hierarchy ? cast(u32, table.firstFlatSlot()) : 0
            .levels    = hierarchy ? table.tree.levels : 0
            .leaves    = hierarchy ? table.tree.leaves : 0
            .constants = Shading.InstanceCullPush{drawTable: table.binding(),
                                                  cullTable: table.cullBinding(),
                                                  boxes: table.primitiveBoxes.descriptor.index,
                                                  meshes: table.meshPrimitives.descriptor.index,
                                                  input: buffer.inputDescriptor.index,
                                                  output: descriptor,
                                                  slotCount: cast(u32, slots),
                                                  bucketCount: cast(u32, count),
                                                  frustum: cast(u32, frustum),
                                                  phase: occludes ? .First : .FrustumOnly,
                                                  history: remembered ? Shading.CullHistoryValid : 0,
                                                  base: cast(u32, base),
                                                  demand: demands ? cast(u32, base + lists) : Shading.NoCullDemand,
                                                  demandWords: cast(u32, demandWords),
                                                  tree: hierarchy ? table.tree.buffer.descriptor.index : Shading.NoCullTree,
                                                  scratch: cast(u32, base + outputWords + (sample ? 1 : 0))}
            // Streaming sums the coverage of all frustum-visible instances, including boxes
            // that miss the sample centers individually. Do not remove them before measurement.
            if not demands and frame.samples == 1 and frame.width and frame.height and me.device is VulkanDevice
            {
                .constants.history |= Shading.CullSampleCenters
                .constants.viewSize = [frame.width, frame.height]
            }

            if seeding
            {
                .constants.seedBase     = culling.cut.constants.seedBase
                .constants.seedCapacity = culling.cut.constants.seedCapacity
                .constants.cutViews     = culling.cut.constants.viewCount
                .constants.seeds        = descriptor
                .constants.cutTable     = culling.cut.constants.views
                .constants.cutFrame     = culling.cut.constants.frameTable
            }

            if occludes
            {
                .constants.visibility = culling.visibilityDescriptor.index
            }
        }

        if occludes
        {
            let layout = HzbLayout.forCulling(frame.width, frame.height)
            culling.secondPass = culling.pass
            culling.secondPass.readback = demands ? buffer.readback : BufferHandle{}
            culling.secondPass.occlusionReadback = sample ? buffer.occlusionReadback : BufferHandle{}
            with culling.secondPass.constants
            {
                .phase       = .Second
                if sample
                {
                    .history |= Shading.CullMeasureHidden
                }

                .sampler     = me.clampEntry.index
                .levels      = layout.levels
                .viewSize    = [frame.width, frame.height]
                .pyramidSize = [layout.width, layout.height]
            }
        }
    }

    mtd const awaitsInstanceCulling(settings: *const RenderSettings)->bool
    {
        return .deferredPipelines and
               settings.gpuCulling and
               not .instanceCullReady.isRaised() and
               supportsInstanceCulling(.device.features())
    }

    // A view whose cull is still cooking keeps the CPU instance list.
    mtd adoptInstanceCullPipelines(device: *VulkanDevice)
    {
        for index in InstanceCullModes where not .instanceCullPipelines[index].isValid()
        {
            .instanceCullPipelines[index] = device.adoptCompute({shaders: instanceCullShaders(index),
                                                                 pushConstantBytes: cast(u32, #sizeof(Shading.InstanceCullPush))})
            if not .instanceCullPipelines[index].isValid()
            {
                break
            }
        }

        if .instanceCullPipelines[1].isValid()
        {
            discard .instanceCullReady.raise()
        }
    }

    // The second phase may finish cooking after the frustum pass is already in use.
    mtd adoptOcclusionPyramid(device: *VulkanDevice)
    {
        if device.features().storageTextures and
           device.features().sampledDepth and
           not .occlusionPyramidPipeline.isValid()
        {
            .occlusionPyramidPipeline = device.adoptCompute({shaders: OcclusionPyramidShaders,
                                                             pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }
    }

    mtd prepareCompactInstanceDemand()->bool fail
    {
        if not .compactInstanceDemandPipeline.isValid()
        {
            let desc = ComputePipelineDesc{shaders: CompactDemandShaders, pushConstantBytes: cast(u32, #sizeof(Shading.CompactInstanceDemand))}
            if let device = .deferredPipelines
            {
                device.prepareComputePipeline(desc)
                .compactInstanceDemandPipeline = device.adoptCompute(desc)
            }
            else
            {
                .compactInstanceDemandPipeline = try .device.createComputePipeline(desc)
            }
        }

        return .compactInstanceDemandPipeline.isValid()
    }

    // Creates the pipelines of the culling pass, once: the reset, then the culling; and with
    // `occludes`, the pipeline that builds the depth pyramid.
    mtd prepareInstanceCullPipelines(occludes: bool) fail
    {
        if occludes
        {
            try .prepareOcclusionPyramid()
        }

        if .instanceCullPipelines[1].isValid()
        {
            return
        }

        var wanted: Array!{ComputePipelineDesc}
        for index in InstanceCullModes where not .instanceCullPipelines[index].isValid()
        {
            wanted.add({shaders: instanceCullShaders(index), pushConstantBytes: cast(u32, #sizeof(Shading.InstanceCullPush))})
        }

        try requirePipelines(.device, wanted.toSlice())
        defer #fail
        {
            for ref pipeline in .instanceCullPipelines
            {
                .device.destroyPipeline(deref pipeline)
                deref pipeline = {}
            }
        }

        for index in InstanceCullModes where not .instanceCullPipelines[index].isValid()
        {
            .instanceCullPipelines[index] = try .device.createComputePipeline({shaders: instanceCullShaders(index), pushConstantBytes: cast(u32, #sizeof(Shading.InstanceCullPush))})
        }
    }

    // Declares the culling pass of the frame in `graph` before the passes that draw its buckets,
    // and returns its culling buffer, which those passes read; nothing without a bucket. A frame
    // that cuts clusters on the GPU declares the cut first, and culls its instances into the cut
    // buffer.
    mtd declareInstanceCulling(graph: *RenderGraph, recorders: *Array!{IRenderPass})->GraphResource
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let culling = ref .gpuCulling
        var output: GraphResource
        if culling.clusters
        {
            output = .declareClusterCut(graph, recorders)
        }

        if not culling.instanced
        {
            return output
        }

        if not culling.instanceDeclared
        {
            .declareInstancePass(graph, recorders, output)
        }

        return culling.pass.output
    }

    // Declares the culling pass of the instances into `output`, the cut buffer, or their own
    // culled buffer when it is not valid. A cut that its instances seed declares it between its
    // reset and its traversal ([[declareClusterCut]]).
    mtd declareInstancePass(graph: *RenderGraph, recorders: *Array!{IRenderPass}, output: GraphResource)
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let culling = ref .gpuCulling
        let buffer  = ref culling.buffers[culling.current]
        culling.instanceDeclared = true
        culling.pass.input       = graph.importBuffer("instance culling input", buffer.input)
        culling.pass.output      = output.isValid() ? output : graph.importBuffer("culled instances", buffer.output)
        let pass = graph.addPass("instance culling", .Compute)
        graph.read(pass, culling.pass.input)
        graph.write(pass, culling.pass.output)
        if culling.instanceSecond
        {
            culling.pass.visibility = graph.importBuffer("instance visibility", culling.visibility)
            graph.read(pass, culling.pass.visibility)
        }

        recorders.add(ref culling.pass)
    }

    // Creates the pipeline that builds the depth pyramid, once.
    mtd prepareOcclusionPyramid() fail
    {
        if not .occlusionPyramidPipeline.isValid()
        {
            .occlusionPyramidPipeline = try .device.createComputePipeline({shaders: OcclusionPyramidShaders, pushConstantBytes: ScreenDispatch.PushConstantBytes})
        }
    }

    // Declares the second phase of the occlusion culling of the frame in `graph`, when the frame
    // occludes, after the pass that draws the first phase into the depth of `depth`, a target of
    // `width` by `height` pixels of `samples` samples: the passes that build the depth pyramid,
    // then the second culling pass. Returns whether it declared them; the caller then declares
    // the pass that draws the second lists ([[recordCulledDraws]]) into `depth`.
    mtd declareInstanceOcclusion(graph: *RenderGraph, recorders: *Array!{IRenderPass}, depth: GraphResource, width, height, samples: u32, texels: GraphResource = {})->bool
        where recorders keeps me
        where ends .gpuCulling.pyramid
        where ends graph
        where ends recorders
    {
        let culling = ref .gpuCulling
        if not culling.occludes
        {
            return false
        }

        let pyramid = .declareDepthPyramid(graph, recorders, depth, width, height, samples, texels)

        // The second phase of the cut tests the clusters it listed against the pyramid, appends
        // those newly visible to the second lists, and writes the visibility of each cluster of
        // the views, which the next frame's cut reads.
        culling.history = true
        if culling.clusters
        {
            culling.cutOcclusion.cut     = ref culling.cut
            culling.cutOcclusion.pyramid = pyramid
            let pass = graph.addPass("cluster occlusion", .Compute)
            graph.read(pass, pyramid)
            graph.read(pass, culling.cutPass.output)
            graph.write(pass, culling.cutPass.output)
            graph.read(pass, culling.cutPass.visibility)
            graph.write(pass, culling.cutPass.visibility)
            if culling.cut.hides
            {
                graph.use(pass, culling.cutPass.readback, .CopyDest)
            }

            recorders.add(ref culling.cutOcclusion)
        }

        if not culling.instanceSecond
        {
            return true
        }

        // The second phase reads the pyramid and writes the visibility of every slot, which the
        // next frame's first phase reads.
        culling.secondPass.input      = culling.pass.input
        culling.secondPass.output     = culling.pass.output
        culling.secondPass.visibility = culling.pass.visibility
        culling.secondPass.pyramid    = pyramid
        let pass = graph.addPass("instance occlusion", .Compute)
        graph.read(pass, culling.secondPass.input)
        graph.read(pass, pyramid)
        graph.write(pass, culling.secondPass.output)
        graph.write(pass, culling.secondPass.visibility)
        if culling.secondPass.occlusionReadback.isValid()
        {
            graph.use(pass, graph.importBuffer("instance occlusion sample", culling.secondPass.occlusionReadback, .CopyDest), .CopyDest)
        }

        recorders.add(ref culling.secondPass)
        return true
    }

    // Reports whether the opaque pass of the current frame, in the screen-space path when
    // `screenSpace` is set, tests the clusters of the CPU cut it draws through the mesh stages
    // against a depth pyramid of its own ([[declareMeshOcclusion]]): when the frame draws such
    // clusters, does not build the pyramid of a second phase, and could build one
    // ([[occludesFor]]).
    mtd const meshOcclusionFor(screenSpace: bool, samples: u32)->bool
        => .meshFrame and .meshRuns and not .gpuCulling.occludes and .occludesFor(screenSpace, samples)

    // Declares in `graph` the depth pyramid the task stage of the opaque pass tests the clusters
    // of the CPU cut against, once the depth of `depth`, a target of `width` by `height` pixels of
    // `samples` samples, holds every opaque draw of the frame, with the nearer depth of the
    // software rasterization in `texels`. A frame that builds the pyramid of a second phase
    // already has it.
    mtd declareMeshOcclusion(graph: *RenderGraph, recorders: *Array!{IRenderPass}, depth: GraphResource, width, height, samples: u32, texels: GraphResource = {}) fail
        where ends .gpuCulling.pyramid
        where ends graph
        where ends recorders
    {
        try .prepareOcclusionPyramid()
        discard .declareDepthPyramid(graph, recorders, depth, width, height, samples, texels)
    }

    // Declares in `graph` the passes that reduce the depth of `depth`, a target of `width` by
    // `height` pixels of `samples` samples, to a pyramid ([[HzbLayout]]) of the farthest depth over
    // each square of pixels, with the nearer depth of the software rasterization in `texels`, and
    // returns the pyramid, which the frame keeps as its [[GpuCulling.depthPyramid]].
    mtd declareDepthPyramid(graph: *RenderGraph, recorders: *Array!{IRenderPass}, depth: GraphResource, width, height, samples: u32, texels: GraphResource)->GraphResource
        where recorders keeps me
        where ends .gpuCulling.pyramid
        where ends graph
        where ends recorders
    {
        let culling = ref .gpuCulling

        // Up to four levels of the pyramid a dispatch, the first from every sample of the depth.
        let layout  = HzbLayout.forCulling(width, height)
        let pyramid = graph.createTexture("occlusion depth pyramid", {width: layout.width, height: layout.height, format: .Rg32Float, mipmaps: true, levels: layout.levels, storage: true})
        culling.pyramid.clear()
        culling.pyramid.reserve(layout.levels)
        var level = 0_u32
        while level < layout.levels
        {
            let size      = layout.levelSize(level)
            let levels    = layout.cullingBatch(level)
            var constants = Shading.HzbPush{level: level, levels: levels, size: [size.width, size.height], samples: samples, sampler: .clampEntry.index}
            if level == 0
            {
                constants.sourceSize = [width, height]
            }
            else
            {
                let below = layout.levelSize(level - 1)
                constants.sourceSize = [below.width, below.height]
            }

            culling.pyramid.add(ScreenDispatch.of(.occlusionPyramidPipeline, constants, size.width, size.height))
            let dispatch = culling.pyramid.backPtr()
            for i in levels
            {
                dispatch.bind(#offsetof(Shading.HzbPush.destination) + i * #sizeof(u32), pyramid, .Storage, level + i)
            }

            let pass = graph.addPass("occlusion depth pyramid", .Compute)
            if level == 0
            {
                dispatch.bind(#offsetof(Shading.HzbPush.depth), depth, .Depth)
                graph.use(pass, depth, .DepthRead)

                // The software rasterization's nearer depth, which the visibility pass did not draw.
                if texels.isValid()
                {
                    dispatch.bind(#offsetof(Shading.HzbPush.linear), texels, .Buffer)
                    graph.read(pass, texels)
                }
            }
            else
            {
                dispatch.bind(#offsetof(Shading.HzbPush.source), pyramid, .Storage, level - 1)
            }

            graph.write(pass, pyramid)
            recorders.add(dispatch)
            level += levels
        }

        culling.depthPyramid  = pyramid
        culling.pyramidLevels = layout.levels
        culling.pyramidSize      = layout.width | (layout.height << 16)
        culling.pyramidDepthSize = width | (height << 16)
        return pyramid
    }
}

// Declares that `pass` draws the buckets of the instances culled on the GPU from `culled`, the
// culling buffer [[Renderer.declareInstanceCulling]] returned, when there is one.
func readCulledDraws(graph: *RenderGraph, pass: GraphPass, culled: GraphResource)
    where ends graph
{
    if culled.isValid()
    {
        graph.use(pass, culled, .IndirectArgument)
        graph.read(pass, culled)
    }
}

// Returns the buckets that items `items` of a `second` pass name, which draws the second lists of
// the buckets of `draws` alone.
func secondItems(draws: *const FrameDraws, items: GraphItems)->[..] const CullBucket
{
    let count = draws.culled.buckets.count
    let first = Math.min(cast(u64, items.first), count)
    return draws.culled.buckets[first until Math.min(first + items.count, count)]
}

// Returns the buckets that items `items` of an opaque pass name: its items are the draws of the
// sorted keys of `draws`, then its buckets.
func culledItems(draws: *const FrameDraws, items: GraphItems)->[..] const CullBucket
{
    let keys  = draws.keys.count
    let first = Math.max(cast(u64, items.first), keys) - keys
    let end   = Math.min(Math.max(cast(u64, items.first) + items.count, keys) - keys, draws.culled.buckets.count)
    return first < end ? draws.culled.buckets[first until end] : []
}
