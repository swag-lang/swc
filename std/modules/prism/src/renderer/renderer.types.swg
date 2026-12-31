#global public

using Core, Core.Math, Core.Threading

internal var g_ViewGeneration: u64 = 1

// GPU copy of one scene primitive.
internal struct GpuPrimitive
{
    vertices:    BufferHandle     // First stream: position, normal, first coordinates, tangent.
    extras:      BufferHandle     // Second stream: further coordinate sets and color, when present.
    extraStride: u32
    indices:     BufferHandle
    indexCount:  u32
    material:    u32         // Index in `Renderer.materials`, never `NoMaterial`.
    key:         u64         // Shader key bits of the material and the vertex streams.
    center:      Vector3     // Center of the local box, for sorting transparent draws.
    drawBounds:  WorldBox
    occluder:    OccluderSurface         // A small part of the actual opaque geometry.
    pipelines:   [PipelineSlots] u32     // Pipeline cache index by pass, mirroring and deformation or packed cluster pages, once resolved.
    visibility:  VisibilityStorage       // Storage entries of its buffers, once a visibility-buffer resolve shaded it.

    // A cooked primitive draws levels of detail instead of the buffers above: entries
    // `levelFirst` to `levelFirst + levelCount` of `Renderer.meshLevels`, finest first, of which
    // those from `levelResident` on are on the GPU. `indexCount` is that of its finest resident one.
    levelFirst:    u32
    levelCount:    u32
    levelResident: u32
    levelCapacity: u32
}

// Entry of `Renderer.meshLevels` of a draw that uses the buffers of its primitive.
internal const NoLevel = Swag.U32.Max

// The split-sum BRDF table that a CPU device integrates unless the options say otherwise.
internal const CpuBrdfTableSize    = 64_u32
internal const CpuBrdfTableSamples = 128_u32

// Pipelines a primitive resolves: one per shading pass, mirroring and deformation.
internal const PipelineSlots = 4 * (cast(u32, ShadingPass.VisibilityResolve) + 1)

// What the passes read for one material.
internal struct GpuMaterial
{
    maps:            [TextureSlotCount] Shading.U32x2     // Table entries of each slot's texture and sampler.
    key:             u64      // Shader key bits of the material.
    displaced:       bool     // The material supplies a vertex displacement function.
    materialShader:  u32      // One-based index of its custom shader source, or zero.
    viewTextures:    u64      // Texture slot bits overridden by the current view.
    heightRevision:  u64      // Changes to the metallic-roughness binding used for terrain relief.
    transparent:     bool     // Whether it is drawn by the transparent pass.
    filtersLight:    bool     // Whether the shadow filter draws this material.
    frontFaceShadow: bool
    castsNoShadow:   bool     // Whether light passes it without being filtered.
}

// Pipelines of one kept draw, as pipeline cache indices, and the level of detail it draws.
internal struct DrawPipelines
{
    depth:          u32                             // In the depth prepass for opaque and masked draws, in a shadow view for casters.
    shading:        u32                             // In the pass that shades it.
    gbuffer:        u32                             // In the G-buffer pass for opaque and masked draws, when the frame has one.
    level:          u32                             // Entry of `Renderer.meshLevels` it draws, `NoLevel` for the buffers of its primitive.
    fade:           f32                             // Its share of a crossfade between two levels, as `Shading.ForwardPush.levelFade` takes it.
    casterOffset:   f32                             // How far a caster moves away from the light, zero for a draw of the camera, as `Shading.ForwardPush.casterOffset` takes it.
    picking:        u32 = PipelineCache.Missing     // In the optional editor pass.
    visibility:     u32 = PipelineCache.Missing     // In the visibility buffer, for opaque and masked draws, when the frame has one.
    resolve:        u32 = PipelineCache.Missing     // In the resolve of the visibility buffer that shades it, instead of the forward pass.
    software:       bool                            // Rasterized in software with the small triangles of the visibility buffer, out of the visibility pass ([[VisibilityRaster]]).
    meshDepth:      u32 = PipelineCache.Missing     // In `Renderer.meshPipelines`, in the depth prepass, for a cluster drawn through the mesh stages.
    meshShading:    u32 = PipelineCache.Missing     // In `Renderer.meshPipelines`, in the opaque forward pass, with `meshDepth`,
    meshGBuffer:    u32 = PipelineCache.Missing     // in the G-buffer pass, when the frame has one,
    meshVisibility: u32 = PipelineCache.Missing     // and in the visibility pass, when the frame has one.
}

