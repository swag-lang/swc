#global internal

using Core, Core.Math

// Counters of the virtual shadow maps of a [[Prism.Renderer]], for the newest frame the GPU
// completed.
//
// [[Prism.VirtualShadowSettings]] describes the pages these counters count.
public struct VirtualShadowStats
{
    public
    {
        lights:         u32     // Directional lights shadowed through a virtual shadow map.
        poolPages:      u32     // Physical pages of the pool.
        resident:       u32     // Pages of the pool that hold a drawn page.
        requested:      u32     // Pages the depth of the frame asked for.
        cached:         u32     // Of them, those drawn by an earlier frame and still valid.
        drawn:          u32     // Pages the frame drew, including the pages it redrew.
        waiting:        u32     // Pages asked for and not drawn: past the frame's page slots or without room in the pool.
        stale:          u32     // Waiting pages that still supply a previous depth. Other waiting pages need a fallback.
        unplaced:       u32     // Admitted new pages with no available physical tile.
        resetLights:    u32     // Lights whose grid or backing storage was reset.
        redrawLights:   u32     // Lights whose complete cache was marked for redraw.
        changedCasters: u32     // Instances whose streamed geometry changed in this update.
        invalidated:    u32     // Drawn pages a moving, added or removed instance made stale.
        evicted:        u32     // Drawn pages whose room went to a page asked for more recently.
        primed:         u32     // Lights whose pages served the frame's opaque surfaces in place of their cascades.
        slots:          u32     // Page slots the frame recorded: the most pages it could draw.

        // What the page slots drew, each culled against the page it received.
        drawingSlots: u32     // Page slots that drew a page; the others drew nothing.
        casterDraws:  u32     // Caster instances and cluster draws the slots drew: those whose box reaches the page.
        viewDraws:    u32     // Those every slot would draw without the culling: every caster of its view, in every slot.
        shortSlots:   u32     // Slots whose casters the instance pool could not hold, whose pages wait for a later frame.

        // The casters drawn apart from the still ones over the static depths of their pages.
        movingInstances: u32     // Instances of the world that moved or deformed since they were added.
        movingSlots:     u32     // Page slots the frame gave to the moving casters alone.
        deferred:        u32     // Drawn pages of coarse levels whose moving casters wait for the turn of their level.
        redrawn:         u32     // Of the pages drawn, those refreshing cached depths kept while stale.
    }

    repeatedFeedback: u32     // Feedback records whose cluster levels were already invalidated.
}

// One page of a clipmap level window, in pages of the level from the light-space origin.
struct VirtualWindow
{
    x: s32
    y: s32
}

// A rectangle of pages of one level, its corners included; empty when `x1` is below `x0`.
struct VirtualRect
{
    x0: s32
    y0: s32
    x1: s32 = -1
    y1: s32 = -1
}

impl VirtualRect
{
    mtd const isEmpty()->bool        => .x1 < .x0 or .y1 < .y0
    mtd const count()->u32           => .isEmpty() ? 0 : cast(u32, (.x1 - .x0 + 1) * (.y1 - .y0 + 1))
    mtd const holds(x, y: s32)->bool => x >= .x0 and y >= .y0 and x <= .x1 and y <= .y1

    // Returns the smallest rectangle that holds both.
    mtd const merged(other: VirtualRect)->VirtualRect
    {
        if .isEmpty()
        {
            return other
        }

        if other.isEmpty()
        {
            return deref me
        }

        return {Math.min(.x0, other.x0), Math.min(.y0, other.y0), Math.max(.x1, other.x1), Math.max(.y1, other.y1)}
    }

    mtd const intersection(other: VirtualRect)->VirtualRect
    {
        return {Math.max(.x0, other.x0), Math.max(.y0, other.y0), Math.min(.x1, other.x1), Math.min(.y1, other.y1)}
    }
}

// The virtual shadow map of one directional light.
struct VirtualLight
{
    active:    bool
    direction: Vector3       // Unit direction the light travels.
    radius:    f32           // Shadow radius: the tangent of the angular radius of the sun.
    rotation:  Matrix4x4     // World to light space, the light looking down its minus Z axis.
    depthNear: f32           // Light-space depth range of the drawn pages, kept while the casters fit in it.
    depthFar:  f32
    exponent:  s32     // Level zero has texels of 2^exponent meters.
    levels:    u32
    primed:    bool     // Whether the light's pages serve the current frame without its cascades.
    events:    u32      // What the frame does to every page of the light: `ResetLight`, `StaleLight`, `RedrawLight`.
    windows:   [VirtualShadowMaps.MaxLevels] VirtualWindow
    earlier:   [VirtualShadowMaps.MaxLevels] VirtualWindow     // The windows of the update before, which the late marks of its frame address.
    regions:   [VirtualShadowMaps.MaxLevels] VirtualRect       // Per level, the pages the frame may ask for.
    previous:  [VirtualShadowMaps.MaxLevels] VirtualRect       // The same for the frame before, empty after an event.
    pending:   [VirtualShadowMaps.MaxLevels] u32               // Per level, pages the newest completed frame left waiting for a slot.
    asked:     [VirtualShadowMaps.MaxLevels] u32               // Per level, pages the newest completed frame had to draw, drawn or left waiting.
    moved:     [VirtualShadowMaps.MaxLevels] u32               // Of them, per level, those whose static depths the static pool held,
    held:      [VirtualShadowMaps.MaxLevels] u32               // and those of them it left waiting for a slot.
}

struct VirtualLightInput
{
    slot:      u32         // Position among the directional lights of the light grid.
    direction: Vector3     // Unit direction the light travels.
    casters:   Bounds      // Bounds of every shadow caster.
    radius:    f32         // Shadow radius: the tangent of the angular radius of the sun.
}

// The camera of a frame, as the virtual shadow maps place their levels and bound the pages its
// depth may ask for.
struct VirtualCamera
{
    eye:          Vector3     // Center of the windows of the levels: the camera, or the middle of an orthographic view.
    forward:      Vector3
    pixelScale:   f32     // Size of a pixel per meter of distance from the eye, anywhere in an orthographic view.
    nearPlane:    f32
    farPlane:     f32
    toWorld:      Matrix4x4     // From view space, looking down minus Z, to the world.
    tanX:         f32           // Half the field of view across and down, as tangents; zero bounds nothing.
    tanY:         f32
    gridScale:    f32      // Finest display footprint for a stable clipmap origin, zero for the current footprint.
    orthographic: bool     // Whether the view and its pixels keep their size at every depth.
}

// What a streamed primitive held on the GPU when the virtual shadow maps last looked at it.
struct VirtualGeometry
{
    resident:           u32     // Finest resident level of detail.
    indexCount:         u32
    clusters:           u64      // Residency count of its cluster hierarchy.
    tracked:            bool     // Seeded page cuts report which levels lack detail.
    missing:            u32      // Levels waiting for clusters.
    classic:            u32      // Levels waiting for classic geometry.
    dirty:              u32      // Levels whose missing geometry has arrived.
    clusterInvalidated: u32      // Levels queued for invalidation since the last cluster arrival.
}

impl VirtualGeometry
{
    mtd clusterArrived(stamp: u64, tracked: bool)
    {
        .clusters = stamp
        .clusterInvalidated = tracked ? .missing : Swag.U32.Max
        .dirty    |= .clusterInvalidated
        .missing  = 0
    }

    // Older feedback can find another level that drew before the upload. A level already
    // invalidated for this upload has nothing more to repair, even if it has drawn again.
    mtd observeClusterFeedback(stamp: u64, levels: u32)->bool
    {
        if stamp == .clusters
        {
            .missing |= levels
            return false
        }

        if stamp > .clusters
        {
            .dirty |= levels
            return false
        }

        let repeated = (.clusterInvalidated & levels) != 0
        .dirty |= levels & ~.clusterInvalidated
        .clusterInvalidated |= levels
        return repeated
    }
}

// The pages of one level of one light that the world's changes made stale since the last frame.
// An instance as the virtual shadow maps last saw it: its box in its own space, and the transform
// that places it, so that a long caster invalidates the pages along it, not those of its world box.
struct VirtualPlacement
{
    local:     WorldBox
    transform: Matrix4x4
    levels:    u32 = Swag.U32.Max
}

struct VirtualInvalidation
{
    light:  u32
    level:  u32
    rect:   VirtualRect
    moving: bool     // Whether only moving casters touched them: the pages keep their static depths.
}

// The page slots of a frame that draw pages of one level of one light, and the shadow view whose
// casters they draw: the casters of every page of the level the depth of the frame may ask for.
//
// While the pages keep the depths of their still casters apart ([[VirtualShadowMaps.layered]]),
// the group also has moving slots, which draw the moving casters alone over those depths.
struct VirtualSlotGroup
{
    light:       u32
    level:       u32
    first:       u32     // First full slot.
    count:       u32
    view:        u64     // Shadow view of its casters ([[ShadowMaps.addPageViews]]).
    movingFirst: u32     // First moving slot.
    movingCount: u32
}

// What one frame slot of the renderer keeps for the virtual shadow maps: the input of its frame,
// and the copy of the counters of its frame the CPU reads once the GPU completed it.
struct VirtualFrameSlot
{
    input:      BufferHandle
    inputEntry: Descriptor
    inputBytes: u64
    readback:   BufferHandle
    ticket:     SubmitTicket
    table:      BufferHandle     // The table of the culling of the page slots ([[Renderer.planVirtualSlotDraws]]).
    tableEntry: Descriptor
    tableBytes: u64
    published:  bool
    pending:    bool     // Captured by a frame not submitted yet.
    clear:      bool     // Whether the frame starts the state of the GPU over.
    serial:     u64
    stats:      VirtualShadowStats     // The counters the CPU knows for the frame.
    frameIndex: u64     // Index of the frame in the renderer's profiler.
    frameStart: u64     // Profiler clock at the start of that frame.
}

// Where the counters of a frame sit in the state of the GPU, after `Counters`.
enum VirtualCounter: u32
{
    Requested
    Cached
    Drawn
    Invalidated
    Evicted
    Resident
    Available
    Unplaced
    Outside
    ViewDraws
    CasterDraws
    DrawingSlots
    PoolUsed
    Short
    Stale
    Redrawn
}

// The virtual shadow maps of the directional lights of a renderer ([[Prism.VirtualShadowSettings]]).
//
// The CPU places the clipmap levels of each light around the camera every frame
// ([[VirtualShadowMaps.update]]), and turns what it knows into the input of the frame: the level
// windows, a light dropped, turned or whose depth range changed, and the pages the instances
// changed since the frame before touch, those of the instances whose streamed levels of detail or
// clusters came or left. The GPU does the rest in the same frame, in the state it keeps across
// frames (shaders/virtualpages.comp): it frees the pages out of their window and makes the
// invalidated ones stale, the depth of the frame marks the pages it samples
// (shaders/virtualmark.comp), each marked page is cached when drawn and valid, any other one takes
// a physical page, a free one or the one asked for the longest ago, the coarsest level first, so
// that a full pool never evicts a page the frame samples, and the page tables of the light data
// follow.
//
// The pages are drawn through page slots, as many as [[Prism.VirtualShadowSettings.pagesPerFrame]]
// allows: each level of a light that may need pages gets a group of slots, and a shadow view that
// covers every page of the level the frame's depth may ask for, whose casters each of its slots
// draws ([[ShadowMaps.addPageViews]]), so that the culling and the cluster cut measure them at the
// level's texel. The GPU fills the slots of a level with its pages to draw, writes the frame
// record of each, which places the page, and an empty slot draws nothing. Each slot draws into its
// tile of a staging texture, which a last pass copies into the tile of the slot's physical page in
// the pool. The CPU sizes the groups from what it knows: every page of the level after an event,
// otherwise the pages the level gains as the camera moves, those changes invalidated, and those
// the newest completed frame left waiting. It reads the counters of a frame back once the GPU
// completed it, for [[Prism.Renderer.virtualShadowStats]] and for the sizes, never for the pages.
//
// The volumetric fog marks the pages of its cells before the allocation, with those of the depth.
// The transparent surfaces, which read pages after the allocation, mark them into the late marks,
// which the allocation of the next frame takes with the marks of its own depth: their pages come
// one frame late, and a late mark counts only where the window of its level held the same page at
// the frame that wrote it. The light-filtering casters
// of each slot tint the filter pools the same way, through staging tiles of their own.
#[Swag.NoCopy]
struct VirtualShadowMaps
{
    pool:          TextureHandle
    poolEntry:     Descriptor
    poolSize:      u32
    staticPool:    TextureHandle     // The depths of the still casters of each page, laid out as the pool, while `layered`.
    staticEntry:   Descriptor
    pages:         u32     // Physical pages of the pool.
    lights:        [MaxLights] VirtualLight
    serial:        u64
    stats:         VirtualShadowStats
    statsSerial:   u64     // Serial of the frame the stats count.
    groups:        Array!{VirtualSlotGroup}     // Page slots of the current frame, by level and light.
    slots:         u32
    invalidations: Array!{VirtualInvalidation}
    staleAll:      bool                   // Whether the next frame makes every drawn page stale.
    redrawAll:     bool                   // Whether the next frame draws every drawn page again, which serves the frames meanwhile.
    hardCuts:      bool                   // Whether the last update used the tighter hard-shadow cluster tolerance.
    clearState:    bool                   // Whether the next frame starts the state of the GPU over: every page free.
    input:         Array!{u32}            // The input of the current frame, but its template records.
    uncaptured:    bool                   // Whether no frame took the input of the last update.
    outsideGroups: u32                    // Light and level pairs that asked for a page outside their caster region.
    current:       VirtualShadowStats     // What the CPU knows of the counters of the current frame.
    pixelScale:    f32                    // Size of a pixel per meter of distance, as the last update placed the levels; negated, that of every pixel of an orthographic view.
    levelBias:     f32                    // Level bias of the last update.
    levelBlend:    f32 = LevelBlend       // Share of a level, toward its end, that the shading blends with the next level.
    reach:         u32 = 2                // Coarser levels than a pixel's the marks of the frame may ask for pages of.
    lateReach:     u32                    // Of them, those only the late marks ask for: the cells of the volumetric fog are coarser than pixels.
    lateFar:       f32                    // Farthest camera depth whose late marks ask for the levels of `lateReach`: the far end of the fog.
    eye:           Vector3                // Camera position of the last update.