// What one draw of a shadow caster needs beyond its item, which [[FrameDraws.stateOf]] completes.
//
// A large scene lists several hundred thousand of them, kept for each frame in flight.
internal struct CasterDraw
{
    pipeline: u32     // In the shadow view, as `DrawPipelines.depth`.
    level:    u32     // As `DrawPipelines.level`.
    offset:   f32     // As `DrawPipelines.casterOffset`.
}

// The second draw of a draw in a crossfade, added once the camera's draws are compacted.
internal struct FadeDraw
{
    source:       u32     // Index of the draw it doubles in `Renderer.drawItems`.
    level:       u32     // Entry in `Renderer.meshLevels` for the incoming level.
    fade:        f32     // Signed dither threshold, as the first draw uses with the opposite sign.
    transparent: bool    // Whether the incoming level belongs to the transparent pass.
    key:         u64     // Sort key of the source, without its index.
}

// An environment the renderer baked, kept for when it is asked for again.
internal struct CachedEnvironment
{
    key:         u64
    environment: maybe *Environment
}

// What a [[Prism.Renderer]] cooks, and where it keeps what it cooked (std.prism.024).
//
// The renderer cooks the images without levels into textures of levels, the streamed primitives
// into levels of detail, and the environments and the BRDF table it bakes. Each result lives in
// the tiers of a [[Prism.Cook.Cache]] under a key that hashes the content of its sources: a local
// directory first, then, when `shared` is given, a directory that several machines share, such as
// a network share, where a result one machine published is found by the others. A shared tier
// that does not answer within `sharedTimeout` milliseconds is left alone for a while: the
// renderer cooks instead of waiting.
struct CookOptions
{
    public
    {
        enabled:           bool                   = true           // Whether anything is cooked, or read cooked, at all.
        directory:         string                 = ""             // Local tier; empty for `cache` under Prism's default cache root. Tests use no implicit local tier.
        shared:            string                 = ""             // Shared tier, searched after the local one; empty for none.
        sharedAccess:      Cook.TierAccess        = .ReadWrite     // Whether the shared tier is read, written, or both.
        sharedCompression: Cook.SharedCompression = .None          // Format of packs published to the shared tier.
        adaptiveLocal:     bool     // Reclaims confirmed shared copies and compacts cold local packs under disk pressure.
        copyShared:        bool                   = true           // Whether a result found in the shared tier is copied to the local one, or read where it lies.
        cookMemoryBudget:  u64                    = Cook.DefaultMemoryBudget     // Estimated CPU workspace for cooks and streamed decodes. Concurrent work shares the smallest active configured budget.
        localBudget:       u64                    = 0              // Optional ceiling in bytes for packs and manifests. Zero uses the free-space policy alone.
        sharedTimeout:     u32                    = 2000           // Milliseconds a shared operation may wait without progress.
        racyWindow:        u32                    = 2000           // Milliseconds after its last change during which a file is hashed again at each run: file systems, network ones above all, keep coarse modification times.
        onDemand:          bool                   = true           // Whether a result found in no tier is cooked; otherwise the source is used as it is.
        textures:          bool                   = true           // Whether images without levels are cooked into textures of levels.
        meshes:            bool                   = true           // Whether streamed primitives are cooked into levels of detail.
        environments:      bool                   = true           // Whether baked environments and the BRDF table are kept.

        // Opts into the experimental Vulkan BC7 mode 6 encoder for new texture base levels.
        // Existing CPU packs take priority. Unavailable or failed Vulkan work uses the CPU encoder.
        vulkanBc7: bool

        // Stores cluster pages with 16-bit indices in uncompressed chunks.
        // Changes the recipe of paged meshes so both storage layouts can coexist.
        rawMeshPages: bool

        localFreeSpaceReserve: u64 = Cook.DefaultLocalFreeSpaceReserve     // Minimum free bytes to leave on the local cache volume. Zero reserves no space.
    }
}

// Selects the workload of a [[Prism.Renderer]] at creation.
enum RendererMode
{
    Standard      // General scene rendering with the configured preparation and cooking options.
    Thumbnail     // Single-frame studio previews with on-demand pipelines and no mesh or texture cooking.
}

// How a [[Prism.Renderer]] measures the time between its frames and bounds their work.
//
// A view can provide its own effect times through [[Prism.RenderViewTiming]].
enum FramePacing
{
    Automatic     // `Fixed` in a test run, started with the `swag.test` argument, `Clock` otherwise.
    Clock         // Time comes from the clock, and wall-clock limits cut the streaming work of a frame.

    // Every frame lasts `FramePacing.FrameSeconds` for exposure adaptation, fog wind and level
    // crossfades, dynamic resolution ignores the measured frame time, and only count and byte
    // limits bound the streaming work: what a frame does then depends on the frames before it,
    // never on the speed or the load of the machine.
    Fixed
}

impl FramePacing
{
    public const FrameSeconds = 1.0_f32 / 60     // Duration of a frame under `Fixed`.
}

// Settings of a [[Prism.Renderer]], fixed when it is created.
struct RendererOptions
{
    public
    {
        cook: CookOptions     // What the renderer cooks, and where it keeps it.

        // The level the renderer's [[Prism.Renderer.settings]] start from ([[Prism.RenderSettings.setQuality]]).
        // A thumbnail renderer always starts from `Reference`. Tests that compare frames ask for
        // `Reference` too: its frames depend on the scene and the camera alone.
        quality: RenderQuality = .High

        // Builds material shaders and graphics pipelines off the render thread on Gpu.Vulkan.
        //
        // A device with [[Gpu.IPipelineAdoption]] can also prepare optional effects in the background.
        //
        // With Vulkan shader fallbacks, a shared neutral pipeline keeps resident geometry
        // visible while its specialized material cooks. Without them, pending draws wait.
        deferMaterialPipelines: bool

        // Starts preparing common fixed pipelines when the renderer is created.
        //
        // A device that offers [[Gpu.IPipelinePreparation]] can prepare them for the first frame.
        preparePipelines: bool = true

        // Starts file-backed geometry and image streaming for each uploaded scene.
        //
        // Set to false when the engine selects the resources of active world cells with
        // [[Prism.Renderer.setMeshStreamingActive]] and [[Prism.Renderer.setImageStreamingActive]].
        streamOnUpload: bool = true

        // Selects the setup and initial render settings. Thumbnail mode disables pipeline
        // preparation, deferred material pipelines, and mesh and texture cooking.
        mode: RendererMode = .Standard

        // Selects whether frames follow the clock or advance by fixed steps.
        pacing: FramePacing

        // Side of the split-sum BRDF table in texels, and GGX samples integrated per texel; zero
        // keeps the defaults of [[Prism.EnvironmentBakerOptions]], or on [[Prism.CpuDevice]], which
        // integrates the table slowly, 64 texels and 128 samples.
        brdfTableSize:    u32
        brdfTableSamples: u32
    }
}

// What the renderer keeps of [[Prism.CookOptions]] once its cache is open.
internal struct CookChoices
{
    textures:     bool
    meshes:       bool
    onDemand:     bool
    vulkanBc7:    bool
    rawMeshPages: bool
}

// The stages of a forward permutation, empty for the opaque materials of the transparent pass, which nothing draws.
internal struct ShaderTexts
{
    vertex:   String
    fragment: String
    task:     String     // Task stage of a mesh permutation.
    mesh:     String     // Mesh stage of a mesh permutation, instead of `vertex`.
}

// What the preparation of a view hands to the job that draws its passes.
internal struct ViewPreparation
{
    drawPages: bool     // Material stages for this view look up paged draw records.
    frame:           Shading.FrameConstants     // The frame's record, completed by the traced scene's job.
    lightingBounds:  Bounds         // What the probes and the shadows enclose.
    lightView:       LightView      // The camera as the light grid sees it.
    lightsJob:       ProfileJob     // The profile mark of the light jobs.
    mipBias:         f32
    shadowViews:     u64     // Shadow views planned for the frame.
    streamingMeshes: bool
    opaqueSunOnly:   bool     // One directional light and no virtual shadow maps.
    retainShadows:   bool     // Whether the frame's shadow views stay valid for the next frame.
    emissive:        bool
    traces:          bool
    reflects:        bool
    tracesShadow:    bool     // Whether the brightest directional light's shadow is traced in place of its shadow map.
    fogShadows:      bool     // Whether the volumetric fog reads the shadow maps of the frame.
}

// The passes of the view being drawn, and their recorders in declaration order. The renderer keeps
// them so that the jobs that record the passes may run after the declarations return.
internal struct ViewPasses
{
    using storage: ViewPassStorage
    using state:   ViewPassState
}