    // The world as the last update saw it.
    cursor:           ChangeCursor
    windRevision:     u64
    boxes:            Array!{WorldBox}
    moving:           Array!{bool}                    // Per instance slot, whether its casters were drawn apart from the still ones.
    placed:           Array!{VirtualPlacement}        // Per instance slot, its box in its own space and its transform.
    deferred:         Array!{VirtualInvalidation}     // Pages of coarse levels only moving casters invalidated, left drawn until the level's turn ([[updatePeriod]]).
    layered:          bool                            // Whether the pages keep the depths of their still casters apart: the world has moving instances.
    movingCount:      u32                             // Moving instances of the world at the last update.
    changes:          Array!{u32}
    retextured:       HashSet!{u32}                // Caster materials whose mask or filter changed since this view last drew.
    fallbackCasters:  HashSet!{u32}                // Primitives whose shadow cut overflowed since this view last drew.
    repeatedFeedback: u32                          // Older feedback already covered by the queued cluster invalidations.
    geometry:         Array!{VirtualGeometry}      // Per streamed mesh, what its primitive held on the GPU at the last update.
    streamedParts:    Array!{VirtualPlacement}     // Only changed primitives within those instances.
    streamed:         Array!{u32}                  // Instances whose streamed geometry changed since then.
    filtering:        Array!{u32}                  // Changed instances with a light-filtering caster, in the order of the changes.

    // The GPU side.
    state:         BufferHandle
    stateEntry:    Descriptor
    marks:         BufferHandle     // The marks of the frame's depth, which its allocation takes.
    marksEntry:    Descriptor
    lateMarks:     BufferHandle     // The marks of the passes after the allocation, which the next frame takes.
    lateEntry:     Descriptor
    records:       BufferHandle     // The frame record of each page slot, then of each slot of the second filter pool.
    recordsEntry:  Descriptor
    recordEntries: Array!{Descriptor}     // Per page slot, its frame record, then those of the second filter pool.
    staging:       TextureHandle          // The tiles the page slots draw into.
    stagingEntry:  Descriptor
    stagingRows:   u32
    frames:        Array!{VirtualFrameSlot}
    markPipeline:  PipelineHandle
    pagePipelines: [7] PipelineHandle     // Per mode of shaders/virtualpages.comp.
    copyPipeline:  PipelineHandle
    filterCopy:    PipelineHandle     // The copy of the tiles of the filter pools.
    marking:       bool     // Whether the current frame marks the pages it samples.

    // The culling of the casters of each page slot ([[Renderer.planVirtualSlotDraws]]).
    binJobs:        u32     // Mesh runs to distribute to the slots of their level.
    slotDraws:      BufferHandle     // The indirect draws of the slots, then the instance pool.
    slotDrawsEntry: Descriptor
    slotDrawWords:  u64
    slotPool:       u32 = InitialPool           // Instances the pool holds.
    slotTable:      Array!{u32}                 // The table of the current frame.
    slotGates:      Array!{VirtualSlotGate}     // Per page slot of the current frame, where its draws sit in the output.

    // The filter pools: the tint of the light-filtering casters of each page, and of the casters
    // behind the nearest, in tiles of `FilterTexels` laid out as the pages of the depth pool, and
    // the staging tiles the page slots draw them into.
    filterPool:    TargetHandle
    filterEntry:   Descriptor
    secondPool:    TargetHandle
    secondEntry:   Descriptor
    filterSize:    u32
    filterSampler: u32     // Sampler table entry the shading reads the tints with.
    filterStaging: [2] TargetHandle     // Per pool, the tiles of the page slots.
    stagingFilter: [2] Descriptor
    filterRows:    u32
}

impl VirtualShadowMaps
{
    const MaxLights    = Shading.VirtualLights
    const MaxLevels    = Shading.VirtualLevels
    const PagesAcross  = Shading.VirtualPagesAcross
    const PageTexels   = Shading.VirtualPageTexels
    const PageBorder   = Shading.VirtualPageBorder
    const PageInterior = Shading.VirtualPageInterior
    const LevelPages   = Shading.VirtualLevelPages
    const MarkBits     = MaxLevels * LevelPages     // Marks of one light.
    const MarkWords    = MaxLights * MarkBits / 32
    const NoSlot       = Swag.U32.Max
    const NoGroup      = Swag.U32.Max
    const Drawn        = Shading.PageDrawn
    const Static       = Shading.PageStatic
    const Redraw       = Shading.PageRedraw
    const MovingSlot   = Shading.MovingSlot
    const RedrawnSlot  = Shading.RedrawnSlot
    const RecordTexels = Shading.VirtualRecordTexels
    const SoftTexels   = PageBorder - 2     // Widest soft filter within the border of a page.
    const WideLevels   = 3_u32              // Most coarser levels a wide penumbra is filtered from.
    const LevelBlend   = 0.25               // Default share of a level blended with the next one.
    const TableTexels  = LevelPages / 8     // Texels of a level's page table: two entries per word.

    // Events of a light in the input of a frame.
    const ResetLight  = Shading.ResetLight
    const StaleLight  = Shading.StaleLight
    const RedrawLight = Shading.RedrawLight

    // The page slots.
    const MaxSlots       = Shading.VirtualSlots
    const GuessedSlots   = 2_u32     // Slots a level takes for pages it may draw when the newest completed frame drew fewer.
    const StagingColumns = 16_u32
    const RecordWords    = cast(u32, GraphRecords.RecordBytes / 4)