// Arrays grow with the number of passes. Their capacity can be reused by the next view.
internal struct ViewPassStorage
{
    recorders:     Array!{IRenderPass}
    particleKeys:  Array!{u64}
    paneKeys:      Array!{u64}
    blendKeys:     Array!{u64}
    shadowPasses:  Array!{ShadowPass}
    shadowRows:    Array!{ShadowRowPass}
    filterPasses:  Array!{ShadowFilterPass}
    filterTargets: Array!{GraphResource}
    markDraws:     Array!{MarkDraw}
    waterPasses:   Array!{WaterPass}
}

internal impl ViewPassStorage
{
    mtd clear()
    {
        .recorders.clear()
        .particleKeys.clear()
        .paneKeys.clear()
        .blendKeys.clear()
        .shadowPasses.clear()
        .shadowRows.clear()
        .filterPasses.clear()
        .filterTargets.clear()
        .markDraws.clear()
        .waterPasses.clear()
    }
}

internal struct ViewPassState
{
    simulationTick:       SimulationTick
    frameRequest:         u64
    pickingPass:          PickingPass
    marksPass:            MarksPass
    palettePass:          JointPalettePass
    clusterPass:          LightClusterPass
    depthPass:            DepthPrepass
    gbufferPass:          GBufferPass
    secondDepthPass:      DepthPrepass     // The second phase of occlusion culling, with `depthPass`,
    secondGBufferPass:    GBufferPass      // or with `gbufferPass` ([[GpuCulling]]).
    forwardPass:          ForwardPass
    visibilityPass:       VisibilityPass
    secondVisibilityPass: VisibilityPass     // The second phase of occlusion culling, with `visibilityPass`.
    visibilityRaster:     VisibilityRasterPasses
    visibilityClassify:   VisibilityClassifyPass
    overlayContext:       OverlayContext
    copyPass:             TransmissionCopyPass
    waterCapture:         WaterCapturePass
    waterCaustics:        WaterCausticPass
    waterMedium:          WaterMediumPass
    waterlineMask:        WaterlineMaskPass
    transparentPass:      TransparentPass
    behindGlass:          TransparentPass
    overlappingBack:      TransparentPass
    overlappingFront:     TransparentPass
    betweenPanes:         TransparentPass
    rearPane:             TransparentPass
    rearCopyPass:         TransmissionCopyPass
    paneDepthPass:        TransmissionDepthPass
    rearDepthPass:        TransmissionDepthPass
    gpuParticleDraw:      GpuParticleDrawPass
    particlePaneTiles:    ParticlePaneTilesPass
    particlePaneMasks:    ParticlePaneMaskPass
    alphaClearPasses:     [6] AlphaClearPass
    alphaResolvePasses:   [6] AlphaResolvePass
    blendOcclusion:       TransparentVisibilityPass
    blendOcclusionFilter: ScreenDispatch
    glassReflections:     GlassReflectionPass
    glassHistory:         ScreenDispatch
    glassSpatial:         ScreenDispatch
    glassRefraction:      GlassRefractionPass
    outputPass:           ToneMapPass
    depthFeedback:        StreamingDepthPass
    depthReadback:        StreamingDepthPass
    virtualTextureReadback: Streaming.VirtualTextureFeedbackCopy
    virtualMarks:         VirtualPagePass
    virtualAllocation:    VirtualPagePass
    virtualCopy:          VirtualPagePass
    virtualSave:          VirtualPagePass     // Copies the still casters of the full slots to the static pool.
    virtualLoad:          VirtualPagePass     // Starts the moving slots from the static depths of their pages.
    virtualReadback:      VirtualPagePass
    virtualFilterCopies:  [2] VirtualPagePass
    movingPages:          ShadowPagesPass     // The moving casters of every page slot of the virtual shadow maps.
}

// The jobs that upload what the passes of a view read besides its draws.
internal struct ViewUploads
{
    uploads: Threading.TaskNode     // The deformation and the material table.
    places:  Threading.TaskNode     // The instances and lights of the traced scene, on the CPU.
    trace:   Threading.TaskNode     // The traced scene of the frame, the job the passes wait for.
}

// A view of several drawn in turn whose state the renderer holds while the jobs of its draw run
// ([[Prism.Renderer.enterView]]).
internal struct EnteredView
{
    state:    maybe *RenderViewState     // Where the view's state goes back; null when no view is held.
    request:  maybe *const RenderView
    fogClock: Time.Stopwatch             // Clock before the pending draw advances it.
    fogDrift: Vector3                    // Simulation displacement of the last submitted draw.
}

// The state shared by the jobs of a multi-view batch until its cleanup runs.
internal struct ViewBatch
{
    owner:     Threading.TaskNode
    settings:  RenderSettings
    features:  DeviceFeatures
    bounds:    Bounds
    submitted: u64
    scheduled: bool
}

// Where the jobs of a stage of a frame go: into a graph the caller runs, or spawned by a running
// job of the frame's graph, so that the stage needs no graph of its own.
internal struct FrameJobs
{
    graph:    *Threading.TaskGraph
    parent:   Threading.TaskJob        // The job that spawns the stage; names nothing for a graph of its own.
    executor: maybe *Swag.Executor     // The device thread, for spawned device jobs.
    workers:  u32                      // The host worker allowance, or zero to size work for the whole pool.
}

internal impl FrameJobs
{
    // Adds a job that any worker of the pool may run.
    mtd const pool(body: func||(Threading.TaskJob) fail)->Threading.TaskNode
        where ends any TaskGraph
            => .parent.current().isValid() ? .parent.spawn(body) : .graph.add(body)

    // Adds small CPU work to the caller when it is participating in this stage.
    mtd const caller(body: func||(Threading.TaskJob) fail)->Threading.TaskNode
        where ends any TaskGraph
    {
        if not .parent.current().isValid()
        {
            return .graph.addCaller(body)
        }

        return .executor ? .parent.spawn(body) : .parent.spawnCaller(body)
    }

    // Adds a job that uses the device, which runs on the device thread: the executor the renderer
    // was given, or the thread that runs the graph.
    mtd const device(body: func||(Threading.TaskJob) fail)->Threading.TaskNode
        where ends any TaskGraph
    {
        let spawned = .parent.current().isValid()
        if let executor = .executor
        {
            let node = spawned ? .parent.spawn(body) : .graph.add(body)
            .graph.pin(node, executor)
            return node
        }

        return spawned ? .parent.spawnCaller(body) : .graph.addCaller(body)
    }

    // Makes `after` start once `before` has completed.
    mtd const precede(before, after: Threading.TaskNode)
        where ends any TaskGraphNode => .graph.precede(before, after)
}

// The jobs that prepare the draws, the light grid and the shadow views of a view.
internal struct PreparationJobs
{
    first: [2] Threading.TaskNode     // The jobs that start it: the camera draws, then the light grid when the view is lit.
    draws: Threading.TaskNode         // The preparation of the camera draws.
    lists: Threading.TaskNode         // The last job that adds draws: the shadow casters, or the camera draws.
    sort:  Threading.TaskNode
    tracedShadowPlan: Threading.TaskNode     // The shadow plan, when it needs the traced scene's readiness.
}

// One frame of the renderer's own view: the graph of its jobs and what they share, kept until
// the frame is submitted, so that the next frame may prepare in the other slot meanwhile.
#[Swag.NoCopy]
internal struct FrameSlot
{
    jobs:        Threading.TaskGraph
    request:     RenderView
    overlays:    Array!{IRenderOverlay}     // The overlays of `request`, held by the slot.
    camera:      CameraFrame
    features:    DeviceFeatures
    bounds:      Bounds
    culled:      Array!{DrawItem}         // The camera draws culling keeps, until the frame's preparation takes them.
    completed:   maybe func||(maybe any)  // Receives the typed frame error, or null on success.
    pending:     bool                     // Whether the graph started and was not joined since.
    streamingIdle: Swag.AtomicFlag        // Raised at a frame boundary where no streaming work owns the bindings.
    meshBudgetSample: u64                // Budget when the frame began drawing.
    residentMeshSample: Swag.AtomicValue!{u64} // Publishes the budget and residency together; max means unavailable.
    early:       bool                     // Whether the preparation runs beside the passes of the frame before.
    table:       u32                      // The renderer's draw table the frame writes: another than the frame before's when early.
    dropShadows: bool                     // Whether the frame draws the shadows it would retain again.
    declared:    Swag.AtomicFlag          // Raised once the frame's passes are declared and its lists held.
    seeds:       ClusterSeedSet           // The seeds the frame decided once it drew, or read when the frame before had not ([[Prism.Renderer.refreshClusterSeeds]]).

    // The draw lists of the frame while its passes record ([[Prism.Renderer.holdDraws]]).
    items:           Array!{DrawItem}
    pipelines:       Array!{DrawPipelines}
    casterDraws:     Array!{CasterDraw}
    keys:            Array!{u64}
    opaqueRuns:  Array!{u32}          // Starts of the opaque runs while the passes record.
    transparentKeys: Array!{u64}
    shadowKeys:      Array!{Array!{u64}}     // The casters, the thin casters and the moving casters of each shadow view.
}