    // The state of the GPU, in words (shaders/virtualpages.comp).
    const PoolCapacity  = Shading.VirtualPool
    const ListCapacity  = PoolCapacity
    const Groups        = Shading.VirtualGroups
    const GroupCounters = cast(u32, #offsetof(Shading.VirtualCounters.groups) / 4)
    const CounterWords  = cast(u32, #sizeof(Shading.VirtualCounters) / 4)
    const Entries       = cast(u32, #offsetof(Shading.VirtualState.entries) / 4)
    const Pages         = cast(u32, #offsetof(Shading.VirtualState.pages) / 4)
    const Counters      = cast(u32, #offsetof(Shading.VirtualState.counters) / 4)
    const Misses        = cast(u32, #offsetof(Shading.VirtualState.misses) / 4)
    const Requests      = cast(u32, #offsetof(Shading.VirtualState.requests) / 4)
    const Victims       = cast(u32, #offsetof(Shading.VirtualState.victims) / 4)
    const Slots         = cast(u32, #offsetof(Shading.VirtualState.slots) / 4)
    const StateWords    = cast(u32, #sizeof(Shading.VirtualState) / 4)

    #assert(#offsetof(Shading.VirtualCounters.redrawn) / 4 == cast(u32, VirtualCounter.Redrawn) and #offsetof(Shading.VirtualCounters.stale) / 4 == cast(u32, VirtualCounter.Stale))
    #assert(#offsetof(Shading.VirtualCounters.outside) / 4 == cast(u32, VirtualCounter.Outside) and #offsetof(Shading.VirtualCounters.short) / 4 == cast(u32, VirtualCounter.Short))

    // The input of a frame, in words.
    const HeaderWords      = cast(u32, #offsetof(Shading.VirtualFrame.lights) / 4)
    const LightWords       = cast(u32, #sizeof(Shading.VirtualLightFrame) / 4)
    const LevelGroupWords  = cast(u32, #sizeof(Shading.VirtualGroup) / 4)
    const GroupWord        = cast(u32, #offsetof(Shading.VirtualLightFrame.groups) / 4)
    const MatrixWord       = cast(u32, #offsetof(Shading.VirtualLightFrame.toClip) / 4)
    const EarlierWord      = cast(u32, #offsetof(Shading.VirtualLightFrame.earlier) / 4)
    const InverseWord      = cast(u32, #offsetof(Shading.VirtualLightFrame.toWorld) / 4)
    const MaxInvalidations = 4096_u64
    const MaxPieces        = 8_u32      // Pieces a moving instance's box is cut in at most to invalidate the pages along it.
    const MaxDeferred      = 64_u64     // Rectangles a level keeps waiting for its turn before they merge.

    const MarkSource = #run shaderText(#include("shaders/virtualmark.comp"))
    const PageSource = #run shaderText(#include("shaders/virtualpages.comp"))
    const CopySource = #run shaderText(#include("shaders/virtualcopy.glsl"))
    const PageModes: [7] string = ["VIRTUAL_CLEAR", "VIRTUAL_UPDATE", "VIRTUAL_REQUEST", "VIRTUAL_ALLOCATE", "VIRTUAL_SLOTS", "VIRTUAL_TABLES", "VIRTUAL_CULL"]

    // The same stages in Swag.
    private const SwagState = #run swagFile("virtualstate.swg", #include("shaders/virtualstate.swg"))
    private const SwagMark  = #run swagMark()
    private const SwagModes: [7] string = #run [swagMode("clearPages"), swagMode("updatePages"), swagMode("requestPages"), swagMode("allocatePages"),
                                                swagMode("fillSlots"), swagMode("writePageTables"), swagMode("cullSlots")]
    private const SwagPlaces: [2] string = #run [swagCopy("placeCopy", [PageTexels]), swagCopy("placeCopy", [FilterTexels])]
    private const SwagCopies: [2] string = #run [swagCopy("copyPageDepth"), swagCopy("copyPageTint")]

    #assert(RecordWords == Shading.SlotRecordWords)
    #assert(#sizeof(Shading.VirtualPagesPush) == 32 and
            #sizeof(Shading.VirtualCullPush) == 32 and
            #sizeof(Shading.VirtualCopyPush) == 32)

    mtd opDrop()
    {
        Swag.assert(not .pool.isValid() and not .state.isValid() and not .filterPool.isValid(), "release the virtual shadow maps before dropping them")
    }

    // Returns whether a frame of `settings` of `samples` samples on a device of `features` can
    // shadow its directional lights through virtual shadow maps: its marks read the depth of
    // every sample.
    func supports(settings: ShadowSettings, samples: u32, features: DeviceFeatures)->bool
    {
        return settings.enabled and
               settings.virtual.enabled and
               features.compute and
               features.sampledDepth and
               (samples <= 1 or (features.sampledDepthSamples & samples) != 0)
    }

    // Returns the pages across the pool of `size` texels.
    func poolColumns(size: u32)->u32 => Math.clamp(size, PageTexels, 64 * PageTexels) / PageTexels

    // Returns the most page slots a frame of `settings` records.
    func slotLimit(settings: VirtualShadowSettings)->u32 => Math.min(settings.pagesPerFrame, MaxSlots)

    // Returns the source of the pipeline of mode `mode` of shaders/virtualpages.comp, or of a stage
    // of the copy, `VIRTUAL_COPY_VERTEX` or `VIRTUAL_COPY_FRAGMENT`, with the layout constants; the
    // copy of the filter pools when `filters`.
    func pageSource(mode: string, copy = false, filters = false)->String
    {
        var result = String.from("#version 450\n#define ")
        result += mode
        result += "\n"
        if filters
        {
            result += "#define VIRTUAL_COPY_FILTERS\n"
        }

        result += Format.toString("#define VSM_MAX_LIGHTS %u\n#define VSM_MAX_LEVELS %u\n#define VSM_LEVEL_PAGES %u\n#define VSM_PAGES_ACROSS %\n",
                                  MaxLights,
                                  MaxLevels,
                                  LevelPages,
                                  PagesAcross)
        result += Format.toString("#define VSM_PAGE_TEXELS %\n#define VSM_PAGE_INTERIOR %\n#define VSM_MARK_BITS %u\n#define VSM_TABLE_TEXELS %u\n#define VSM_RECORD_TEXELS %u\n#define VSM_FILTER_TEXELS %\n",
                                  PageTexels,
                                  PageInterior,
                                  MarkBits,
                                  TableTexels,
                                  RecordTexels,
                                  FilterTexels)
        result += Format.toString("#define VSM_ENTRIES %u\n#define VSM_PAGES %u\n#define VSM_COUNTERS %u\n#define VSM_GROUP_COUNTERS %u\n#define VSM_MISSES %u\n",
                                  Entries,
                                  Pages,
                                  Counters,
                                  GroupCounters,
                                  Misses)
        result += Format.toString("#define VSM_REQUESTS %u\n#define VSM_VICTIMS %u\n#define VSM_SLOTS %u\n#define VSM_LIST_CAPACITY %u\n#define VSM_MAX_SLOTS %u\n",
                                  Requests,
                                  Victims,
                                  Slots,
                                  ListCapacity,
                                  MaxSlots)
        result += Format.toString("#define VSM_RECORD_WORDS %u\n#define VSM_DRAWN %u\n#define VSM_STATIC %u\n#define VSM_REDRAW %u\n#define VSM_MOVING_SLOT %u\n#define VSM_HEADER_WORDS %u\n#define VSM_LIGHT_WORDS %u\n#define VSM_RESET %u\n#define VSM_STALE %u\n#define VSM_REDRAW_LIGHT %u\n",
                                  RecordWords,
                                  Drawn,
                                  Static,
                                  Redraw,
                                  MovingSlot,
                                  HeaderWords,
                                  LightWords,
                                  ResetLight,
                                  StaleLight,
                                  RedrawLight)
        result += Format.toString("#define VSM_GROUP_WORD %u\n#define VSM_MATRIX_WORD %u\n#define VSM_EARLIER_WORD %u\n#define VSM_INVERSE_WORD %u\n", GroupWord, MatrixWord, EarlierWord, InverseWord)
        result += Format.toString("#define VSM_COUNT_STALE %u\n#define VSM_COUNT_REDRAWN %u\n#define VSM_REDRAWN_SLOT %u\n",
                                  cast(u32, VirtualCounter.Stale),
                                  cast(u32, VirtualCounter.Redrawn),
                                  RedrawnSlot)
        result += Format.toString("#define VSM_COUNT_REQUESTED %u\n#define VSM_COUNT_CACHED %u\n#define VSM_COUNT_DRAWN %u\n#define VSM_COUNT_INVALIDATED %u\n#define VSM_COUNT_EVICTED %u\n",
                                  cast(u32, VirtualCounter.Requested),
                                  cast(u32, VirtualCounter.Cached),
                                  cast(u32, VirtualCounter.Drawn),
                                  cast(u32, VirtualCounter.Invalidated),
                                  cast(u32, VirtualCounter.Evicted))
        result += Format.toString("#define VSM_COUNT_RESIDENT %u\n#define VSM_COUNT_AVAILABLE %u\n#define VSM_COUNT_UNPLACED %u\n#define VSM_COUNT_OUTSIDE %u\n",
                                  cast(u32, VirtualCounter.Resident),
                                  cast(u32, VirtualCounter.Available),
                                  cast(u32, VirtualCounter.Unplaced),
                                  cast(u32, VirtualCounter.Outside))
        result += Format.toString("#define VSM_COUNT_VIEW_DRAWS %u\n#define VSM_COUNT_CASTER_DRAWS %u\n#define VSM_COUNT_DRAWING_SLOTS %u\n#define VSM_COUNT_POOL_USED %u\n#define VSM_COUNT_SHORT %u\n",
                                  cast(u32, VirtualCounter.ViewDraws),
                                  cast(u32, VirtualCounter.CasterDraws),
                                  cast(u32, VirtualCounter.DrawingSlots),
                                  cast(u32, VirtualCounter.PoolUsed),
                                  cast(u32, VirtualCounter.Short))
        result += Format.toString("#define VSM_CULL_HEADER %u\n#define VSM_CULL_SLOT_WORDS %u\n#define VSM_TEMPLATE_WORDS %u\n#define VSM_NO_VIEW %u\n", CullHeader, CullSlotWords, TemplateWords, NoView)
        if mode == "VIRTUAL_CULL"
        {
            result += ClusterPagePool.Source
        }

        result += copy ? CopySource : PageSource
        return result
    }

    // Creates the pool of `settings` on `device`, again when its size changed, which drops every page.
    mtd prepare(device: IDevice, settings: VirtualShadowSettings) fail
    {
        let columns = poolColumns(settings.poolSize)
        let size    = columns * PageTexels
        if .pool.isValid() and .poolSize == size
        {
            return
        }

        .releasePool(device)
        .pool      = try device.createTexture({width: size, height: size, format: .Depth32Float, mipmaps: false, renderable: true}, [])
        .poolEntry = try device.createTextureDescriptor(.pool)
        .poolSize  = size
        .resetPool(columns * columns)
    }

    // Makes `count` physical pages, every one free, and forgets every light.
    mtd resetPool(count: u32)
    {
        .pages      = count
        .clearState = true
        for ref light in .lights
        {
            light.active = false
            light.levels = 0
        }

        .cursor = {}
    }

    // Starts building the pipelines of the passes on the shared task pool of `device`, so that the
    // first frame that shadows through the pages compiles nothing on its thread.
    func queuePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let features = device.caps
        if not features.compute or not features.sampledDepth
        {
            return
        }

        let mark = markSource()
        device.prepareComputePipeline(markDesc(cast(string, mark)))
        for mode, index in PageModes
        {
            let source = pageSource(mode)
            device.prepareComputePipeline(pageDesc(cast(string, source), index))
        }

        for filters in 2
        {
            let vertex   = pageSource("VIRTUAL_COPY_VERTEX", true, filters == 1)
            let fragment = pageSource("VIRTUAL_COPY_FRAGMENT", true, filters == 1)
            device.preparePipeline(copyDesc(cast(string, vertex), cast(string, fragment), filters == 1))
        }
    }

    // Returns the source of the pass that marks the pages the depth of a frame asks for.
    func markSource()->String
    {
        var result = String.from("#version 450\n#define PRISM_LIGHTS\n#define PRISM_VIRTUAL_MARKS\n")
        result += """

            PRISM_PUSH_CONSTANTS
            {
             uint lightDataIndex;
             uint depthIndex;
             uint samplerIndex;
             uint marksIndex;
             uvec4 size;
             mat4 inverseViewProjection;
            } prismPush;
            #define PRISM_PUSH_DECLARED 1


            """
        result += LightGrid.glslSource()
        result += MarkSource
        return result
    }

    // Returns the pipeline of the marks from their `source`.
    func markDesc(source: string)->ComputePipelineDesc
    {
        return {shaders: markShaders(source), pushConstantBytes: cast(u32, #sizeof(Shading.VirtualMarkPush))}
    }

    // Returns the two texts of the marks, whose GLSL is `source`.
    func markShaders(source: string)->ShaderSources
    {
        return {glslCompute: source, swagCompute: SwagMark, name: "virtualshadows.mark"}
    }

    private func swagMark()->string
    {
        let files = [SwagCommon, SwagLightShadows, swagFile("virtualmark.swg", #include("shaders/virtualmark.swg"))]
        return kept(swagStage("markVisiblePages", files))
    }

    // Returns the pipeline of a mode of the pages, by its place in [[PageModes]], from its GLSL `source`.
    func pageDesc(source: string, mode: u64)->ComputePipelineDesc
    {
        return {shaders: {glslCompute: source, swagCompute: SwagModes[mode], name: "virtualshadows.page"}, pushConstantBytes: cast(u32, #sizeof(Shading.VirtualPagesPush))}
    }

    private func swagMode(entry: string)->string
    {
        return kept(swagStage(entry, [SwagCommon, ClusterPagePool.SwagFile, SwagState, swagFile("virtualpages.swg", #include("shaders/virtualpages.swg"))]))
    }

    private func swagCopy(entry: string, args: [..] const u64 = [])->string
    {
        return kept(swagStage(entry, [SwagCommon, SwagState, swagFile("virtualcopy.swg", #include("shaders/virtualcopy.swg"))], args))
    }

    // Returns the pipeline that copies the staging tiles into the depth pool, or into the filter
    // pools when `filters`.
    func copyDesc(vertex, fragment: string, filters: bool)->PipelineDesc
        where result from vertex or fragment
    {
        if filters
        {
            return {shaders: {vertex, fragment, swagVertex: SwagPlaces[1], swagFragment: SwagCopies[1], name: "virtualshadows.copy"},
                    cullMode: .None,
                    depthCompare: .Always,
                    depthWrite: false,
                    attachments: {color: .Rgba16Float, samples: 1},
                    pushConstantBytes: 32}
        }

        return {shaders: {vertex, fragment, swagVertex: SwagPlaces[0], swagFragment: SwagCopies[0], name: "virtualshadows.copy"},
                cullMode: .None,
                depthCompare: .Always,
                colorWrite: false,
                attachments: {noColor: true, samples: 1},
                pushConstantBytes: 32}
    }

    // Creates the pipelines of the passes, the state the GPU keeps across frames, the marks and the
    // frame records of the page slots.
    mtd prepareGpu(device: IDevice) fail
        where ends .recordEntries
    {
        if not .markPipeline.isValid()
        {
            let source = markSource()
            .markPipeline = try device.createComputePipeline(markDesc(cast(string, source)))
        }

        for mode, index in PageModes where not .pagePipelines[index].isValid()
        {
            let source = pageSource(mode)
            .pagePipelines[index] = try device.createComputePipeline(pageDesc(cast(string, source), index))
        }

        if not .copyPipeline.isValid()
        {
            let vertex   = pageSource("VIRTUAL_COPY_VERTEX", true)
            let fragment = pageSource("VIRTUAL_COPY_FRAGMENT", true)
            .copyPipeline = try device.createPipeline(copyDesc(cast(string, vertex), cast(string, fragment), false))
        }

        if not .filterCopy.isValid()
        {
            let vertex   = pageSource("VIRTUAL_COPY_VERTEX", true, true)
            let fragment = pageSource("VIRTUAL_COPY_FRAGMENT", true, true)
            .filterCopy = try device.createPipeline(copyDesc(cast(string, vertex), cast(string, fragment), true))
        }

        if not .state.isValid()
        {
            let bytes = cast(u64, StateWords) * #sizeof(u32)
            .state      = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopySource}, [])
            .stateEntry = try device.createBufferDescriptor(.state, 0, bytes)
            .clearState = true
        }

        if not .marks.isValid()
        {
            let bytes = cast(u64, MarkWords) * #sizeof(u32)
            .marks      = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopyDest}, [])
            .marksEntry = try device.createBufferDescriptor(.marks, 0, bytes)
        }

        // The late marks hold anything until a frame that starts the state over takes them.
        if not .lateMarks.isValid()
        {
            let bytes = cast(u64, MarkWords) * #sizeof(u32)
            .lateMarks  = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage}, [])
            .lateEntry  = try device.createBufferDescriptor(.lateMarks, 0, bytes)
            .clearState = true
        }

        if not .records.isValid()
        {
            let bytes = GraphRecords.RecordBytes * MaxSlots * 2
            .records      = try device.createBuffer(BufferDesc{size: bytes, usage: .Storage | .CopySource}, [])
            .recordsEntry = try device.createBufferDescriptor(.records, 0, bytes)
            for slot in MaxSlots * 2
            {
                .recordEntries.add(try device.createBufferDescriptor(.records, cast(u64, slot) * GraphRecords.RecordBytes, GraphRecords.RecordBytes))
            }
        }
    }

    // Destroys the pool, the pipelines and the buffers.
    mtd release(device: IDevice)
    {
        .releasePool(device)
        .releaseFilters(device)
        for ref frame in .frames
        {
            device.destroyDescriptor(frame.inputEntry)
            device.destroyBuffer(frame.input)
            device.destroyBuffer(frame.readback)
            device.destroyDescriptor(frame.tableEntry)
            device.destroyBuffer(frame.table)
        }

        .frames.clear()
        for entry in .recordEntries
        {
            device.destroyDescriptor(entry)
        }

        .recordEntries.clear()
        device.destroyDescriptor(.recordsEntry)
        device.destroyDescriptor(.stateEntry)
        device.destroyBuffer(.state)
        device.destroyDescriptor(.marksEntry)
        device.destroyBuffer(.marks)
        device.destroyDescriptor(.lateEntry)
        device.destroyBuffer(.lateMarks)
        device.destroyBuffer(.records)
        device.destroyDescriptor(.stagingEntry)
        device.destroyTexture(.staging)
        device.destroyDescriptor(.slotDrawsEntry)
        device.destroyBuffer(.slotDraws)
        .slotDraws      = {}
        .slotDrawsEntry = {}
        .slotDrawWords  = 0
        .state          = {}
        .stateEntry     = {}
        .marks          = {}
        .marksEntry     = {}
        .lateMarks      = {}
        .lateEntry      = {}
        .records        = {}
        .recordsEntry   = {}
        .staging        = {}
        .stagingEntry   = {}
        .stagingRows    = 0
        device.destroyPipeline(.markPipeline)
        device.destroyPipeline(.copyPipeline)
        device.destroyPipeline(.filterCopy)
        .markPipeline = {}
        .copyPipeline = {}
        .filterCopy   = {}
        for ref pipeline in .pagePipelines
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }
    }

    private mtd releasePool(device: IDevice)
    {
        device.destroyDescriptor(.poolEntry)
        device.destroyTexture(.pool)
        device.destroyDescriptor(.staticEntry)
        device.destroyTexture(.staticPool)
        .pool        = {}
        .poolEntry   = {}
        .staticPool  = {}
        .staticEntry = {}
        .poolSize    = 0
        .resetPool(0)
    }

    // Takes the counters of the newest frame the GPU completed, and the pages it left waiting for
    // a slot at each level.
    mtd poll(device: IDevice, profile: maybe *ProfileSnapshot = null)
    {
        for ref frame in .frames where frame.ticket.isValid() and device.isComplete(frame.ticket)
        {
            frame.ticket = {}
            if not frame.published or frame.serial <= .statsSerial
            {
                continue
            }

            let bytes = cast(u64, CounterWords) * #sizeof(u32)
            catch device.invalidateBuffer(frame.readback, 0, bytes)
            {
                continue
            }

            let mapped = catch device.mapBuffer(frame.readback)
            {
                continue
            }

            if mapped.count < bytes
            {
                continue
            }

            let words = cast([*] const u32, mapped.buffer)
            .readCounters(Swag.makeSlice(words, cast(u64, CounterWords)), frame.stats)
            .statsSerial = frame.serial
            profile?.recordShadowFrame(frame.frameIndex, frame.frameStart, .stats)
        }
    }

    // Takes the counters `words` of a frame the GPU completed, whose CPU counters are `known`.
    mtd readCounters(words: [..] const u32, known: VirtualShadowStats)
    {
        .stats = known
        with .stats
        {
            .requested    = words[cast(u32, VirtualCounter.Requested)]
            .cached       = words[cast(u32, VirtualCounter.Cached)]
            .drawn        = words[cast(u32, VirtualCounter.Drawn)]
            .redrawn      = words[cast(u32, VirtualCounter.Redrawn)]
            .invalidated  = words[cast(u32, VirtualCounter.Invalidated)]
            .evicted      = words[cast(u32, VirtualCounter.Evicted)]
            .resident     = words[cast(u32, VirtualCounter.Resident)]
            .waiting      = .requested - .cached - .drawn
            .stale        = words[cast(u32, VirtualCounter.Stale)]
            .unplaced     = words[cast(u32, VirtualCounter.Unplaced)]
            .drawingSlots = words[cast(u32, VirtualCounter.DrawingSlots)]
            .casterDraws  = words[cast(u32, VirtualCounter.CasterDraws)]
            .viewDraws    = words[cast(u32, VirtualCounter.ViewDraws)]
            .shortSlots   = words[cast(u32, VirtualCounter.Short)]
        }

        .growSlotPool(words[cast(u32, VirtualCounter.PoolUsed)])

        .outsideGroups = words[cast(u32, VirtualCounter.Outside)]
        for ref light, slot in .lights
        {
            for level in MaxLevels
            {
                let group = GroupCounters + (cast(u32, slot) * MaxLevels + level) * 8
                light.asked[level]   = words[group] + words[group + 1]
                light.pending[level] = words[group + 3]
                light.moved[level]   = words[group + 6]
                light.held[level]    = words[group + 5]
            }
        }
    }

    // Writes the input of the current frame, with `template`, the record of its camera, into
    // frame slot `slot`, creating its buffers and the staging tiles of its page slots, and returns
    // the slot. The records of the slots take the template with no filter to peel; those of the
    // second filter pool peel the tints of the first. The slot keeps the counters the CPU knows
    // until it is submitted ([[VirtualShadowMaps.submitted]]).
    mtd capture(device: IDevice, slot: u32, template: FrameRecord, frameIndex: u64 = 0, frameStart: u64 = 0, profile: maybe *ProfileSnapshot = null)->u32 fail
        where ends .frames
    {
        if .frames.count <= slot
        {
            .frames.resize(slot + 1)
        }

        let frame = ref .frames[slot]
        if frame.ticket.isValid()
        {
            try device.wait(frame.ticket)
            .poll(device, profile)
        }

        let words = .input.count + RecordWords * 2
        let bytes = cast(u64, words) * #sizeof(u32)
        if frame.inputBytes < bytes
        {
            device.destroyDescriptor(frame.inputEntry)
            device.destroyBuffer(frame.input)
            frame.input      = {}
            frame.inputEntry = {}
            frame.inputBytes = 0
            let size = Math.max(bytes, 64 * 1024)
            frame.input      = try device.createBuffer(BufferDesc{size: size, usage: .Storage, memory: .Upload}, [])
            frame.inputEntry = try device.createBufferDescriptor(frame.input, 0, size)
            frame.inputBytes = size
        }

        if not frame.readback.isValid()
        {
            frame.readback = try device.createBuffer(BufferDesc{size: cast(u64, CounterWords) * #sizeof(u32), usage: .CopyDest, memory: .Readback}, [])
        }

        try .prepareStaging(device)
        try .prepareStatic(device)
        try .prepareFilterStaging(device)
        var first = template
        first.emissiveLighting[2] = 0
        first.emissiveLighting[3] = .filterSampler
        var second = first
        second.emissiveLighting[2] = .stagingFilter[0].isValid() ? .stagingFilter[0].index : 0

        var mapped = try device.mapBuffer(frame.input)
        let target = cast([*] u32, mapped.buffer)
        Memory.copy(target, .input.toSlice().buffer, .input.count * #sizeof(u32))
        Memory.copy(target + .input.count, ref first, #sizeof(FrameRecord))
        Memory.copy(target + .input.count + RecordWords, ref second, #sizeof(FrameRecord))
        target[6] = .secondPool.isValid() ? 2 : 1
        target[7] = .clearState ? 0 : 1
        try device.flushBuffer(frame.input, 0, bytes)

        frame.published  = false
        frame.pending    = true
        frame.clear      = .clearState
        frame.serial     = .serial
        frame.stats      = .current
        frame.frameIndex = frameIndex
        frame.frameStart = frameStart
        .clearState      = false
        .uncaptured      = false
        return slot
    }

    // Returns the recorder of the passes of the frame of frame slot `slot`, whose light data is
    // the buffer table entry `lightData`, with the pass of `stage`; a copy of the filters copies the
    // staging tiles of the pool of `layer`.
    mtd const pagePass(slot: u32, lightData: u32, stage: VirtualPageStage, layer: u32 = 0)->VirtualPagePass
    {
        let frame   = ref .frames[slot]
        let filters = stage == .CopyFilters
        return {stage: stage, markPipeline: .markPipeline, pagePipelines: .pagePipelines, copyPipeline: filters ? .filterCopy : .copyPipeline, clear: frame.clear,
                state: .stateEntry.index, input: frame.inputEntry.index, marks: .marksEntry.index, lateEntry: .lateEntry.index, records: .recordsEntry.index,
                lightData: lightData, staging: filters ? .stagingFilter[layer].index : .stagingEntry.index, pages: .pages, columns: .poolSize / PageTexels,
                slots: frame.stats.slots, binJobs: .binJobs, slotTable: frame.tableEntry.index, slotDraws: .slotDrawsEntry.index,
                staticEntry: .staticEntry.index, stagingRows: .stagingRows}
    }

    // Creates the static pool once the pages keep their still casters apart. It lives with the pool:
    // an entry keeps `Static` only while the frames that drew it saved its static depths there.
    private mtd prepareStatic(device: IDevice) fail
    {
        if not .layered or .staticPool.isValid() or not .pool.isValid()
        {
            return
        }

        .staticPool  = try device.createTexture({width: .poolSize, height: .poolSize, format: .Depth32Float, mipmaps: false, renderable: true}, [])
        .staticEntry = try device.createTextureDescriptor(.staticPool)
    }

    // Reports whether the page slots of the current frame keep the still casters of their pages
    // apart: the full slots save their static depths, the moving slots start from them, and every
    // slot then draws the moving casters.
    mtd const keepsStatic()->bool => .layered and .staticPool.isValid()

    // Creates the staging tiles the page slots of the current frame draw into, again when they need
    // more rows.
    private mtd prepareStaging(device: IDevice) fail
    {
        let rows = (.slots + StagingColumns - 1) / StagingColumns
        if rows == 0 or rows <= .stagingRows
        {
            return
        }

        var size = 1_u32
        while size < rows
        {
            size *= 2
        }

        device.destroyDescriptor(.stagingEntry)
        device.destroyTexture(.staging)
        .staging      = {}
        .stagingEntry = {}
        .stagingRows  = 0
        .staging      = try device.createTexture({width: StagingColumns * PageTexels, height: size * PageTexels, format: .Depth32Float, mipmaps: false, renderable: true}, [])
        .stagingEntry = try device.createTextureDescriptor(.staging)
        .stagingRows  = size
    }

    // Records `ticket`, the submission that carries the passes of frame slot `slot`, and whether it
    // ran every pass; `slot` may be `NoSlot`.
    mtd submitted(slot: u32, ticket: SubmitTicket, published: bool)
    {
        if slot == NoSlot
        {
            return
        }

        let frame = ref .frames[slot]
        frame.ticket    = ticket
        frame.published = published
        frame.pending   = false
        if not published
        {
            .clearState = true
        }
    }

    // Brings the virtual shadow maps of `lights` up to the camera `camera` and to the instances of
    // `world`, sizes the page slots of the frame and writes its input. A light absent from `lights`
    // loses its pages. The instances of `streamed`, whose streamed geometry changed, invalidate the
    // pages under them as a moving one does. Those of `filtering`, whose casters filter light, have
    // their pages drawn whole as they move.
    mtd update(world: *const RenderWorld, camera: VirtualCamera, lights: [..] const VirtualLightInput, settings: ShadowSettings, streamed: [..] const u32 = [], filtering: [..] const u32 = [])
    {
        .serial += 1
        .invalidations.clear()
        let hard = not settings.softShadows
        if .serial > 1 and hard != .hardCuts
        {
            .redrawDrawn()
        }

        .hardCuts = hard
        if .uncaptured
        {
            .clearState = true
        }

        .eye        = camera.eye
        .pixelScale = camera.orthographic ? -camera.pixelScale : camera.pixelScale
        .levelBias  = settings.virtual.levelBias
        .reach      = Math.max(2_u32, wideLevels(settings) + 1) + .lateReach
        for ref light in .lights
        {
            light.events = 0
        }

        for slot in MaxLights
        {
            var input = lights.count
            for candidate, index in lights where candidate.slot == slot
            {
                input = index
            }

            if input < lights.count
            {
                .placeLight(slot, lights[input], camera, settings.virtual)
            }
            else if .lights[slot].active
            {
                .dropLight(slot)
            }
        }

        .invalidateChanges(world, filtering)
        if .streamedParts.count
        {
            for part in .streamedParts
            {
                .invalidatePieces(part, false)
            }

            .streamedParts.clear()
        }
        else
        {
            for slot in streamed where slot < world.boxes.count
            {
                .invalidatePieces(.placed[slot], false)
            }
        }

        .flushDeferred()

        if .invalidations.count > MaxInvalidations
        {
            .mergeInvalidations()
        }

        .planSlots(camera, slotLimit(settings.virtual), settings.virtual.fullPagesPerFrame)
        .current = {poolPages: .pages, slots: .slots, movingInstances: .movingCount, deferred: .deferredPages()}
        .current.changedCasters   = cast(u32, streamed.count)
        .current.repeatedFeedback = .repeatedFeedback
        .repeatedFeedback         = 0
        for group in .groups
        {
            .current.movingSlots += group.movingCount
        }

        for ref light in .lights where light.active
        {
            if .clearState or (light.events & ResetLight) != 0
            {
                .current.resetLights += 1
            }
            else if .staleAll or .redrawAll or (light.events & StaleLight) != 0
            {
                .current.redrawLights += 1
            }

            light.primed    = true
            .current.lights += 1
            .current.primed += 1
        }

        .writeInput()
        .staleAll   = false
        .redrawAll  = false
        .uncaptured = .current.lights != 0
    }

    // Reports whether a directional light shadows through its virtual shadow map.
    mtd const hasLights()->bool
    {
        for light in .lights where light.active
        {
            return true
        }

        return false
    }

    // Drops the pages of every light, for a frame without virtual shadow maps.
    mtd disable()
        where ends .deferred
    {
        for ref light, slot in .lights where light.active
        {
            .dropLight(cast(u32, slot))
        }

        .groups.clear()
        .slots   = 0
        .current = {poolPages: .pages}
        .stats   = .current
    }

    // Makes every drawn page stale on the next frame, as after a frame that may not have drawn
    // them or a change of what the casters draw with.
    mtd invalidateDrawn()
    {
        .staleAll = true
    }

    // Draws every drawn page again over the next frames, as after a change of how the casters
    // draw that leaves their old depths close: each page keeps serving the frames until it is
    // drawn again, so that no shadow falls to a coarser level meanwhile.
    mtd redrawDrawn()
    {
        .redrawAll = true
    }

    // Bound a burst of streamed changes to an 8 by 8 grid per light, level and layer.
    // Two changes at opposite ends of a street must not invalidate everything between them.
    mtd mergeInvalidations()
        where ends .invalidations
    {
        const Across = 8
        const Side   = cast(s32, PagesAcross) / Across
        var bins: Array!{u32}
        bins.resize(MaxInvalidations)
        bins.fill(0)
        var merged: Array!{VirtualInvalidation}
        for change in .invalidations
        {
            let window = .lights[change.light].windows[change.level]
            let rect   = change.rect.intersection(windowRect(window))
            if rect.isEmpty()
            {
                continue
            }

            let layer = (change.light * MaxLevels + change.level) * 2 + (change.moving ? 1 : 0)
            for y in (rect.y0 - window.y) / Side until (rect.y1 - window.y) / Side + 1
            {
                for x in (rect.x0 - window.x) / Side until (rect.x1 - window.x) / Side + 1
                {
                    let left = window.x + x * Side
                    let top  = window.y + y * Side
                    let part = rect.intersection({left, top, left + Side - 1, top + Side - 1})
                    let bin  = layer * Across * Across + cast(u32, y * Across + x)
                    if bins[bin] == 0
                    {
                        merged.add({change.light, change.level, part, change.moving})
                        bins[bin] = cast(u32, merged.count)
                    }
                    else
                    {
                        let entry = ref merged[bins[bin] - 1]
                        entry.rect = entry.rect.merged(part)
                    }
                }
            }
        }

        .invalidations.clear()
        .invalidations.add(merged.toSlice())
    }

    // Returns the coarser levels than a pixel's that its wide penumbra is filtered from, with
    // `settings`, as the record tells the shading.
    func wideLevels(settings: ShadowSettings)->u32
    {
        let widest = settings.softShadows ? Math.max(settings.maxPenumbra, 1) : 0
        return widest > SoftTexels ? Math.min(cast(u32, Math.ceil(Math.log2(widest / SoftTexels))), WideLevels) : 0
    }

    // Returns the light-space center of page `x`, `y` of level `level` of `light`, and the size of
    // its texels.
    mtd const pageCenter(light: *const VirtualLight, level: u32, x, y: s32)->{center: Vector2, texel: f32}
    {
        let texel = levelTexel(light, level)
        let size  = texel * PageInterior
        return {{(x + 0.5) * size, (y + 0.5) * size}, texel}
    }

    // Returns the transform from the world to the clip space of the drawing of page `x`, `y` of
    // level `level` of the light of slot `slot`, as the page slot that draws it gets it from the GPU.
    mtd const pageView(slot, level: u32, x, y: s32)->Matrix4x4
    {
        let light  = ref .lights[slot]
        let placed = .pageCenter(light, level, x, y)
        let half   = placed.texel * PageTexels * 0.5
        let view   = light.rotation.multiplied(Matrix4x4.createTranslation({-placed.center.x, -placed.center.y, 0}))
        return view.multiplied(Matrix4x4.createOrthographic(-half, half, -half, half, light.depthNear, light.depthFar))
    }

    // Returns the transform from the world to the clip space of the shadow view whose casters the
    // page slots of `group` draw: every page of its level the frame may ask for, with its border,
    // and the texels across it at the level's texel.
    mtd const groupView(group: VirtualSlotGroup)->{viewProjection: Matrix4x4, texels: u32}
    {
        let light  = ref .lights[group.light]
        let region = light.regions[group.level]
        let texel  = levelTexel(light, group.level)
        let size   = texel * PageInterior
        let border = texel * PageBorder
        let low    = Vector2{region.x0 * size - border, region.y0 * size - border}
        let high   = Vector2{(region.x1 + 1) * size + border, (region.y1 + 1) * size + border}
        let center = (low + high) * 0.5
        let half   = Math.max(high.x - low.x, high.y - low.y) * 0.5
        let view   = light.rotation.multiplied(Matrix4x4.createTranslation({-center.x, -center.y, 0}))
        let ortho  = Matrix4x4.createOrthographic(-half, half, -half, half, light.depthNear, light.depthFar)
        return {view.multiplied(ortho), cast(u32, Math.ceil(2 * half / texel))}
    }

    // Returns the tile of the staging texture page slot `slot` draws into.
    func stagingTile(slot: u32)->AtlasTile => {(slot % StagingColumns) * PageTexels, (slot / StagingColumns) * PageTexels, PageTexels}

    // Appends to `words` the record of the light of slot `slot`, as shaders/lights.glsl reads it,
    // and returns its first texel in `words`. The page tables of its levels, which the GPU writes
    // each frame (shaders/virtualpages.comp), follow one another from texel `tables` of `words`.
    mtd const writeRecord(slot: u32, words: *Array!{u32}, settings: ShadowSettings, tables: u32)->u32
        where ends words
    {
        let light  = ref .lights[slot]
        let first  = cast(u32, words.count / 4)
        let ortho  = Matrix4x4.createOrthographic(-1, 1, -1, 1, light.depthNear, light.depthFar)
        var toTile = Matrix4x4.createIdentity()
        toTile.m[2, 2] = 0.5
        toTile.m[3, 2] = 0.5
        let depth      = light.rotation.multiplied(ortho).multiplied(toTile)
        let toDistance = ShadowMaps.depthToDistance(ortho, false)
        let widest     = settings.softShadows ? Math.max(settings.maxPenumbra, 1) : 0

        var record: Array!{u32}
        record.resize(cast(u64, RecordTexels + light.levels) * 4)
        for row in 4
        {
            record[row]     = LightGrid.bits(light.rotation.m[row, 0])
            record[4 + row] = LightGrid.bits(light.rotation.m[row, 1])
            record[8 + row] = LightGrid.bits(depth.m[row, 2])
        }

        record[12] = LightGrid.bits(.eye.x)
        record[13] = LightGrid.bits(.eye.y)
        record[14] = LightGrid.bits(.eye.z)
        record[15] = LightGrid.bits(.pixelScale)
        record[16] = cast #bit (u32, light.exponent)
        record[17] = light.levels
        record[18] = .poolSize / PageTexels
        record[19] = .poolEntry.index
        record[20] = LightGrid.bits(1.0 / .poolSize)
        record[21] = LightGrid.bits(cast(f32, .poolSize))
        record[22] = LightGrid.bits(settings.filterRadius)
        record[23] = LightGrid.bits(Math.min(widest, cast(f32, SoftTexels)))
        record[24] = LightGrid.bits(toDistance.x)
        record[25] = LightGrid.bits(toDistance.y)
        record[26] = LightGrid.bits(settings.normalOffset)
        record[27] = LightGrid.bits(.levelBias)
        record[28] = LightGrid.bits(widest)
        record[29] = LightGrid.bits(cast(f32, wideLevels(settings)))
        record[30] = LightGrid.bits(.levelBlend)
        record[31] = LightGrid.bits(light.radius)
        record[32] = 0
        record[33] = 0
        record[34] = 0
        record[35] = 0

        // Record texel +8, the filter pools and the marks of the frame, is written once the frame
        // knows them ([[VirtualShadowMaps.patchRecords]]).

        // The window of each level, and its page table, from the record.
        for level in light.levels
        {
            let base = cast(u64, (RecordTexels + level) * 4)
            record[base]     = cast #bit (u32, light.windows[level].x)
            record[base + 1] = cast #bit (u32, light.windows[level].y)
            record[base + 2] = tables + level * TableTexels - first
        }

        words.add(record.toSlice())
        return first
    }
}

// The geometry of the levels and their pages.
internal impl VirtualShadowMaps
{
    // Returns the size in meters of a texel of level `level` of `light`, a power of two written as
    // its bits: every moving instance asks for the texel of each level.
    func levelTexel(light: *const VirtualLight, level: u32)->f32
    {
        let exponent = light.exponent + cast(s32, level)
        Swag.assert(exponent > -127 and exponent < 128)
        return cast #bit (f32, cast(u32, exponent + 127) << 23)
    }

    // Returns the window of level `level` of `light` around the light-space point `eye`.
    func levelWindow(light: *const VirtualLight, level: u32, eye: Vector2)->VirtualWindow
    {
        let size = levelTexel(light, level) * PageInterior
        let half = cast(s32, PagesAcross / 2)
        return {Math.floorS32(eye.x / size) - half, Math.floorS32(eye.y / size) - half}
    }

    // Returns the entry of page `x`, `y` of level `level` in the tables of a light.
    func entryIndex(level: u32, x, y: s32)->u64
    {
        let mask = cast(s32, PagesAcross - 1)
        return cast(u64, level) * LevelPages + cast(u64, (y & mask) * cast(s32, PagesAcross) + (x & mask))
    }

    // Returns the pages of the window `window`.
    func windowRect(window: VirtualWindow)->VirtualRect
    {
        let last = cast(s32, PagesAcross) - 1
        return {window.x, window.y, window.x + last, window.y + last}
    }

    // Returns the pages of level `level` of `light` the depth of a frame seen by `camera` may ask
    // for, as shaders/virtualmark.comp marks them: a pixel marks the level of its footprint, the
    // levels up to `reach` coarser, all within two texels. Its pixels lie between the distances
    // whose footprints are of that level and of `reach` levels finer, nearer still for the finest
    // levels, which the pixels nearer than the finest level's footprint mark too. The `lateReach`
    // levels of the fog's cells widen a level only where the fog reaches, nearer than `lateFar`.
    // The rectangle holds the light-space bounds of the frustum between them; the whole window for
    // a camera without a frustum.
    mtd const levelRegion(light: *const VirtualLight, level: u32, camera: VirtualCamera)->VirtualRect
    {
        let window = windowRect(light.windows[level])
        if camera.tanX <= 0 or camera.tanY <= 0 or camera.pixelScale <= 0
        {
            return window
        }

        if camera.orthographic
        {
            // Every pixel asks for the finest level, or for the first one whose window holds it.
            return regionBetween(light, level, camera, camera.nearPlane, camera.farPlane).intersection(window)
        }

        let scale  = Math.pow(2_f32, cast(f32, light.exponent) - .levelBias) / camera.pixelScale
        let corner = 1 / Math.sqrt(1 + camera.tanX * camera.tanX + camera.tanY * camera.tanY)
        let direct = .reach - .lateReach
        var lowest = level > .reach ? scale * Math.pow(2_f32, cast(f32, level - .reach)) : 0
        if lowest * corner >= .lateFar
        {
            lowest = level > direct ? scale * Math.pow(2_f32, cast(f32, level - direct)) : 0
        }

        let highest = level + 1 >= light.levels ? camera.farPlane : scale * Math.pow(2_f32, cast(f32, level + 1))
        let near    = Math.max(camera.nearPlane, lowest * corner)
        let far     = Math.min(camera.farPlane, highest)
        if near >= far
        {
            return {}
        }

        return regionBetween(light, level, camera, near, far).intersection(window)
    }

    // Returns the pages of level `level` that hold the light-space bounds of the frustum of
    // `camera` between two depths.
    private func regionBetween(light: *const VirtualLight, level: u32, camera: VirtualCamera, near, far: f32)->VirtualRect
    {
        var box: Bounds
        for depth in [near, far]
        {
            let spread = camera.orthographic ? 1 : depth
            for corners in 4
            {
                let x = (corners & 1) != 0 ? camera.tanX : -camera.tanX
                let y = (corners & 2) != 0 ? camera.tanY : -camera.tanY
                box.add(light.rotation.transformPoint(camera.toWorld.transformPoint({x * spread, y * spread, -depth})))
            }
        }

        let texel = levelTexel(light, level)
        let size  = texel * PageInterior
        let guard = 2 * texel
        return {Math.floorS32((box.min.x - guard) / size), Math.floorS32((box.min.y - guard) / size),
                Math.floorS32((box.max.x + guard) / size), Math.floorS32((box.max.y + guard) / size)}
    }
}

private impl VirtualShadowMaps
{
    // Places the levels of the light of slot `slot` for the camera: its rotation, its depth range,
    // the exponent of its finest level and the window of each level. Turning the light, a finer
    // level than the light has, or casters past its depth range drop or invalidate its pages.
    mtd placeLight(slot: u32, input: VirtualLightInput, camera: VirtualCamera, settings: VirtualShadowSettings)
    {
        let light = ref .lights[slot]
        if not light.active or light.direction.dot(input.direction) < 0.99999
        {
            .dropLight(slot)
            let up = Math.abs(input.direction.y) < 0.99 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
            light.direction = input.direction
            light.rotation  = Matrix4x4.createLookAt({}, input.direction, up)
            light.depthNear = 0
            light.depthFar  = 0
            light.active    = true
        }

        // The size of the sun only changes how the shading filters the pages.
        light.radius = input.radius

        // The depth range keeps a margin so that casters moving a little draw no page again.
        let scene = input.casters.transformed(light.rotation)
        let near  = -scene.max.z
        let far   = -scene.min.z
        if near < light.depthNear or far > light.depthFar
        {
            let margin = 0.25 * (far - near) + 0.01
            light.depthNear = near - margin
            light.depthFar  = far + margin
            light.events    |= StaleLight
        }

        // Keep level numbers stable as dynamic resolution crosses powers of two. Sampling
        // still uses the rendered pixel size. Reserve finer levels only when the far plane fits.
        let nearest  = camera.orthographic ? 1 : camera.nearPlane
        var coarsest = Math.floorS32(Math.log2(Math.max(camera.farPlane * camera.pixelScale, 1e-30)) + settings.levelBias)
        var finest   = Math.floorS32(Math.log2(Math.max(nearest * camera.pixelScale, 1e-30)) + settings.levelBias)
        if camera.orthographic
        {
            // The coarsest window surrounds the whole view.
            let halfDepth = (camera.farPlane - camera.nearPlane) * 0.5
            let reach     = Math.sqrt(camera.tanX * camera.tanX + camera.tanY * camera.tanY + halfDepth * halfDepth)
            let across    = cast(f32, (PagesAcross - 2) * PageInterior)
            coarsest = Math.max(finest, Math.floorS32(Math.log2(Math.max(2 * reach / across, 1e-30))) + 1)
        }

        if camera.gridScale > 0 and camera.gridScale < camera.pixelScale
        {
            let display = Math.floorS32(Math.log2(Math.max(nearest * camera.gridScale, 1e-30)) + settings.levelBias)
            if coarsest - display < cast(s32, MaxLevels)
            {
                finest = display
            }
        }

        if light.levels == 0 or finest < light.exponent or finest > light.exponent + 2
        {
            .dropLight(slot)
            light.active   = true
            light.exponent = finest
        }

        // Pages out of their window, or of a level the light no longer has, are free again on the
        // GPU, which reads the windows.
        let levels = cast(u32, Math.clamp(coarsest - light.exponent + 1, 1, cast(s32, MaxLevels)))
        light.levels  = camera.gridScale > 0 ? Math.max(light.levels, levels) : levels
        light.earlier = light.windows
        let eye = light.rotation.transformPoint(camera.eye)
        for level in MaxLevels
        {
            light.windows[level] = level < light.levels ? levelWindow(light, level, {eye.x, eye.y}) : {}
        }
    }

    // Frees every page of the light of slot `slot` on the GPU.
    mtd dropLight(slot: u32)
    {
        let light = ref .lights[slot]
        light.active   = false
        light.levels   = 0
        light.primed   = false
        light.events   |= ResetLight
        light.previous = [{}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}]
        light.pending  = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        light.asked    = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        light.moved    = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        light.held     = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        var kept = 0_u64
        for index in .deferred.count where .deferred[index].light != slot
        {
            .deferred[kept] = .deferred[index]
            kept += 1
        }

        .deferred.resize(kept)
    }

    // The poses change with the wind clock, independently of the placement log.
    internal mtd const changedCasters(world: *const RenderWorld, changes: *Array!{u32})->bool
    {
        if not .cursor.origin or not world.changedSlots(.cursor, changes)
        {
            return false
        }

        if .windRevision != world.windRevision and world.hasWind()
        {
            for mesh, slot in world.meshes where mesh != NoMesh and world.windReach(slot) > 0
            {
                changes.add(cast(u32, slot))
            }
        }

        return true
    }

    // Invalidates the drawn pages the boxes of the instances `world` changed since the last
    // update touched, before or after the change; every page when the world's log no longer
    // answers for them. `filtering` names, in the order of that log, the changed instances with a
    // light-filtering caster.
    mtd invalidateChanges(world: *const RenderWorld, filtering: [..] const u32)
    {
        .changes.clear()
        let known = .changedCasters(world, ref .changes)
        .cursor       = world.changeCursor()
        .windRevision = world.windRevision
        if not known
        {
            .movingCount = 0
            .staleAll    = true
            .boxes.clear()
            .boxes.add(world.boxes.toSlice())
            .moving.resize(world.boxes.count)
            .placed.resize(world.boxes.count)
            for slot in world.boxes.count
            {
                let moving = world.isMoving(slot)
                .moving[slot] = moving
                .movingCount  += moving ? 1 : 0
                .placed[slot] = {world.windBox(world.localBoxes[slot], slot), world.transforms[slot]}
            }

            .layered = .movingCount != 0

            return
        }

        if .boxes.count < world.boxes.count
        {
            let count = .boxes.count
            .boxes.resize(world.boxes.count)
            .moving.resize(world.boxes.count)
            .placed.resize(world.boxes.count)
            for slot in count until .boxes.count
            {
                .boxes[slot]  = {{}, {-1, -1, -1}}
                .moving[slot] = false
                .placed[slot] = {{{}, {-1, -1, -1}}, {}}
            }
        }

        // An instance that keeps moving touches the moving casters of its pages alone. One that
        // starts or stops moving, or leaves, changes their still casters.
        //
        // A moving instance invalidates the pages along its oriented box, cut in pieces along its
        // longest axis, as a swinging string of lights crosses its world box on a diagonal.
        // The tints of a page hold every caster: a moving one that filters light redraws them all.
        // The log can name a tail slot added and removed between both snapshots.
        var nextFilter = 0_u64
        for slot in .changes where slot < .boxes.count
        {
            let filters = nextFilter < filtering.count and filtering[nextFilter] == slot
            if filters
            {
                nextFilter += 1
            }

            let moving    = world.isMoving(slot)
            let wasMoving = .moving[slot]
            let alone     = moving and wasMoving
            let live      = slot < world.boxes.count
            let box       = live ? world.boxes[slot] : WorldBox{{}, {-1, -1, -1}}
            let placed    = live ? VirtualPlacement{world.windBox(world.localBoxes[slot], slot), world.transforms[slot]} : VirtualPlacement{{{}, {-1, -1, -1}}, {}}
            if alone
            {
                .invalidatePieces(.placed[slot], not filters)
                .invalidatePieces(placed, not filters)
            }
            else
            {
                .invalidateBox(.boxes[slot])
                .invalidateBox(box)
            }

            if moving != wasMoving
            {
                .movingCount = moving ? .movingCount + 1 : .movingCount - 1
            }

            .boxes[slot]  = box
            .moving[slot] = moving
            .placed[slot] = placed
        }

        // A moving-only invalidation requires a caster moving in both snapshots.
        .layered = .movingCount != 0
    }

    // Invalidates the pages along the box `placed` places: the box is
    // cut along its longest axis in pieces about as long as it is wide, at most `MaxPieces`, and
    // each piece invalidates the pages its own footprint overlaps.
    mtd invalidatePieces(placed: VirtualPlacement, moving = true)
    {
        let local = placed.local
        if local.isEmpty()
        {
            return
        }

        let e     = local.extent
        let axis  = e.x >= e.y and e.x >= e.z ? 0 : e.y >= e.z ? 1 : 2
        let long  = axis == 0 ? e.x : axis == 1 ? e.y : e.z
        let width = Math.max(axis == 0 ? Math.max(e.y, e.z) : axis == 1 ? Math.max(e.x, e.z) : Math.max(e.x, e.y), long / cast(f32, MaxPieces))
        let count = Math.clamp(cast(u32, Math.ceil(long / Math.max(width, 1e-6))), 1, MaxPieces)
        let step  = long / cast(f32, count)
        for piece in count
        {
            var center = local.center
            var extent = e
            let offset = -long + step * cast(f32, 2 * piece + 1)
            switch axis
            {
            case 0:
                center.x += offset
                extent.x = step

            case 1:
                center.y += offset
                extent.y = step

            default:
                center.z += offset
                extent.z = step
            }

            .invalidatePlaced({center, extent}, placed.transform, moving, placed.levels)
        }
    }

    // Lists the pages whose tiles, border included, the light-space footprint of `box` overlaps,
    // for every level of every light: the GPU makes those it drew stale, and with them their static
    // depths unless `moving`, when only moving casters touched them.
    mtd invalidateBox(box: WorldBox, moving = false)
    {
        .invalidatePlaced(box, Matrix4x4.createIdentity(), moving)
    }

    // Does what `invalidateBox` does for `box` in an instance's own space, which `placed` places.
    mtd invalidatePlaced(box: WorldBox, placed: Matrix4x4, moving: bool, levels: u32 = Swag.U32.Max)
    {
        if box.isEmpty()
        {
            return
        }

        for ref light, slot in .lights where light.active
        {
            let lit = box.transformed(placed.multiplied(light.rotation))
            for level in light.levels where levels & (1_u32 << level)
            {
                let texel = levelTexel(light, level)
                let size  = texel * PageInterior
                let reach = texel * PageBorder
                let rect  = VirtualRect{Math.floorS32((lit.center.x - lit.extent.x - reach) / size), Math.floorS32((lit.center.y - lit.extent.y - reach) / size),
                                        Math.floorS32((lit.center.x + lit.extent.x + reach) / size), Math.floorS32((lit.center.y + lit.extent.y + reach) / size)}
                let held = rect.intersection(windowRect(light.windows[level]))
                if held.isEmpty()
                {
                    continue
                }

                // A coarse level draws its moving casters again in its turn alone: its pages
                // shadow distant receivers, for which a few frames of lag do not show.
                let alone = moving and .keepsStatic()
                if alone and updatePeriod(level) > 1
                {
                    .postpone({cast(u32, slot), level, held, true})
                    continue
                }

                .invalidations.add({cast(u32, slot), level, held, alone})
            }
        }
    }

    // Returns how many frames apart level `level` draws the pages only moving casters invalidated:
    // every frame for the finest levels, near the camera, then two, four and eight frames apart.
    func updatePeriod(level: u32)->u32 => level < 3 ? 1 : 1 << Math.min((level - 1) / 2, 3)

    // Invalidates the deferred pages of the levels whose turn the frame is, staggered so that the
    // levels of one period take different frames. A level whose static depths the pool no longer
    // keeps draws them at once.
    mtd flushDeferred()
    {
        var kept = 0_u64
        for index in .deferred.count
        {
            let entry = .deferred[index]
            let light = ref .lights[entry.light]
            if not light.active or entry.level >= light.levels
            {
                continue
            }

            if .keepsStatic() and (.serial + entry.level) % updatePeriod(entry.level) != 0
            {
                .deferred[kept] = entry
                kept += 1
                continue
            }

            let held = entry.rect.intersection(windowRect(light.windows[entry.level]))
            if not held.isEmpty()
            {
                .invalidations.add({entry.light, entry.level, held, .keepsStatic()})
            }
        }

        .deferred.resize(kept)
    }

    // Keeps `entry` for the turn of its level, once: a rectangle a waiting one holds adds nothing,
    // and past `MaxDeferred` the level's rectangles merge into the one that holds them all.
    mtd postpone(entry: VirtualInvalidation)
    {
        var count = 0_u64
        for ref waiting in .deferred where waiting.light == entry.light and waiting.level == entry.level
        {
            if waiting.rect.intersection(entry.rect).count() == entry.rect.count()
            {
                return
            }

            count += 1
        }

        if count < MaxDeferred
        {
            .deferred.add(entry)
            return
        }

        var merged = entry.rect
        var kept   = 0_u64
        for index in .deferred.count
        {
            let waiting = .deferred[index]
            if waiting.light == entry.light and waiting.level == entry.level
            {
                merged = merged.merged(waiting.rect)
                continue
            }

            .deferred[kept] = waiting
            kept += 1
        }

        .deferred.resize(kept)
        .deferred.add({entry.light, entry.level, merged, true})
    }

    // Returns the pages left drawn whose moving casters wait for the turn of their level.
    mtd const deferredPages()->u32
    {
        var result = 0_u32
        for entry in .deferred
        {
            result += entry.rect.count()
        }

        return result
    }

    // Gives the levels of the lights the page slots of the frame, at most `limit`, the coarsest
    // level first, as the GPU draws them.
    //
    // The pages a level is known to draw come first: those the newest completed frame left
    // waiting, or, when every drawn page is stale, those that frame had to draw. The slots left go
    // to the pages a level may draw, which the CPU only bounds: every page the frame may ask for
    // once the pages of the light are free, otherwise the pages the level gains as the camera
    // moves and those changes invalidated within it. A slot costs its draws whether a page fills
    // it or not, and the bounds are far above what the depth asks for, so but for free pages a
    // level takes no more of them than it had to draw in the newest completed frame, and at least
    // `GuessedSlots`: a page left out waits for the counters of its frame to name it.
    //
    // While the pages keep their still casters apart, a level also gets moving slots, sized the
    // same way from the pages only moving casters invalidated and from those whose static depths
    // the newest completed frame found: a moving slot draws a few casters, a full one every caster
    // of the level. The full slots go first, then the moving ones.
    //
    // At most `fullLimit` slots are full, including a frame with no known requests. A full slot
    // draws every caster of its level, which costs tens of times what a moving slot does, so frames that find
    // hundreds of pages to draw, as the first ones of a scene do, spread them over a few frames,
    // shared evenly between the levels.
    mtd planSlots(camera: VirtualCamera, limit, fullLimit: u32)
    {
        .groups.clear()
        .slots = 0
        var known:   [MaxLights] [MaxLevels] u32
        var guessed: [MaxLights] [MaxLevels] u32
        var kept:    [MaxLights] [MaxLevels] u32     // The same for the moving slots.
        var hoped:   [MaxLights] [MaxLevels] u32
        for ref light, slot in .lights
        {
            for level in MaxLevels
            {
                if not light.active or level >= light.levels
                {
                    light.regions[level]  = {}
                    light.previous[level] = {}
                    continue
                }

                // A page asked for out of the region of its level, which the bounds of the frustum
                // should not leave out, has its level take the whole window for a frame.
                let region = .levelRegion(light, level, camera)
                let freed  = (light.events & ResetLight) != 0 or .clearState
                let stale  = (light.events & StaleLight) != 0 or .staleAll or .redrawAll
                let bit    = 1_u32 << cast(u32, slot * MaxLevels + level)
                let widen  = (.outsideGroups & bit) != 0 and
                             not freed and
                             not stale and
                             light.pending[level] != 0
                let drawn = widen ? windowRect(light.windows[level]) : region
                let all   = drawn.count()
                var sure  = 0_u32
                var guess = all
                if not freed
                {
                    sure = stale ? light.asked[level] : light.pending[level]
                    if not stale
                    {
                        guess = widen ? 0 : all - region.intersection(light.previous[level]).count()
                        for invalidation in .invalidations where invalidation.light == slot and
                                                                 invalidation.level == level and
                                                                 not invalidation.moving
                        {
                            guess += invalidation.rect.intersection(drawn).count()
                        }
                    }

                    guess = Math.min(guess, Math.max(light.asked[level], GuessedSlots))
                }

                // The pages of the moving casters, which keep their static depths.
                var hope = 0_u32
                var keep = 0_u32
                if .keepsStatic() and not freed and not stale
                {
                    keep = light.held[level]
                    for invalidation in .invalidations where invalidation.light == slot and
                                                             invalidation.level == level and
                                                             invalidation.moving
                    {
                        hope += invalidation.rect.intersection(drawn).count()
                    }

                    hope = Math.min(hope, Math.max(light.moved[level], GuessedSlots))
                }

                known[slot][level]    = Math.min(sure, all)
                guessed[slot][level]  = Math.min(guess, all - known[slot][level])
                kept[slot][level]     = Math.min(keep, all)
                hoped[slot][level]    = Math.min(hope, all - kept[slot][level])
                light.regions[level]  = drawn
                light.previous[level] = region
            }
        }

        var grants: [MaxLights] [MaxLevels] u32
        var moving: [MaxLights] [MaxLevels] u32
        var remaining = limit
        var full      = Math.min(fullLimit, limit)
        for round in 4
        {
            var left: [MaxLights] [MaxLevels] u32
            for slot in MaxLights
            {
                for level in MaxLevels
                {
                    switch round
                    {
                    case 0:  left[slot][level] = known[slot][level]
                    case 1:  left[slot][level] = kept[slot][level]
                    case 2:  left[slot][level] = guessed[slot][level]
                    default: left[slot][level] = hoped[slot][level]
                    }
                }
            }

            // The full slots are shared evenly between the levels that want them, the coarsest
            // first when they do not divide, so that no level waits for all the others.
            while true
            {
                let budget  = round & 1 ? remaining : Math.min(remaining, full)
                var wanting = 0_u32
                for slot in MaxLights
                {
                    for level in MaxLevels where left[slot][level]
                    {
                        wanting += 1
                    }
                }

                if budget == 0 or wanting == 0
                {
                    break
                }

                let share = round & 1 ? budget : Math.max(budget / wanting, 1)
                for step in MaxLevels
                {
                    let level = MaxLevels - 1 - step
                    for slot in MaxLights
                    {
                        let grant = Math.min(left[slot][level], Math.min(share, round & 1 ? remaining : Math.min(remaining, full)))
                        if round & 1
                        {
                            moving[slot][level] += grant
                        }
                        else
                        {
                            grants[slot][level] += grant
                            full -= grant
                        }

                        left[slot][level] -= grant
                        remaining         -= grant
                    }
                }
            }
        }

        for step in MaxLevels
        {
            let level = MaxLevels - 1 - step
            for slot in MaxLights where grants[slot][level] or moving[slot][level]
            {
                .groups.add({slot, level, .slots, grants[slot][level], Swag.U64.Max, 0, moving[slot][level]})
                .slots += grants[slot][level]
            }
        }

        for ref group in .groups
        {
            group.movingFirst = .slots
            .slots += group.movingCount
        }
    }

    // Writes the input of the frame (shaders/virtualpages.comp) into `input`, but the templates of
    // the frame records, which follow it, and what [[VirtualShadowMaps.capture]] knows: the
    // templates the slots take and whether the late marks are valid.
    mtd writeInput()
    {
        // The invalidated rectangles, grouped by light and level, those of the moving casters after
        // the others.
        func groupOf(invalidation: VirtualInvalidation)->u32 => (invalidation.light * MaxLevels + invalidation.level) * 2 + (invalidation.moving ? 1 : 0)

        let invalidations = .invalidations.toSlice()
        var counts: [MaxLights * MaxLevels * 2] u32
        for invalidation in invalidations
        {
            counts[groupOf(invalidation)] += 1
        }

        var firsts: [MaxLights * MaxLevels * 2] u32
        for group in 1 until counts.count
        {
            firsts[group] = firsts[group - 1] + counts[group - 1]
        }

        let rects = HeaderWords + MaxLights * LightWords
        .input.clear()
        .input.resize(cast(u64, rects) + invalidations.count * 4)
        .input.fill(0)
        let words = .input.toSlice()
        words[0] = cast(u32, .serial & 0xFFFFFFFF)
        words[1] = .pages
        words[2] = .poolSize / PageTexels
        words[3] = .slots
        words[4] = cast(u32, .input.count)
        words[5] = rects
        words[8] = .keepsStatic() ? 1 : 0
        var next = firsts
        for invalidation in invalidations
        {
            let group = groupOf(invalidation)
            let at    = cast(u64, rects) + next[group] * 4
            next[group]   += 1
            words[at]     = cast #bit (u32, invalidation.rect.x0)
            words[at + 1] = cast #bit (u32, invalidation.rect.y0)
            words[at + 2] = cast #bit (u32, invalidation.rect.x1)
            words[at + 3] = cast #bit (u32, invalidation.rect.y1)
        }

        for light, slot in .lights
        {
            let base = cast(u64, HeaderWords + cast(u32, slot) * LightWords)
            words[base]     = light.active ? light.levels : 0
            words[base + 1] = light.events | (.staleAll ? StaleLight : 0) | (.redrawAll ? RedrawLight : 0)
            words[base + 2] = cast #bit (u32, light.exponent)
            for level in MaxLevels
            {
                let window = base + 4 + cast(u64, level) * 2
                words[window]     = cast #bit (u32, light.windows[level].x)
                words[window + 1] = cast #bit (u32, light.windows[level].y)
                let earlier = base + EarlierWord + cast(u64, level) * 2
                words[earlier]     = cast #bit (u32, light.earlier[level].x)
                words[earlier + 1] = cast #bit (u32, light.earlier[level].y)

                let group  = base + GroupWord + cast(u64, level) * LevelGroupWords
                let region = light.regions[level]
                words[group + 2] = cast #bit (u32, region.x0)
                words[group + 3] = cast #bit (u32, region.y0)
                words[group + 4] = cast #bit (u32, region.x1)
                words[group + 5] = cast #bit (u32, region.y1)
                for moving in 2_u32
                {
                    let part = (cast(u32, slot) * MaxLevels + level) * 2 + moving
                    let at   = group + (moving ? 10 : 6)
                    words[at]     = counts[part] ? firsts[part] : 0
                    words[at + 1] = counts[part]
                }

                // A page of the level centered on the light's axis; the GPU moves it to its page.
                if level < light.levels
                {
                    let half    = levelTexel(light, level) * PageTexels * 0.5
                    let matrix  = light.rotation.multiplied(Matrix4x4.createOrthographic(-half, half, -half, half, light.depthNear, light.depthFar))
                    let inverse = matrix.inverted()
                    let at      = base + MatrixWord + cast(u64, level) * 16
                    let back    = base + InverseWord + cast(u64, level) * 16
                    for row in 4
                    {
                        for column in 4
                        {
                            words[at + cast(u64, row * 4 + column)]   = LightGrid.bits(matrix.m[row, column])
                            words[back + cast(u64, row * 4 + column)] = LightGrid.bits(inverse.m[row, column])
                        }
                    }
                }
            }
        }

        for group in .groups
        {
            let at = cast(u64, HeaderWords + group.light * LightWords + GroupWord + group.level * LevelGroupWords)
            words[at]     = group.first
            words[at + 1] = group.count
            words[at + 8] = group.movingFirst
            words[at + 9] = group.movingCount
        }
    }
}

// The filter pools, which hold the tint of the light-filtering casters of each page.
//
// A page slot whose group's casters filter light draws them into its tile of the first staging
// filter, the nearest, then into its tile of the second, those behind it, as the filter maps of the
// cascades do (renderer.drawview.swg). The copy of the frame then copies the tiles of each slot
// that drew a page into the tiles of its physical page in the filter pools, as it copies the
// depths, so that the tints follow the pages the GPU chose; a slot without such casters copies a
// clear tile. The pools have the layout of the depth pool at a quarter of its resolution, so the
// coordinates of a receiver in the depth pool address its tint.
impl VirtualShadowMaps
{
    const FilterTexels = PageTexels / 4     // Texels across the tile of a page in the filter pools.

    // Creates the first filter pool when `wanted`, laid out as the pages of the depth pool, and
    // releases both pools otherwise. Every drawn page is drawn again once a new pool exists, so that
    // its tints come to the pool.
    mtd prepareFilters(device: IDevice, wanted: bool) fail
    {
        let size = .poolSize / PageTexels * FilterTexels
        if not wanted or not .pool.isValid()
        {
            .releaseFilters(device)
            return
        }

        if .filterPool.isValid() and .filterSize == size
        {
            return
        }

        .releaseFilters(device)
        defer #fail .releaseFilters(device)
        .filterPool  = try createFilter(device, size, size)
        .filterEntry = try device.createTargetDescriptor(.filterPool)
        .filterSize  = size
        .invalidateDrawn()
    }

    // Creates the second filter pool, for the pages whose light-filtering casters overlap; every
    // drawn page is drawn again.
    mtd prepareSecondFilter(device: IDevice) fail
    {
        if .secondPool.isValid() or not .filterPool.isValid()
        {
            return
        }

        defer #fail
        {
            device.destroyTarget(.secondPool)
            .secondPool = {}
        }

        .secondPool  = try createFilter(device, .filterSize, .filterSize)
        .secondEntry = try device.createTargetDescriptor(.secondPool)
        .invalidateDrawn()
    }

    // Destroys the filter pools and their staging tiles.
    mtd releaseFilters(device: IDevice)
    {
        device.destroyDescriptor(.secondEntry)
        device.destroyTarget(.secondPool)
        device.destroyDescriptor(.filterEntry)
        device.destroyTarget(.filterPool)
        .secondEntry = {}
        .secondPool  = {}
        .filterEntry = {}
        .filterPool  = {}
        .filterSize  = 0
        .releaseFilterStaging(device)
    }

    // Returns whether the frame draws the tints of its page slots into the pool of `layer`.
    mtd const filtersLayer(layer: u32)->bool => layer == 0 ? .filterPool.isValid() : .secondPool.isValid()

    // Returns the region of the staging filters page slot `slot` draws its tints into.
    func filterTile(slot: u32)->PassRegion => {(slot % StagingColumns) * FilterTexels, (slot / StagingColumns) * FilterTexels, FilterTexels, FilterTexels}

    // Creates the staging filters of the page slots of the current frame for the pools that exist,
    // again when they need more rows.
    mtd prepareFilterStaging(device: IDevice) fail
    {
        let rows = (.slots + StagingColumns - 1) / StagingColumns
        if not .filterPool.isValid() or rows == 0
        {
            return
        }

        var size = Math.max(.filterRows, 1)
        while size < rows
        {
            size *= 2
        }

        if size != .filterRows
        {
            .releaseFilterStaging(device)
        }

        defer #fail .releaseFilterStaging(device)
        for layer in 2_u32 where .filtersLayer(layer) and not .filterStaging[layer].isValid()
        {
            .filterStaging[layer] = try createFilter(device, StagingColumns * FilterTexels, size * FilterTexels)
            .stagingFilter[layer] = try device.createTargetDescriptor(.filterStaging[layer])
        }

        .filterRows = size
    }

    private mtd releaseFilterStaging(device: IDevice)
    {
        for layer in 2
        {
            device.destroyDescriptor(.stagingFilter[layer])
            device.destroyTarget(.filterStaging[layer])
            .stagingFilter[layer] = {}
            .filterStaging[layer] = {}
        }

        .filterRows = 0
    }

    // Writes record texel +8 of each light of `grid` with a virtual shadow map: the entries of the
    // filter pools and their sampler, and the buffer entry `marks` of the late marks of the frame,
    // zero when the frame does not mark.
    mtd const patchRecords(grid: *LightGrid, marks: u32)
    {
        for record in grid.virtualRecords where record != LightGrid.NoRecord
        {
            let first = cast(u64, record + 8) * 4
            grid.virtualWords[first]     = .filterEntry.isValid() ? .filterEntry.index : 0
            grid.virtualWords[first + 1] = .secondEntry.isValid() ? .secondEntry.index : 0
            grid.virtualWords[first + 2] = .filterSampler
            grid.virtualWords[first + 3] = marks
        }
    }

    // Creates a filter target of `width` by `height` texels, with no tint.
    private func createFilter(device: IDevice, width, height: u32)->TargetHandle fail
    {
        let target = try device.createTarget({width: width, height: height, samples: 1, format: .Rgba16Float, sampled: true})
        defer #fail device.destroyTarget(target)
        var commands: CommandList
        commands.beginPass(target, {})
        commands.endPass()
        commands.barrier(Barrier.ofTarget(target, .Color, .ColorTarget, .ShaderRead))
        let lists: [1] *const CommandList = [ref commands]
        discard try device.submit(SubmitDesc{lists: lists})
        return target
    }
}

// What a recorder of [[VirtualPagePass]] records.
enum VirtualPageStage
{
    Mark            // Starts the frame's state, then marks the pages the depth samples.
    Allocate        // Gives the marked pages their physical pages and the page slots, then writes the page tables.
    SaveStatic      // Copies the still casters the full slots drew into the staging tiles to the static pool.
    LoadStatic      // Starts the staging tile of each moving slot from the static depths of its page.
    Copy            // Copies the slots drawn into the staging tiles to their physical pages.
    CopyFilters     // Copies the tints the slots drew into the staging filters to the filter pool of their physical pages.
    Readback        // Copies the counters of the frame for the CPU.
}

// Records one stage of the virtual shadow maps of a frame ([[VirtualShadowMaps]]).
struct VirtualPagePass
{
    stage:                 VirtualPageStage
    markPipeline:          PipelineHandle
    pagePipelines:         [7] PipelineHandle
    copyPipeline:          PipelineHandle
    clear:                 bool     // Whether the state starts over: every page free.
    state:                 u32      // Buffer table entries of the state, the input, the marks, the late marks, the slot records and the light data.
    input:                 u32
    marks:                 u32
    lateEntry:             u32
    records:               u32
    lightData:             u32
    staging:               u32     // Texture table entry of the staging tiles, or of the staging filter a copy of the filters reads.
    pages:                 u32     // Physical pages of the pool.
    columns:               u32     // Pages across the pool.
    slots:                 u32     // Page slots of the frame.
    binJobs:               u32
    slotTable:             u32     // Buffer table entries of the table of the culling of the slots, of its output,
    slotDraws:             u32
    culled:                u32     // of the culled buffer of the shadow views, of the culling record of each instance slot,
    boxes:                 u32
    cut:                   u32     // and of the cut buffer, zero when the slots draw nothing of them.
    sampler:               u32
    width:                 u32
    height:                u32
    samples:               u32     // Samples of the depth: one reads it single-sampled.
    inverseViewProjection: Matrix4x4
    depth:                 GraphResource
    stateBuffer:           GraphResource
    marksBuffer:           GraphResource
    recordsBuffer:         GraphResource     // The frame records of the slots.
    readback:              GraphResource
    pool:                  GraphResource     // The depth pool, the static pool the save writes, or the filter pool a copy of the filters writes.
    stagingTexture:        GraphResource     // The staging tiles the load of the static depths writes.
    staticEntry:           u32               // Texture table entry of the static pool.
    stagingRows:           u32               // Rows of tiles of the staging texture.
}

impl IRenderPass for VirtualPagePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        switch .stage
        {
        case .Mark:
            .recordStart(commands, graph.buffer(.stateBuffer), graph.buffer(.marksBuffer))
            let depth = graph.depthDescriptor(.depth)
            Swag.assert(depth.isValid(), "the virtual shadow marks need a sampled depth descriptor")
            commands.setPipeline(.markPipeline)
            commands.setPushConstants(Shading.VirtualMarkPush{lights: .lightData, depth: depth.index, sampler: .sampler, marks: .marks,
                                                              size: [.width, .height], samples: .samples,
                                                              toWorld: deref cast(*const Shading.Columns4x4, ref .inverseViewProjection)})
            commands.dispatch((.width + 7) / 8, (.height + 7) / 8)

        case .Allocate:
            .recordAllocation(commands, graph.buffer(.stateBuffer), graph.buffer(.recordsBuffer))

        case .SaveStatic:
            let size = .columns * VirtualShadowMaps.PageTexels
            commands.beginDepthPass({graph.texture(.pool)}, {}, keep: true)
            .recordCopy(commands, .staging, .Full, size, size)
            commands.endPass()

        case .LoadStatic:
            commands.beginDepthPass({graph.texture(.stagingTexture)}, {}, keep: true)
            .recordCopy(commands, .staticEntry, .Moving, VirtualShadowMaps.StagingColumns * VirtualShadowMaps.PageTexels, .stagingRows * VirtualShadowMaps.PageTexels)
            commands.endPass()

        case .Copy:
            let size = .columns * VirtualShadowMaps.PageTexels
            commands.beginDepthPass({graph.texture(.pool)}, {}, keep: true)
            .recordCopy(commands, .staging, .All, size, size)
            commands.endPass()

        case .CopyFilters:

            // A moving slot keeps the tints of its page: its light-filtering casters are still.
            let size = .columns * VirtualShadowMaps.FilterTexels
            commands.resumePass(graph.target(.pool))
            .recordCopy(commands, .staging, .Full, size, size)
            commands.endPass()

        case .Readback:
            .recordReadback(commands, graph.buffer(.stateBuffer), graph.buffer(.readback))
        }
    }
}

impl VirtualPagePass
{
    // Records a copy of the tiles of the slots, six vertices each.
    mtd const recordCopy(commands: *CommandList, source: u32, slots: Shading.VirtualCopySlots, width, height: u32)
    {
        commands.setPipeline(.copyPipeline)
        commands.setPushConstants(Shading.VirtualCopyPush{.state, source, .columns, VirtualShadowMaps.StagingColumns, cast(u32, slots), [width, height]})
        commands.draw(.slots * 6)
    }

    // Records a dispatch of `groups` workgroups of mode `mode` of shaders/virtualpages.comp.
    mtd const dispatchPages!{T}(commands: *CommandList, mode: u32, groups: u32, push: T)
        where ends commands.commands
    {
        commands.setPipeline(.pagePipelines[mode])
        commands.setPushConstants(push)
        commands.dispatch(groups)
    }

    // Clears the counters, or the whole state, and the marks, then frees and invalidates the pages
    // the input says. The marks of the frame follow.
    mtd const recordStart(commands: *CommandList, state, marks: BufferHandle)
        where ends commands.barrierData
        where ends commands.commands
    {
        let first = .clear ? 0 : VirtualShadowMaps.Counters
        let count = .clear ? VirtualShadowMaps.StateWords : VirtualShadowMaps.CounterWords
        .dispatchPages(commands, 0, (count + 63) / 64, Shading.VirtualPagesPush{state: .state, firstWord: first, wordCount: count})
        .dispatchPages(commands, 0, (VirtualShadowMaps.MarkWords + 63) / 64, Shading.VirtualPagesPush{state: .marks, wordCount: VirtualShadowMaps.MarkWords})
        commands.barrier(Barrier.ofBuffer(state, .ShaderWrite, .ShaderWrite))
        commands.barrier(Barrier.ofBuffer(marks, .ShaderWrite, .ShaderWrite))
        .dispatchPages(commands, 1, (.pages + 63) / 64, Shading.VirtualPagesPush{.state, .input, .marks})
    }

    // Takes the marks and the late marks of the frame before, which it clears, gives physical
    // pages and page slots, writes the frame record of each slot, culls the casters of each slot
    // against its page into the slot's draws, then writes the page tables of the light data.
    mtd const recordAllocation(commands: *CommandList, state, records: BufferHandle)
        where ends commands.barrierData
        where ends commands.commands
    {
        let push = Shading.VirtualPagesPush{.state, .input, .marks, .records, lateMarks: .lateEntry}
        .dispatchPages(commands, 2, VirtualShadowMaps.MarkWords / 64, push)
        commands.barrier(Barrier.ofBuffer(state, .ShaderWrite, .ShaderWrite))
        .dispatchPages(commands, 3, 1, push)
        commands.barrier(Barrier.ofBuffer(state, .ShaderWrite, .ShaderWrite))
        if .slots
        {
            .dispatchPages(commands, 4, .slots, push)
            commands.barrier(Barrier.ofBuffer(records, .ShaderWrite, .ShaderWrite))
            .dispatchPages(commands, 6, .slots + .binJobs, Shading.VirtualCullPush{.state, .slotTable, .records, .slotDraws, .culled, .boxes, .cut})
            commands.barrier(Barrier.ofBuffer(state, .ShaderWrite, .ShaderWrite))
        }

        let texels = VirtualShadowMaps.MaxLights * VirtualShadowMaps.MaxLevels * VirtualShadowMaps.TableTexels
        .dispatchPages(commands, 5, texels / 64, Shading.VirtualPagesPush{.state, .input, .marks, .lightData})
    }

    // Copies the counters of the frame from `state` into `readback`.
    mtd const recordReadback(commands: *CommandList, state, readback: BufferHandle)
        where ends commands.commands
    {
        let words = cast(u64, VirtualShadowMaps.CounterWords)
        commands.copyBuffer(state, cast(u64, VirtualShadowMaps.Counters) * #sizeof(u32), readback, 0, words * #sizeof(u32))
    }
}
