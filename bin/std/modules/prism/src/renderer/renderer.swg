#global public

using Core, Core.Math, Assets

private var g_ViewGeneration: u64 = 1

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
    occluder:    OccluderSurface     // A small part of the actual opaque geometry.
    pipelines:   [PipelineSlots] u32     // Pipeline cache index by pass, mirroring and deformation, once resolved.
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

// Pipelines a primitive resolves: one per shading pass, mirroring and deformation.
private const PipelineSlots = 4 * (cast(u32, ShadingPass.VisibilityResolve) + 1)

// What the passes read for one material.
private struct GpuMaterial
{
    maps:         [TextureSlotCount] MaterialMap     // Table entries of each slot's texture and sampler.
    key:          u64      // Shader key bits of the material.
    viewTextures: u64      // Texture slot bits overridden by the current view.
    transparent:  bool     // Whether it is drawn by the transparent pass.
    filtersLight: bool     // Whether the shadow filter draws this material.
}

// Pipelines of one kept draw, as pipeline cache indices, and the level of detail it draws.
internal struct DrawPipelines
{
    depth:        u32     // In the depth prepass for opaque and masked draws, in a shadow view for casters.
    shading:      u32     // In the pass that shades it.
    gbuffer:      u32     // In the G-buffer pass for opaque and masked draws, when the frame has one.
    level:        u32     // Entry of `Renderer.meshLevels` it draws, `NoLevel` for the buffers of its primitive.
    fade:         f32     // Its share of a crossfade between two levels, as `ForwardConstants.levelFade` takes it.
    casterOffset: f32     // How far a caster moves away from the light, as `ForwardConstants.casterOffset` takes it.
    picking:      u32 = PipelineCache.Missing     // In the optional editor pass.
    visibility:   u32 = PipelineCache.Missing     // In the visibility buffer, for opaque and masked draws, when the frame has one.
    resolve:      u32 = PipelineCache.Missing     // In the resolve of the visibility buffer that shades it, instead of the forward pass.
    software:     bool                            // Rasterized in software with the small triangles of the visibility buffer, out of the visibility pass ([[VisibilityRaster]]).
    meshDepth:    u32 = PipelineCache.Missing     // In `Renderer.meshPipelines`, in the depth prepass, for a cluster drawn through the mesh stages.
    meshShading:  u32 = PipelineCache.Missing     // In `Renderer.meshPipelines`, in the opaque forward pass, with `meshDepth`.
}

// The second draw of a draw in a crossfade, added once the camera's draws are compacted.
private struct FadeDraw
{
    source: u32     // Index of the draw it doubles in `Renderer.drawItems`.
    level:  u32     // Entry of `Renderer.meshLevels` it draws: the incoming level.
    fade:   f32     // Share of the pixels it draws.
    key:    u64     // Sort key of the source, without its index.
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
// the tiers of a [[Assets.Cook.Cache]] under a key that hashes the content of its sources: a local
// directory first, then, when `shared` is given, a directory that several machines share, such as
// a network share, where a result one machine published is found by the others. A shared tier
// that does not answer within `sharedTimeout` milliseconds is left alone for a while: the
// renderer cooks instead of waiting.
struct CookOptions
{
    public
    {
        enabled:       bool   = true                       // Whether anything is cooked, or read cooked, at all.
        directory:     string = ""                         // Local tier; empty for `cache` under Prism's default cache root. Tests use no implicit local tier.
        shared:        string = ""                         // Shared tier, searched after the local one; empty for none.
        sharedAccess:  Cook.TierAccess = .ReadWrite        // Whether the shared tier is read, written, or both.
        copyShared:    bool   = true                       // Whether a result found in the shared tier is copied to the local one, or read where it lies.
        localBudget:   u64    = 4 * 1024 * 1024 * 1024     // Bytes the local tier keeps; the results used least recently are deleted beyond. Zero for no bound.
        sharedTimeout: u32    = 2000                       // Milliseconds a lookup waits for the shared tier.
        racyWindow:    u32    = 2000                       // Milliseconds after its last change during which a file is hashed again at each run: file systems, network ones above all, keep coarse modification times.
        onDemand:      bool   = true                       // Whether a result found in no tier is cooked; otherwise the source is used as it is.
        textures:      bool   = true                       // Whether images without levels are cooked into textures of levels.
        meshes:        bool   = true                       // Whether streamed primitives are cooked into levels of detail.
        environments:  bool   = true                       // Whether baked environments and the BRDF table are kept.

        // Opts into the experimental Vulkan BC7 mode 6 encoder for new texture base levels.
        // Existing CPU packs take priority. Unavailable or failed Vulkan work uses the CPU encoder.
        vulkanBc7: bool
    }
}

// Selects the workload of a [[Prism.Renderer]] at creation.
enum RendererMode
{
    Standard      // General scene rendering with the configured preparation and cooking options.
    Thumbnail     // Single-frame studio previews with on-demand pipelines and no mesh or texture cooking.
}

// Settings of a [[Prism.Renderer]], fixed when it is created.
struct RendererOptions
{
    public
    {
        cook: CookOptions     // What the renderer cooks, and where it keeps it.
        // Builds material shaders and graphics pipelines off the render thread on Vulkan.
        //
        // While a material's pipelines are pending, frames omit its affected draws and continue.
        deferMaterialPipelines: bool

        // Builds the pipelines of every fixed pass on the shared task pool of a Vulkan device as
        // soon as the renderer is created, so that the first frame of a scene compiles none of
        // them ([[Prism.VulkanDevice.preparePipeline]]).
        preparePipelines: bool = true

        // Starts file-backed geometry and image streaming for each uploaded scene.
        //
        // Set to false when the engine selects the resources of active world cells with
        // [[Prism.Renderer.setMeshStreamingActive]] and [[Prism.Renderer.setImageStreamingActive]].
        streamOnUpload: bool = true

        // Selects the setup and initial render settings. Thumbnail mode disables pipeline
        // preparation, deferred material pipelines, and mesh and texture cooking.
        mode: RendererMode = .Standard
    }
}

// What the renderer keeps of [[Prism.CookOptions]] once its cache is open.
private struct CookChoices
{
    textures:  bool
    meshes:    bool
    onDemand:  bool
    vulkanBc7: bool
}

// The two stages of a forward permutation.
private struct ShaderTexts
{
    vertex:   String
    fragment: String
    task:     String     // Task stage of a mesh permutation.
    mesh:     String     // Mesh stage of a mesh permutation, instead of `vertex`.
}

// What the preparation of a view hands to the job that draws its passes.
internal struct ViewPreparation
{
    frame:           FrameRecord     // The frame's record, completed by the traced scene's job.
    lightingBounds:  Bounds          // What the probes and the shadows enclose.
    lightView:       LightView       // The camera as the light grid sees it.
    lightsJob:       ProfileJob      // The profile mark of the light jobs.
    mipBias:         f32
    shadowViews:     u64     // Shadow views planned for the frame.
    streamingMeshes: bool
    retainShadows:   bool    // Whether the frame's shadow views stay valid for the next frame.
    emissive:        bool
    traces:          bool
    reflects:        bool
    tracesShadow:    bool    // Whether the brightest directional light's shadow is traced in place of its shadow map.
    fogShadows:      bool    // Whether the volumetric fog reads the shadow maps of the frame.
}

// The passes of the view being drawn, and their recorders in declaration order. The renderer keeps
// them so that the jobs that record the passes may run after the declarations return.
internal struct ViewPasses
{
    recorders:            Array!{IRenderPass}
    pickingPass:          PickingPass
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
    transparentPass:      TransparentPass
    behindGlass:          TransparentPass
    overlappingBack:      TransparentPass
    overlappingFront:     TransparentPass
    betweenPanes:         TransparentPass
    rearPane:             TransparentPass
    rearCopyPass:         TransmissionCopyPass
    paneDepthPass:        TransmissionDepthPass
    rearDepthPass:        TransmissionDepthPass
    alphaClearPasses:     [6] AlphaClearPass
    alphaResolvePasses:   [6] AlphaResolvePass
    paneKeys:             Array!{u64}
    blendKeys:            Array!{u64}
    blendOcclusion:       TransparentVisibilityPass
    blendOcclusionFilter: ScreenDispatch
    glassReflections:     GlassReflectionPass
    glassHistory:         ScreenDispatch
    glassSpatial:         ScreenDispatch
    glassRefraction:      GlassRefractionPass
    outputPass:           ToneMapPass
    depthFeedback:        StreamingDepthPass
    depthReadback:        StreamingDepthPass
    shadowPasses:         Array!{ShadowPass}
    filterPasses:         Array!{ShadowFilterPass}
    filterTargets:        Array!{GraphResource}
}

// The jobs that upload what the passes of a view read besides its draws.
private struct ViewUploads
{
    uploads: Threading.TaskNode     // The deformation and the material table.
    places:  Threading.TaskNode     // The instances and lights of the traced scene, on the CPU.
    trace:   Threading.TaskNode     // The traced scene of the frame, the job the passes wait for.
}

// A view of several drawn in turn whose state the renderer holds while the jobs of its draw run
// ([[Prism.Renderer.enterView]]).
private struct EnteredView
{
    state:   maybe *RenderViewState     // Where the view's state goes back; null when no view is held.
    request: maybe *const RenderView
    bound:   u64                        // Textures of `request` bound to materials.
}

// Where the jobs of a stage of a frame go: into a graph the caller runs, or spawned by a running
// job of the frame's graph, so that the stage needs no graph of its own.
private struct FrameJobs
{
    graph:    *Threading.TaskGraph
    parent:   Threading.TaskJob          // The job that spawns the stage; names nothing for a graph of its own.
    executor: maybe *Swag.Executor       // The device thread, for spawned device jobs.
}

private impl FrameJobs
{
    // Adds a job that any worker of the pool may run.
    mtd const pool(body: func||(Threading.TaskJob) fail)->Threading.TaskNode
        => .parent.current().isValid() ? .parent.spawn(body) : .graph.add(body)

    // Adds a job that uses the device, which runs on the device thread: the executor the renderer
    // was given, or the thread that runs the graph.
    mtd const device(body: func||(Threading.TaskJob) fail)->Threading.TaskNode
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
    mtd const precede(before, after: Threading.TaskNode) => .graph.precede(before, after)
}

// The jobs that prepare the draws, the light grid and the shadow views of a view.
private struct PreparationJobs
{
    first: [2] Threading.TaskNode     // The jobs that start it: the camera draws, then the light grid when the view is lit.
    draws: Threading.TaskNode         // The preparation of the camera draws.
    lists: Threading.TaskNode         // The last job that adds draws: the shadow casters, or the camera draws.
    sort:  Threading.TaskNode
}

// One frame of the renderer's own view: the graph of its jobs and what they share, kept until
// the frame is submitted, so that the next frame may prepare in the other slot meanwhile.
#[Swag.NoCopy]
internal struct FrameSlot
{
    jobs:      Threading.TaskGraph
    request:   RenderView
    overlays:  Array!{IRenderOverlay}     // The overlays of `request`, held by the slot.
    camera:    CameraFrame
    features:  DeviceFeatures
    bounds:    Bounds
    culled:    Array!{DrawItem}         // The camera draws culling keeps, until the frame's preparation takes them.
    completed: maybe func||(string)     // Told once the frame is submitted, with why it failed.
    pending:   bool                     // Whether the graph started and was not joined since.
    early:     bool                     // Whether the preparation runs beside the passes of the frame before.
    table:     u32                      // The renderer's draw table the frame writes: another than the frame before's when early.
    dropShadows: bool                   // Whether the frame draws the shadows it would retain again.
    declared:  Swag.AtomicFlag          // Raised once the frame's passes are declared and its lists held.

    // The draw lists of the frame while its passes record ([[Prism.Renderer.holdDraws]]).
    items:           Array!{DrawItem}
    pipelines:       Array!{DrawPipelines}
    keys:            Array!{u64}
    transparentKeys: Array!{u64}
    shadowKeys:      Array!{Array!{u64}}     // The casters and the thin casters of each shadow view.
}

// Draws a [[Prism.RenderWorld]] through an [[Prism.IDevice]], with physically based shading.
//
// The renderer borrows the device, which must outlive it. [[Prism.Renderer.upload]] copies the
// geometry, images, samplers and materials of a scene to the GPU; [[Prism.Renderer.render]] then
// draws a render world extracted from that same scene, from a camera into a target, as many
// times as needed.
//
// Shading follows the Khronos glTF Sample Viewer: the metallic-roughness model and every material
// extension the importer reads (clearcoat, specular, index of refraction, sheen, iridescence,
// anisotropy, transmission, volume, diffuse transmission, dispersion, emissive strength, unlit),
// each texture with its coordinate set, `KHR_texture_transform` and glTF sampler, vertex colors,
// the three alpha modes, and double-sided lighting. Surfaces are lit by an environment
// prefiltered for image-based lighting: [[Prism.Renderer.setEnvironment]] bakes one from an HDR
// image, and the first frame that has none bakes a neutral studio ([[Prism.Environment.studioImage]]).
// Baked environments, cooked textures and the levels of detail of streamed primitives are kept in
// a cook cache ([[Prism.CookOptions]]), so that a later run, or another machine sharing the
// cache, reads them back instead of computing them again.
// On a device with storage buffers, the world's punctual lights are assigned to clusters of the
// view by a [[Prism.LightGrid]] and shaded with their shadows ([[Prism.ShadowSettings]]); a world
// with lights is lit by them instead of the headlight.
//
// Each material compiles only the shader code it uses: a shader key gathers its textures,
// features and alpha mode, its primitive's vertex streams and the pass, and the renderer keeps
// one pipeline per key in a cache, filled for a scene's materials at upload.
//
// A frame culls the instances of the world against the view frustum, splits the kept draws into
// opaque and transparent ones, sorts the opaque draws by pipeline and primitive, so that a pass
// draws the instances of one primitive in one instanced call, and the transparent ones back to
// front, then runs a graph of passes: one per shadow view, drawing the
// opaque and masked casters culled against it into the shadow atlas, a G-buffer where screen-space
// lighting or contact shadows are supported, the depth prepass when needed, the screen-space
// lighting and contact-shadow passes, the forward pass that shades the opaque draws (and draws the
// environment behind them when asked), scene overlays, a copy of the opaque scene for transmission,
// the transparent pass, bloom and metered exposure when [[Prism.RenderSettings]] asks for them,
// and the output pass
// that tone maps the linear, pre-exposed scene color with [[Prism.RenderSettings.toneMapper]],
// encodes it as sRGB and composites it over the background. Screen overlays draw over the result.
//
// The scene passes run at a render size that may be below the target's
// ([[Prism.ResolutionSettings]]), and may change from frame to frame
// ([[Prism.Renderer.setRenderScale]], [[Prism.DynamicResolution]]): an upscaler then brings the
// lit frame to the target's size, and a sharpening pass draws it into the output color. Output
// overlays draw there, and post-processing, the output pass and the screen overlays work at the
// target's size.
//
// Every frame is measured by the renderer's [[Prism.FrameProfiler]]: each job above, the
// recording of each pass and the submission on the CPU, each pass on the GPU, and
// [[Prism.Renderer.frameStats]] reports the last frame whose GPU results came back.
#[Swag.NoCopy, Swag.ReflectPublic]
struct Renderer
{
    public settings: RenderSettings     // Lighting, exposure, tone mapping and anti-aliasing of following frames.

    using viewState:     RenderViewState
    frameJobs:           Threading.TaskGraph     // The frame of several views drawn in turn.
    enteredView:         EnteredView             // The view of that frame whose state the renderer holds.
    frameSlots:          [2] FrameSlot           // The frames of the renderer's own view: the last one and the one before.
    frameSlot:           u32                     // Slot of the last frame.
    lastMeasure:         FrameMeasure            // The frame the profiler published last, once the last frame joined.
    dropRetainedShadows: bool                    // Whether the next frame draws the shadows it would retain again.
    deviceThread:        maybe *Swag.Executor    // Runs the device jobs of a frame; null for the thread that renders.
    viewPreparation:     ViewPreparation         // What the preparation of the view being drawn hands to its passes.
    viewPasses:          maybe *ViewPasses       // The passes of the view being drawn, once a view was.
    recordedDraws:       FrameDraws              // The draws the passes of that view record, until the next view declares its own.
    cameraFrames:        Array!{CameraFrame}
    graph:               RenderGraph     // Shared transient resources and pass recording.
    views:               Array!{RenderViewSlot}
    activeView:          RenderViewHandle
    sharedViewFrame:     bool     // A batch without overlays takes one slot in the frame ring.
    compositionPipeline: PipelineHandle
    targetTextures:      [..] const ViewTexture = []     // Material overrides of the current view.
    viewOutputs:         HashTable!{u32, u64}
    viewHandles:         HashSet!{u32}
    viewSlots:           HashSet!{u64}
    viewDescriptors:     HashTable!{u32, Descriptor}     // One descriptor per sampled target for the batch.
    batchOverlays:       Array!{IRenderOverlay}

    device:                              IDevice
    pipelines:                           PipelineCache
    meshPipelines:                       PipelineCache               // Mesh-stage permutations of `pipelines`, under the same keys ([[MeshClusterTable]]).
    toneMapPipeline:                     PipelineHandle
    resolvePipeline:                     PipelineHandle     // Tone-mapped resolve of the multisampled scene color.
    backgroundPipeline:                  PipelineHandle
    transparentVisibilityPipeline:       PipelineHandle
    transparentVisibilityFilterPipeline: PipelineHandle
    glassReflectionPipeline:             PipelineHandle
    glassHistoryPipeline:                PipelineHandle
    glassSpatialPipeline:                PipelineHandle
    glassReflectionLights:               GlassReflectionLights
    glassRefractionPipeline:             PipelineHandle
    alphaClearPipeline:                  PipelineHandle
    alphaResolvePipeline:                PipelineHandle
    copyPipeline:                        PipelineHandle
    downsamplePipeline:                  PipelineHandle     // Builds the levels of the transmission copy; none without storage textures.
    transmissionRefreshPipeline:         PipelineHandle
    defaultSampler:                      SamplerHandle     // Trilinear and repeating, for textures without a glTF sampler.
    clampSampler:                        SamplerHandle     // Trilinear and clamped, for the transmission copy.
    clampEntry:                          Descriptor        // Sampler table entry of `clampSampler`, for the full-screen passes and thin shadow maps.
    baker:                               EnvironmentBaker
    environment:                         maybe *Environment     // Environment of following frames, one of `environments`; the studio when the first frame finds none.
    environments:                        Array!{CachedEnvironment}
    frameEnvironment:                    maybe *Environment         // Panorama or solar sky selected for the current frame.
    primitives:                          Array!{GpuPrimitive}       // Every primitive, mesh by mesh.
    meshFirst:                           Array!{u32}                // First primitive of each mesh in `primitives`, then their count.
    materials:                           Array!{GpuMaterial}        // Each scene material, then the default material.
    materialTable:                       Array!{MaterialRecord}     // Shader parameters of each material, indexed like `materials`.
    samplers:                            Array!{SamplerHandle}      // Device sampler of each scene sampler.
    colorTextures:                       Array!{TextureHandle}      // sRGB copy of each scene image a material reads as a color.
    dataTextures:                        Array!{TextureHandle}      // Linear copy of each scene image a material reads as data.
    samplerEntries:                      Array!{Descriptor}         // Sampler table entry of each of `samplers`.
    colorEntries:                        Array!{Descriptor}         // Texture table entry of each of `colorTextures`.
    dataEntries:                         Array!{Descriptor}         // Texture table entry of each of `dataTextures`.
    imagePlaceholders:                   [4] ImageReplacement       // Shared neutral textures of file-backed images.
    packSources:                         Array!{*Streaming.Pack.Source}
    packFiles:                           maybe *Streaming.FileSource
    defaultMaterial:                     u32
    streamingProxyBound:                 f32  = -1
    probeSceneBounds:                    Bounds
    probeRayQueries:                     bool
    defaultEntry:                        Descriptor                  // Sampler table entry of `defaultSampler`.
    materialBuffers:                     [2] ElementArray            // `materialTable` on the GPU, read by the forward shaders, by table slot.
    materialsDirty:                      [2] DirtyRecords            // Records of `materialTable` that each of `materialBuffers` does not hold yet.
    drawTables:                          [2] DrawTable               // The draw table of the last frame, and the one the frame before may read.
    drawTableSlot:                       u32                         // Which of `drawTables` and `materialBuffers` the last frame wrote.
    cullPrimitives:                      Array!{bool}                // Whether the instance culling pass draws each primitive ([[CullFilter]]).
    cullMeshes:                          Array!{bool}                // Whether it draws every primitive of each mesh.
    cullRevision:                        u64                         // Changes with the two lists above.
    cullInstancePrimitives:              u64                         // Most primitives the culling pass draws for one instance.
    instanceCullPipelines:               [2] PipelineHandle          // `renderer/visibility/shaders/instancecull.comp`: reset and culling, created by the first frame that culls on the GPU.
    occlusionPyramidPipeline:            PipelineHandle              // `renderer/visibility/shaders/hzb.comp` for the occlusion culling of instances, created by the first frame that occludes.
    visibilityFrame:                     bool                        // Whether the frame draws its opaque surfaces into the visibility buffer.
    meshFrame:                           bool                        // Whether the frame draws its opaque clusters through the mesh stages.
    visibilityDraws:                     ElementArray                // What the resolve reads of each draw of the frame, by position.
    visibilityBlocks:                    ElementArray                // The bucket of each block of identifiers past the CPU draws ([[VisibilityPass.LookupBlock]]).
    visibilityBlockWords:                Array!{u32}                 // Staging of `visibilityBlocks`.
    visibilityRecords:                   Array!{VisibilityDraw}      // Staging of `visibilityDraws`.
    clusterVisibility:                   Array!{VisibilityStorage}   // Storage entries of the buffers of each chunk of the page pool, once a resolve shaded its clusters.
    visibilityGroups:                    Array!{u32}                 // Pipelines of the resolve permutations of the frame.
    visibilityRaster:                    VisibilityRaster            // Software rasterization of the small triangles of the visibility buffer.
    visibilityTiles:                     VisibilityTiles             // Classification of the pixels of the visibility buffer by resolve permutation.
    multisample:                         bool                        // Whether the resolved pipelines of `primitives` assume several samples.
    deformation:                         DeformationResources        // Skinning and morphing data of the primitives and of the frame.
    frames:                              FrameRing                   // Frames the GPU may still run, whose slot the overlays index.
    overlayRecorders:                    Array!{OverlayRecorder}     // Recorders of the passes the overlays declared.
    overlayOutput:                       OverlayLatePasses           // Draws of the overlays into the output color, after the upscale.
    overlayScreen:                       OverlayLatePasses           // Draws of the overlays into the display, after the output pass.
    lighting:                            bool                        // Whether the device reads the light grid: frames shade punctual lights.
    lightGrid:                           LightGrid                   // Lights of the current frame, by cluster.
    retainShadowAtlas:                   bool                        // A View owns the world and invalidates the atlas whenever it poses it.
    punctualOnly:                        bool                        // The frame has only punctual lights and a black environment.
    pointLightsOnly:                     bool                        // The frame has only punctual point lights and does not draw shadow maps.
    thinShadows:                         bool                        // The uploaded scene includes casters that filter direct light.
    rayStructures:                       RayTracingScene             // Acceleration structures of `rayScene`, on devices with ray queries.
    postProcessing:                      bool                        // Whether the current frame runs `post`.
    rayScene:                            RayScene                    // The uploaded scene for the traced passes, on devices with compute.
    cookCache:                           maybe *Cook.Cache           // Where cooked results are kept; null when nothing is.
    internal activity:                   maybe *ViewActivityLog
    cooking:                             CookChoices             // What is cooked into `cookCache`.
    deferredPipelines:                   maybe *VulkanDevice     // Builds material permutations off the render thread.
    streamOnUpload:                      bool = true
    imageStreaming:                      maybe *ImageStreaming       // Images streamed from their files, created by the first upload that has one.
    imageUploadBudget:                   u64  = 64 * 1024 * 1024     // Bytes of streamed image levels a frame writes, beyond its first change.
    meshStreaming:                       maybe *MeshStreaming        // Primitives streamed from their files, created by the first upload that has one.
    streamUploads:                       Array!{StreamingUpload}
    streamTrim:                          bool     // Base uploads were refused by the device memory ceiling.
    streamVisible:                       Array!{DrawItem}     // Camera draws whose bounds the feedback did not occlude.
    streamDepth:                         PipelineHandle
    meshUploadBudget:                    u64  = 64 * 1024 * 1024       // Bytes of streamed geometry a frame writes, beyond its first primitive.
    imageMemoryBudget:                   u64  = 1024 * 1024 * 1024     // Bytes of GPU memory the streamed images hold.
    meshLevels:                          Array!{GpuMeshLevel}          // Levels of detail of the cooked primitives, a run per primitive.
    drawnRegions:                        u32
    meshPageDraws:                       Array!{DrawItem}
    meshPageDrawLevels:                  Array!{u32}
    meshClusterRefine:                   Array!{f32}
    meshClusterDraws:                    Array!{u32}
    meshClusterResident:                 Array!{f32}
    meshClusterDemand:                   Array!{u32}
    meshClusterKeys:                     Array!{u64}
    meshClusterUploads:                  Array!{u64}                  // Clusters read and admitted by the upload budget, by mesh then number.
    clusterPages:                        ClusterPagePool              // Geometry of the resident clusters of the cluster hierarchies (std.prism.012).
    clusterTables:                       ClusterCutTables             // Their hierarchies and residency, on the GPU.
    clusterResidencyDirty:               bool                         // A cluster came or went since the residency was last written.
    poolClusterPages:                    bool                         // Whether a frame of the scene cut on the GPU, so that the GPU keeps the residency.
    meshLevelBytes:                      u64                          // Bytes of the buffers of `meshLevels`.
    meshLevelError:                      f32  = 1                     // Screen pixels the error of a drawn level of detail may cover.
    meshShadowError:                     f32  = 1                     // Shadow texels the error of a caster's level of detail may cover.
    meshMemoryBudget:                    u64  = 512 * 1024 * 1024     // Bytes of GPU memory the streamed geometry holds.
    fadeDraws:                           Array!{FadeDraw}             // Second draws of the crossfades of the frame, kept between frames.
    casterOffsets:                       bool = true                  // Whether casters move away from the light by the error of their level; off only to measure what it prevents.
    lodEye:                              Vector3                      // Eye of the current frame, for the screen measures of its draws.
    lodPixels:                           f32                          // Pixels a unit of length covers at a distance of one in the current frame.

    // Draw lists of the current frame, kept between frames to allocate nothing in a steady state.
    drawPipelines:   Array!{DrawPipelines}     // Pipelines of each kept draw, indexed like `drawItems`.
    pickingTarget:   TargetHandle
    pickingSize:     {width: u32, height: u32}
    drawKeys:        Array!{u64}     // Opaque draws: pipeline, primitive, then index in `drawItems`.
    transparentKeys: Array!{u64}     // Transparent draws: distance, farthest first, then index.
    drawSortScratch, transparentSortScratch: Array!{u64}
    drawOccluders:   Array!{DrawOccluder}
}

impl Renderer
{
    private const VertexShader     = #include("shaders/forward.vert")
    private const FragmentShader   = #include("shaders/forward.frag")
    private const MaterialSource   = #include("shaders/material.glsl")
    private const PreludeSource    = #include("shaders/prelude.glsl")
    private const BrdfSource       = #include("../lighting/shaders/brdf.glsl")
    private const BackgroundVertex = #include("shaders/background.vert")
    private const BackgroundShader = #include("shaders/background.frag")
    private const CopyShader       = #include("shaders/copy.frag")
    private const DownsampleShader = #include("shaders/downsample.comp")
    private const TransmissionRefreshShader = #include("shaders/transmissionrefresh.comp")
    private const FullScreenShader = #include("shaders/fullscreen.vert")
    private const ToneMapShader    = #include("shaders/tonemap.frag")
    private const ResolveShader    = #include("shaders/sceneresolve.frag")
    private const ProbesSource     = #include("../lighting/shaders/probes.glsl")
    private const ProbesForward    = #include("../lighting/shaders/probesforward.glsl")
    private const ForwardOcclusion = #include("shaders/forwardocclusion.glsl")
    private const ForwardGlass     = #include("shaders/glassreflections.glsl")
    private const ComposeVertex    = #include("shaders/compose.vert")
    private const ComposeShader    = #include("shaders/compose.frag")
    private const VisibilitySource = #include("shaders/visibility.glsl")
    private const MeshClustersSource = #include("shaders/meshclusters.glsl")
    private const TaskShader         = #include("shaders/forward.task")
    private const MeshShader         = #include("shaders/forward.mesh")

    // Layout of an opaque draw sort key, from the most significant bit: the pipeline, the
    // material, then the index of the draw, which keeps the cull order within a material.
    internal const PipelineShift  = 50_u64
    internal const PipelineMask   = (1_u64 << 14) - 1
    internal const PrimitiveShift = 32_u64
    internal const PrimitiveMask  = (1_u64 << 18) - 1
    internal const DrawIndexMask  = (1_u64 << 32) - 1

    private const ParallelSortDraws = 8192_u64

    // Pipelines of a primitive before any is resolved.
    private const Unresolved: [PipelineSlots] u32 = [PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing,
                                          PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing, PipelineCache.Missing]

    // Settings of the default studio environment: its light is smooth, so a small cube and few
    // samples prefilter it without visible error, at a fraction of the Sample Viewer's cost.
    internal const StudioOptions = EnvironmentOptions{cubeSize: 128, specularSize: 128, specularLowestSize: 4, specularSamples: 128, sheenSize: 64, sheenSamples: 64}
    private const SolarOptions   = EnvironmentOptions{cubeSize: 32, specularSize: 32, specularLowestSize: 4, specularSamples: 32,
                                                      irradianceSize: 16, sheenSize: 16, sheenSamples: 16}

    // Creates a renderer on `device` and prepares its initial pipelines and environment BRDF table.
    //
    // [[Prism.RendererMode.Thumbnail]] starts with one sample per pixel, studio and headlight
    // illumination, and no solar sky, shadows or screen-space lighting. The caller chooses the
    // camera and target. The first frame uses the studio unless an environment is set with
    // [[Prism.Renderer.setEnvironment]] or the solar sky is enabled.
    func create(device: IDevice, options: RendererOptions = {})->Renderer fail
    {
        let thumbnail = options.mode == .Thumbnail

        // The fixed passes cook in parallel from now on: those below wait for their own stages,
        // and the first frame finds the others cooked.
        if device is VulkanDevice as vulkan where options.preparePipelines and not thumbnail
        {
            preparePipelines(vulkan)
        }

        // The renderer owns the cache once it exists; until then, a failure deletes it.
        let cookCache = openCookCache(options.cook)
        var owned     = false
        defer
        {
            if not owned and cookCache
            {
                Memory.delete(cookCache)
            }
        }

        let cooking = CookChoices{options.cook.textures and not thumbnail, options.cook.meshes and not thumbnail,
                                  options.cook.onDemand, options.cook.vulkanBc7 and not thumbnail}
        var result = Renderer{device: device,
                              baker: try EnvironmentBaker.create(device, {cache: options.cook.environments ? cookCache : null}),
                              cookCache: cookCache,
                              cooking: cooking,
                              streamOnUpload: options.streamOnUpload,
                              frames: FrameRing.create(2),
                              viewState: RenderViewState.create()}
        owned = true
        result.lighting = device.features().storageBuffers
        if thumbnail
        {
            result.settings.samples             = 1
            result.settings.solarSky.enabled    = false
            result.settings.shadows.enabled     = false
            result.settings.screenSpace.enabled = false
            result.settings.headlight           = 1
        }

        if device is VulkanDevice as vulkan where options.deferMaterialPipelines and not thumbnail
        {
            result.deferredPipelines = vulkan
        }

        result.toneMapPipeline = try device.createPipeline(toneMapDesc())
        result.resolvePipeline = try device.createPipeline(resolveDesc())
        result.copyPipeline    = try device.createPipeline(copyDesc())

        let features = device.features()
        if device is VulkanDevice as vulkan where vulkan.shaders().canCompile() and AlphaResources.supports(features, 1, 1)
        {
            try result.createAlphaPipelines()
        }

        // Without storage textures, the device's blits build the levels of the transmission copy.
        if features.compute and features.storageTextures and TextureFormat.Rgba16Float.supportsStorage()
        {
            result.downsamplePipeline = try device.createComputePipeline({shaders: {glslCompute: cast(string, DownsampleShader)},
                                                                          pushConstantBytes: cast(u32, #sizeof(DownsampleConstants))})
            result.transmissionRefreshPipeline = try device.createComputePipeline({shaders: {glslCompute: cast(string, TransmissionRefreshShader)},
                                                                                   pushConstantBytes: cast(u32, #sizeof(TransmissionRefreshConstants))})
        }

        let backgroundSource = backgroundShader()
        result.backgroundPipeline = try device.createPipeline(backgroundDesc(backgroundSource))

        result.defaultSampler = try device.createSampler({maxAnisotropy: 16})
        result.defaultEntry   = try device.createSamplerDescriptor(result.defaultSampler)
        result.clampSampler   = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge})
        result.clampEntry     = try device.createSamplerDescriptor(result.clampSampler)
        if result.lighting
        {
            try result.lightGrid.prepare(device)
        }

        result.release()
        return result
    }

    // Returns the fragment stage of the environment drawn behind the scene.
    private func backgroundShader()->String
    {
        var result = String.from("#version 450\n")
        result += cast(string, PreludeSource)
        result += Environment.glslSource()
        result += cast(string, #include("../lighting/shaders/sundisk.glsl"))
        result += cast(string, BackgroundShader)
        return result
    }

    // Returns the description of the output pass, which tone maps the scene color.
    private func toneMapDesc()->PipelineDesc
    {
        return {shaders: {cast(string, FullScreenShader), cast(string, ToneMapShader)},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(OutputConstants))}
    }

    // Returns the description of the tone-mapped resolve of the multisampled scene color.
    private func resolveDesc()->PipelineDesc
    {
        return {shaders: {cast(string, FullScreenShader), cast(string, ResolveShader)},
                cullMode: .None,
                depthTest: false,
                depthWrite: false,
                attachments: {color: .Rgba16Float, samples: 1, depth: false},
                pushConstantBytes: cast(u32, #sizeof(ResolveConstants))}
    }

    // Returns the description of the pass that copies the opaque scene for transmission.
    private func copyDesc()->PipelineDesc
    {
        return {shaders: {cast(string, FullScreenShader), cast(string, CopyShader)},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(CopyConstants))}
    }

    // Returns the description of the environment drawn behind the scene, of fragment stage
    // `fragment`.
    private func backgroundDesc(fragment: string)->PipelineDesc
    {
        return {shaders: {cast(string, BackgroundVertex), fragment},
                pushConstantBytes: cast(u32, #sizeof(ForwardConstants)),
                cullMode: .None,
                depthCompare: .LessEqual,
                depthWrite: false}
    }

    // Returns the description of the pass that composes views into a destination.
    private func compositionDesc()->PipelineDesc
    {
        return {shaders: {cast(string, ComposeVertex), cast(string, ComposeShader)},
                cullMode: .None, depthTest: false, depthWrite: false, pushConstantBytes: cast(u32, #sizeof(CompositionConstants))}
    }

    // Returns the description of the resolve of the exact alpha layers.
    private func alphaResolveDesc(vertex, fragment: string)->PipelineDesc
    {
        return {shaders: {vertex, fragment},
                cullMode: .None, depthTest: false, depthWrite: false, blend: .Alpha,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(AlphaResolveConstants))}
    }

    // Returns the stages of the exact alpha layers: the compute stage that clears them, then the
    // vertex and fragment stages of their resolve.
    private func alphaShaders()->{clear, resolveVertex, resolveFragment: String}
    {
        var header = String.from(AlphaShaderHeader)
        header += cast(string, AlphaLayerSource)
        var clear = header
        clear += cast(string, #include("shaders/alphaclear.comp"))
        var resolveVertex = String.from("#version 450\n")
        resolveVertex += AlphaResolveConstants.ShaderLayout
        resolveVertex += cast(string, #include("shaders/alpharesolve.vert"))
        var resolveFragment = #move header
        resolveFragment += AlphaResolveConstants.ShaderLayout
        resolveFragment += cast(string, #include("shaders/alpharesolve.frag"))
        return {#move clear, #move resolveVertex, #move resolveFragment}
    }

    // Starts building the pipelines of every fixed pass the device runs on its shared task pool,
    // whatever the settings of the frames select: the passes of the renderer, of its environment
    // baker, screen-space lighting, upscaling, post-processing, probe lighting, traces and joint
    // palettes. A frame that creates one of them then takes it built, or waits for its job, and
    // compiles nothing. Material permutations and debug views are not fixed passes.
    internal func preparePipelines(device: *VulkanDevice)
    {
        func compute(device: *VulkanDevice, text: string)
        {
            device.prepareComputePipeline({shaders: {glslCompute: text}})
        }

        let features   = device.caps
        let background = backgroundShader()
        device.preparePipeline(toneMapDesc())
        device.preparePipeline(resolveDesc())
        device.preparePipeline(copyDesc())
        device.preparePipeline(backgroundDesc(background))
        device.preparePipeline(compositionDesc())
        EnvironmentBaker.preparePipelines(device)
        if device.shaders().canCompile() and AlphaResources.supports(features, 1, 1)
        {
            let alpha = alphaShaders()
            compute(device, alpha.clear)
            device.preparePipeline(alphaResolveDesc(alpha.resolveVertex, alpha.resolveFragment))
        }

        if features.compute and features.storageTextures and TextureFormat.Rgba16Float.supportsStorage()
        {
            compute(device, cast(string, DownsampleShader))
            compute(device, cast(string, TransmissionRefreshShader))
        }

        if features.sampledDepth
        {
            compute(device, cast(string, StreamingOcclusion.Source))
        }

        if features.compute and features.storageBuffers
        {
            compute(device, cast(string, DeformationResources.PaletteSource))
        }

        if PostProcess.isSupported(device)
        {
            PostProcess.preparePipelines(device)
        }

        if ScreenSpaceLighting.supports(features)
        {
            ScreenSpaceLighting.preparePipelines(device, cast(string, FullScreenShader))
            compute(device, cast(string, ScreenContactShadows.source()))
            GlassReflectionPass.preparePipelines(device)
        }

        if Upscaler.supports(features)
        {
            Upscaler.preparePipelines(device, cast(string, FullScreenShader))
        }

        if GlobalIllumination.supports(features)
        {
            GlobalIllumination.preparePipelines(device)
            compute(device, cast(string, EmissiveLighting.source()))
            if features.rayQuery
            {
                compute(device, cast(string, TransparentVisibilityPass.traceSource()))
                compute(device, cast(string, TransparentVisibilityPass.filterSource()))
            }

            compute(device, cast(string, GlassRefractionPass.source()))
        }

        if TracedReflections.supports(features)
        {
            TracedReflections.preparePipelines(device)
        }
    }

    // Returns the local directory of the cook cache of a renderer created with `options`, empty
    // for none.
    internal func cookDirectory(options: CookOptions)->String
    {
        if not options.enabled
        {
            return ""
        }

        if options.directory.count
        {
            return String.from(options.directory)
        }

        // A test computes what it checks, whatever an earlier run left behind.
        if Env.hasArgument("swag.test")
        {
            return ""
        }

        return Path.combine(defaultCacheDirectory(), "cache")
    }

    // Opens the cook cache `options` describe; null when it has no tier.
    internal func openCookCache(options: CookOptions)->maybe *Cook.Cache
    {
        let local = cookDirectory(options)
        var tiers: Array!{Cook.Tier}
        if local.count
        {
            tiers.add({path: local})
        }

        if options.enabled and options.shared.count
        {
            tiers.add({path: options.shared, access: options.sharedAccess, shared: true})
        }

        if tiers.isEmpty()
        {
            return null
        }

        let result = Memory.new!{Cook.Cache}()
        result.open({tiers: tiers.toSlice(), localBudget: options.localBudget, sharedTimeout: options.sharedTimeout, copyShared: options.copyShared, racyWindow: options.racyWindow})
        return result
    }

    mtd opDrop()
    {
        .finishFrames()

        // Resources of frames still running on the GPU are destroyed only once they complete.
        catch .frames.waitIdle(.device)
        .release()
        if let passes = .viewPasses
        {
            Memory.delete(passes)
        }

        .releaseViewState(ref .viewState)
        .graph.release(.device)
        .device.destroyTarget(.pickingTarget)
        for ref slot in .views where slot.state
        {
            .releaseViewState(slot.state)
            Memory.delete(slot.state)
        }

        .pipelines.release(.device)
        .meshPipelines.release(.device)
        .device.destroyPipeline(.toneMapPipeline)
        .device.destroyPipeline(.resolvePipeline)
        .device.destroyPipeline(.backgroundPipeline)
        .device.destroyPipeline(.copyPipeline)
        .device.destroyPipeline(.transmissionRefreshPipeline)
        .device.destroyPipeline(.compositionPipeline)
        .device.destroyPipeline(.transparentVisibilityPipeline)
        .device.destroyPipeline(.transparentVisibilityFilterPipeline)
        .device.destroyPipeline(.glassReflectionPipeline)
        .device.destroyPipeline(.glassHistoryPipeline)
        .device.destroyPipeline(.glassSpatialPipeline)
        .glassReflectionLights.data.release(.device)
        .device.destroyPipeline(.glassRefractionPipeline)
        .device.destroyPipeline(.alphaClearPipeline)
        .device.destroyPipeline(.alphaResolvePipeline)
        if .downsamplePipeline.id
        {
            .device.destroyPipeline(.downsamplePipeline)
        }

        .device.destroyDescriptor(.defaultEntry)
        .device.destroySampler(.defaultSampler)
        .device.destroyPipeline(.streamDepth)
        for pipeline in .instanceCullPipelines where pipeline.isValid()
        {
            .device.destroyPipeline(pipeline)
        }

        if .occlusionPyramidPipeline.isValid()
        {
            .device.destroyPipeline(.occlusionPyramidPipeline)
        }

        for ref buffer in .materialBuffers
        {
            buffer.release(.device)
        }

        for ref table in .drawTables
        {
            table.release(.device)
        }

        .visibilityDraws.release(.device)
        .visibilityBlocks.release(.device)
        for ref storage in .clusterVisibility
        {
            storage.release(.device)
        }

        .clusterVisibility.clear()
        .visibilityRaster.release(.device)
        .visibilityTiles.release(.device)
        .device.destroyDescriptor(.clampEntry)
        .device.destroySampler(.clampSampler)
        .deformation.destroy(.device)
        .lightGrid.release(.device)
        .rayStructures.release(.device)
        .rayScene.release(.device)
        for cached in .environments
        {
            Memory.delete(cached.environment)
        }

        if .imageStreaming
        {
            Memory.delete(.imageStreaming)
        }

        if .meshStreaming
        {
            Memory.delete(.meshStreaming)
        }

        // The streaming states waited for the decodes that publish to the cache; the baker waits
        // for its writes here, since it drops after the cache.
        .baker.cache.wait()
        if .cookCache
        {
            Memory.delete(.cookCache)
        }
    }

    // Returns the counters of the cook cache of the renderer: the results found in each tier, the
    // misses, the source files hashed; zero when it keeps nothing ([[Prism.CookOptions]]).
    mtd cookStats()->Cook.CacheStats
    {
        if let cache = .cookCache
        {
            return cache.stats()
        }

        return {}
    }

    // Lights following frames with the environment of an equirectangular radiance image.
    //
    // The image is laid out as [[Prism.EnvironmentBaker.bake]] reads it, such as a Radiance `.hdr`
    // or OpenEXR panorama decoded by [[Pixel.Image]]. The renderer keeps the last few environments
    // it baked, recognized by the content of their image and `options`, so that switching back to
    // one bakes nothing. Fails, keeping the current environment, when the image cannot be baked.
    mtd setEnvironment(image: Pixel.Image, options: EnvironmentOptions = {}) fail
    {
        .finishFrames()
        try .useEnvironment(image, options)
    }

    // Makes the environment of `image` and `options` current, baking it unless it is kept. A frame
    // calls it from its own jobs once the frame before has completed, so it waits for no frame.
    internal mtd useEnvironment(image: Pixel.Image, options: EnvironmentOptions) fail
    {
        // Environments kept besides the one in use; each holds a few megabytes of cubes.
        const Kept = 4_u64

        var key = Hash.xxHash64(image.pixels.toSlice())
        key = Hash.xxHash64(Swag.makeSlice(cast([*] const u8, ref options), #sizeof(EnvironmentOptions)), key)
        key ^= (cast(u64, image.width) << 32) | cast(u64, image.height)
        for cached in .environments where cached.key == key
        {
            .environment = cached.environment
            return
        }

        let baked = Memory.new!{Environment}()
        defer #fail Memory.delete(baked)
        deref baked = try .baker.bake(image, options)
        if .environments.count > Kept
        {
            .discardEnvironment(.environments[0].environment)
            .environments.removeAt(0)
        }

        .environments.add(CachedEnvironment{key, baked})
        .environment = baked
    }

    // Selects the filtered panorama and the directional light used throughout this frame.
    internal mtd prepareFrameEnvironment(world: *const RenderWorld) fail
    {
        let solar   = .settings.solarSky.enabled and not .settings.neutralLighting
        var azimuth = .settings.environmentRotation.radians
        if solar
        {
            let requested = .settings.solarSky.hour
            let hour      = Math.isFinite(requested) ? Math.clamp(requested, 6, 18) : 12_f32
            if not .solarEnvironment or
               hour != .solarHour or
               .settings.solarSky.atmosphere != .solarAtmosphere or
               .settings.solarSky.sunColor != .solarColor
            {
                let sky   = SolarSky.create(hour, .settings.solarSky.atmosphere, .settings.solarSky.sunColor)
                let image = sky.image()
                let baked = Memory.new!{Environment}()
                defer #fail Memory.delete(baked)
                deref baked = try .baker.bakeImage(image, SolarOptions, false)

                .discardEnvironment(.solarEnvironment)
                .solarEnvironment = baked
                .solarHour        = hour
                .solarAtmosphere  = .settings.solarSky.atmosphere
                .solarColor       = .settings.solarSky.sunColor
                .solarSun         = sky.sun
            }

            .frameEnvironment = .solarEnvironment
            azimuth = 0
            let lights = world.lights.records.toSlice()
            let slot   = solarLightSlot(lights, .solarSun)
            if slot < lights.count
            {
                let toward = -lights[slot].direction
                if toward.x * toward.x + toward.z * toward.z > 1e-6
                {
                    azimuth = Math.atan2(toward.x, toward.z)
                }
            }
        }
        else
        {
            if not .environment
            {
                try .useEnvironment(Environment.studioImage(), StudioOptions)
            }

            .frameEnvironment = .environment
        }

        let environment = unwrap .frameEnvironment
        environment.intensity = .settings.environmentIntensity
        environment.rotation  = Quaternion.fromAxisAngle({0, 1, 0}, azimuth)
        if solar
        {
            let toward = environment.rotation.rotate(-.solarSun.direction)
            environment.sun = {toward.x, toward.y, toward.z, .solarSun.extentY}
        }
    }

    internal mtd const frameSun()->RenderLight
    {
        if not .settings.solarSky.enabled or .settings.neutralLighting
        {
            return {}
        }

        let toward = (unwrap .frameEnvironment).sun
        var result = .solarSun
        result.direction = {-toward.x, -toward.y, -toward.z}
        return result
    }

    private mtd discardEnvironment(environment: maybe *Environment)
    {
        if .rayScene.environmentShown == environment
        {
            .rayScene.environmentShown = null
        }

        if let released = environment
        {
            .screenSpace.forgetFogIrradiance(.device, released.irradiance)
        }

        Memory.delete(environment)
    }

    // Releases the GPU copy of the uploaded scene.
    mtd release()
    {
        .finishFrames()
        .releaseScene()
    }

    // Releases the GPU copy of the uploaded scene, which no frame in flight may read.
    private mtd releaseScene()
    {
        .streamTrim  = false
        .thinShadows = false
        .cullPrimitives.clear()
        .cullMeshes.clear()
        .cullRevision += 1
        .viewState.resetGeometry(.device)
        for slot in .views where slot.state
        {
            slot.state.resetScene(.device)
        }

        if .imageStreaming
        {
            for image in .imageStreaming.images
            {
                .releaseNormalZ(image.normalZ)
            }

            .imageStreaming.clear()
        }

        if .meshStreaming
        {
            .meshStreaming.clear()
        }

        if .packFiles
        {
            if let images = .imageStreaming
            {
                let streams: *ImageStreaming = images
                Swag.helpUntil(func|streams|()->bool => streams.loader.isIdle())
            }

            for pack in .packSources
            {
                Memory.delete(pack)
            }

            .packSources.clear()
            Memory.delete(.packFiles)
            .packFiles = null
        }

        for ref primitive in .primitives
        {
            primitive.visibility.release(.device)
            .device.destroyBuffer(primitive.vertices)
            .device.destroyBuffer(primitive.extras)
            .device.destroyBuffer(primitive.indices)
        }

        for ref level in .meshLevels
        {
            .releaseLevel(level)
        }

        .meshLevels.clear()
        .meshLevelBytes = 0
        .clusterPages.releaseAll(.device)
        .clusterTables.release(.device)
        .clusterResidencyDirty = false
        .poolClusterPages      = false

        for texture, index in .colorTextures
        {
            .releaseImageTexture(texture, .colorEntries[index])
        }

        for texture, index in .dataTextures
        {
            .releaseImageTexture(texture, .dataEntries[index])
        }

        for ref placeholder in .imagePlaceholders
        {
            .device.destroyDescriptor(placeholder.entry)
            .device.destroyTexture(placeholder.texture)
            deref placeholder = {}
        }

        for entry in .samplerEntries
        {
            .device.destroyDescriptor(entry)
        }

        for sampler in .samplers
        {
            .device.destroySampler(sampler)
        }

        .deformation.release(.device)
        .rayStructures.release(.device)
        .rayScene.release(.device)
        .primitives.clear()
        .meshFirst.clear()
        .colorTextures.clear()
        .dataTextures.clear()
        .samplers.clear()
        .colorEntries.clear()
        .dataEntries.clear()
        .samplerEntries.clear()

        // Only the default material remains: a world draws nothing it does not know.
        .materials.clear()
        .materialTable.clear()
        .materials.add(.gpuMaterial(null, {}))
        .materialTable.add(MaterialRecord.from({}))
        .markMaterials()
    }

    // Copies the geometry, images, samplers and materials of `scene` to the GPU, replacing the
    // previous scene, and compiles the pipelines its materials need.
    //
    // Missing normals are computed from the faces, and missing tangents from the faces and the
    // first texture coordinates. Only the images that materials use are copied, each with its
    // full mip chain, or with the levels of its [[Prism.Scene.compressedImages]] blocks when the
    // device samples their format. The scene is not retained: draw it with a [[Prism.RenderWorld]] extracted
    // from the same scene.
    //
    // Images the importer left in their files ([[Prism.Scene.imageFiles]]) are streamed instead:
    // each is drawn with a neutral texel until the smallest levels of its file arrive, then gains
    // its finer levels over the following frames, level zero last, read and decoded in the
    // background, those the frames show most magnified first, within a budget of GPU memory
    // ([[Prism.Renderer.imageStreamingStats]], [[Prism.Renderer.setImagePriority]],
    // [[Prism.Renderer.setImageMemoryBudget]]).
    // KTX2 files stream by level, as blocks the device samples when it can; other files arrive
    // whole, with a mip chain the device builds.
    //
    // Primitives whose geometry the importer left in its files ([[Prism.Primitive.deferred]]) are
    // not drawn until it arrives: their byte ranges are read and decoded in the background, meshopt
    // views and Draco primitives on workers, and each frame writes the primitives ready within the
    // budget of [[Prism.Renderer.setMeshUploadBudget]] ([[Prism.Renderer.meshStreamingStats]],
    // [[Prism.Renderer.setMeshPriority]]). Ray-traced passes only see the primitives resident at
    // upload.
    mtd upload(scene: *const Scene)->void fail => try .upload(scene, [])

    // Uploads the scene once for the supplied view settings, including their traced passes.
    //
    // Supply the settings of views that use emissive lighting, traced reflections or
    // probe lighting. Settings may otherwise vary between subsequent draws. The renderer copies
    // the scene data and borrows the settings for this call.
    mtd upload(scene: *const Scene, viewSettings: [..] const RenderSettings) fail
    {
        .finishFrames()
        try .uploadScene(scene, viewSettings)
    }

    // Uploads `scene` as [[Prism.Renderer.upload]] does, without waiting for the frames in flight,
    // which must read nothing of the scene it replaces: a frame calls it from the job it runs
    // before the others ([[Prism.Renderer.renderPrepared]]), once the frame before has completed.
    internal mtd uploadScene(scene: *const Scene, viewSettings: [..] const RenderSettings = []) fail
    {
        .releaseScene()
        defer #fail .releaseScene()
        .post.resetExposure()
        try .globalIllumination.cache.clear(.device)

        for sampler in scene.samplers
        {
            .samplers.add(try .device.createSampler(samplerDesc(sampler)))
            .samplerEntries.add(try .device.createSamplerDescriptor(.samplers[.samplers.count - 1]))
        }

        let uses = imageUsage(scene)

        .colorTextures.resize(scene.images.count)
        .dataTextures.resize(scene.images.count)
        .colorEntries.resize(scene.images.count)
        .dataEntries.resize(scene.images.count)
        let features = .device.features()
        for image, index in scene.images where (uses[index].color or uses[index].data) and image.width > 0
        {
            // Blocks the importer kept go up as they are where the device samples them. A color
            // read needs the sRGB variant the decoded image goes up as, which BC4, BC5 and BC6H
            // lack. BC4 reads as red alone, where its decoded image is gray: only red reads take
            // its blocks.
            if index < scene.compressedImages.count
            {
                let compressed = ref scene.compressedImages[index]
                let srgb       = compressed.format.srgbVariant() != compressed.format
                if compressed.levels and
                   features.samplesFormat(compressed.format) and
                   (srgb or not uses[index].color) and
                   (compressed.format != .Bc4 or not uses[index].nonRed)
                {
                    var desc = TextureDesc{width: compressed.width, height: compressed.height, format: compressed.format, levels: compressed.levels}
                    if uses[index].color
                    {
                        desc.format = compressed.format.srgbVariant()
                        .colorTextures[index] = try .device.createTexture(desc, compressed.blocks.toSlice())
                        .colorEntries[index]  = try .device.createTextureDescriptor(.colorTextures[index])
                    }

                    if uses[index].data
                    {
                        desc.format          = compressed.format
                        .dataTextures[index] = try .device.createTexture(desc, compressed.blocks.toSlice())
                        .dataEntries[index]  = try .device.createTextureDescriptor(.dataTextures[index])
                    }

                    continue
                }
            }

            var pixels = image.convertedTo(.RGBA8)
            pixels.flip()
            var desc = TextureDesc{width: cast(u32, pixels.width), height: cast(u32, pixels.height)}
            if uses[index].color
            {
                .colorTextures[index] = try .device.createTexture(desc, pixels.pixels.toSlice())
                .colorEntries[index]  = try .device.createTextureDescriptor(.colorTextures[index])
            }

            if uses[index].data
            {
                desc.format          = .Rgba8
                .dataTextures[index] = try .device.createTexture(desc, pixels.pixels.toSlice())
                .dataEntries[index]  = try .device.createTextureDescriptor(.dataTextures[index])
            }
        }

        // Images the importer left in their files stream in over the following frames.
        try .startStreaming(scene, uses.toSlice())

        // Scene materials keep their index; the default material moves after them.
        .materials.clear()
        .materialTable.clear()
        for material in scene.materials
        {
            .addMaterial(scene, material)
        }

        .addMaterial(scene, {})
        .defaultMaterial = cast(u32, scene.materials.count)

        var meshBoxes: Array!{Bounds}
        for mesh in scene.meshes
        {
            var box: Bounds
            .meshFirst.add(cast(u32, .primitives.count))
            for primitive in mesh.primitives
            {
                // Listed before its buffers exist, so that a failure releases the ones created. A
                // deferred primitive is not drawn until its geometry arrives.
                let material = primitive.material < .defaultMaterial ? primitive.material : .defaultMaterial
                let bounds = primitive.bounds()
                box.add(bounds)
                .primitives.add(GpuPrimitive{material: material, center: bounds.center()})
                .primitives.backPtr().pipelines = Unresolved
                if primitive.deferred.isEmpty()
                {
                    let streams = GeometryStreams.build(primitive)
                    try .writeGeometry(cast(u32, .primitives.count - 1), streams.view(primitive.indices.toSlice()))
                }

                try .deformation.addPrimitive(.device, primitive)
            }

            meshBoxes.add(box)
        }

        .meshFirst.add(cast(u32, .primitives.count))
        try .deformation.addSkins(.device, scene)

        // Only explicit traced lighting selects ray queries for the probes. A blended
        // material can still request hardware visibility without changing diffuse GI
        // throughout the scene, even for an off-camera or fully transparent surface.
        let probesSupported      = GlobalIllumination.isSupported(.device)
        let reflectionsSupported = TracedReflections.supports(features)
        var blended              = false
        if RayTracingScene.isSupported(.device) and ScreenSpaceLighting.supports(features)
        {
            for ref material in scene.materials where material.alphaMode == .Blend and not material.unlit
            {
                blended = true
                break
            }
        }

        var hardware   = false
        var proxyBound = -1_f32
        .probeSceneBounds = {}
        .probeRayQueries  = false
        if RayScene.isSupported(.device)
        {
            for index in viewSettings.count + 1
            {
                let settings     = index == viewSettings.count ? .settings : viewSettings[index]
                let usesProbes   = settings.globalIllumination.enabled and probesSupported
                let blendShadows = blended and
                                   usesProbes and
                                   settings.screenSpace.enabled and
                                   settings.screenSpace.occlusion.enabled and
                                   settings.screenSpace.occlusion.radius > 0
                let tracedLighting = settings.emissiveLights or (settings.tracedReflections.enabled and reflectionsSupported)
                .probeRayQueries = .probeRayQueries or (tracedLighting and features.rayQuery)
                hardware = hardware or tracedLighting or blendShadows
                if tracedLighting or usesProbes
                {
                    let probes = settings.globalIllumination
                    if usesProbes and probes.probeSpacing <= 0 and .probeSceneBounds.isEmpty()
                    {
                        .probeSceneBounds = scene.placedBounds(meshBoxes.toSlice())
                    }

                    let bound  = Math.max(probes.proxyError, 0) * sceneProbeSpacing(probes, .probeSceneBounds)
                    proxyBound = proxyBound < 0 ? bound : Math.min(proxyBound, bound)
                }
            }
        }

        let traced = proxyBound >= 0

        // Primitives the importer left in their files stream in over the following frames; a
        // traced scene takes their proxy levels as they arrive.
        .streamingProxyBound = proxyBound
        .startMeshStreaming(scene, proxyBound)
        if traced
        {
            try .rayScene.upload(.device, scene, me)
            if hardware and RayTracingScene.isSupported(.device)
            {
                try .rayStructures.build(.device, ref .rayScene)
            }
        }

        .emissiveLighting.restart()
        .refreshCullEligibility()

        // Compile what the scene draws ahead of the first frame, for unmirrored nodes; a streamed
        // primitive compiles when it arrives.
        .multisample = .settings.samples > 1
        for index in .primitives.count where .primitives[index].indexCount
        {
            let gpu      = ref .primitives[index]
            let deformed = .deformation.deforms(cast(u32, index))
            if .materials[gpu.material].transparent
            {
                discard try .pipelineFor(gpu, .Transparent, false, deformed)
            }
            else
            {
                discard try .pipelineFor(gpu, .Depth, false, deformed)
                discard try .pipelineFor(gpu, .Opaque, false, deformed)
            }
        }
    }

    internal mtd mountWorldPack(pack: *const WorldPack) fail
    {
        let scene = ref pack.scene
        if pack.path.isEmpty() or scene.meshes.isEmpty()
        {
            fail Errors.BadParameterError{"a mounted world pack needs a loaded mesh catalog"}
        }

        var primitiveCount = .primitives.count
        for mesh in scene.meshes
        {
            primitiveCount += mesh.primitives.count
        }

        if primitiveCount >= Swag.U32.Max or
           .meshFirst.count + scene.meshes.count >= Swag.U32.Max or
           .materials.count + scene.materials.count >= Swag.U32.Max or
           .colorTextures.count + scene.images.count >= Swag.U32.Max or
           .samplers.count + scene.samplers.count >= Swag.U32.Max
        {
            fail Errors.OverflowError{"the mounted world catalog exceeds the renderer index range"}
        }

        // Prepare the only GPU objects needed to register the catalog. A failed preparation
        // leaves the renderer catalogs and existing instance indices untouched.
        let usage = imageUsage(scene)
        if scene.images.count
        {
            for kind in TexturePlaceholder
            {
                discard try .imagePlaceholder(kind)
            }
        }

        var samplers: Array!{SamplerHandle}
        var entries:  Array!{Descriptor}
        defer #fail
        {
            for entry in entries
            {
                .device.destroyDescriptor(entry)
            }

            for sampler in samplers
            {
                .device.destroySampler(sampler)
            }
        }

        for sampler in scene.samplers
        {
            let handle = try .device.createSampler(samplerDesc(sampler))
            samplers.add(handle)
            entries.add(try .device.createSamplerDescriptor(handle))
        }

        if not .packFiles
        {
            .packFiles       = Memory.new!{Streaming.FileSource}()
            deref .packFiles = Streaming.FileSource.create()
        }

        let source = Memory.new!{Streaming.Pack.Source}()
        source.open(pack.index, pack.path.toString(), .packFiles)
        .packSources.add(source)

        let firstImage     = cast(u32, .colorTextures.count)
        let firstSampler   = cast(u32, .samplers.count)
        let firstMaterial  = cast(u32, .materials.count)
        let firstPrimitive = cast(u32, .primitives.count)
        .colorTextures.resize(firstImage + scene.images.count)
        .dataTextures.resize(firstImage + scene.images.count)
        .colorEntries.resize(firstImage + scene.images.count)
        .dataEntries.resize(firstImage + scene.images.count)
        try .startStreaming(scene, usage.toSlice(), firstImage, firstMaterial, firstPrimitive, source)
        .samplers.add(samplers.toSlice())
        .samplerEntries.add(entries.toSlice())
        for material in scene.materials
        {
            .addMaterial(scene, material, firstImage, firstSampler)
        }

        .appendStreamedMeshes(scene, firstMaterial, scene.materials.count, source)
    }

    // Pack meshes use the new materials of the pack. HLOD regions bind to the
    // original scene's material slots and read ordinary file ranges.
    internal mtd appendStreamedMeshes(scene: *const Scene, firstMaterial: u32, materialCount: u64,
                                      source: maybe Streaming.ISource, ownedMeshes: [..] Mesh = [])
    {
        let firstPrimitive = cast(u32, .primitives.count)
        discard .meshFirst.popBack()
        for mesh in scene.meshes
        {
            .meshFirst.add(cast(u32, .primitives.count))
            for primitive in mesh.primitives
            {
                let material = primitive.material < materialCount ? firstMaterial + primitive.material : .defaultMaterial
                .primitives.add(GpuPrimitive{material: material, center: primitive.bounds().center()})
                .primitives.backPtr().pipelines = Unresolved
                .deformation.primitives.add({})
            }
        }

        .meshFirst.add(cast(u32, .primitives.count))
        .startMeshStreaming(scene, .streamingProxyBound, firstPrimitive, source, ownedMeshes)
        if .rayScene.uploaded
        {
            .rayScene.appendStreamedCatalog(me, scene, firstPrimitive, firstMaterial)
        }
    }

    // Writes the vertex streams and the indices of primitive `index` to the GPU, and derives its
    // shader key from the streams it has. The primitive is drawn from then on.
    internal mtd writeGeometry(index: u32, geometry: GeometryView) fail
    {
        let gpu     = ref .primitives[index]
        let buffers = try .createGeometry(geometry)
        gpu.vertices = buffers.vertices
        gpu.extras   = buffers.extras
        gpu.indices  = buffers.indices
        .setStreams(gpu, geometry)
        gpu.indexCount = cast(u32, geometry.indices.count)
        if .device is VulkanDevice
        {
            gpu.drawBounds = geometry.drawBounds()
            if not .materials[gpu.material].transparent and ShaderKey{gpu.key}.alphaMode() == .Opaque
            {
                gpu.occluder = OccluderSurface.of(geometry)
            }
        }
    }

    // Creates the buffers of the vertex streams and the indices of `geometry`; further coordinate
    // sets and colors go to a second stream, only when present.
    internal mtd createGeometry(geometry: GeometryView)->{vertices: BufferHandle, extras: BufferHandle, indices: BufferHandle, bytes: u64} fail
    {
        var result: #returntype
        defer #fail
        {
            .device.destroyBuffer(result.vertices)
            .device.destroyBuffer(result.indices)
        }

        let vertexBytes = geometry.vertices.count * #sizeof(Vertex)
        let indexBytes  = geometry.indices.count * #sizeof(u32)
        let extraBytes  = geometry.extras.count * #sizeof(f32)

        // A visibility-buffer resolve fetches the triangles it shades from storage.
        let storage      = .device.features().storageBuffers ? BufferUsage.Storage : BufferUsage.None
        let vertexUsage  = BufferUsage.Vertex | storage
        result.vertices = try .device.createBuffer(BufferDesc{size: Math.max(vertexBytes, 4), usage: vertexUsage}, Swag.makeSlice(cast([*] const u8, geometry.vertices.buffer), vertexBytes))
        result.indices  = try .device.createBuffer(BufferDesc{size: Math.max(indexBytes, 4), usage: BufferUsage.Index | storage}, Swag.makeSlice(cast([*] const u8, geometry.indices.buffer), indexBytes))
        if extraBytes
        {
            result.extras = try .device.createBuffer(BufferDesc{size: extraBytes, usage: vertexUsage}, Swag.makeSlice(cast([*] const u8, geometry.extras.buffer), extraBytes))
        }

        result.bytes = vertexBytes + indexBytes + extraBytes
        return result
    }

    // Derives the shader key and the second stream's stride of primitive `gpu` from the streams
    // of `geometry`, and resolves its pipelines again.
    internal mtd setStreams(gpu: *GpuPrimitive, geometry: GeometryView)
    {
        gpu.key = .materials[gpu.material].key | (cast(u64, geometry.extraSets) << ShaderKey.TexCoordShift)
        if geometry.hasColors
        {
            gpu.key |= ShaderKey.VertexColorBit
        }

        if geometry.flatNormals
        {
            gpu.key |= ShaderKey.FlatNormalBit
        }

        // A primitive drawn by levels of detail fades from one to the next.
        if gpu.levelCount
        {
            gpu.key |= ShaderKey.LevelFadeBit
        }

        if geometry.extras.count
        {
            gpu.extraStride = cast(u32, (geometry.extraSets * 2 + (geometry.hasColors ? 4 : 0)) * #sizeof(f32))
        }

        gpu.pipelines = Unresolved
    }

    // Draws `world` seen from `camera` into `target`, over `background`, then `overlays`.
    //
    // `world` must come from the scene last uploaded; instances placing a mesh the renderer does
    // not hold are skipped. `background` is a display color, shown as is where nothing is drawn
    // unless the settings show the environment there. The image fills the whole target, whose
    // aspect ratio the projection follows. Scene overlays draw after the opaque scene and screen
    // overlays draw into the final display. See [[Prism.IRenderOverlay]]. The first frame without
    // an environment bakes the studio ([[Prism.Environment.studioImage]]).
    // Fails when an overlay fails, when a pipeline the frame needs does not compile, or when the
    // device fails.
    //
    // The camera's visible draws set the priorities of streamed images and meshes before
    // uploading ready data within the frame's streaming budgets.
    mtd render(world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, background: Vector4, overlays: [..] const IRenderOverlay = []) fail
    {
        let desc = try .device.targetDesc(target)
        try .renderFrame(world, {camera: camera, target: target, settings: .settings, background: background, overlays: overlays}, desc)
    }

    // Renders the display and returns the depth and instance snapshot of the same view.
    //
    // The picking pass uses output pixels and the unjittered camera. It draws the resident
    // surfaces, including deformation and alpha masks. Fully transparent fragments and overlays
    // do not pick. The readback waits for the GPU. Fails as [[Prism.Renderer.render]] does, or
    // when the picking attachment or its readback fails. The device must implement
    // [[Prism.ITargetTexelReadback]].
    mtd renderPicking(world: *const RenderWorld, camera: OrbitCamera, target: TargetHandle, background: Vector4, overlays: [..] const IRenderOverlay = [])->PickingBuffer fail
        => try .renderPickingPrepared(world, null, {camera: camera, target: target, settings: .settings, background: background, overlays: overlays})

    // Renders `request` as [[Prism.Renderer.render]] does, after `prepareWorld` brought `world` up
    // to date as the first job of the frame's graph. The frame takes the settings of `request`.
    //
    // `prepareWorld` runs before every job that reads `world`, while the jobs that do not, such as
    // the camera's, run beside it: on a worker of the pool for a large world, on the calling
    // thread otherwise. It may change the instances, the lights and their counts, but not the
    // meshes the world places.
    //
    // With `completed` and a [[Prism.Renderer.deviceThread]], the call returns once the jobs that
    // run on the calling thread have run: world update, camera and culling of a small world, then
    // the completion of the frame before. The device jobs, the recording and the submission of the
    // frame go on, on the device thread and the pool, while the caller prepares the next frame,
    // whose device jobs start once this frame is submitted. `completed` is then called on the
    // calling thread, with why the frame failed or an empty string, within the next call that
    // renders or [[Prism.Renderer.finishFrames]], before the device jobs of the next frame start.
    // Without `completed`, the frame is drawn and submitted before the call returns. `world` and
    // the target of `request` must stay until `completed` is called.
    //
    // `prepareScene`, when given, is a job that uses the device, run beside `prepareWorld` as the
    // other first job of the frame's graph, once the frames in flight have completed: it may upload
    // a scene ([[Prism.Renderer.uploadScene]]) or bake an environment
    // ([[Prism.Renderer.useEnvironment]]), which the jobs that follow it read. Every other job of the
    // frame follows both, and the call returns once it has run.
    internal mtd renderPrepared(world: *const RenderWorld, prepareWorld: func||(Threading.TaskJob) fail, request: RenderView, completed: maybe func||(string) = null,
                                prepareScene: maybe func||(Threading.TaskJob) fail = null) fail
    {
        let desc = try .device.targetDesc(request.target)
        try .renderFrame(world, request, desc, prepareWorld: prepareWorld, completed: completed, prepareScene: prepareScene)
    }

    // Renders `request` as [[Prism.Renderer.renderPicking]] does, after `prepareWorld`, when given,
    // brought `world` up to date as the first job of the frame's graph, beside `prepareScene`, as
    // [[Prism.Renderer.renderPrepared]] runs them.
    internal mtd renderPickingPrepared(world: *const RenderWorld, prepareWorld: maybe func||(Threading.TaskJob) fail, request: RenderView,
                                       prepareScene: maybe func||(Threading.TaskJob) fail = null)->PickingBuffer fail
    {
        if .device is ITargetTexelReadback as readback
        {
            let camera = request.camera
            let desc   = try .device.targetDesc(request.target)
            try .renderFrame(world, request, desc, true, prepareWorld, prepareScene: prepareScene)
            let reading = .frameProfiler.beginWait("picking readback")
            defer .frameProfiler.endJob(reading)
            let projection = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, desc.width) / desc.height))
            return PickingBuffer{width: desc.width, height: desc.height, texels: try readback.readTargetTexels(.pickingTarget),
                                 generations: world.generations, inverseViewProjection: projection.inverted()}
        }

        fail Errors.BadParameterError{"picking needs a device with target texel readback"}
    }

    // Renders just the tile containing an in-bounds output pixel. The tile origin is aligned to
    // the level-of-detail dither, and the crop preserves the full-size projection's depth.
    internal mtd pickPixel(world: *const RenderWorld, camera: OrbitCamera, width, height, x, y: u32)->PickingHit fail
    {
        .finishFrames()

        let projection = camera.viewMatrix().multiplied(camera.projectionMatrix(cast(f32, width) / height))
        const TileSize = 8_u32
        let row    = height - y - 1
        let left   = x / TileSize * TileSize
        let bottom = row / TileSize * TileSize
        var crop   = Matrix4x4.createScale({cast(f32, width) / TileSize, cast(f32, height) / TileSize, 1})
        crop.m[3, 0] = (cast(f32, width) - 2 * cast(f32, left)) / TileSize - 1
        crop.m[3, 1] = (cast(f32, height) - 2 * cast(f32, bottom)) / TileSize - 1
        let tileProjection = projection.multiplied(crop)
        .drawItems.clear()
        world.cull(CullPlanes.from(tileProjection), 0, world.slotCount(), ref .drawItems)
        if .drawItems.isEmpty()
        {
            return {}
        }

        let eye = camera.position()
        .lodEye    = eye
        .lodPixels = viewPixels(camera, height)
        .expandClusterDraws(world, projection)
        try .prepareDraws(world, eye, (camera.target - eye).normalized(), picking: true, screenSpace: false, advanceLevels: false)
        try .preparePickingTarget(TileSize, TileSize)
        try .uploadDrawTable(world)
        try .deformation.uploadFrame(.device, world)
        try .uploadMaterialTable()

        let frame = FrameRecord{viewProjection: tileProjection, cameraPosition: {eye.x, eye.y, eye.z, 1},
                                viewport: {width, height, 0, 0}}
        let pass = PickingPass{renderer: me, world: world, frame: frame}
        .recordedDraws = .capturedDraws()

        // The draws read the frame record through the buffer table, as in a graph's records.
        let recordBytes = Swag.makeSlice(cast([*] const u8, ref frame), #sizeof(FrameRecord))
        let record      = try .device.createBuffer(BufferDesc{size: #sizeof(FrameRecord), usage: .Storage, memory: .Upload}, recordBytes)
        defer .device.destroyBuffer(record)
        let recordEntry = try .device.createBufferDescriptor(record, 0, #sizeof(FrameRecord))
        defer .device.destroyDescriptor(recordEntry)
        var commands: CommandList
        let deformation = .recordedDraws.deformation
        if deformation.pending
        {
            commands.barrier(Barrier.ofBuffer(deformation.buffer, .AnyRead, .ShaderWrite))
            recordPalettes(ref commands, .deformation.palettePipeline, deformation)
            commands.barrier(Barrier.ofBuffer(deformation.buffer, .ShaderWrite, .AnyRead))
        }

        // The pass clears the target it finds at rest, after whatever drew into it or read it.
        var color = Barrier.ofTarget(.pickingTarget, .Color, .ColorTarget, .ColorTarget)
        var depth = Barrier.ofTarget(.pickingTarget, .Depth, .DepthWrite, .DepthWrite)
        color.discardContent = true
        depth.discardContent = true
        commands.barriers([color, depth])
        pass.recordTarget(.pickingTarget, ref commands, recordEntry.index)
        let lists: [1] *const CommandList = [ref commands]
        discard try .device.submit(SubmitDesc{lists: lists})
        if .device is ITargetTexelReadback as readback
        {
            let texels = try readback.readTargetTexels(.pickingTarget)
            let index  = ((row - bottom) * TileSize + x - left) * 4
            let pixel  = cast([*] const f32, texels.storage()) + index
            return decodePickingHit(pixel, x, y, width, height, world.generations.toSlice(), projection.inverted())
        }

        fail Errors.BadParameterError{"picking needs a device with target texel readback"}
    }

    // Builds and runs the graph of a frame in the next frame slot. With `prepareWorld`, the graph
    // opens with it, and every job that reads `world` waits for it: those jobs read the counts of
    // the world when they run, not when the graph is built. With `prepareScene`, the graph opens
    // with it too, on the device thread, and every other job waits for both.
    //
    // The jobs that do not use the device (world update, camera, culling, lighting bounds) read
    // and write only the frame's slot, so they run while the frame before is still drawn. A job
    // on the calling thread then completes that frame and hands this frame its settings; the jobs
    // that use what the frame before also uses (streaming, the environment, the probe volume, the
    // traced scene's tables and the passes) start after it. See [[Prism.Renderer.renderPrepared]]
    // for `completed`.
    //
    // The preparation of the draws, the light grid and the shadow views writes only the lists the
    // renderer hands to the passes of a frame once they are declared ([[Renderer.holdDraws]]), and
    // the draw table, the deformation and the material table of the frame go to tables of its
    // slot ([[Renderer.drawTableSlot]]). When the frame before is in flight with the same settings,
    // and nothing streams, they start as soon as that frame has declared its passes, with the
    // placement of the traced scene's instances, so they run while those passes record and submit;
    // otherwise they follow streaming, as the other device jobs do.
    private mtd renderFrame(world: *const RenderWorld, request: RenderView, desc: TargetDesc, picking = false, prepareWorld: maybe func||(Threading.TaskJob) fail = null, completed: maybe func||(string) = null,
                            prepareScene: maybe func||(Threading.TaskJob) fail = null) fail
    {
        let overlapped = completed != null and .deviceThread != null and not picking
        if not overlapped or prepareScene
        {
            .finishFrames()
        }

        let previous = ref .frameSlots[.frameSlot]
        .frameSlot = (.frameSlot + 1) % cast(u32, .frameSlots.count)
        let slot = ref .frameSlots[.frameSlot]
        .finishFrame(slot)

        slot.overlays.clear()
        slot.overlays.add(request.overlays)
        slot.request          = request
        slot.request.overlays = slot.overlays.toSlice()
        slot.camera           = {outputWidth: desc.width, outputHeight: desc.height}
        slot.features         = .device.features()
        slot.bounds           = {}
        slot.completed        = completed
        slot.dropShadows      = .dropRetainedShadows
        slot.early            = overlapped and previous.pending and .preparesEarly(ref slot.request.settings)
        slot.table            = slot.early ? 1 - previous.table : previous.table
        .dropRetainedShadows  = false
        slot.declared.reset()
        if previous.pending
        {
            slot.camera.followFrame(ref previous.camera, .requestedScale, .lastMeasure)
        }
        else
        {
            slot.camera.follow(ref .viewState)
        }

        let jobs     = FrameJobs{graph: ref slot.jobs, executor: .deviceThread}
        let graph    = ref slot.jobs
        let renderer = me
        let input    = ref slot.request
        let frame    = ref slot.camera
        let profiler = ref .frameProfiler

        // A small world is prepared on the calling thread, which would wait for a worker anyway,
        // beside what the scene asks of the device.
        var worldReady, sceneReady: Threading.TaskNode
        if prepareWorld
        {
            worldReady = world.slotCount() >= RenderWorld.CullBatch ? graph.add(prepareWorld) : graph.addCaller(prepareWorld)
        }

        if prepareScene
        {
            sceneReady = jobs.device(prepareScene)
        }

        let filter = .cullFilter(ref input.settings, picking, world.slotCount())
        .poolClusterPages = .poolClusterPages or filter.clusters
        let cull = scheduleCamera(graph, world, input, ref .viewState, frame, ref slot.culled, ref slot.features, .lighting, 1, filter)
        var lightingBounds: Threading.TaskNode
        if .needsLightingBounds(ref input.settings, true)
        {
            lightingBounds = .scheduleLightingBounds(graph, world, ref input.settings, ref slot.bounds, profiler)
        }

        // The preparation of the frame's draws begins once the frame before has declared its
        // passes: on the calling thread, which waits for that, when it may run beside them.
        let beginPreparation = func|renderer, previous, slot, input, frame|(_: Threading.TaskJob) fail
        {
            if slot.early
            {
                let waiting = renderer.frameProfiler.beginWait("previous passes")
                Swag.helpUntil(func|previous|()->bool => previous.declared.isRaised() or previous.jobs.isDone())
                renderer.frameProfiler.endJob(waiting)
                swap(ref renderer.drawItems, ref slot.culled)
            }

            if slot.dropShadows
            {
                renderer.shadows.retainedViews = 0
            }

            renderer.beginPreparation(input, frame, ref slot.bounds)
        }

        let begin = slot.early ? graph.addCaller(beginPreparation) : jobs.device(beginPreparation)

        // The frame before is complete once this job ends, and every job that uses what it uses
        // starts after it.
        let handover = graph.addCaller(func|renderer, previous, slot|(_)
        {
            renderer.finishFrame(previous)
            renderer.takeFrameSlot(slot)
        })

        let streaming = .scheduleStreaming(graph, world, Swag.makeSlice(input, 1), Swag.makeSlice(frame, 1), profiler, false)
        let prepare   = jobs.device(func|renderer, frame, picking|(_) fail
        {
            if picking
            {
                try renderer.preparePickingTarget(frame.outputWidth, frame.outputHeight)
            }
        })
        let table    = .scheduleDrawTable(graph, world, profiler, slot.table, .cullFilter(ref input.settings, picking, world.slotCount()).active)
        let prepared = .scheduleViewPreparation(jobs, world, input, frame, picking)
        let view     = jobs.device(func|renderer, world, frame|(_) fail { try renderer.beginView(world, frame) })
        let uploads  = .scheduleViewUploads(jobs, world, frame, prepared, slot.early)
        let draw     = jobs.device(func|renderer, world, input, frame, slot, picking|(job) fail
        {
            defer #fail renderer.shadows.retainedViews = 0
            let pickingTarget = picking ? renderer.pickingTarget : TargetHandle{}
            try renderer.drawView(job, world, input, frame, pickingTarget)
            renderer.holdDraws(slot)
        })

        jobs.precede(cull, begin)
        jobs.precede(cull, handover)
        jobs.precede(handover, streaming)
        jobs.precede(streaming, prepare)
        jobs.precede(prepare, view)
        jobs.precede(table, view)
        jobs.precede(begin, view)
        jobs.precede(view, draw)
        jobs.precede(uploads.trace, draw)
        jobs.precede(prepared.sort, draw)
        jobs.precede(table, uploads.uploads)
        jobs.precede(begin, uploads.places)
        jobs.precede(view, uploads.trace)
        for node in prepared.first where node.isValid()
        {
            jobs.precede(begin, node)
        }

        // Early, the environment and the screen-space view of the frame wait for the preparation,
        // which reads those of the frame before, the same with the same settings. Late, the
        // preparation follows them, as it follows streaming.
        if slot.early
        {
            jobs.precede(begin, handover)
            jobs.precede(begin, table)
            jobs.precede(uploads.places, streaming)
            jobs.precede(prepared.lists, view)
            jobs.precede(prepared.sort, view)
        }
        else
        {
            jobs.precede(prepare, table)
            jobs.precede(table, begin)
            for node in prepared.first where node.isValid()
            {
                jobs.precede(view, node)
            }
        }

        if lightingBounds.isValid()
        {
            jobs.precede(lightingBounds, begin)
            jobs.precede(lightingBounds, handover)
        }

        for ready in [worldReady, sceneReady] where ready.isValid()
        {
            jobs.precede(ready, cull)
            jobs.precede(ready, handover)
            if lightingBounds.isValid()
            {
                jobs.precede(ready, lightingBounds)
            }
        }

        slot.pending = true
        graph.start()
        if overlapped
        {
            graph.waitFor(handover)
            return
        }

        if completed
        {
            .finishFrame(slot)
            return
        }

        try .joinFrame(slot)
    }

    // Reports whether the preparation of a frame with `settings` may run beside the recording of
    // the frame before: when that frame's settings, environment, probe volume and screen-space
    // view, which the preparation reads, are those this frame would have; when nothing streams,
    // since streaming changes the levels and the lists the preparation reads once the frame before
    // has completed; and when no caster filters light, since the shadow views of the preparation
    // would resize the transmission targets the frame before draws.
    private mtd const preparesEarly(settings: *const RenderSettings)->bool
    {
        return not .imageStreaming and
               not .meshStreaming and
               not .thinShadows and
               Memory.compare(cast([*] const void, settings), cast([*] const void, ref .settings), #sizeof(RenderSettings)) == 0
    }

    // Hands the jobs of the frame of `slot` its settings, and its culled draws when its
    // preparation follows the frame before, once that frame has completed.
    private mtd takeFrameSlot(slot: *FrameSlot)
    {
        if not slot.early
        {
            swap(ref .drawItems, ref slot.culled)
        }

        .settings = slot.request.settings
    }

    // Moves the lists of the draws whose passes were just declared into `slot`, where the passes
    // read them while they record ([[Renderer.recordedDraws]]), and lets the next frame prepare
    // into the renderer's lists meanwhile.
    private mtd holdDraws(slot: *FrameSlot)
    {
        swap(ref .drawItems, ref slot.items)
        swap(ref .drawPipelines, ref slot.pipelines)
        swap(ref .drawKeys, ref slot.keys)
        swap(ref .transparentKeys, ref slot.transparentKeys)
        if slot.shadowKeys.count < .shadows.views.count * 2
        {
            slot.shadowKeys.resize(.shadows.views.count * 2)
        }

        for ref view, index in .shadows.views
        {
            swap(ref view.keys, ref slot.shadowKeys[index * 2])
            swap(ref view.filterKeys, ref slot.shadowKeys[index * 2 + 1])
        }

        discard slot.declared.raise()
    }

    // Waits for the frame of `slot`, raises the first error of its jobs, and makes the slot free.
    private mtd joinFrame(slot: *FrameSlot) fail
    {
        slot.pending = false
        defer
        {
            slot.jobs.reset()
            .lastMeasure = FrameMeasure.of(ref .frameProfiler)
        }

        defer #fail
        {
            // A job the draw spawned may have failed after the draw itself returned.
            .frameProfiler.abandonFrame()
            .shadows.retainedViews = 0
        }

        try slot.jobs.join()
    }

    // Waits for the frame of `slot` when it is in flight, then tells its owner how it ended.
    private mtd finishFrame(slot: *FrameSlot)
    {
        if not slot.pending
        {
            return
        }

        var failure: String
        catch .joinFrame(slot) as error
        {
            failure = Errors.message(error)
        }

        if let completed = slot.completed
        {
            slot.completed = null
            completed(failure)
        }
    }

    // Waits for the frames of the renderer's own view still in flight, oldest first, and tells
    // their owners how they ended. Call it on the thread that renders before it uses the device
    // itself, or releases what such a frame borrows.
    internal mtd finishFrames()
    {
        for index in .frameSlots.count
        {
            .finishFrame(ref .frameSlots[(.frameSlot + 1 + index) % .frameSlots.count])
        }
    }

    // Reports whether a frame of the renderer's own view is still in flight.
    internal mtd const hasFrameInFlight()->bool
    {
        for slot in .frameSlots where slot.pending
        {
            return true
        }

        return false
    }

    private mtd preparePickingTarget(width, height: u32) fail
    {
        if width == .pickingSize.width and height == .pickingSize.height
        {
            return
        }

        let next = try .device.createTarget({width: width, height: height, format: .Rgba32Float})
        .device.destroyTarget(.pickingTarget)
        .pickingTarget = next
        .pickingSize   = {width, height}
    }

    private func scheduleCamera(graph: *Threading.TaskGraph, world: *const RenderWorld, request: *const RenderView, state: *RenderViewState, frame: *CameraFrame, items: *Array!{DrawItem}, features: *const DeviceFeatures, lighting: bool, viewCount: u64, filter: CullFilter)->Threading.TaskNode
    {
        let body = func|request, frame, features, lighting|(_: Threading.TaskJob) fail
        {
            frame.prepare(request.camera, ref request.settings, deref features, lighting)
        }

        let useWorkers = viewCount > 1 or world.slotCount() >= RenderWorld.CullBatch * 2
        let prepare    = useWorkers ? graph.add(body) : graph.addCaller(body)
        frame.gpuCulling  = filter.active
        frame.gpuClusters = filter.clusters
        let cull = state.culling.schedule(graph, world, ref frame.planes, items, ref state.frameProfiler, viewCount, filter)
        graph.precede(prepare, cull)
        return cull
    }

    // Adds a job that uses the device to `graph`: pinned to the device thread when the renderer
    // has one, run by the thread that runs the graph otherwise.
    private mtd addDeviceJob(graph: *Threading.TaskGraph, body: func||(Threading.TaskJob) fail)->Threading.TaskNode
    {
        if let executor = .deviceThread
        {
            let node = graph.add(body)
            graph.pin(node, executor)
            return node
        }

        return graph.addCaller(body)
    }

    // The draw table contains world transforms, so one upload serves every view of the frame. The
    // frame writes table `table` of the renderer, and the frames that follow use it too. With
    // `culling`, a view of the frame culls on the GPU and the table writes what it reads.
    private mtd scheduleDrawTable(graph: *Threading.TaskGraph, world: *const RenderWorld, profiler: *FrameProfiler, table: u32, culling: bool)->Threading.TaskNode
    {
        let renderer = me
        return .addDeviceJob(graph, func|renderer, world, profiler, table, culling|(_) fail
        {
            let mark = profiler.beginJob("draw table upload")
            defer profiler.endJob(mark)
            renderer.drawTableSlot = table
            try renderer.uploadDrawTable(world, culling)
        })
    }

    private mtd const needsLightingBounds(settings: *const RenderSettings, hasLights: bool)->bool
    {
        return .lighting and
               not settings.neutralLighting and
               (settings.globalIllumination.enabled or (settings.shadows.enabled and (hasLights or settings.solarSky.enabled)))
    }

    // Probes and shadows enclose the live instances, including moved and deformed meshes. An
    // empty world, or one whose lights the settings do not shadow, leaves `bounds` empty.
    private mtd scheduleLightingBounds(graph: *Threading.TaskGraph, world: *const RenderWorld, settings: *const RenderSettings, bounds: *Bounds, profiler: *FrameProfiler)->Threading.TaskNode
    {
        let renderer = me
        let work     = func|renderer, world, settings, bounds, profiler|(_: Threading.TaskJob) fail
        {
            if not world.instanceCount() or not renderer.needsLightingBounds(settings, world.lightCount() != 0)
            {
                return
            }

            let mark = profiler.beginJob("lighting bounds")
            deref bounds = world.bounds()
            profiler.endJob(mark)
        }

        return world.slotCount() >= RenderWorld.CullBatch ? graph.add(work) : graph.addCaller(work)
    }

    // Begins the preparation of a view: its frame record, what its probes and shadows enclose, the
    // camera of its light grid and the retention of its shadow views, leaving in `viewPreparation`
    // what the jobs of the preparation read. It reads the settings, and writes nothing the passes
    // of the frame before read.
    private mtd beginPreparation(request: *const RenderView, cameraFrame: *const CameraFrame, bounds: maybe *const Bounds)
    {
        let neutral = .settings.neutralLighting
        let camera  = request.camera
        let eye     = camera.position()

        // The headlight comes from above and to the left of the viewer, wherever it stands.
        let forward = (camera.target - eye).normalized()
        let right   = forward.cross({0, 1, 0}).normalized()
        let up      = right.cross(forward)
        let toLight = (up * 0.7 - right * 0.4 - forward * 0.6).normalized()

        let prepared = ref .viewPreparation
        deref prepared = {}
        let frame = ref prepared.frame
        frame.viewProjection        = cameraFrame.viewProjection
        frame.inverseViewProjection = frame.viewProjection.inverted()
        frame.cameraPosition        = {eye.x, eye.y, eye.z, 1}
        frame.lightDirection        = {toLight.x, toLight.y, toLight.z, 0}
        frame.lightColor            = {.settings.headlight, .settings.headlight, .settings.headlight, 1}
        let exposure = neutral ? 1_f32 : .settings.exposure.scale
        frame.exposure = {exposure, neutral ? 1_f32 : 0_f32, exposure > 0 ? 1 / exposure : 0, 0}

        prepared.lightingBounds = bounds ? deref bounds : Bounds{}
        let range = camera.depthRange()
        prepared.lightView = {view: cameraFrame.view, projection: cameraFrame.projection, nearPlane: range.nearPlane,
                              farPlane: range.farPlane, width: cameraFrame.width, height: cameraFrame.height,
                              exposure: .settings.exposure.scale}

        // The shadow planning needs to know, before the traced scene is prepared and before the
        // probe volume of the frame begins, whether the frame traces it and whether the fog reads
        // the shadow maps.
        let screenSpace = cameraFrame.screenSpace
        let traced      = .tracesEmissive() or
                          (.wantsGlobalIllumination() and .rayScene.uploaded) or
                          .tracesReflections()
        prepared.tracesShadow = screenSpace and
                                .lighting and
                                not neutral and
                                .settings.shadows.enabled and
                                .settings.shadows.traced.enabled and
                                traced
        prepared.fogShadows = screenSpace and
                              not neutral and
                              .settings.volumetricFog.enabled and
                              .device.features().volumeTextures

        // Casters with opacity sample their textures at the frame's texture bias. Streaming
        // can also replace caster geometry or texture levels independently of the world's pose.
        let streamingImages = .imageStreaming and .imageStreaming.active.items.count != 0
        prepared.mipBias         = cameraFrame.temporalUpscaling ? Math.log2(cast(f32, cameraFrame.width) / cameraFrame.outputWidth) : 0
        prepared.streamingMeshes = .meshStreaming and .meshStreaming.active.items.count != 0
        prepared.retainShadows   = .retainShadowAtlas and
                                   not .activeView.isValid() and
                                   not streamingImages and
                                   not prepared.streamingMeshes
        if not prepared.retainShadows or prepared.mipBias != .shadows.mipBias
        {
            .shadows.retainedViews = 0
        }

        .shadows.mipBias = prepared.mipBias
    }

    // Prepares the environment, the probe volume and the screen-space view of a view whose
    // preparation began, once the frame before has completed: the passes of that frame read them.
    private mtd beginView(world: *const RenderWorld, cameraFrame: *const CameraFrame) fail
    {
        try .prepareFrameEnvironment(world)

        // The scene passes run at the render size; the upscaler brings their result to the output
        // size, the target's, where the passes after it work (std.prism.034).
        .dynamicResolution = cameraFrame.resolution
        .measuredFrame     = cameraFrame.measuredFrame

        let prepared = ref .viewPreparation
        let eye      = prepared.frame.cameraPosition
        if not .settings.neutralLighting
        {
            try .prepareGlobalIllumination()
        }

        if cameraFrame.screenSpace
        {
            .temporal.beginProjected(cameraFrame.outputProjection, cameraFrame.width, cameraFrame.height, cameraFrame.outputWidth, cameraFrame.outputHeight,
                                     .settings.exposure.scale, cameraFrame.jitter, cameraFrame.jitterPhases)
            try .screenSpace.prepare(.device)
            try .screenSpace.writeView(.device, ref .temporal, prepared.frame.viewProjection, cameraFrame.view, cameraFrame.projection, {eye.x, eye.y, eye.z})
        }
        else
        {
            .temporal.reset()
        }
    }

    // Declares, records and submits the passes of a view whose preparation has completed.
    //
    // Given the running job of the frame's graph, the parts of the passes record as jobs of that
    // graph and a device job submits them, so the device thread does not wait for them. Without
    // one, the passes record and submit before the call returns.
    private mtd drawView(job: Threading.TaskJob, world: *const RenderWorld, request: *const RenderView, cameraFrame: *const CameraFrame, picking: TargetHandle) fail
    {
        defer #fail .shadows.retainedViews = 0

        let neutral  = .settings.neutralLighting
        let profiler = ref .frameProfiler

        let camera     = request.camera
        let target     = request.target
        let background = request.background
        let overlays   = request.overlays
        let eye        = camera.position()
        let forward    = (camera.target - eye).normalized()

        let outputWidth  = cameraFrame.outputWidth
        let outputHeight = cameraFrame.outputHeight
        let width        = cameraFrame.width
        let height       = cameraFrame.height
        let upscaling    = width != outputWidth or height != outputHeight

        let prepared             = ref .viewPreparation
        var frame                = prepared.frame
        let outputViewProjection = cameraFrame.outputProjection
        let exposure             = neutral ? 1_f32 : .settings.exposure.scale
        let probeDebug           = cameraFrame.probeDebug
        let screenSpace          = cameraFrame.screenSpace
        let temporalUpscaling    = cameraFrame.temporalUpscaling
        let antiAliasing         = cameraFrame.antiAliasing
        let mipBias              = prepared.mipBias
        let streamingMeshes      = prepared.streamingMeshes
        let retainShadows        = prepared.retainShadows
        let shadowViews          = prepared.shadowViews

        let emissive = prepared.emissive
        let traces   = prepared.traces
        let reflects = prepared.reflects

        // The brightest directional light gets contact shadows, or a traced shadow in place of its
        // shadow map in frames that trace the scene for another pass.
        let tracesShadow = prepared.tracesShadow
        Swag.assert(not tracesShadow or emissive or reflects or traces, "the frame traces the shadow without a traced scene")
        let contacts = screenSpace and
           .lighting and
           .settings.contactShadows.enabled and
           .settings.contactShadows.strength > 0 and
           .settings.contactShadows.maxDistance > 0
        var contactDirection       = Vector3{}
        var contactRadius          = 0_f32
        var contactDirectionalSlot = Swag.U32.Max
        if tracesShadow or contacts
        {
            contactDirectionalSlot = .lightGrid.brightestDirectional()
            if contactDirectionalSlot != Swag.U32.Max
            {
                let light  = .lightGrid.gpuLights[.lightGrid.directional[contactDirectionalSlot]]
                let travel = Vector3{cast #bit (f32, light.words[4]), cast #bit (f32, light.words[5]), cast #bit (f32, light.words[6])}
                contactDirection = travel * -1
                contactRadius    = cast #bit (f32, light.words[19])
            }

            if contactDirectionalSlot != Swag.U32.Max and not tracesShadow
            {
                try .contactShadows.prepare(.device)
            }
        }

        var blendVisibility: TransmissionRegion
        if traces and
           screenSpace and
           .settings.screenSpace.occlusion.enabled and
           .settings.screenSpace.occlusion.radius > 0 and
           .rayStructures.isBuilt()
        {
            blendVisibility = .blendVisibilityRegion(world, frame.viewProjection, width, height)
        }

        .postProcessing = not neutral and
                          (.settings.bloom.intensity > 0 or .settings.autoExposure.enabled) and
                          PostProcess.isSupported(.device)
        if .postProcessing
        {
            if not .post.isCreated()
            {
                .post = try PostProcess.create(.device)
            }

            .post.prepare(outputWidth, outputHeight, .settings.bloom)
        }

        var glassBounds:  Bounds
        var transmission: {needed: bool, backgroundDraws: u32, glossy: bool}
        if not neutral
        {
            transmission = .transmissionDraws(world, eye, forward, reflects ? ref glassBounds : null)
        }

        let transmits  = transmission.needed
        let opaqueCopy = (antiAliasing or temporalUpscaling) and
                         .transparentKeys.count and
                         .settings.screenSpace.antiAliasing.transparencyResponse > 0
        if screenSpace
        {
            try .screenSpace.prepareEffects(.device, cast(string, FullScreenShader), ref .settings, antiAliasing, reflects, opaqueCopy)
        }

        // Sharpening and output overlays run at the resolved size.
        let resolved  = antiAliasing or upscaling
        let sharpness = resolved ? .settings.resolution.sharpness : 0
        if upscaling
        {
            try .upscaler.prepareUpscale(.device, temporalUpscaling)
        }

        // Temporal upscaling samples the material textures at the levels of the output size.
        frame.viewport = {cast(f32, width), cast(f32, height), transmits ? Math.sqrt(cast(f32, width) * height) : 0, mipBias}

        // The frame takes the slot of the oldest frame in flight, once the GPU has finished it.
        let waiting = profiler.beginWait("frame wait")
        let slot    = try .beginViewFrame()
        profiler.endJob(waiting)
        profiler.beginFrame(.device, slot)
        let slotting = profiler.beginJob("draw slots")
        try .writeDrawSlots(slot, prepared.shadowViews)
        try .writeMeshClusters(slot)
        try .prepareCulledDraws(world, cameraFrame, slot, screenSpace)
        try .prepareShadowCulledDraws(world, slot, shadowViews)
        profiler.endJob(slotting)
        if .lighting and not neutral
        {
            let writing = profiler.beginJob("light data")
            try .writeLightData(slot)
            profiler.endJob(writing)
        }

        if screenSpace
        {
            try .previousTransforms.update(.device, world, ref .temporal)
        }

        if .visibilityFrame
        {
            try .writeVisibilityDraws(screenSpace)
        }

        let declaring = profiler.beginJob("declare passes")

        // The passes and their recorders live in the renderer: the jobs that record them may run
        // after this function returns.
        let passes = .resetViewPasses()
        let pickingPass          = ref passes.pickingPass
        let palettePass          = ref passes.palettePass
        let clusterPass          = ref passes.clusterPass
        let depthPass            = ref passes.depthPass
        let gbufferPass          = ref passes.gbufferPass
        let secondDepthPass      = ref passes.secondDepthPass
        let secondGBufferPass    = ref passes.secondGBufferPass
        let forwardPass          = ref passes.forwardPass
        let visibilityPass       = ref passes.visibilityPass
        let secondVisibilityPass = ref passes.secondVisibilityPass
        let overlayContext       = ref passes.overlayContext
        let copyPass             = ref passes.copyPass
        let transparentPass      = ref passes.transparentPass
        let behindGlass          = ref passes.behindGlass
        let overlappingBack      = ref passes.overlappingBack
        let overlappingFront     = ref passes.overlappingFront
        let betweenPanes         = ref passes.betweenPanes
        let rearPane             = ref passes.rearPane
        let rearCopyPass         = ref passes.rearCopyPass
        let paneDepthPass        = ref passes.paneDepthPass
        let rearDepthPass        = ref passes.rearDepthPass
        let paneKeys             = ref passes.paneKeys
        let blendKeys            = ref passes.blendKeys
        let blendOcclusion       = ref passes.blendOcclusion
        let blendOcclusionFilter = ref passes.blendOcclusionFilter
        let glassReflections     = ref passes.glassReflections
        let glassHistory         = ref passes.glassHistory
        let glassSpatial         = ref passes.glassSpatial
        let glassRefraction      = ref passes.glassRefraction
        let outputPass           = ref passes.outputPass
        deref palettePass      = JointPalettePass{.deformation.palettePipeline, .deformation.captured()}
        deref clusterPass      = LightClusterPass.of(ref .lightGrid)
        deref depthPass        = DepthPrepass{renderer: me, world: world, frame: frame}
        deref gbufferPass      = GBufferPass{renderer: me, world: world, frame: frame, temporal: {.temporal.viewProjection, .temporal.previousViewProjection}}
        deref forwardPass      = ForwardPass{renderer: me, world: world, frame: frame}
        deref visibilityPass   = VisibilityPass{renderer: me, world: world, frame: frame}
        deref copyPass         = TransmissionCopyPass{pipeline: .copyPipeline, downsample: .downsamplePipeline, sampler: .clampEntry}
        copyPass.constants.background = backgroundRadiance(background, .settings.background == .Environment)
        deref transparentPass  = TransparentPass{renderer: me, world: world, frame: frame, background: copyPass.constants.background}
        deref overlappingBack  = deref transparentPass
        deref overlappingFront = deref transparentPass
        deref betweenPanes     = deref transparentPass
        deref rearPane         = deref transparentPass
        deref paneDepthPass    = TransmissionDepthPass{renderer: me, world, frame: frame}
        deref outputPass       = ToneMapPass{pipeline: .toneMapPipeline, sampler: .clampEntry.index}
        outputPass.constants.background = background
        outputPass.constants.toneMapper = cast(s32, .settings.toneMapper)
        outputPass.constants.dither     = displayStep(try .device.targetDesc(target).format)
        if overlays.count
        {
            let range = camera.depthRange()
            with overlayContext
            {
                .viewProjection        = frame.viewProjection
                .inverseViewProjection = frame.inverseViewProjection
                .outputViewProjection  = outputViewProjection
                .eye                   = eye
                .nearPlane             = range.nearPlane
                .farPlane              = range.farPlane
                .exposure              = exposure
                .width                 = width
                .height                = height
                .outputWidth           = outputWidth
                .outputHeight          = outputHeight
                .frameSlot             = slot
                .framesInFlight        = me.frames.count()
                .frameIndex            = me.frames.frameCount() - 1
            }
        }

        let depthSlot     = try .prepareStreamingDepth(world, cameraFrame, camera)
        let depthFeedback = ref passes.depthFeedback
        let depthReadback = ref passes.depthReadback

        // Every reader of the scene color reads its samples resolved with tone-mapped weights,
        // so bright edges ramp as they do once tone mapped (shaders/sceneresolve.frag).
        let samples        = Math.max(.settings.samples, 1)
        let sceneColorDesc = TargetDesc{width: width,
                                        height: height,
                                        samples: samples,
                                        format: .Rgba16Float,
                                        sampled: true,
                                        sampledDepth: (depthSlot != null or .gpuCulling.occludes) and not screenSpace,
                                        resolve: samples > 1 ? .resolvePipeline : PipelineHandle{}}
        overlayContext.sceneAttachments = {color: sceneColorDesc.format, samples: sceneColorDesc.samples}

        // One recorder per declared pass, in order: the shadow views first, as the shading passes
        // read the atlas they draw.
        let shadowPasses = ref passes.shadowPasses
        for index in shadowViews where not .shadows.views[index].retained
        {
            let view = ref .shadows.views[index]
            var shadowFrame = frame
            shadowFrame.viewProjection = view.viewProjection
            shadowPasses.add(ShadowPass{renderer: me, world: world, keys: view.keys.toSlice(), slots: view.keySlots, tile: view.tile, frame: shadowFrame, culled: .viewState.shadowCulling.drawsOf(index),
                                        clusters: .shadowClustersOf(index), cut: .gpuCulling.captured()})
        }

        let filterPasses = ref passes.filterPasses
        if .thinShadows
        {
            filterPasses.reserve(2 * shadowPasses.count)
        }

        let filterTargets = ref passes.filterTargets
        let recorders     = ref passes.recorders

        // The previous frame predicts the number of passes without keeping borrowed pointers.
        recorders.reserve(.graph.passes.count)
        .overlayRecorders.clear()
        .overlayOutput.clear()
        .overlayScreen.clear()
        .beginViewGraph()
        with let graph = ref .graph
        {
            .reserveRecords()
            .itemsPerList = me.settings.drawsPerList
            .balancing    = me.settings.balanceLists
            .aliasing     = me.settings.aliasTransients
            let sceneColor = .createTarget("scene color", sceneColorDesc, descriptors: true)
            let display    = .importTarget("display", target)
            var inputs:       Array!{GraphResource}
            var inputTargets: Array!{TargetHandle}
            for input in me.targetTextures where not inputTargets.contains(input.target)
            {
                inputTargets.add(input.target)
                inputs.add(.importTarget("view texture", input.target))
            }

            func readViewTextures(graph: *RenderGraph, pass: GraphPass, inputs: [..] const GraphResource)
            {
                for input in inputs
                {
                    graph.read(pass, input)
                }
            }

            // Joint poses become joint matrices before any pass draws them.
            if palettePass.frame.pending
            {
                let pass = .addPass("joint palettes", .Compute)
                .use(pass, .importBuffer("deformation", palettePass.frame.buffer), .StorageWrite)
                recorders.add(palettePass)
            }

            // The lights of each cluster, listed on the GPU before any pass reads them; the graph
            // returns the light data to its resting state right after.
            if me.lighting and not neutral and me.lightGrid.clustersOnGpu
            {
                clusterPass.data = .importBuffer("light data", me.lightGrid.buffer)
                let pass = .addPass("light clusters", .Compute)
                .write(pass, clusterPass.data)
                recorders.add(clusterPass)
            }

            if picking.isValid()
            {
                deref pickingPass = {renderer: me, world: world, frame: frame, target: .importTarget("picking", picking)}
                pickingPass.frame.viewProjection = outputViewProjection
                pickingPass.frame.viewport       = {outputWidth, outputHeight, 0, 0}
                let pass = .addPass("picking")
                readViewTextures(graph, pass, inputs.toSlice())
                .write(pass, pickingPass.target)
                recorders.add(pickingPass)
            }

            // Refresh the tiles that need drawing before the shading passes sample the atlas.
            var atlas: GraphResource
            if shadowViews
            {
                // The atlas returns to shader read between views and frames.
                atlas = .importTexture("shadow atlas", me.shadows.atlas, .ShaderRead)

                for index in shadowViews where me.shadows.views[index].filtered
                {
                    let view   = ref me.shadows.views[index]
                    var previous: GraphResource
                    let layers = view.secondEntry.isValid() ? 2 : 1
                    for layer in layers
                    {
                        let target = layer == 0 ? view.filterTarget : view.secondFilter
                        let filter = .importTarget("shadow transmission", target, .ShaderRead)
                        filterTargets.add(filter)
                        if view.retained
                        {
                            continue
                        }

                        var lightFrame = frame
                        lightFrame.viewProjection        = view.viewProjection
                        lightFrame.inverseViewProjection = view.viewProjection.inverted()
                        // The filter pass uses the spare pair for the layer to peel.
                        lightFrame.emissiveLighting[2] = layer == 0 ? 0 : view.filterEntry.index
                        lightFrame.emissiveLighting[3] = me.clampEntry.index
                        let pass = .addPass("shadow transmission")
                        readViewTextures(graph, pass, inputs.toSlice())
                        if layer != 0
                        {
                            .read(pass, previous)
                        }

                        .write(pass, filter)
                        previous = filter
                        .splitPass(pass, cast(u32, view.filterKeys.count))
                        filterPasses.add(ShadowFilterPass{me, world, view.filterKeys.toSlice(), view.filterSlots, lightFrame, filter})
                        recorders.add(filterPasses.backPtr())
                    }
                }

                // The cut of the clusters on the GPU comes before the shadow passes when they draw
                // some of its buckets.
                let shadowCulled = me.declareShadowCulling(graph, recorders)
                var shadowCut: GraphResource
                if me.gpuCulling.clusters and not me.gpuCulling.shadowBuckets.isEmpty()
                {
                    shadowCut = me.declareClusterCut(graph, recorders)
                }

                for ref pass in shadowPasses
                {
                    pass.atlas = atlas
                    let shadow = .addPass("shadow")
                    readViewTextures(graph, shadow, inputs.toSlice())
                    readCulledDraws(graph, shadow, shadowCulled)
                    if pass.clusters.count
                    {
                        readCulledDraws(graph, shadow, shadowCut)
                    }

                    .use(shadow, atlas, .DepthTarget)
                    .splitPass(shadow, pass.itemCount())
                    recorders.add(pass)
                }
            }

            // Import the traced scene and schedule any pending acceleration structure builds.
            var top: GraphResource
            if emissive or reflects or traces
            {
                top = me.rayStructures.declare(graph, recorders)
            }

            if not blendVisibility.isEmpty() and top.isValid()
            {
                if not me.transparentVisibilityPipeline.isValid()
                {
                    me.transparentVisibilityPipeline = try TransparentVisibilityPass.createPipeline(me.device)
                }

                if not me.transparentVisibilityFilterPipeline.isValid()
                {
                    me.transparentVisibilityFilterPipeline = try TransparentVisibilityPass.createFilterPipeline(me.device)
                }

                let spacing            = me.globalIllumination.volume.spacing[0]
                let occlusion          = nearFieldSettings(me.settings.screenSpace, spacing).occlusion
                let temporalVisibility = antiAliasing or temporalUpscaling
                let sampleFrame        = temporalVisibility ? me.globalIllumination.volume.frame : 0
                deref blendOcclusion = TransparentVisibilityPass{pipeline: me.transparentVisibilityPipeline,
                                                                 constants: me.rayScene.constants()}
                blendOcclusion.declare(graph, top, width, height, blendVisibility, occlusion.resolution, occlusion.radius, sampleFrame, streamingMeshes, temporalVisibility)
                transparentPass.frame.indirectOcclusion[2] = cast #bit (u32, occlusion.radius)
                recorders.add(blendOcclusion)

                let hasPrevious = temporalVisibility and
                                  me.temporal.valid and
                                  me.transparentVisibilityFrame + 1 == me.temporal.frameIndex
                var filterConstants = TransparentVisibilityFilterConstants{reach: occlusion.radius}
                if hasPrevious
                {
                    let previous = TemporalState.jittered(me.temporal.previousViewProjection, me.temporal.previousJitter)
                    filterConstants.clipToPrevious = frame.inverseViewProjection.multiplied(previous)
                    filterConstants.depthScale     = -cameraFrame.projection.m[2, 2]
                    filterConstants.depthOffset    = cameraFrame.projection.m[3, 2]
                }

                if temporalVisibility
                {
                    me.transparentVisibilityFrame = me.temporal.frameIndex
                }

                transparentPass.visibility = blendOcclusion.filter(graph,
                                                                   me.transparentVisibilityFilterPipeline,
                                                                   filterConstants,
                                                                   temporalVisibility,
                                                                   hasPrevious,
                                                                   blendOcclusionFilter)
                recorders.add(blendOcclusionFilter)
            }

            // Global illumination (std.prism.023): the probes the frame updates are traced,
            // relocated and blended; shading reads the volume.
            var probes = ProbeResources{}
            if me.globalIllumination.active
            {
                if traces
                {
                    probes = me.globalIllumination.declare(graph, recorders, me.rayScene.constants(), top)
                }
                else
                {
                    probes = me.globalIllumination.declareRead(graph)
                }
            }

            if reflects and transmits and me.settings.tracedReflections.distance > 0
            {
                if not me.glassReflectionPipeline.isValid()
                {
                    me.glassReflectionPipeline = try TracedReflections.createGlassPipeline(me.device)
                }

                let volume      = probes.irradiance.isValid() ? me.globalIllumination.probeVolumeIndex() : 0
                let localLights = try me.glassReflectionLights.prepare(me.device, me.rayScene.frameLocalLights.toSlice())
                let sampleFrame = antiAliasing or temporalUpscaling ? cast(u32, me.temporal.frameIndex & 4095) : 0
                let reuseGlossy = transmission.glossy and
                                  (antiAliasing or temporalUpscaling) and
                                  me.settings.tracedReflections.maxRoughness > GlassReflectionPass.GlossyThreshold
                let viewIndex = reuseGlossy ? me.screenSpace.viewDescriptor.index : 0
                deref glassReflections = GlassReflectionPass{pipeline: me.glassReflectionPipeline,
                                                             constants: {me.rayScene.constants(), localLights, sampleFrame, viewIndex}}
                glassReflections.declare(graph, top, probes, volume, width, height, me.settings.tracedReflections, glassBounds, frame.viewProjection)
                transparentPass.reflections = glassReflections.output
                transparentPass.frame.glassTextures[1] = glassReflections.constants.trace.passTables[2]
                transparentPass.frame.glassTextures[2] = glassReflections.grid[0]
                transparentPass.frame.glassTextures[3] = glassReflections.grid[1]
                recorders.add(glassReflections)
            }

            // Emissive lighting: the light of the emissive triangles at the surface of each pixel.
            var emissiveRadiance: GraphResource
            if emissive
            {
                let lighting                  = ref me.emissiveLighting
                let names:   [5] string       = ["emissive surfaces", "emissive previous surfaces", "emissive temporal reservoirs", "emissive reservoirs", "emissive radiance"]
                let buffers: [5] BufferHandle = [lighting.surfaces[lighting.current], lighting.surfaces[1 - lighting.current], lighting.temporal, lighting.history, lighting.radiance]
                let traced                    = .addPass("emissive lighting", .Compute)
                if top.isValid()
                {
                    .read(traced, top)
                }

                for i in 5
                {
                    lighting.pass.buffers[i] = .importBuffer(names[i], buffers[i])
                    .write(traced, lighting.pass.buffers[i])
                }

                emissiveRadiance = lighting.pass.buffers[4]
                recorders.add(ref lighting.pass)
            }

            // The instances culled on the GPU, before any pass draws them.
            let culled = me.declareInstanceCulling(graph, recorders)

            // Screen-space lighting (std.prism.023) draws the G-buffer of the opaque and masked
            // draws first.
            var gbuffer: GraphResource
            if screenSpace
            {
                gbuffer = .createTarget("g-buffer", ScreenSpaceLighting.gbufferDesc(width, height, me.device.features().maxColorImages >= 3), true)
                gbufferPass.gbuffer = gbuffer
                let gbufferWrite = .addPass("g-buffer")
                readViewTextures(graph, gbufferWrite, inputs.toSlice())
                readCulledDraws(graph, gbufferWrite, culled)
                .write(gbufferWrite, gbuffer)
                .splitPass(gbufferWrite, gbufferPass.itemCount())
                recorders.add(gbufferPass)

                // The instances the second phase of occlusion culling finds visible.
                if me.declareInstanceOcclusion(graph, recorders, gbuffer, width, height, 1)
                {
                    deref secondGBufferPass = deref gbufferPass
                    secondGBufferPass.second = true
                    let second = .addPass("g-buffer, second phase")
                    readViewTextures(graph, second, inputs.toSlice())
                    readCulledDraws(graph, second, culled)
                    .read(second, gbuffer)
                    .write(second, gbuffer)
                    .splitPass(second, secondGBufferPass.itemCount())
                    recorders.add(secondGBufferPass)
                }
            }

            // The visibility buffer, when the frame has one, holds the draw and triangle of each
            // opaque pixel (std.prism.028).
            var visibility: GraphResource
            var raster:     VisibilityRasterFrame
            var tiles:      VisibilityTileFrame
            if me.visibilityFrame and sceneColorDesc.samples == 1
            {
                visibility            = .createTarget("visibility buffer", VisibilityPass.targetDesc(width, height), descriptors: true)
                raster                = try me.declareVisibilityRaster(graph, recorders, ref passes.visibilityRaster, frame, culled, width, height)
                visibilityPass.target = visibility
                visibilityPass.tail   = raster.tail
                let drawn = .addPass("visibility")
                readViewTextures(graph, drawn, inputs.toSlice())
                readCulledDraws(graph, drawn, culled)
                .write(drawn, visibility)
                readVisibilityTail(graph, drawn, raster)
                .splitPass(drawn, visibilityPass.itemCount())
                recorders.add(visibilityPass)

                // In place of the depth prepass, it draws the instances the second phase of
                // occlusion culling finds visible; the G-buffer drew them in the screen-space path.
                if not gbuffer.isValid() and me.declareInstanceOcclusion(graph, recorders, visibility, width, height, 1, raster.texels)
                {
                    deref secondVisibilityPass = deref visibilityPass
                    secondVisibilityPass.second = true
                    secondVisibilityPass.tail   = try me.declareVisibilitySecondRaster(graph, recorders, ref passes.visibilityRaster, culled, raster)
                    let second = .addPass("visibility, second phase")
                    readViewTextures(graph, second, inputs.toSlice())
                    readCulledDraws(graph, second, culled)
                    if secondVisibilityPass.tail.isValid()
                    {
                        .use(second, secondVisibilityPass.tail, .IndirectArgument)
                        .read(second, secondVisibilityPass.tail)
                    }

                    .read(second, visibility)
                    .write(second, visibility)
                    .splitPass(second, secondVisibilityPass.itemCount())
                    recorders.add(secondVisibilityPass)
                }

                if raster.isValid()
                {
                    me.declareVisibilityMerge(graph, recorders, ref passes.visibilityRaster, visibility, raster)
                }

                tiles = try me.declareVisibilityTiles(graph, recorders, ref passes.visibilityClassify, visibility, raster, culled, width, height)
            }

            // Opaque: visibility first, then shading of what stays visible. A single-sampled scene
            // color takes the depth the G-buffer or the visibility buffer drew instead of drawing
            // it again.
            if gbuffer.isValid() and sceneColorDesc.samples == 1
            {
                recorders.add(me.screenSpace.declareDepthCopy(graph, gbuffer, sceneColor))
            }
            else if raster.isValid()
            {
                recorders.add(me.declareVisibilityDepth(graph, ref passes.visibilityRaster, raster, sceneColor))
            }
            else if visibility.isValid()
            {
                try me.screenSpace.prepareDepthCopy(me.device, cast(string, FullScreenShader))
                recorders.add(me.screenSpace.declareDepthCopy(graph, visibility, sceneColor))
            }
            else
            {
                depthPass.color = sceneColor
                let prepass = .addPass("depth prepass")
                readViewTextures(graph, prepass, inputs.toSlice())
                readCulledDraws(graph, prepass, culled)
                .write(prepass, sceneColor)
                .splitPass(prepass, depthPass.itemCount())
                recorders.add(depthPass)

                // The instances the second phase of occlusion culling finds visible.
                if me.declareInstanceOcclusion(graph, recorders, sceneColor, width, height, sceneColorDesc.samples)
                {
                    deref secondDepthPass = deref depthPass
                    secondDepthPass.second = true
                    let second = .addPass("depth prepass, second phase")
                    readViewTextures(graph, second, inputs.toSlice())
                    readCulledDraws(graph, second, culled)
                    .read(second, sceneColor)
                    .write(second, sceneColor)
                    .splitPass(second, secondDepthPass.itemCount())
                    recorders.add(secondDepthPass)
                }
            }

            if depthSlot
            {
                let depth  = gbuffer.isValid() ? gbuffer : sceneColor
                let output = .importBuffer("streaming depth tiles", depthSlot.output)
                let target = .importBuffer("streaming depth readback", depthSlot.readback, .CopyDest)
                let reduce = .addPass("streaming depth tiles", .Compute)
                .use(reduce, depth, .DepthRead)
                .write(reduce, output)
                deref depthFeedback = {pipeline: me.streamDepth, sampler: me.defaultEntry, depth, output, slot: depthSlot}
                recorders.add(depthFeedback)

                let copy = .addPass("streaming depth readback", .Copy)
                .use(copy, output, .CopySource)
                .use(copy, target, .CopyDest)
                deref depthReadback = {output, target, slot: depthSlot, copy: true}
                recorders.add(depthReadback)
            }

            // Then the screen-space passes that read the G-buffer, whose results the forward pass
            // shades with.
            if screenSpace
            {
                let screenSettings = me.globalIllumination.active ? nearFieldSettings(me.settings.screenSpace, me.globalIllumination.volume.spacing[0]) : me.settings.screenSpace
                me.screenSpace.probes      = probes.irradiance.isValid() ? ScreenProbes{me.globalIllumination.probeVolumeIndex(), me.globalIllumination.probeDataIndex(), probes} : ScreenProbes{}

                // The occlusion traces the scene only in frames that prepared it for another pass.
                let tracesOcclusion = screenSettings.occlusion.traced and (emissive or reflects or traces)
                me.screenSpace.occlusionTracing = tracesOcclusion ? ScreenOcclusionTracing{true, me.rayScene.constants(), top} : ScreenOcclusionTracing{}
                forwardPass.screenLighting = me.screenSpace.declare(ref me.graph, screenSettings, gbuffer, width, height, me.temporal.valid)
                if contactDirectionalSlot != Swag.U32.Max and tracesShadow
                {
                    let tracing = ScreenShadowTracing{true, me.rayScene.constants(), top, contactDirection, contactRadius}
                    forwardPass.screenLighting.contactLightSlot = contactDirectionalSlot
                    forwardPass.screenLighting.contactShadows   = me.screenSpace.declareTracedShadow(ref me.graph, screenSettings, me.settings.shadows.traced, tracing, width, height)
                    forwardPass.screenLighting.tracedShadow     = true
                }
                else if contactDirectionalSlot != Swag.U32.Max
                {
                    forwardPass.screenLighting.contactLightSlot = contactDirectionalSlot
                    forwardPass.screenLighting.contactShadows   = me.contactShadows.declare(ref me.graph, gbuffer, me.settings.contactShadows, contactDirection, me.screenSpace.viewDescriptor.index, width, height, ref me.screenSpace.dispatches)
                }

                for ref dispatch in me.screenSpace.dispatches
                {
                    recorders.add(dispatch)
                }

                if glassReflections.motion.isValid()
                {
                    if not me.glassHistoryPipeline.isValid()
                    {
                        me.glassHistoryPipeline = try GlassReflectionPass.createHistoryPipeline(me.device)
                    }

                    if not me.glassSpatialPipeline.isValid()
                    {
                        me.glassSpatialPipeline = try GlassReflectionPass.createSpatialPipeline(me.device)
                    }

                    // Camera reprojection alone cannot follow a moved reflected placement.
                    let hasPrevious = me.temporal.valid and
                                      me.glassHistoryFrame + 1 == me.temporal.frameIndex and
                                      world.placementRevision == me.temporal.previousRevision
                    let history = glassReflections.resolveHistory(graph,
                                                                  me.glassHistoryPipeline,
                                                                  me.screenSpace.cut,
                                                                  me.glassHistoryOrigin,
                                                                  hasPrevious,
                                                                  glassHistory)
                    transparentPass.reflections   = history.radiance
                    transparentPass.filteredGlass = glassReflections.resolveSpatial(graph,
                                                                                    me.glassSpatialPipeline,
                                                                                    history.radiance,
                                                                                    history.placements,
                                                                                    glassSpatial)
                    transparentPass.frame.glassTextures[1] |= 0x80000000
                    me.glassHistoryFrame  = me.temporal.frameIndex
                    me.glassHistoryOrigin = glassReflections.grid[0]
                    recorders.add(glassHistory)
                    recorders.add(glassSpatial)
                }
            }

            // Traced reflections (std.prism.023): rays through the traced scene for the rough
            // lobes and for the rays the screen misses, composed with the screen-space reflections
            // into the reflection input of the shading.
            if reflects
            {
                var cache = probes.cache
                if not cache.isValid() and me.globalIllumination.cache.buffer.isValid()
                {
                    cache = graph.importBuffer("probe radiance cache", me.globalIllumination.cache.buffer)
                }

                with forwardPass.screenLighting
                {
                    .reflections = me.tracedReflections.declare(graph,
                                                                ref me.screenSpace,
                                                                me.settings.screenSpace,
                                                                .reflections,
                                                                me.rayScene.constants(),
                                                                top,
                                                                probes,
                                                                me.globalIllumination.probeVolumeIndex(),
                                                                cache,
                                                                width,
                                                                height,
                                                                me.temporal.valid)
                }

                recorders.add(ref me.tracedReflections.trace)
                for ref dispatch in me.tracedReflections.dispatches
                {
                    recorders.add(dispatch)
                }
            }

            forwardPass.color            = sceneColor
            forwardPass.visibility       = visibility
            forwardPass.visibilityRaster = raster
            forwardPass.visibilityTiles  = tiles
            let shaded = .addPass("forward")
            readViewTextures(graph, shaded, inputs.toSlice())
            readCulledDraws(graph, shaded, culled)
            .read(shaded, sceneColor)
            if visibility.isValid()
            {
                .read(shaded, visibility)
            }
            if raster.isValid()
            {
                .read(shaded, raster.texels)
            }

            if tiles.isValid()
            {
                .read(shaded, tiles.decoded)
                .read(shaded, tiles.lists)
                .use(shaded, tiles.arguments, .IndirectArgument)
                .read(shaded, tiles.arguments)
            }
            if atlas.isValid()
            {
                .read(shaded, atlas)
            }

            for filter in filterTargets
            {
                .read(shaded, filter)
            }

            if probes.irradiance.isValid()
            {
                .read(shaded, probes.irradiance)
                .read(shaded, probes.visibility)
                .read(shaded, probes.data)
            }

            with forwardPass.screenLighting
            {
                if .occlusion.isValid()
                {
                    graph.read(shaded, .occlusion)
                }

                if .reflections.isValid()
                {
                    graph.read(shaded, .reflections)
                }

                if .diffuse.isValid()
                {
                    graph.read(shaded, .diffuse)
                }

                if .contactShadows.isValid()
                {
                    graph.read(shaded, .contactShadows)
                }
            }

            if emissiveRadiance.isValid()
            {
                .read(shaded, emissiveRadiance)
            }

            .write(shaded, sceneColor)
            .splitPass(shaded, forwardPass.itemCount())
            recorders.add(forwardPass)

            // The medium in front of the opaque scene, blended over it before the overlays and the
            // transparent surfaces, which apply it at their own depth.
            if screenSpace and
               not neutral and
               me.settings.volumetricFog.enabled and
               me.device.features().volumeTextures
            {
                // The fog scatters the lights of the light grid with their shadows; the headlight
                // stands in for them in a world without any, as it does for the surfaces.
                var lighting = FogLighting{sky: me.frameEnvironment, exposure: frame.exposure.x}
                if me.lighting and me.lightGrid.descriptor.isValid() and me.lightGrid.lightCount()
                {
                    lighting.lights    = true
                    lighting.lightData = me.lightGrid.descriptor.index
                    if atlas.isValid()
                    {
                        lighting.atlas      = atlas
                        lighting.atlasEntry = me.shadows.atlasEntry.index
                    }
                }
                else
                {
                    let headlight = Vector3{frame.lightDirection.x, frame.lightDirection.y, frame.lightDirection.z}
                    lighting.towardLight   = headlight
                    lighting.lightRadiance = Vector3{me.settings.headlight, me.settings.headlight, me.settings.headlight}
                }

                let fog = try me.screenSpace.declareVolumetricFog(me.device,
                                                                  graph,
                                                                  cameraFrame,
                                                                  sceneColor,
                                                                  gbuffer,
                                                                  me.settings.volumetricFog,
                                                                  lighting,
                                                                  world,
                                                                  me.temporal.valid,
                                                                  recorders)
                if fog.isValid()
                {
                    transparentPass.fog = fog.volume
                    transparentPass.frame.fogVolume = fog.words
                    transparentPass.frame.fogView   = fog.view
                }
            }

            // Overlays declare their passes over the opaque scene, before anything is recorded.
            var overlayGraph = OverlayGraph{graph: graph, color: sceneColor,
                                            recorders: ref me.overlayRecorders, output: ref me.overlayOutput, screen: ref me.overlayScreen}
            for overlay in overlays
            {
                try overlay.declare(me.device, overlayContext, ref overlayGraph)
            }

            for ref recorder in me.overlayRecorders
            {
                recorders.add(recorder)
            }

            // The reactive mask compares the final scene against its opaque color.
            if opaqueCopy
            {
                recorders.add(me.screenSpace.declareOpaqueCopy(graph, sceneColor, width, height))
            }

            // Draw the blends wholly behind the glass before capturing the transmission source.
            let transparent = me.transparentKeys.toSlice()
            deref behindGlass = deref transparentPass
            behindGlass.keys          = transparent[0 until transmission.backgroundDraws]
            behindGlass.reflections   = {}
            behindGlass.filteredGlass = {}
            transparentPass.keys      = transparent[transmission.backgroundDraws until transparent.count]

            let orderedAlpha = not me.settings.neutralLighting and
                               me.settings.samples == 1 and
                               me.alphaClearPipeline.isValid() and
                               AlphaResources.supports(me.device.features(), width, height)
            var alphaStages: [6] bool

            let partitioned = transmits and
                              me.settings.samples == 1 and
                              me.device.features().sampledDepth and
                              me.partitionTransmission(transparentPass.keys, paneKeys, blendKeys)
            let splitsAlpha = partitioned and not blendKeys.isEmpty()
            var overlap: TransmissionRegion
            if partitioned and (not splitsAlpha or orderedAlpha)
            {
                overlap = me.paneOverlap(world, paneKeys.toSlice(), blendKeys.toSlice(), frame.viewProjection, width, height)
            }

            let layersPanes = not overlap.isEmpty()
            var paneDepth: GraphResource
            if (splitsAlpha or layersPanes) and try me.preparePaneDepth(paneKeys.toSlice())
            {
                paneDepth = .createTexture("pane depth", {width, height, format: .Depth32Float, renderable: true, mipmaps: false})
                paneDepthPass.keys  = paneKeys.toSlice()
                paneDepthPass.depth = paneDepth
                let depthPass = .addPass("transmission depth")
                readViewTextures(graph, depthPass, inputs.toSlice())
                .use(depthPass, paneDepth, .DepthTarget)
                recorders.add(paneDepthPass)
            }

            // Alpha fragments shade on either side of the nearest pane. Pixels with no pane
            // keep their overlapping alpha fragments in the final pass.
            if paneDepth.isValid() and splitsAlpha
            {
                deref overlappingBack = deref behindGlass
                if orderedAlpha
                {
                    // Draws wholly behind the panes enter the same ordered layers as the
                    // clipped fragments. They also fill the copy outside the pane silhouettes.
                    let overlappingCount = blendKeys.count
                    blendKeys.add(behindGlass.keys)
                    let prepared = try me.prepareAlphaCapture(blendKeys.toSlice())
                    blendKeys.resize(overlappingCount)
                    if prepared
                    {
                        overlappingBack.unclipped = behindGlass.keys
                        behindGlass.keys = []
                        alphaStages[1]   = true
                        alphaStages[5]   = true
                    }
                }

                deref overlappingFront = deref behindGlass
                overlappingFront.keys      = blendKeys.toSlice()
                overlappingFront.paneDepth = paneDepth
                overlappingBack.keys       = overlappingFront.keys
                overlappingBack.paneDepth  = paneDepth
                overlappingBack.paneClip   = .AlphaBehind
                transparentPass.keys       = paneKeys.toSlice()
            }

            if paneDepth.isValid() and layersPanes and (not splitsAlpha or alphaStages[1])
            {
                var rearDepth: GraphResource
                if splitsAlpha
                {
                    rearDepth             = .createTexture("second pane depth", {width, height, format: .Depth32Float, renderable: true, mipmaps: false})
                    deref rearDepthPass = deref paneDepthPass
                    rearDepthPass.depth   = rearDepth
                    rearDepthPass.nearest = paneDepth
                    let depthPass = .addPass("second transmission depth")
                    readViewTextures(graph, depthPass, inputs.toSlice())
                    .read(depthPass, paneDepth)
                    .use(depthPass, rearDepth, .DepthTarget)
                    recorders.add(rearDepthPass)

                    overlappingBack.rearDepth = rearDepth
                    deref betweenPanes = deref overlappingFront
                    betweenPanes.rearDepth    = rearDepth
                    betweenPanes.paneClip     = .AlphaBetween
                    alphaStages[3]            = true
                }

                // The second copy includes the rear refraction and any alpha in front of it.
                deref rearPane = deref transparentPass

                // The reflection grid belongs to the nearest pane.
                rearPane.reflections      = {}
                rearPane.filteredGlass    = {}
                rearPane.paneDepth        = paneDepth
                rearPane.paneClip         = .RearGlass
                rearPane.rearDepth        = rearDepth
                transparentPass.paneDepth = paneDepth
                transparentPass.paneClip  = .NearestGlass
            }

            if orderedAlpha
            {
                if transmits
                {
                    alphaStages[0] = try me.prepareAlphaCapture(behindGlass.keys)
                }
                else
                {
                    alphaStages[4] = try me.prepareAlphaCapture(transparentPass.keys)
                }
            }

            if reflects and
               transmits and
               gbuffer.isValid() and
               sceneColorDesc.samples == 1
            {
                let volume = me.glassRefractionRegion(world, frame.viewProjection, width, height)
                let region = volume.region
                if not region.isEmpty()
                {
                    if not me.glassRefractionPipeline.isValid()
                    {
                        me.glassRefractionPipeline = try GlassRefractionPass.createPipeline(me.device)
                    }

                    let strength    = Math.min(1.0, cast(f32, GlassRefractionPass.PixelBudget - GlassRefractionPass.workPixels(region)) / 8192.0)
                    let opaqueDepth = gbufferPass.itemCount() ? gbuffer : GraphResource{}
                    deref glassRefraction = {pipeline: me.glassRefractionPipeline, constants: me.rayScene.constants(), region: region,
                                             paneDepth: paneDepth, opaqueDepth: opaqueDepth, nearest: volume.nearest, sampler: me.screenSpace.nearest}
                    glassRefraction.declare(graph, top, width, height)
                    transparentPass.frame.glassExit[2] = region.left | (region.top << 16)
                    transparentPass.frame.glassExit[3] = cast #bit (u32, strength)
                    recorders.add(glassRefraction)
                }
            }

            let stages       = [behindGlass, overlappingBack, rearPane, betweenPanes, transparentPass, overlappingFront]
            let stageNames   = ["transparent behind glass", "alpha behind pane", "rear glass", "alpha between panes", "transparent", "alpha in front of pane"]
            let clearNames   = ["alpha clear behind glass", "alpha clear behind pane", "", "alpha clear between panes", "alpha clear", "alpha clear in front of pane"]
            let captureNames = ["alpha capture behind glass", "alpha capture behind pane", "", "alpha capture between panes", "alpha capture", "alpha capture in front of pane"]
            let resolveNames = ["alpha resolve behind glass", "alpha resolve behind pane", "", "alpha resolve between panes", "alpha resolve", "alpha resolve in front of pane"]
            var capture: AlphaResources
            var transmissionSource: GraphResource
            for stage, index in stages
            {
                let drawsRearPane = stage == rearPane and stage.keys.count != 0
                if drawsRearPane or (transmits and stage == transparentPass)
                {
                    if not transmissionSource.isValid()
                    {
                        transmissionSource = .createTexture("transmission source", {width, height, format: .Rgba16Float,
                                                                                    renderable: true, storage: me.downsamplePipeline.isValid()})
                    }

                    copyPass.sceneColor = sceneColor
                    copyPass.copy       = transmissionSource
                    copyPass.width      = width
                    copyPass.height     = height
                    let refresh = not drawsRearPane and
                                  rearPane.keys.count != 0 and
                                  me.transmissionRefreshPipeline.isValid() and
                                  not overlap.isFull(width, height)
                    let copyName = drawsRearPane ? "transmission copy behind rear glass" : "transmission copy"
                    let copied   = .addPass(refresh ? "transmission refresh" : copyName, refresh ? .Compute : .Graphics)
                    .read(copied, sceneColor)
                    .write(copied, transmissionSource)
                    if drawsRearPane
                    {
                        deref rearCopyPass = deref copyPass
                        recorders.add(rearCopyPass)
                    }
                    else
                    {
                        if refresh
                        {
                            copyPass.refresh = me.transmissionRefreshPipeline
                            copyPass.region  = overlap
                            copyPass.sampler = me.defaultEntry
                        }

                        recorders.add(copyPass)
                    }

                    stage.transmission = transmissionSource
                    stage.opaqueDepth  = gbuffer
                    if not drawsRearPane
                    {
                        stage.refraction = glassRefraction.output
                    }
                }

                if not stage.keys.count
                {
                    continue
                }

                stage.color = sceneColor
                let capturesAlpha = alphaStages[index]
                var alphaRegion: TransmissionRegion
                if capturesAlpha
                {
                    if not capture.layers.isValid()
                    {
                        capture = AlphaResources.declare(graph, width, height)
                    }

                    let clear = .addPass(clearNames[index], .Compute)
                    .write(clear, capture.layers)
                    alphaRegion = me.alphaCaptureRegion(stage, cameraFrame)
                    passes.alphaClearPasses[index] = {me.alphaClearPipeline, capture.layers, width, alphaRegion}
                    recorders.add(ref passes.alphaClearPasses[index])
                    stage.capture = capture
                }

                let blended = .addPass(capturesAlpha ? captureNames[index] : stageNames[index])
                if capturesAlpha
                {
                    .use(blended, sceneColor, .DepthRead)
                    .write(blended, capture.layers)
                    .write(blended, capture.weights)
                    .write(blended, capture.opticalDepth)
                }
                else
                {
                    .read(blended, sceneColor)
                    .write(blended, sceneColor)
                }

                if stage.paneDepth.isValid()
                {
                    .read(blended, stage.paneDepth)
                }

                if stage.rearDepth.isValid()
                {
                    .read(blended, stage.rearDepth)
                }

                readViewTextures(graph, blended, inputs.toSlice())
                if stage.transmission.isValid()
                {
                    .read(blended, stage.transmission)
                }

                if stage.refraction.isValid()
                {
                    .read(blended, stage.refraction)
                }

                if stage.opaqueDepth.isValid()
                {
                    .use(blended, stage.opaqueDepth, .DepthRead)
                }

                if atlas.isValid()
                {
                    .read(blended, atlas)
                }

                for filter in filterTargets
                {
                    .read(blended, filter)
                }

                if probes.irradiance.isValid()
                {
                    .read(blended, probes.irradiance)
                    .read(blended, probes.visibility)
                    .read(blended, probes.data)
                }

                if stage.visibility.isValid()
                {
                    .read(blended, stage.visibility)
                }

                if stage.reflections.isValid()
                {
                    .read(blended, stage.reflections)
                }

                if stage.filteredGlass.color.isValid()
                {
                    .read(blended, stage.filteredGlass.color)
                    .read(blended, stage.filteredGlass.depth)
                }

                if stage.fog.isValid()
                {
                    .read(blended, stage.fog)
                }

                // The alpha pass clears the tail attachments when it begins. Record it whole.
                if not capturesAlpha
                {
                    .splitPass(blended, stage.itemCount())
                }

                recorders.add(stage)

                if capturesAlpha
                {
                    let resolve = .addPass(resolveNames[index])
                    .read(resolve, capture.layers)
                    .read(resolve, capture.weights)
                    .read(resolve, capture.opticalDepth)
                    .read(resolve, sceneColor)
                    .write(resolve, sceneColor)
                    passes.alphaResolvePasses[index] = {me.alphaResolvePipeline, me.defaultEntry, capture, sceneColor, alphaRegion, width, height}
                    recorders.add(ref passes.alphaResolvePasses[index])
                }
            }

            // The lit scene, kept for the next frame's screen-space rays.
            if screenSpace and me.screenSpace.lit.isValid()
            {
                let litCopy = me.screenSpace.declareLitCopy(ref me.graph, me.copyPipeline, sceneColor)
                litCopy.constants = copyPass.constants
                litCopy.sampler   = copyPass.sampler
                recorders.add(litCopy)
            }

            // Keep the inspection geometry out of the lit history sampled by diffuse and reflection rays.
            if probeDebug != .None and probes.irradiance.isValid()
            {
                try me.globalIllumination.debug.declare(me.device, graph, recorders, ref me.globalIllumination, probes, probeDebug, sceneColor, frame.viewProjection, me.settings.exposure.scale, ref me.rayScene)
            }

            // The upscale stage, from the render size to the output size (std.prism.034). The
            // temporal upscaler resolves the jitter of the lit scene as it upscales; otherwise
            // temporal anti-aliasing resolves it at the render size, and the spatial upscaler
            // brings the result to the output size.
            var lit = sceneColor
            if temporalUpscaling
            {
                lit = me.upscaler.declareTemporal(graph, ref me.screenSpace, sceneColor, outputWidth, outputHeight, me.temporal.outputValid, me.settings.screenSpace, me.temporal.jitterPhases)
                recorders.add(ref me.upscaler.upscale)
            }
            else
            {
                if antiAliasing
                {
                    lit = me.screenSpace.declareAntiAliasing(graph, me.settings.screenSpace, sceneColor, width, height, me.temporal.valid, me.temporal.jitterPhases)
                    recorders.add(ref me.screenSpace.antiAliasing)
                }

                if upscaling
                {
                    lit = me.upscaler.declareSpatial(graph, lit, outputWidth, outputHeight)
                    recorders.add(ref me.upscaler.upscale)
                }
            }

            // The output stage: the passes after the upscale, at the output size. Sharpening
            // draws the frame into the output color, where output overlays draw over it.
            if sharpness > 0 or me.overlayOutput.draws.count
            {
                try me.upscaler.prepareSharpen(me.device, cast(string, FullScreenShader))
                lit = me.upscaler.declareSharpen(graph, lit, outputWidth, outputHeight, sharpness, me.clampEntry.index)
                recorders.add(ref me.upscaler.sharpen)
                me.overlayOutput.declare(graph, lit, recorders)
            }

            // Post-processing: bloom and metered exposure over the linear scene color.
            if me.postProcessing
            {
                me.post.declare(graph, lit, me.settings, outputPass, recorders)
            }

            outputPass.sceneColor = lit
            outputPass.display    = display
            let output = .addPass("output")
            .read(output, lit)
            if outputPass.bloom.isValid()
            {
                .read(output, outputPass.bloom)
            }

            if outputPass.exposure.isValid()
            {
                .read(output, outputPass.exposure)
            }

            if outputPass.localExposure.isValid()
            {
                .read(output, outputPass.localExposure)
            }

            .write(output, display)
            recorders.add(outputPass)

            if screenSpace and me.settings.screenSpace.debugView != .None
            {
                let debug = me.screenSpace.declareDebug(ref me.graph, me.settings.screenSpace, display, outputWidth, outputHeight, me.settings.exposure.scale)
                if debug
                {
                    recorders.add(debug)
                }
            }

            me.overlayScreen.declare(graph, display, recorders)
        }

        profiler.endJob(declaring)

        // The passes record the draws as they are now, and the shadow views the frame draws stay
        // valid for the next frame unless it fails, which the next frame's planning reads.
        .recordedDraws = .capturedDraws()
        .shadows.retainedViews = retainShadows ? shadowViews : 0

        let tracing = emissive or reflects or traces
        if not job.current().isValid()
        {
            try .executeViewGraph(recorders.toSlice(), profiler, depthSlot)
            .finishView(world, tracing, screenSpace)
            return
        }

        // The parts of the passes record as jobs of the frame's graph, on any worker, and a device
        // job submits them once they are all recorded.
        let pieces   = try .beginViewExecution(recorders.toSlice(), profiler)
        let jobs     = FrameJobs{graph: job.graph(), parent: job, executor: .deviceThread}
        let renderer = me
        let submit   = jobs.device(func|renderer, world, passes, depthSlot, tracing, screenSpace|(_) fail
        {
            try renderer.endViewExecution(passes.recorders.toSlice(), depthSlot)
            renderer.finishView(world, tracing, screenSpace)
        })
        let renderGraph = ref .graph
        for index in pieces
        {
            let piece = jobs.pool(func|renderGraph, passes, index|(_) { renderGraph.recordPiece(index, passes.recorders.toSlice()) })
            jobs.precede(piece, submit)
        }
    }

    // Returns the passes of the view about to be drawn, those of the view before forgotten.
    //
    // The passes name the renderer and the world, so they have no default: each view starts them
    // from zeros, as a local of their type does.
    private mtd resetViewPasses()->*ViewPasses
    {
        var result = .viewPasses
        if result
        {
            Swag.drop(result)
        }
        else
        {
            result      = cast(*ViewPasses, Memory.alloc(#sizeof(ViewPasses), alignment: #alignof(ViewPasses)))
            .viewPasses = result
        }

        Memory.clear(cast([*] void, result), #sizeof(ViewPasses))
        return result
    }

    // Ends the frame of a view whose passes are submitted.
    private mtd finishView(world: *const RenderWorld, tracing: bool, screenSpace: bool)
    {
        if tracing
        {
            .rayStructures.submitted()
        }

        .frameProfiler.endFrame(.device, .graph.submissions())
        if screenSpace
        {
            .temporal.finish(world)
        }
    }

    // Creates a view that keeps its rendering history between calls to [[Prism.Renderer.renderViews]].
    //
    // The renderer owns the history until [[Prism.Renderer.destroyView]] or its own destruction.
    // The view borrows a target and other inputs separately for each draw.
    mtd createView()->RenderViewHandle
    {
        let state = Memory.new!{RenderViewState}()
        deref state = RenderViewState.create()
        state.levelFades.duration   = .levelFades.duration
        state.levelFades.unit       = .levelFades.unit
        state.levelFades.hysteresis = .levelFades.hysteresis
        let generation = Atomic.add(ref g_ViewGeneration, 1)
        for ref slot, index in .views where not slot.state
        {
            deref slot = {state, generation}
            return {cast(u32, index + 1), generation}
        }

        .views.add(RenderViewSlot{state, generation})
        return {cast(u32, .views.count), generation}
    }

    // Releases a view's rendering history. Its caller-owned targets remain available.
    //
    // Repeated destruction of the same handle has no effect.
    mtd destroyView(view: RenderViewHandle)
    {
        .finishFrames()

        if let state = .stateOf(view)
        {
            .releaseViewState(state)
            Memory.delete(state)
            let slot = ref .views[view.slot - 1]
            slot.state = null
        }
    }

    // Restarts a view's temporal effects and LOD transitions, for example after a camera cut.
    //
    // Fails when the handle is invalid or no longer live.
    mtd resetView(view: RenderViewHandle) fail
    {
        .finishFrames()

        let state = .stateOf(view)
        if not state
        {
            fail Errors.BadParameterError{"the renderer does not own this view"}
        }

        state.restart()
    }

    // Renders several cameras of the same world in submission order, using one streaming budget.
    //
    // The cameras in this batch set streaming priorities together before any view draws.
    // Each draw uses a distinct live view and a distinct target. Give a producer before its
    // consumers when a view samples another view from this batch. For feedback, use a
    // separate source containing a previous frame. Input slices are borrowed only during this
    // call. An empty batch does nothing. If rendering fails after validation, earlier draws may
    // already have been submitted.
    mtd renderViews(world: *const RenderWorld, views: [..] const RenderView) fail
    {
        .finishFrames()

        if not views.count
        {
            return
        }

        try .validateViews(views)
        let settings = .settings
        defer
        {
            .settings        = settings
            .sharedViewFrame = false
            for _, descriptor in .viewDescriptors
            {
                .device.destroyDescriptor(descriptor)
            }

            .viewDescriptors.clear()
        }

        let renderer = me
        let jobs     = ref .frameJobs
        let prepare  = .addDeviceJob(jobs, func|renderer, views|(_) fail
        {
            renderer.graph.advancePool()
            try renderer.beginViewBatch(views)
        })
        let features    = .device.features()
        let profiler    = ref (unwrap .stateOf(views[0].view)).frameProfiler
        let needsDemand = .hasStreamingDemand()
        let streaming   = .scheduleStreaming(jobs, world, views, .cameraFrames.toSlice(), profiler, true)
        var culling     = false
        for view in views
        {
            culling = culling or .cullFilter(ref view.settings, false, world.slotCount()).active
        }

        var previous = .scheduleDrawTable(jobs, world, profiler, .drawTableSlot, culling)
        .frameJobs.precede(streaming, prepare)
        .frameJobs.precede(prepare, previous)

        var submitted    = 0_u64
        var bounds:         Bounds
        var lightingBounds: Threading.TaskNode
        let hasLights    = world.lightCount() != 0
        let hasInstances = world.instanceCount() != 0
        for request, index in views
        {
            let state = unwrap .stateOf(request.view)
            let input = ref views[index]
            var region: maybe *const Bounds
            if hasInstances and .needsLightingBounds(ref input.settings, hasLights)
            {
                if not lightingBounds.isValid()
                {
                    lightingBounds = .scheduleLightingBounds(jobs, world, ref input.settings, ref bounds, ref state.frameProfiler)
                }

                region = ref bounds
            }

            let frame = ref .cameraFrames[index]
            frame.follow(state)
            let cull = scheduleCamera(jobs, world, input, state, frame, ref state.drawItems, ref features, .lighting, views.count, .cullFilter(ref input.settings, false, world.slotCount()))
            if needsDemand
            {
                .frameJobs.precede(cull, streaming)
            }

            // The view takes the renderer's state, prepares its draws, records and submits its
            // passes as jobs of the frame, then gives the state back.
            let viewJobs = FrameJobs{graph: jobs, executor: .deviceThread}
            let enter    = .addDeviceJob(jobs, func|renderer, world, input, state, frame, region|(_) fail
            {
                try renderer.enterView(input, state)
                renderer.beginPreparation(input, frame, region)
                try renderer.beginView(world, frame)
            })
            let prepared = .scheduleViewPreparation(viewJobs, world, input, frame, false)
            let uploads  = .scheduleViewUploads(viewJobs, world, frame, prepared, false)
            let draw     = .addDeviceJob(jobs, func|renderer, world, input, frame|(job) fail
            {
                try renderer.drawView(job, world, input, frame, {})
            })
            let leave = .addDeviceJob(jobs, func|renderer, ref submitted|(_)
            {
                renderer.leaveView(false)
                submitted += 1
            })

            .frameJobs.precede(cull, enter)
            if region
            {
                .frameJobs.precede(lightingBounds, enter)
            }

            for node in prepared.first where node.isValid()
            {
                .frameJobs.precede(enter, node)
            }

            .frameJobs.precede(enter, uploads.uploads)
            .frameJobs.precede(enter, uploads.places)
            .frameJobs.precede(prepared.sort, draw)
            .frameJobs.precede(uploads.trace, draw)
            .frameJobs.precede(draw, leave)

            // Views share the renderer's state and GPU tables, and may sample the targets of
            // earlier draws: each one starts once the one before has submitted its passes.
            .frameJobs.precede(previous, enter)
            previous = leave
        }

        defer .frameJobs.reset()
        defer #fail
        {
            // A view whose jobs failed gives its state back here.
            .leaveView(true)

            // A cancelled view can already have culling marks from this batch.
            for index in submitted until views.count
            {
                let state = unwrap .stateOf(views[index].view)
                state.frameProfiler.abandonFrame()
            }
        }

        try .frameJobs.run()
    }

    // Clears a display target and draws sampled view outputs into its rectangles in order.
    //
    // Rectangles use top-left pixel coordinates. Later draws cover earlier ones where they
    // overlap. Each source must be a sampled target distinct from the display target.
    // The targets are borrowed for submission and can subsequently be used by the same device.
    mtd composeViews(target: TargetHandle, views: [..] const ViewComposition, background: Vector4 = {}) fail
    {
        .finishFrames()

        let desc = try .device.targetDesc(target)
        for view in views
        {
            let region = view.region
            let source = try .device.targetDesc(view.source)
            if not source.sampled or
               view.source.id == target.id or
               not region.width or
               not region.height or
               cast(u64, region.x) + region.width > desc.width or
               cast(u64, region.y) + region.height > desc.height
            {
                fail Errors.BadParameterError{"a view composition needs a distinct sampled source and a rectangle inside the destination"}
            }
        }

        if views.count and not .compositionPipeline.isValid()
        {
            .compositionPipeline = try .device.createPipeline(compositionDesc())
        }

        // A composition has no temporal resources and does not age the view pool.
        var history: RenderGraphHistories
        swap(ref .graph.history, ref history)
        defer swap(ref .graph.history, ref history)
        .graph.beginView()

        // Each source is read through a texture table entry of its own, released once the
        // composition no longer reads it.
        let device  = .device
        let display = .graph.importTarget("composed display", target)
        let pass    = .graph.addPass("compose views")
        var sources: HashTable!{u32, Descriptor}
        defer
        {
            for _, descriptor in sources
            {
                device.destroyDescriptor(descriptor)
            }
        }

        var entries: Array!{u32}
        for view in views
        {
            var found = sources.tryFind(view.source.id)
            if not found
            {
                found = sources.add(view.source.id, try device.createTargetDescriptor(view.source))
                .graph.read(pass, .graph.importTarget("view output", view.source))
            }

            entries.add(found.value.index)
        }

        .graph.write(pass, display)
        var composition = ComposeViewsPass{display: display, desc: desc, background: background, pipeline: .compositionPipeline,
                                           sampler: .clampEntry.index, views: views, entries: entries.toSlice()}
        let recorders: [1] IRenderPass = [ref composition]
        try .executeViewGraph(recorders, null)
    }

    // Returns the profiler that measures the frames of the renderer.
    //
    // Mark the jobs the program runs for a frame before [[Prism.Renderer.render]], such as
    // extraction or animation, with it: they count in the frame that `render` ends.
    mtd profiler()->*FrameProfiler => ref .frameProfiler

    // Returns the last frame measured whose GPU results came back, a few frames after it ran.
    //
    // See [[Prism.FrameProfiler.frameStats]].
    mtd const frameStats()->*const FrameStats => .frameProfiler.frameStats()

    // Returns the memory the transient resources of the last rendered view took.
    //
    // A frame of several views reports its last view; the heaps count every view.
    mtd const transientMemoryStats()->TransientMemoryStats => .graph.memoryStats()

    // Creates the pipeline of every neutral permutation the renderer may draw with, so that their
    // shaders are cooked into the tiers of the device.
    //
    // A fallback permutation preserves the base color and alpha coverage from the material map
    // and vertex colors. The rest of the material uses the scalar metallic-roughness model.
    // A tool bakes the fallbacks and fixed passes into the shader set a program ships
    // (`tools/std/prism/shaders/bake-shaders.swgs`): with it, a material whose own
    // permutation is cooked nowhere draws at once, and a program without a compiler draws every
    // material.
    mtd bakeFallbacks() fail
    {
        .finishFrames()

        var passes: Array!{ShadingPass}
        passes.add([ShadingPass.Depth, ShadingPass.Opaque, ShadingPass.Transparent, ShadingPass.Shadow, ShadingPass.ShadowFilter, ShadingPass.Picking, ShadingPass.TransmissionDepth])
        if ScreenSpaceLighting.supports(.device.features())
        {
            passes.add(ShadingPass.GBuffer)
        }

        let alphas: [3] AlphaMode = [.Opaque, .Mask, .Blend]
        for pass in passes
        {
            for alpha in alphas
            {
                for variant in 128
                {
                    var bits = cast(u64, alpha) << ShaderKey.AlphaShift
                    if variant & 1
                    {
                        bits |= ShaderKey.FlatNormalBit
                    }

                    if variant & 8
                    {
                        bits |= ShaderKey.VertexColorBit
                    }

                    if variant & 64
                    {
                        bits |= ShaderKey.LevelFadeBit
                    }

                    bits |= cast(u64, (variant >> 4) & 3) << ShaderKey.TexCoordShift
                    var key = ShaderKey.forPass(bits, pass, false, (variant & 2) != 0).fallback()
                    if variant & 4
                    {
                        key.bits |= ShaderKey.DeformedBit
                    }

                    if .pipelines.find(key) == PipelineCache.Missing
                    {
                        discard .pipelines.add(key, try .compile(key))
                    }
                }
            }
        }
    }

    // Returns the render scale of the next frame: the share of the target's width and height its
    // scene passes render at ([[Prism.ResolutionSettings]]).
    mtd const renderScale()->f32 => .supportsUpscaling() ? .dynamicResolution.scale : 1

    // Renders the following frames at `scale` times the target's width and height, rounded to the
    // steps of [[Prism.DynamicResolution.Step]] within the bounds of
    // [[Prism.RenderSettings.resolution]], from the next frame on.
    //
    // With [[Prism.ResolutionSettings.dynamic]], the frame time moves the scale from there; without
    // it, the scale stays until the next call, or until the settings' bounds exclude it. A scale of
    // zero follows the settings again: their largest scale, or the dynamic one.
    mtd setRenderScale(scale: f32)
    {
        .requestedScale = Math.max(scale, 0)
        .dynamicResolution.reset(scale > 0 ? scale : 1, .settings.resolution)
    }

    // Returns the size the scene passes of a frame into a target of `width` by `height` pixels
    // render at, with the current render scale within the bounds of the settings for that target
    // ([[Prism.ResolutionSettings.forTarget]]): at least one pixel each way, and the target's size
    // where the device does not upscale.
    mtd const renderSize(width, height: u32)->{width: u32, height: u32}
    {
        let scale = .settings.resolution.forTarget(width, height).clampScale(.dynamicResolution.scale)
        return CameraFrame.renderSize(width, height, scale, .supportsUpscaling())
    }
}

internal impl Renderer
{
    mtd beginViewFrame()->u32 fail
    {
        if .sharedViewFrame
        {
            return .frames.slot()
        }

        return try .frames.begin(.device)
    }

    mtd beginViewGraph()
    {
        if not .activeView.isValid()
        {
            .graph.advancePool()
        }

        .graph.beginView()
    }

    mtd executeViewGraph(recorders: [..] const IRenderPass, profiler: maybe *FrameProfiler, feedback: maybe *StreamingDepthSlot = null) fail
    {
        let pieces = try .beginViewExecution(recorders, profiler)
        .graph.recordPieces(pieces, recorders)
        try .endViewExecution(recorders, feedback)
    }

    // Compiles the declared graph of a view and returns the pieces of its passes to record
    // ([[RenderGraph.beginExecution]]); [[Prism.Renderer.endViewExecution]] submits them.
    mtd beginViewExecution(recorders: [..] const IRenderPass, profiler: maybe *FrameProfiler)->u64 fail
    {
        .graph.profiler = profiler
        defer #fail
        {
            .graph.profiler = null
            .graph.release(.device)
        }

        return try .graph.beginExecution(.device, recorders)
    }

    // Submits the recorded passes of a view, and tracks the tickets of its submissions.
    mtd endViewExecution(recorders: [..] const IRenderPass, feedback: maybe *StreamingDepthSlot = null) fail
    {
        var published = false
        defer
        {
            .graph.profiler = null
            for ticket in .graph.submissions()
            {
                .frames.track(ticket)
                if feedback and ticket.queue == .Graphics
                {
                    feedback.ticket    = ticket
                    feedback.published = published
                }
            }
        }

        defer #fail .graph.release(.device)
        try .graph.endExecution(.device, recorders)
        published = true
    }

    mtd const hasStreamingDemand()->bool
    {
        return (.imageStreaming and .imageStreaming.active.items.count != 0) or
               (.meshStreaming and .meshStreaming.active.items.count != 0)
    }

    // The same cull lists serve both streaming and drawing. The upload plan can see every
    // camera in the batch even when draws must run in a particular order.
    private mtd scheduleStreaming(graph: *Threading.TaskGraph, world: *const RenderWorld, views: [..] const RenderView, frames: [..] const CameraFrame, profiler: *FrameProfiler, viewDemandOnly: bool)->Threading.TaskNode
    {
        let renderer    = me
        let needsDemand = .hasStreamingDemand()
        return .addDeviceJob(graph, func|renderer, world, views, frames, profiler, needsDemand, viewDemandOnly|(_) fail
        {
            renderer.meshStreaming?.resetClusterDemand()
            if needsDemand
            {
                let measuring = profiler.beginJob("streaming demand")
                renderer.measureViewDemand(world, views, frames)
                profiler.endJob(measuring)
            }

            try renderer.beginStreamingFrame(profiler, viewDemandOnly)
        })
    }

    private mtd measureViewDemand(world: *const RenderWorld, views: [..] const RenderView, frames: [..] const CameraFrame)
    {
        .imageStreaming?.resetDemand()
        .meshStreaming?.resetCameraDemand()
        var area = 0_f32
        for frame in frames
        {
            area += cast(f32, frame.outputWidth) * frame.outputHeight
        }

        for request, index in views
        {
            let frame = ref frames[index]
            let size  = cast(f32, frame.outputWidth) * frame.outputHeight
            let state = .stateOf(request.view) orelse ref .viewState
            state.occlusion.poll(.device, world, frame, request.camera)
            var items: [..] const DrawItem = state.drawItems.toSlice()
            if state.occlusion.usable
            {
                .streamVisible.clear()
                for draw in items
                {
                    let box = world.isDeformed(draw.instance) ? world.boxes[draw.instance] :
                              world.primitiveBoxes[draw.primitive].transformed(world.transforms[draw.instance])
                    if state.occlusion.occludes(box)
                    {
                        state.occlusion.hidden += 1
                        discard state.occlusion.candidates.add(draw.id())
                    }
                    else
                    {
                        .streamVisible.add(draw)
                    }
                }

                items = .streamVisible.toSlice()
            }

            let eye   = request.camera.position()
            let scale = viewPixels(request.camera, frame.outputHeight)
            .viewSlots.clear()
            for binding in request.textures
            {
                discard .viewSlots.add((cast(u64, binding.material) << 32) | cast(u32, binding.slot))
            }

            .measureImageDemand(world, items, eye, scale, size, size / area)
            .measureMeshDemand(world, items, frame.viewProjection, eye, scale, size, size / area, ref state.gpuCulling)
        }
    }

    private func viewPixels(camera: OrbitCamera, height: u32)->f32 => cast(f32, height) * 0.5 / Math.tan(camera.verticalFov.radians * 0.5)

    private mtd prepareStreamingDepth(world: *const RenderWorld, frame: *const CameraFrame, camera: OrbitCamera)->maybe *StreamingDepthSlot fail
    {
        if not .hasStreamingDemand() or
           not (.device is VulkanDevice) or
           not .device.features().sampledDepth or
           (.settings.samples > 1 and not frame.screenSpace)
        {
            return null
        }

        if not .streamDepth.isValid()
        {
            .streamDepth = try .device.createComputePipeline({shaders: {glslCompute: cast(string, StreamingOcclusion.Source)},
                                                              pushConstantBytes: cast(u32, #sizeof(StreamingDepthConstants))})
        }

        return catch .viewState.occlusion.capture(.device, world, frame, camera) as error
        {
            if not (error is GpuMemoryBudgetError)
            {
                fail error
            }

            return null
        }
    }

    // Reports whether the device runs the upscalers, so that frames may render below the target's
    // size.
    mtd const supportsUpscaling()->bool => Upscaler.supports(.device.features())

    // Returns the draws as they are now, as the passes that record read them once the next frame
    // may prepare its own ([[Renderer.recordedDraws]]).
    mtd const capturedDraws()->FrameDraws
    {
        return {items: .drawItems.toSlice(), pipelines: .drawPipelines.toSlice(), keys: .drawKeys.toSlice(),
                transparentKeys: .transparentKeys.toSlice(), constants: .forwardConstants(), drawSlots: .drawSlots.entry,
                deformation: .deformation.captured(), culled: .gpuCulling.captured(),
                visibilityDraws: .visibilityFrame ? .visibilityDraws.descriptor.index : 0, visibilityGroups: .visibilityGroups.toSlice(),
                visibilityBlocks: .visibilityFrame ? .visibilityBlocks.descriptor.index : 0,
                visibilityChunks: .visibilityRaster.chunks.descriptor.index, softwareRaster: .visibilityFrame and .visibilityRaster.active,
                meshClusters: .meshFrame ? .meshClusters.entry : 0}
    }

    mtd const forwardConstants()->ForwardConstants
    {
        var result: #returntype
        result.drawTable     = .drawTables[.drawTableSlot].buffer.descriptor.index
        result.materialTable = .materialBuffers[.drawTableSlot].descriptor.index
        if .lighting
        {
            result.lightData   = .lightGrid.descriptor.index
            result.probeVolume = .globalIllumination.probeVolumeIndex()
            result.probeData   = .globalIllumination.probeDataIndex()
        }

        return result
    }
}

private impl Renderer
{
    mtd const stateOf(view: RenderViewHandle)->maybe *RenderViewState
    {
        if not view.slot or view.slot > .views.count
        {
            return null
        }

        let slot = ref .views[view.slot - 1]
        return slot.generation == view.generation ? slot.state : null
    }

    mtd releaseViewState(state: *RenderViewState)
    {
        if let environment = state.solarEnvironment
        {
            .discardEnvironment(environment)
        }

        state.release(.device)
    }

    mtd beginViewBatch(views: [..] const RenderView) fail
    {
        defer .batchOverlays.clear()
        for request in views
        {
            for overlay in request.overlays
            {
                // A repeated overlay can write into the same mapped storage on each draw.
                if .batchOverlays.contains(overlay)
                {
                    return
                }

                .batchOverlays.add(overlay)
            }
        }

        discard try .frames.begin(.device)
        .sharedViewFrame = true
    }

    mtd validateViews(views: [..] const RenderView) fail
    {
        .viewOutputs.clear()
        .viewHandles.clear()
        .cameraFrames.resize(views.count)
        for request, index in views
        {
            if not .stateOf(request.view) or .viewHandles.contains(request.view.slot)
            {
                fail Errors.BadParameterError{"each draw needs a distinct live view"}
            }

            if .viewOutputs.tryFind(request.target.id)
            {
                fail Errors.BadParameterError{"each view needs a distinct destination target"}
            }

            discard .viewHandles.add(request.view.slot)
            discard .viewOutputs.add(request.target.id, index)
            let target = try .device.targetDesc(request.target)
            .cameraFrames[index].outputWidth  = target.width
            .cameraFrames[index].outputHeight = target.height
        }

        for request, index in views where request.textures.count
        {
            .viewSlots.clear()
            for input in request.textures
            {
                if input.material + 1_u64 >= .materials.count or (input.slot != .BaseColor and input.slot != .Emissive)
                {
                    fail Errors.BadParameterError{"a view texture needs a scene material and its base color or emissive slot"}
                }

                let slot = (cast(u64, input.material) << 32) | cast(u32, input.slot)
                if .viewSlots.contains(slot)
                {
                    fail Errors.BadParameterError{"a view binds each material slot at most once"}
                }

                discard .viewSlots.add(slot)
                if let source = .viewOutputs.tryFind(input.target.id)
                {
                    if source.value >= index
                    {
                        fail Errors.BadParameterError{"a view can only sample an earlier output from the same batch"}
                    }
                }

                let desc = try .device.targetDesc(input.target)
                if not desc.sampled or desc.format != .Rgba8
                {
                    fail Errors.BadParameterError{"a view texture needs a sampled Rgba8 target"}
                }
            }
        }
    }

    // Gives the renderer the state of the view of `request`, its settings and the textures it binds
    // to materials, until [[Prism.Renderer.leaveView]].
    mtd enterView(request: *const RenderView, state: *RenderViewState) fail
    {
        swap(ref .viewState, state)
        swap(ref .graph.history, ref .viewState.histories)
        .activeView  = request.view
        .settings    = request.settings
        .enteredView = {state: state, request: request}
        for input in request.textures
        {
            var found = .viewDescriptors.tryFind(input.target.id)
            if not found
            {
                found = .viewDescriptors.add(input.target.id, try .device.createTargetDescriptor(input.target))
            }

            let material = input.material
            let slot     = cast(u32, input.slot)
            .enteredView.bound += 1
            .materials[material].viewTextures   |= 1_u64 << slot
            .materialTable[material].emissive.w = cast(f32, .materials[material].viewTextures)
            .materialTable[material].maps[slot] = {found.value.index, .clampEntry.index}
            .markMaterial(material)
        }

        .targetTextures = request.textures
    }

    // Gives back the state of the view the renderer holds, if any, and unbinds its textures. A view
    // whose draw `failed` restarts its histories.
    mtd leaveView(failed: bool)
    {
        let state = .enteredView.state
        if not state
        {
            return
        }

        if failed
        {
            .graph.resetHistories()
            .viewState.restart()
        }

        .targetTextures = []
        let request = unwrap .enteredView.request
        for input in request.textures[0 until .enteredView.bound]
        {
            let material = input.material
            let slot     = cast(u32, input.slot)
            .materialTable[material].maps[slot] = .materials[material].maps[slot]
            .materialTable[material].emissive.w = 0
            .materials[material].viewTextures   = 0
            .markMaterial(material)
        }

        .activeView       = {}
        .frameEnvironment = null
        .enteredView      = {}
        swap(ref .graph.history, ref .viewState.histories)
        swap(ref .viewState, state)
    }

    mtd beginStreamingFrame(profiler: *FrameProfiler, viewDemandOnly: bool) fail
    {
        let streaming = profiler.beginJob("streaming")
        defer profiler.endJob(streaming)
        .deferredPipelines?.swapCooked()
        if .imageStreaming
        {
            .imageStreaming.viewDemandOnly = viewDemandOnly or not .streamOnUpload
        }

        if .device is VulkanDevice as vulkan
        {
            let device: *VulkanDevice = vulkan
            device.beginStreamingUploads()
            defer device.endStreamingUploads()
            try .pumpStreaming(.imageStreaming, .meshStreaming, capped: device.options.memoryBudget != 0)
        }
        else
        {
            try .pumpStreaming(.imageStreaming, .meshStreaming)
        }

        if .rayScene.uploaded
        {
            try .rayScene.writeMaterials(.device)
        }

        try .updateTracedScene()
        .meshStreaming?.resetDrawDemand()
    }

    // Adds `material` of `scene` to the materials and to the material table.
    mtd addMaterial(scene: *const Scene, material: Material, imageFirst: u32 = 0, samplerFirst: u32 = 0)
    {
        let gpu = .gpuMaterial(scene, material, imageFirst, samplerFirst)
        .thinShadows = .thinShadows or gpu.filtersLight
        var record = MaterialRecord.from(material)
        record.maps = gpu.maps
        .materials.add(gpu)
        .materialTable.add(record)
        .markMaterials()
    }

    // Marks record `material` of the material table as changed, in each table that exists: a table
    // created later writes every record.
    mtd markMaterial(material: u64)
    {
        for ref dirty, slot in .materialsDirty where .materialBuffers[slot].count
        {
            dirty.mark(material)
        }
    }

    // Marks every record of the material table as changed.
    mtd markMaterials()
    {
        for ref dirty in .materialsDirty
        {
            dirty.markAll()
        }
    }

    // Writes material edits and the texture bindings of the active view into the material table
    // of the last frame's slot ([[Renderer.drawTableSlot]]), which the frame before does not read
    // when it may still be drawn.
    mtd uploadMaterialTable() fail
    {
        let slot = .drawTableSlot
        try .materialsDirty[slot].write(.device, ref .materialBuffers[slot], elementsOf(.materialTable.toSlice()), #sizeof(MaterialRecord) / #sizeof(Vector4))
    }

    // Returns the draw table of the last frame, which the next frame writes too unless the last
    // frame may still be drawn.
    internal mtd drawTable()->*DrawTable => ref .drawTables[.drawTableSlot]

    // Writes the records of the instance slots of `world` that changed into the draw table of the
    // last frame ([[Renderer.drawTable]]).
    internal mtd uploadDrawTable(world: *const RenderWorld, culling = false) fail => try .drawTable().upload(.device, world, culling)

    // Returns what the passes read for `material`.
    mtd const gpuMaterial(scene: maybe *const Scene, material: Material, imageFirst: u32 = 0, samplerFirst: u32 = 0)->GpuMaterial
    {
        var result: #returntype
        var mask = 0_u32
        if scene
        {
            for reference, slot in material.textures
            {
                let local = scene.imageOf(reference)
                if local >= scene.images.count
                {
                    continue
                }

                let image   = imageFirst + local
                let color   = isColorSlot(slot)
                let texture = .texture(color ? .colorTextures : .dataTextures, image)
                if not texture.isValid()
                {
                    continue
                }

                // Only the textures that were uploaded are read: the shader key lists them.
                mask |= 1 << cast(u32, slot)
                result.maps[slot].texture = color ? .colorEntries[image].index : .dataEntries[image].index
                result.maps[slot].sampler = .defaultEntry.index
                let sampler = scene.textures[reference.texture].sampler
                if sampler < scene.samplers.count
                {
                    result.maps[slot].sampler = .samplerEntries[samplerFirst + sampler].index
                }
            }
        }

        result.key         = ShaderKey.ofMaterial(material, mask)
        result.transparent = material.alphaMode == .Blend or (not material.unlit and material.transmission > 0)
        let thinTransmission = not result.transparent and
                               not material.unlit and
                               material.diffuseTransmission.factor > 0 and
                               material.diffuseTransmission.color != Vector3{} and
                               (material.metallic < 1 or material.texture(.MetallicRoughness).isPresent())
        result.filtersLight = (material.alphaMode == .Blend and material.baseColor.w > 0) or
                              thinTransmission or
                              RayScene.isThinGlass(material) or RayScene.isClearShell(material)
        return result
    }

    // Returns the uploaded copy in `textures` of `image`, or the invalid handle when there is none.
    mtd const texture(textures: Array!{TextureHandle}, image: u32)->TextureHandle
    {
        return image < textures.count ? textures[image] : TextureHandle{}
    }

    // Returns the pipeline cache index that draws `gpu` in `pass`, compiling it on first use.
    // A `deformed` draw skins and morphs its vertices first.
    mtd pipelineFor(gpu: *GpuPrimitive, pass: ShadingPass, mirrored: bool, deformed: bool, cellFade: bool = false)->u32 fail
    {
        let slot     = (cast(u64, pass) * 2 + (mirrored ? 1 : 0)) * 2 + (deformed ? 1 : 0)
        let textures = .materials[gpu.material].viewTextures
        var bits     = gpu.key | textures
        if cellFade
        {
            bits |= ShaderKey.LevelFadeBit
        }

        if textures & (1_u64 << cast(u32, TextureSlot.BaseColor))
        {
            bits &= ~ShaderKey.SharedTransmissionColorBit
        }

        var key    = ShaderKey.forPass(bits, pass, mirrored, .multisample)
        let shades = pass == .Opaque or pass == .Transparent or pass == .AlphaCapture or pass == .VisibilityResolve
        if textures and shades
        {
            key.bits |= ShaderKey.ViewTexturesBit
        }

        if deformed
        {
            key.bits |= ShaderKey.DeformedBit
        }

        if .globalIllumination.active and shades
        {
            key.bits |= ShaderKey.ProbesBit
        }

        if .punctualOnly and shades
        {
            key.bits |= ShaderKey.PunctualOnlyBit
        }

        if .thinShadows and shades
        {
            key.bits |= ShaderKey.FilteredLightBit
        }

        if .lighting and shades and not .settings.shadows.enabled
        {
            key.bits |= ShaderKey.NoShadowMapsBit
            if .pointLightsOnly
            {
                key.bits |= ShaderKey.PointLightsOnlyBit
            }
        }

        if let device = .deferredPipelines where pass != .Picking
        {
            let samples = pass == .Shadow or pass == .ShadowFilter or pass == .GBuffer or pass == .Visibility ? 1 : device.supportedSamples(.settings.samples)
            key.bits |= cast(u64, samples) << ShaderKey.SamplesShift
        }

        // Shadow bias is baked into the graphics pipeline. A view keeps its shadow variants
        // when another view uses a different bias.
        if pass == .Shadow and .activeView.isValid()
        {
            let cache = ref .viewState.shadowPipelines
            let index = cache.find(key)
            return index != PipelineCache.Missing ? index : cache.add(key, try .compile(key))
        }

        let previous = gpu.pipelines[slot]
        if previous != PipelineCache.Missing and .pipelines.key(previous).bits == key.bits
        {
            return previous
        }

        var index = .pipelines.find(key)
        if index == PipelineCache.Missing
        {
            index = .pipelines.add(key, try .compile(key))
        }

        gpu.pipelines[slot] = index
        return index
    }

    // Returns the forward shaders of `key`, with task and mesh stages instead of the vertex stage
    // when `mesh` is set.
    mtd forwardShaders(key: ShaderKey, mesh = false)->ShaderTexts
    {
        // The shading passes read the light grid from a storage buffer of the bindless table.
        let pass    = key.pass()
        let lights  = .lighting and (pass == .Opaque or pass == .Transparent or pass == .AlphaCapture or pass == .VisibilityResolve)
        let header  = pass == .AlphaCapture ? AlphaShaderHeader : "#version 450\n"
        var defines = String.from(cast(string, PreludeSource))
        if lights
        {
            defines += "#define PRISM_LIGHTS\n"
        }

        if lights and key.has(ShaderKey.PunctualOnlyBit)
        {
            defines += "#define PRISM_PUNCTUAL_ONLY\n"
        }

        if lights and key.has(ShaderKey.NoShadowMapsBit)
        {
            defines += "#define PRISM_NO_SHADOW_MAPS\n"
        }

        if lights and key.has(ShaderKey.PointLightsOnlyBit)
        {
            defines += "#define PRISM_POINT_LIGHTS_ONLY\n"
        }

        if lights and (key.has(ShaderKey.FilteredLightBit) or key.bits == key.fallback().bits)
        {
            defines += "#define PRISM_FILTERED_SHADOWS\n"
        }

        defines += shaderDefines(key)
        if lights and key.has(ShaderKey.ProbesBit)
        {
            defines += "#define PRISM_PROBES\n"
        }

        var result: #returntype
        if pass == .VisibilityResolve
        {
            // A resolve covers the tiles of its permutation and fetches the surface of each pixel
            // the classification decoded (shaders/visibility.glsl).
            result.vertex = String.from(cast(string, VisibilityTiles.VertexSource))
            result.fragment = String.from(header)
            result.fragment += "#define PRISM_VISIBILITY_PUSH\n"
            result.fragment += defines
            if key.has(ShaderKey.MirroredBit)
            {
                result.fragment += "#define MIRRORED_INSTANCE\n"
            }

            result.fragment += cast(string, VisibilityRaster.DrawsSource)
            result.fragment += cast(string, VisibilitySource)
        }
        else if mesh
        {
            // The task stage culls the clusters of a run and the mesh stage places their meshlets
            // as the vertex stage does (shaders/forward.task, shaders/forward.mesh).
            var stage = String.from("#define PRISM_MESH_PUSH\n")
            stage += defines
            if key.has(ShaderKey.MirroredBit)
            {
                stage += "#define MIRRORED_INSTANCE\n"
            }

            stage += cast(string, MeshClustersSource)
            result.task = String.from(header)
            result.task += "#define PRISM_FORWARD_TASK\n"
            result.task += stage
            result.task += cast(string, TaskShader)
            result.mesh = String.from(header)
            result.mesh += "#define PRISM_FORWARD_MESH\n"
            result.mesh += stage
            result.mesh += cast(string, MeshShader)
            result.fragment = String.from(header)
            result.fragment += "#define PRISM_FORWARD_FRAGMENT\n"
            result.fragment += "#define PRISM_MESH_PUSH\n"
            result.fragment += defines
        }
        else
        {
            result.vertex = String.from(header)
            result.vertex += "#define PRISM_FORWARD_VERTEX\n"
            if key.has(ShaderKey.DeformedBit)
            {
                result.vertex += "#define PRISM_DEFORMED_PUSH\n"
            }

            result.vertex += defines
            if key.has(ShaderKey.MirroredBit)
            {
                result.vertex += "#define MIRRORED_INSTANCE\n"
            }

            if key.has(ShaderKey.DeformedBit)
            {
                result.vertex += cast(string, DeformationResources.VertexSource)
            }

            result.vertex += cast(string, VertexShader)
            result.fragment = String.from(header)
            result.fragment += "#define PRISM_FORWARD_FRAGMENT\n"
            result.fragment += defines
        }
        if pass == .AlphaCapture
        {
            result.fragment += cast(string, AlphaLayerSource)
            result.fragment += cast(string, #include("shaders/alphacapture.glsl"))
        }

        if pass == .GBuffer and .device.features().maxColorImages >= 3
        {
            result.fragment += "#define GBUFFER_REFLECTANCE\n"
        }

        result.fragment += cast(string, BrdfSource)
        result.fragment += Environment.glslSource()
        if lights
        {
            result.fragment += LightGrid.glslSource()
        }

        if lights and key.has(ShaderKey.ProbesBit)
        {
            result.fragment += cast(string, ProbesForward)
            result.fragment += cast(string, ProbesSource)
            if (pass == .Transparent or pass == .AlphaCapture) and key.alphaMode() == .Blend
            {
                result.fragment += "#define PRISM_TRANSPARENT_OCCLUSION\n"
                result.fragment += cast(string, TransparentVisibilityPass.EmissionSource)
                result.fragment += cast(string, ForwardOcclusion)
            }
        }

        if pass == .Transparent and (key.features() & .Transmission)
        {
            result.fragment += cast(string, ForwardGlass)
        }

        result.fragment += cast(string, MaterialSource)
        result.fragment += cast(string, FragmentShader)
        return result
    }

    // Creates the forward pipeline of `pipelineKey`.
    //
    // Interactive Vulkan views queue the variant for its attachments. Devices using fallbacks
    // can draw from a baked neutral shader pair ([[ShaderKey.fallback]]).
    mtd compile(pipelineKey: ShaderKey, mesh = false)->PipelineHandle fail
    {
        let key             = ShaderKey{pipelineKey.bits & ~ShaderKey.SamplesMask}
        let deferredSamples = cast(u32, (pipelineKey.bits & ShaderKey.SamplesMask) >> ShaderKey.SamplesShift)
        let pass            = key.pass()
        let shaders         = .forwardShaders(key, mesh)
        var neutral: ShaderTexts
        if not mesh and key.fallback().bits != key.bits
        {
            neutral = .forwardShaders(key.fallback())
        }

        var attributes: [8] VertexAttribute = [
            {location: 0, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.position))},
            {location: 1, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.normal))},
            {location: 2, format: .Float2, slot: 0, offset: cast(u32, #offsetof(Vertex.texCoord))},
            {location: 3, format: .Float4, slot: 0, offset: cast(u32, #offsetof(Vertex.tangent))}]
        var attributeCount = 4_u64
        var offset         = 0_u32
        for set in key.extraTexCoords()
        {
            attributes[attributeCount] = {location: 4 + set, format: .Float2, slot: 1, offset: offset}
            attributeCount += 1
            offset         += 8
        }

        if key.has(ShaderKey.VertexColorBit)
        {
            attributes[attributeCount] = {location: 7, format: .Float4, slot: 1, offset: offset}
            attributeCount += 1
        }

        // A shadow view draws both faces of its casters, so that open meshes and the back faces
        // of closed ones cast, with the depth bias of the settings.
        let shadow    = pass == .Shadow
        let paneDepth = pass == .TransmissionDepth
        let gbuffer   = pass == .GBuffer
        var desc      = PipelineDesc{shaders: {shaders.vertex, shaders.fragment},
                                     fallback: {neutral.vertex, neutral.fragment},
                                     attributes: attributes[0 until attributeCount],
                                     cullMode: shadow or key.has(ShaderKey.DoubleSidedBit) ? .None : .Back,
                                     frontFace: key.has(ShaderKey.MirroredBit) ? .Clockwise : .CounterClockwise,
                                     depthCompare: pass == .Opaque ? .Equal : .Less,
                                     depthWrite: pass == .Depth or
                                                 pass == .Picking or
                                                 shadow or
                                                 paneDepth or
                                                 gbuffer or
                                                 (pass == .Transparent and key.alphaMode() != .Blend),
                                     colorWrite: pass != .Depth and not shadow and not paneDepth,
                                     alphaToCoverage: pass == .Depth and key.has(ShaderKey.MultisampleBit),
                                     blend: pass == .Transparent ? .Alpha : .Opaque}
        desc.pushConstantBytes = #sizeof(ForwardConstants)

        if shadow
        {
            desc.attachments = {noColor: true, samples: 1}
            desc.depthBias   = .settings.shadows.depthBias
            desc.slopeBias   = .settings.shadows.slopeBias
        }

        if paneDepth
        {
            desc.attachments = {noColor: true, samples: 1}
        }

        if pass == .AlphaCapture
        {
            desc.attachments = {color: .Rgba16Float, samples: 1, colorCount: 2, extraColors: [.R16Float, .Rgba8, .Rgba8]}
            desc.blend       = .Additive
        }

        if pass == .ShadowFilter
        {
            desc.attachments = {color: .Rgba16Float, samples: 1}
            desc.cullMode    = .None
            desc.depthWrite  = true
        }

        // The visibility buffer stores the draw and triangle of the nearest surface with its depth.
        if pass == .Visibility
        {
            desc.attachments = {color: VisibilityPass.Format, samples: 1}
            desc.depthWrite  = true
        }

        // A resolve covers the scene color once per permutation, each pixel for one of them: it
        // reads no vertex and leaves depth alone.
        if pass == .VisibilityResolve
        {
            desc.attributes        = []
            desc.cullMode          = .None
            desc.depthTest         = false
            desc.depthWrite        = false
            desc.pushConstantBytes = #sizeof(VisibilityResolveConstants)
        }

        if pass == .Picking
        {
            desc.attachments = {color: .Rgba32Float, samples: 1}
        }

        // The G-buffer stores normals and motion, with diffuse reflectance on devices with a third output.
        if gbuffer
        {
            let target = ScreenSpaceLighting.gbufferDesc(0, 0, .device.features().maxColorImages >= 3)
            desc.attachments = {color: target.format, samples: target.samples, colorCount: target.colorCount, extraColors: target.extraFormats}
        }

        if deferredSamples and not desc.attachments.samples
        {
            desc.attachments = {color: .Rgba16Float, samples: deferredSamples}
        }

        // The mesh permutation fetches its vertices itself, from the cluster records
        // (shaders/meshclusters.glsl), and is created at once.
        if mesh
        {
            desc.shaders           = {glslTask: shaders.task, glslMesh: shaders.mesh, glslFragment: shaders.fragment}
            desc.fallback          = {}
            desc.attributes        = []
            desc.pushConstantBytes = #sizeof(MeshForwardConstants)
            return try .device.createPipeline(desc)
        }

        if key.has(ShaderKey.DeformedBit)
        {
            var storage: DeformedPipelineDesc
            let prepared = .deformation.preparePipeline(desc, ref storage)
            return deferredSamples ? try .deferredPipelines!.queueMaterialPipeline(prepared) : try .device.createPipeline(prepared)
        }

        return deferredSamples ? try .deferredPipelines!.queueMaterialPipeline(desc) : try .device.createPipeline(desc)
    }

    mtd materialPipelineReady(index: u32, cache: *const PipelineCache)->bool fail
    {
        return not .deferredPipelines or
               index == PipelineCache.Missing or
               try .deferredPipelines.materialPipelineReady(cache.handle(index))
    }

    // Depth bias is pipeline state, not a shader permutation. Preserve the
    // dense indices cached on primitives and refresh only the depth casters.
    mtd refreshShadowBias() fail
    {
        let bias = Vector2{.settings.shadows.depthBias, .settings.shadows.slopeBias}
        if .shadowBiasValid and bias.x == .shadowBias.x and bias.y == .shadowBias.y
        {
            return
        }

        // Retry the whole set if a pipeline fails midway, even if the caller
        // changes back to the previous settings before the next frame.
        .shadowBiasValid       = false
        .shadows.retainedViews = 0
        let cache = .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
        for index in cast(u32, cache.count()) where cache.key(index).pass() == .Shadow
        {
            .device.destroyPipeline(cache.replace(index, try .compile(cache.key(index))))
        }

        .shadowBias      = bias
        .shadowBiasValid = true
    }

    // Adds to `jobs` the preparation of the draws, the light grid and the shadow views of the view
    // that [[Prism.Renderer.beginPreparation]] began.
    //
    // Camera draw preparation and light-grid construction can run together. Shadow casters
    // are culled after their frusta are known and appended once the camera draw indices are set.
    // The jobs write only the renderer's draw lists, its light grid and its shadow views, which
    // the passes of the frame before no longer read ([[Prism.Renderer.holdDraws]]), and leave
    // their results in `viewPreparation`.
    mtd scheduleViewPreparation(jobs: FrameJobs, world: *const RenderWorld, request: *const RenderView, frame: *const CameraFrame, picking: bool)->PreparationJobs
    {
        let renderer = me
        let profiler = ref .frameProfiler
        let prepared = ref .viewPreparation
        var result: PreparationJobs

        result.draws = jobs.device(func|renderer, profiler, world, request, frame, picking|(_) fail
        {
            let camera  = request.camera
            let eye     = camera.position()
            let forward = (camera.target - eye).normalized()
            renderer.lodEye    = eye
            renderer.lodPixels = viewPixels(camera, frame.outputHeight)
            let mark = profiler.beginJob("prepare draws")
            defer profiler.endJob(mark)
            renderer.expandClusterDraws(world, frame.viewProjection, frame.gpuClusters)
            try renderer.prepareDraws(world, eye, forward, picking, frame.screenSpace)
            renderer.cullOccludedDraws(world, frame, picking)
        })
        result.first[0] = result.draws
        result.lists    = result.draws
        if .lighting and not request.settings.neutralLighting
        {
            let onGpu = request.settings.gpuLightClusters and .device.features().compute
            let grid  = jobs.pool(func|renderer, profiler, world, prepared, onGpu|(_)
            {
                prepared.lightsJob = profiler.beginJob("lights")
                let mark = profiler.beginJob("light grid", prepared.lightsJob)
                renderer.lightGrid.buildWithSun(world, prepared.lightView, renderer.frameSun(), refineTiles: true, onGpu: onGpu)
                profiler.endJob(mark)
            })
            result.first[1] = grid

            var drawLists = grid
            if request.settings.shadows.enabled
            {
                let plan = jobs.device(func|renderer, profiler, prepared|(_) fail
                {
                    if renderer.lightGrid.lightCount()
                    {
                        let mark = profiler.beginJob("plan shadows", prepared.lightsJob)
                        defer profiler.endJob(mark)
                        try renderer.refreshShadowBias()
                        try renderer.shadows.prepare(renderer.device, renderer.settings.shadows)
                        renderer.shadows.plan(ref renderer.lightGrid, renderer.settings.shadows, prepared.lightingBounds, renderer.tracedCascades(prepared))
                        prepared.shadowViews = renderer.shadows.viewCount
                    }
                })
                // The GPU culls the casters of the primitives it culls for the camera.
                let onGpu = .cullFilter(ref request.settings, picking, world.slotCount()).active and request.settings.gpuShadowCulling
                let cull  = jobs.pool(func|renderer, profiler, world, prepared, onGpu|(job)
                {
                    let casters = renderer.viewState.shadowCulling.select(renderer, world, onGpu)
                    if prepared.shadowViews
                    {
                        renderer.shadows.cull(world, job, profiler, prepared.lightsJob, casters)
                    }
                })
                jobs.precede(grid, plan)
                jobs.precede(result.draws, plan)
                jobs.precede(plan, cull)
                drawLists = cull
            }

            let lights = jobs.device(func|renderer, profiler, world, prepared|(_) fail
            {
                let mark = profiler.beginJob("light upload", prepared.lightsJob)
                defer
                {
                    profiler.endJob(mark)
                    profiler.endJob(prepared.lightsJob)
                }

                try renderer.uploadLights(world, prepared.shadowViews)
            })
            jobs.precede(drawLists, lights)
            jobs.precede(result.draws, lights)
            result.lists = lights
        }

        let sortWork = func|renderer, profiler, prepared|(_: Threading.TaskJob) fail
        {
            let mark = profiler.beginJob("sort")
            renderer.sortPassDraws(prepared.shadowViews)
            profiler.endJob(mark)
        }

        result.sort = world.slotCount() >= ParallelSortDraws ? jobs.pool(sortWork) : jobs.device(sortWork)
        jobs.precede(result.lists, result.sort)
        return result
    }

    // Adds to `jobs` what the passes of the view read besides its draws: the deformation and the
    // material table, which follow the camera draws, and the traced scene, whose instances and
    // lights are placed on any worker and whose tables and constants follow the lights.
    //
    // The deformation and the material table go to arrays and tables of the frame's slot, which
    // the passes of a frame still in flight, when `inFlight`, do not read; the uploads must follow
    // the job that chose that slot ([[Renderer.drawTableSlot]]). The placement writes only what the
    // passes of the frame before do not read. The traced scene must follow the beginning of the
    // view ([[Renderer.beginView]]), whose environment and probe volume it reads, and which follows
    // the completion of the frame before: its tables and constants are those the passes of that
    // frame read.
    mtd scheduleViewUploads(jobs: FrameJobs, world: *const RenderWorld, frame: *const CameraFrame, prepared: PreparationJobs, inFlight: bool)->ViewUploads
    {
        let renderer = me
        let profiler = ref .frameProfiler
        var result: #returntype
        result.uploads = jobs.device(func|renderer, profiler, world, inFlight|(_) fail
        {
            let deforming = profiler.beginJob("deformation upload")
            try renderer.deformation.uploadFrame(renderer.device, world, inFlight)
            profiler.endJob(deforming)

            let drawing = profiler.beginJob("material table upload")
            try renderer.uploadMaterialTable()
            profiler.endJob(drawing)
        })

        result.places = jobs.pool(func|renderer, profiler, world|(_)
        {
            if renderer.rayScene.uploaded
            {
                let mark = profiler.beginJob("traced placements")
                renderer.rayScene.place(world)
                profiler.endJob(mark)
            }
        })

        let preparation = ref .viewPreparation
        let trace       = jobs.device(func|renderer, profiler, world, frame, preparation|(_) fail
        {
            let neutral  = renderer.settings.neutralLighting
            let uniforms = ref preparation.frame

            // The headlight stands in for punctual lighting in a world without any lights.
            if renderer.lighting and not neutral and renderer.lightGrid.lightCount()
            {
                uniforms.lightColor = {}
            }

            let mark = profiler.beginJob("traced scene")
            defer profiler.endJob(mark)
            // The placement job has finished building the world hierarchy.
            // Sample it with the unjittered view before any probe pass reads it.
            if not neutral and renderer.globalIllumination.active
            {
                let settings = renderer.settings.globalIllumination
                let gi       = ref renderer.globalIllumination
                if settings.probeSpacing <= 0 and renderer.rayScene.uploaded
                {
                    gi.volume.adaptView(ref renderer.rayScene, frame.outputProjection, renderer.probeSceneBounds)
                }

                let eye = uniforms.cameraPosition
                gi.beginFrame(settings, {eye.x, eye.y, eye.z}, preparation.lightingBounds)
            }

            let toLight = Vector3{uniforms.lightDirection.x, uniforms.lightDirection.y, uniforms.lightDirection.z}
            preparation.emissive = not neutral and try renderer.prepareEmissiveLighting(world, deref uniforms, toLight, frame.width, frame.height)
            preparation.traces   = not neutral and try renderer.prepareProbeTracing(world, deref uniforms, toLight, preparation.emissive)
            preparation.reflects = frame.screenSpace and try renderer.prepareReflectionTracing(world, deref uniforms, toLight, preparation.emissive or preparation.traces, frame.width, frame.height)
            if preparation.emissive
            {
                uniforms.emissiveLighting = [renderer.emissiveLighting.entries[4].index, frame.width, 0, 0]
            }
        })

        result.trace = trace
        jobs.precede(prepared.draws, result.uploads)
        jobs.precede(result.uploads, trace)
        jobs.precede(result.places, trace)
        jobs.precede(prepared.lists, trace)
        return result
    }

    // Returns the cascades the frame draws for the directional light whose shadow it traces.
    //
    // The opaque surfaces take the traced shadow; a multisampled edge that shades another surface
    // than its pixel holds takes it from the neighbor pixel of the nearest depth. The transparent
    // surfaces sample the shadow at points the traced shadow does not hold, so they keep the
    // cascades of the settings. So does the volumetric fog, whose coarse cells take a single
    // cascade over the whole depth. The draws of the frame must be prepared.
    mtd const tracedCascades(prepared: *const ViewPreparation)->TracedCascades
    {
        if not prepared.tracesShadow or not .transparentKeys.isEmpty()
        {
            return {}
        }

        let slot = .lightGrid.brightestDirectional()
        return prepared.fogShadows ? TracedCascades{slot, .settings.shadows.cascadeSize, 1} : TracedCascades{slot}
    }

    mtd uploadLights(world: *const RenderWorld, views: u64) fail
    {
        for index in views
        {
            let shadow = ref .shadows.views[index]
            try .addShadowDraws(world, shadow, index)
            if shadow.filtered
            {
                if not shadow.retained
                {
                    try shadow.prepareFilter(.device)
                }

                .lightGrid.shadowViews[index].words[26] = shadow.filterEntry.index
                .lightGrid.shadowViews[index].words[27] = .clampEntry.index
                .lightGrid.shadowViews[index].words[28] = shadow.secondEntry.isValid() ? shadow.secondEntry.index : 0
            }
        }

        // Surfaces under the volumetric fog receive the directional light its height profile lets
        // through, up to the same reach as the fog's own light.
        let fog = ref .settings.volumetricFog
        .lightGrid.header.medium = fog.enabled and fog.dimsSunlight and fog.density > 0
                                   ? Vector4{fog.density, fog.baseHeight, Math.max(fog.heightFalloff, 0), Math.max(fog.maxDistance, 0.01)}
                                   : Vector4{}
    }

    // Writes the light data of the frame in frame slot `slot`, once the GPU has finished the frame
    // that last used it, with the pipelines of the GPU cluster build when it lists the clusters.
    mtd writeLightData(slot: u32) fail
    {
        if .lightGrid.clustersOnGpu
        {
            try .lightGrid.prepareClusters(.device)
        }

        try .lightGrid.upload(.device, slot, .frames.frameCount())
    }

    // Adds the depth and filter casters culled against `view`, shadow view `index`, to the draw
    // lists of the frame, with their shadow pipelines, and lists them in the view's keys, by
    // pipeline and primitive. Deformed instances cast the shape the camera sees. When the frame
    // cuts its clusters on the GPU, the casters of dense primitives go to the GPU's cut instead
    // ([[queueShadowClusterCut]]).
    mtd addShadowDraws(world: *const RenderWorld, view: *ShadowView, index: u64) fail
    {
        view.keys.clear()
        view.filterKeys.clear()
        if view.retained
        {
            return
        }

        view.filtered = false
        for item in view.items where item.primitive < .primitives.count and .primitives[item.primitive].indexCount
        {
            let gpu      = ref .primitives[item.primitive]
            let material = ref .materials[gpu.material]
            if material.transparent and not material.filtersLight
            {
                continue
            }

            let deformed = world.isDeformed(item.instance) and .deformation.deforms(item.primitive)
            let filters  = material.filtersLight
            let pipeline = try .pipelineFor(gpu, filters ? .ShadowFilter : .Shadow, false, deformed)
            let cache    = not filters and .activeView.isValid() ? ref .viewState.shadowPipelines : ref .pipelines
            if not try .materialPipelineReady(pipeline, cache)
            {
                continue
            }

            // A dense primitive casts the clusters of a cut of its hierarchy where that is cheaper,
            // cut on the GPU when the frame cuts there.
            if not filters and not deformed and .gpuCulling.cutsOnGpu and .queueShadowClusterCut(world, view, index, deref item, pipeline)
            {
                continue
            }

            if not filters and not .gpuCulling.cutsOnGpu and .shadowMeshClusters(world, view, deref item)
            {
                let worldScale = largestScale(world.transforms[item.instance])
                let dag        = ref (unwrap .meshStreaming).meshes[.meshStreaming.byPrimitive[item.primitive]].clusters
                for cluster in .meshClusterDraws
                {
                    let slot = dag.clusters[cluster].slot
                    .addShadowCaster(view, deref item, pipeline, slot, .casterOffsets ? .meshLevels[slot].error * worldScale : 0, false)
                }

                continue
            }

            let level = .shadowLevel(world, view, item.instance, item.primitive)
            .addShadowCaster(view, deref item, pipeline, level.level, level.offset, filters)
        }
    }

    // Adds a caster of `item` drawing level `level`, moved by `offset` away from the light, to
    // the draw lists of the frame and to the keys of shadow view `view`.
    mtd addShadowCaster(view: *ShadowView, item: DrawItem, pipeline: u32, level: u32, offset: f32, filters: bool)
    {
        let index = cast(u64, .drawItems.count)
        .drawItems.add(item)
        .drawPipelines.add(DrawPipelines{pipeline, PipelineCache.Missing, PipelineCache.Missing, level, 0, offset})
        .shadowTriangles += (level == NoLevel ? .primitives[item.primitive].indexCount : .meshLevels[level].indexCount) / 3
        let key = ((cast(u64, pipeline) & PipelineMask) << PipelineShift) |
                  ((cast(u64, item.primitive) & PrimitiveMask) << PrimitiveShift) |
                  index
        if filters
        {
            view.filterKeys.add(key)
            view.filtered = true
        }
        else
        {
            view.keys.add(key)
        }
    }

    // Writes the instance of every position of the sorted opaque and shadow lists into the draw
    // slot table of frame slot `slot`, which instanced draws read: the camera's opaque draws
    // first, then the casters and the thin casters of each shadow view.
    mtd writeDrawSlots(slot: u32, shadowViews: u64) fail
    {
        var count = .drawKeys.count
        for index in shadowViews
        {
            let view = ref .shadows.views[index]
            count += view.keys.count + view.filterKeys.count
        }

        let slots = try .drawSlots.begin(.device, slot, count)
        if not count
        {
            return
        }

        let items = .drawItems.toSlice()

        func fill(slots: [..] u32, items: [..] const DrawItem, keys: [..] const u64, first: u64)->u32
        {
            for key, position in keys
            {
                slots[first + position] = items[key & DrawIndexMask].instance
            }

            return cast(u32, first)
        }

        var used = cast(u64, .drawKeys.count)
        discard fill(slots, items, .drawKeys.toSlice(), 0)
        for index in shadowViews
        {
            let view = ref .shadows.views[index]
            view.keySlots    = fill(slots, items, view.keys.toSlice(), used)
            used             += view.keys.count
            view.filterSlots = fill(slots, items, view.filterKeys.toSlice(), used)
            used             += view.filterKeys.count
        }

        try .drawSlots.flush(.device, slot, count)
    }

    // The device thread resolves pipelines and assigns draw indices. Each pass then sorts its
    // own keys, without touching the draw table or another pass's keys.
    mtd sortPassDraws(shadowViews: u64)
    {
        if .drawItems.count < ParallelSortDraws or (not shadowViews and .transparentKeys.isEmpty())
        {
            sortDrawKeys(ref .drawKeys, ref .drawSortScratch)
            sortDrawKeys(ref .transparentKeys, ref .transparentSortScratch)
            for index in shadowViews
            {
                .shadows.views[index].sortDraws()
            }

            return
        }

        let renderer = me
        parallel for |renderer| index in shadowViews + 2
        {
            switch index
            {
            case 0:  sortDrawKeys(ref renderer.drawKeys, ref renderer.drawSortScratch)
            case 1:  sortDrawKeys(ref renderer.transparentKeys, ref renderer.transparentSortScratch)
            default: renderer.shadows.views[index - 2].sortDraws()
            }
        }
    }

    // Allocates the probe volume of the frame when the settings ask for it, or releases
    // it. The shading passes read it, so their pipelines are resolved again when that changes.
    mtd prepareGlobalIllumination() fail
    {
        if .wantsGlobalIllumination()
        {
            var settings = .settings.globalIllumination
            let automatic = settings.probeSpacing <= 0
            if .globalIllumination.active and .globalIllumination.volume.automatic != automatic
            {
                .globalIllumination.release(.device)
            }

            settings.probeSpacing = sceneProbeSpacing(settings, .probeSceneBounds)
            try .globalIllumination.prepare(.device, settings)
            .globalIllumination.volume.automatic = automatic
            .globalIllumination.active = true
        }
        else if .globalIllumination.active
        {
            .globalIllumination.release(.device)
        }
    }

    // Prepares the traced scene for a frame seen through `traced`, whose headlight shines toward
    // -`toLight`: its instances and lights, and on a device with ray queries its top level, which
    // the frame constants then name.
    internal mtd prepareTracedFrame(world: *const RenderWorld, traced: TraceFrameData, toLight: Vector3) fail
    {
        var headlight: TracedLight
        headlight.direction = -toLight
        headlight.kind      = cast(u32, LightKind.Directional)
        headlight.radiance  = {.settings.headlight, .settings.headlight, .settings.headlight}
        try .rayScene.prepareFrame(.device, world, traced, unwrap .frameEnvironment, .clampSampler, .baker.brdfTable, headlight, .frameSun())
        if .rayStructures.isBuilt()
        {
            try .rayStructures.prepareFrame(.device, ref .rayScene)
            try .rayScene.useStructures(.device, .rayStructures.frameTop())
        }
    }

    // Whether a frame without neutral lighting runs the probe volume: when the settings ask for
    // it, the renderer lights the scene and the device supports it.
    mtd const wantsGlobalIllumination()->bool
    {
        return .settings.globalIllumination.enabled and
               .lighting and
               GlobalIllumination.isSupported(.device)
    }

    // Whether the probe volume of the frame traces the scene: when it is on and the scene was
    // uploaded for tracing.
    mtd const tracesProbes()->bool => .globalIllumination.active and .rayScene.uploaded

    // Whether a frame with screen-space lighting traces its reflections through the scene: when
    // the settings ask for them, the device can, and the scene was uploaded for tracing.
    mtd const tracesReflections()->bool
    {
        return .settings.tracedReflections.enabled and
               TracedReflections.supports(.device.features()) and
               .rayScene.uploaded
    }

    // Whether the frame runs the emissive lighting: when the settings ask for it and the traced
    // scene holds emissive triangles.
    mtd const tracesEmissive()->bool => .settings.emissiveLights and .rayScene.uploaded and .rayScene.hasLights()

    // Sends the constants of the probe volume of the frame seen through `frame`, and prepares the
    // traced scene for its trace unless the emissive lighting, when `prepared`, already did.
    // Returns whether the probes are traced: when the volume is on and the scene was uploaded for
    // tracing, which needs the settings to ask for the volume before the upload.
    mtd prepareProbeTracing(world: *const RenderWorld, frame: FrameRecord, toLight: Vector3, prepared: bool)->bool fail
    {
        if not .globalIllumination.active
        {
            return false
        }

        if not .tracesProbes()
        {
            try .globalIllumination.writeConstants(.device)
            return false
        }

        if not prepared
        {
            var traced: TraceFrameData
            traced.viewProjection         = frame.viewProjection
            traced.inverseViewProjection  = frame.inverseViewProjection
            traced.previousViewProjection = frame.viewProjection
            traced.cameraPosition         = {frame.cameraPosition.x, frame.cameraPosition.y, frame.cameraPosition.z, .settings.exposure.scale}
            try .prepareTracedFrame(world, traced, toLight)
        }

        try .globalIllumination.prepareTrace(.device, ref .rayScene, .probeRayQueries, prepared)
        try .globalIllumination.writeConstants(.device)
        return true
    }

    // Prepares the traced reflections of a frame of `width` by `height` pixels seen through
    // `frame`, and the traced scene for their trace unless the emissive lighting or the probes,
    // when `prepared`, already did. Returns whether the frame traces them: when the settings ask
    // for them, the device can, and the scene was uploaded for tracing.
    mtd prepareReflectionTracing(world: *const RenderWorld, frame: FrameRecord, toLight: Vector3, prepared: bool, width, height: u32)->bool fail
    {
        if not .tracesReflections()
        {
            return false
        }

        try .tracedReflections.prepare(.device, .settings.tracedReflections, .settings.screenSpace, width, height)
        if not prepared
        {
            var traced: TraceFrameData
            traced.viewProjection         = frame.viewProjection
            traced.inverseViewProjection  = frame.inverseViewProjection
            traced.previousViewProjection = frame.viewProjection
            traced.cameraPosition         = {frame.cameraPosition.x, frame.cameraPosition.y, frame.cameraPosition.z, .settings.exposure.scale}
            try .prepareTracedFrame(world, traced, toLight)
        }

        return true
    }

    // Prepares the emissive lighting of a frame seen through `frame`, whose headlight shines
    // toward -`toLight`. Returns whether the frame runs it: when the settings ask for it and the
    // traced scene holds emissive triangles.
    mtd prepareEmissiveLighting(world: *const RenderWorld, frame: FrameRecord, toLight: Vector3, width, height: u32)->bool fail
    {
        if not .tracesEmissive()
        {
            .emissiveLighting.restart()
            return false
        }

        if not .emissiveLighting.isCreated()
        {
            .emissiveLighting = try EmissiveLighting.create(.device)
        }

        try .emissiveLighting.prepare(.device, width, height)
        var traced: TraceFrameData
        traced.viewProjection         = frame.viewProjection
        traced.inverseViewProjection  = frame.inverseViewProjection
        traced.previousViewProjection = .emissiveLighting.previous(frame.viewProjection)
        traced.cameraPosition         = {frame.cameraPosition.x, frame.cameraPosition.y, frame.cameraPosition.z, .settings.exposure.scale}
        try .prepareTracedFrame(world, traced, toLight)
        .emissiveLighting.advance(ref .rayScene, frame.viewProjection)
        return true
    }

    // Keep sorted draws until every capture pipeline is ready for this view.
    mtd prepareAlphaCapture(keys: [..] const u64)->bool fail
    {
        if not keys.count
        {
            return false
        }

        var captures: Array!{u32}
        var ready = true
        for key in keys
        {
            let index   = key & DrawIndexMask
            let shader  = .pipelines.key(.drawPipelines[index].shading)
            let gpu     = ref .primitives[.drawItems[index].primitive]
            let capture = try .pipelineFor(gpu, .AlphaCapture, shader.has(ShaderKey.MirroredBit), shader.has(ShaderKey.DeformedBit))
            if not try .materialPipelineReady(capture, ref .pipelines)
            {
                ready = false
            }

            captures.add(capture)
        }

        if not ready
        {
            return false
        }

        for key, index in keys
        {
            .drawPipelines[key & DrawIndexMask].shading = captures[index]
        }

        return true
    }

    mtd createAlphaPipelines() fail
    {
        let shaders = alphaShaders()
        let clear   = try .device.createComputePipeline({shaders: {glslCompute: shaders.clear},
                                                         pushConstantBytes: cast(u32, #sizeof(AlphaClearConstants))})
        defer #fail .device.destroyPipeline(clear)
        .alphaResolvePipeline = try .device.createPipeline(alphaResolveDesc(shaders.resolveVertex, shaders.resolveFragment))
        .alphaClearPipeline   = clear
    }

    // Keep each group's existing order. A blended transmissive surface cannot define the
    // depth of a pane because it leaves a share of the layers behind it visible.
    mtd const partitionTransmission(keys: [..] const u64, panes, blends: *Array!{u64})->bool
    {
        for key in keys
        {
            let state  = .drawPipelines[key & DrawIndexMask]
            let shader = .pipelines.key(state.shading)
            if not (shader.features() & .Transmission)
            {
                blends.add(key)
                continue
            }

            if shader.alphaMode() == .Blend
            {
                return false
            }

            panes.add(key)
        }

        return not panes.isEmpty()
    }

    // A pending depth variant must never hide the pane's lit draw.
    mtd preparePaneDepth(panes: [..] const u64)->bool fail
    {
        var ready = true
        for key in panes
        {
            let index  = key & DrawIndexMask
            let state  = ref .drawPipelines[index]
            let shader = .pipelines.key(state.shading)
            let gpu    = ref .primitives[.drawItems[index].primitive]
            state.depth = try .pipelineFor(gpu, .TransmissionDepth, shader.has(ShaderKey.MirroredBit), shader.has(ShaderKey.DeformedBit))
            if not try .materialPipelineReady(state.depth, ref .pipelines)
            {
                ready = false
            }
        }

        return ready
    }

    // The visibility grid is read only by lit alpha-blended draws. Bound their footprint so
    // rays are not needed over empty tiles, leaving the full view for uncertain bounds.
    mtd const blendVisibilityRegion(world: *const RenderWorld, viewProjection: Matrix4x4, width, height: u32)->TransmissionRegion
    {
        var low  = Vector2{1, 1}
        var high = Vector2{-1, -1}
        for key in .transparentKeys
        {
            let index     = key & DrawIndexMask
            let item      = .drawItems[index]
            let primitive = ref .primitives[item.primitive]
            let shader    = ShaderKey{.materials[primitive.material].key}
            if shader.alphaMode() != .Blend or shader.features() & .Unlit
            {
                continue
            }

            let state = .drawPipelines[index]
            let box   = state.level == NoLevel ? primitive.drawBounds : .meshLevels[state.level].drawBounds
            if .transparentKeys.count > 64 or
               box.isEmpty() or
               .pipelines.key(state.shading).has(ShaderKey.DeformedBit)
            {
                return TransmissionRegion.full(width, height)
            }

            let bounds = OccludedDrawBounds.of(box, world.transforms[item.instance], viewProjection)
            if bounds.nearest <= 0
            {
                return TransmissionRegion.full(width, height)
            }

            low  = {Math.min(low.x, bounds.low.x), Math.min(low.y, bounds.low.y)}
            high = {Math.max(high.x, bounds.high.x), Math.max(high.y, bounds.high.y)}
            if low.x <= -1 and low.y <= -1 and high.x >= 1 and high.y >= 1
            {
                return TransmissionRegion.full(width, height)
            }
        }

        if low.x > high.x or low.y > high.y
        {
            return {}
        }

        return TransmissionRegion.projected(low, high, width, height)
    }

    // Separated pane bounds need only one shading pass. Compare the projected draw bounds
    // directly for small groups, and use conservative grid occupancy for many panes.
    mtd const paneOverlap(world: *const RenderWorld, panes, blends: [..] const u64, viewProjection: Matrix4x4, width, height: u32)->TransmissionRegion
    {
        // Keep pane depth storage within 8 MiB. Mixed views have two depth images and a
        // geometry budget for both the rear pane and the alpha that needs another capture.
        let mixed      = blends.count != 0
        let maxPixels  = (mixed ? 1_u64 : 2_u64) * 1024 * 1024
        let maxIndices = (mixed ? 64_u64 : 32_u64) * 1024 * 3
        if panes.count < 2 or cast(u64, width) * height > maxPixels
        {
            return {}
        }

        var indices = 0_u64
        for group in [panes, blends]
        {
            for key in group
            {
                let index = key & DrawIndexMask
                let level = .drawPipelines[index].level
                let gpu   = ref .primitives[.drawItems[index].primitive]
                indices += level == NoLevel ? gpu.indexCount : .meshLevels[level].indexCount
                if indices > maxIndices
                {
                    return {}
                }
            }
        }

        var projected: [64] OccludedDrawBounds
        let compareBounds = panes.count <= projected.count
        var regionLow     = Vector2{1, 1}
        var regionHigh    = Vector2{-1, -1}
        var overlaps      = false
        var occupied:  [16] u32
        for key, index in panes
        {
            let item  = .drawItems[key & DrawIndexMask]
            let state = .drawPipelines[key & DrawIndexMask]
            let gpu   = ref .primitives[item.primitive]
            let box   = state.level == NoLevel ? gpu.drawBounds : .meshLevels[state.level].drawBounds
            if box.isEmpty() or .pipelines.key(state.shading).has(ShaderKey.DeformedBit)
            {
                return TransmissionRegion.full(width, height)
            }

            let bounds = OccludedDrawBounds.of(box, world.transforms[item.instance], viewProjection)
            if bounds.nearest <= 0
            {
                return TransmissionRegion.full(width, height)
            }

            if compareBounds
            {
                if not overlaps
                {
                    for other in projected[0 until index]
                    {
                        if bounds.low.x <= other.high.x and
                           other.low.x <= bounds.high.x and
                           bounds.low.y <= other.high.y and
                           other.low.y <= bounds.high.y
                        {
                            overlaps = true
                            break
                        }
                    }

                    projected[index] = bounds
                }

                // A draw can overlap itself, so include its whole footprint in the refresh.
                regionLow  = {Math.min(regionLow.x, bounds.low.x), Math.min(regionLow.y, bounds.low.y)}
                regionHigh = {Math.max(regionHigh.x, bounds.high.x), Math.max(regionHigh.y, bounds.high.y)}
                continue
            }

            let low    = bounds.low * 8 + Vector2{8, 8}
            let high   = bounds.high * 8 + Vector2{8, 8}
            let left   = cast(u32, Math.clamp(low.x, 0, 15))
            let right  = cast(u32, Math.clamp(high.x, 0, 15))
            let top    = cast(u32, Math.clamp(low.y, 0, 15))
            let bottom = cast(u32, Math.clamp(high.y, 0, 15))
            let mask   = ((1_u32 << (right - left + 1)) - 1) << left
            for row in top to bottom
            {
                if occupied[row] & mask
                {
                    return TransmissionRegion.full(width, height)
                }

                occupied[row] |= mask
            }
        }

        return overlaps ? TransmissionRegion.projected(regionLow, regionHigh, width, height) : TransmissionRegion{}
    }

    // Bounds the full-resolution ray work before dispatch. Large or near-plane-crossing volumes
    // keep the layered screen result.
    mtd const glassRefractionRegion(world: *const RenderWorld, viewProjection: Matrix4x4, width, height: u32)
        ->{region: TransmissionRegion, nearest: f32}
    {
        if width > 65535 or height > 65535
        {
            return {TransmissionRegion{}, 0}
        }

        var low     = Vector2{1, 1}
        var high    = Vector2{-1, -1}
        var nearest = 1.0_f32
        var found   = false
        for key in .transparentKeys
        {
            let item = .drawItems[key & DrawIndexMask]
            let gpu  = ref .primitives[item.primitive]
            if not (.rayScene.materials[gpu.material].flags & RayScene.ClosedGlassFlag)
            {
                continue
            }

            let bounds = OccludedDrawBounds.of(gpu.drawBounds, world.transforms[item.instance], viewProjection)
            if gpu.drawBounds.isEmpty() or bounds.nearest <= 0
            {
                return {TransmissionRegion{}, 0}
            }

            low  = {Math.min(low.x, bounds.low.x), Math.min(low.y, bounds.low.y)}
            high = {Math.max(high.x, bounds.high.x), Math.max(high.y, bounds.high.y)}
            let state = .drawPipelines[key & DrawIndexMask]

            // Bind-pose bounds do not establish a minimum depth for a deformed surface.
            nearest = .pipelines.key(state.shading).has(ShaderKey.DeformedBit) ? 0 : Math.min(nearest, bounds.nearest)
            found   = true
        }

        if not found
        {
            return {TransmissionRegion{}, 0}
        }

        let region = TransmissionRegion.projected(low, high, width, height)
        if region.isEmpty() or GlassRefractionPass.workPixels(region) >= GlassRefractionPass.PixelBudget
        {
            return {TransmissionRegion{}, 0}
        }

        return {region, nearest}
    }

    // Finds the transmissive draws and the sorted prefix entirely behind their world bounds.
    mtd const transmissionDraws(world: *const RenderWorld, eye, forward: Vector3, bounds: maybe *Bounds)
        ->{needed: bool, backgroundDraws: u32, glossy: bool}
    {
        let absForward = forward.absolute()
        var first      = .transparentKeys.count
        var farthest   = -Swag.F32.Max
        var glossy     = false
        for key, position in .transparentKeys
        {
            let index = key & DrawIndexMask
            let state = .drawPipelines[index]
            if not (.pipelines.key(state.shading).features() & .Transmission)
            {
                continue
            }

            first = Math.min(first, position)
            if first == 0 and not bounds
            {
                return {true, 0, false}
            }

            let box = world.boxes[.drawItems[index].instance]
            if bounds
            {
                bounds.add(box.toBounds())
                let primitive = ref .primitives[.drawItems[index].primitive]
                glossy = glossy or .rayScene.materials[primitive.material].surface.y > GlassReflectionPass.GlossyThreshold
            }

            if first != 0
            {
                let farDepth = box.isEmpty() ? Swag.F32.Max : (box.center - eye).dot(forward) + box.extent.dot(absForward)
                farthest = Math.max(farthest, farDepth)
            }
        }

        if first == .transparentKeys.count
        {
            return {false, 0, false}
        }

        var backgroundDraws = 0_u32
        for position in first
        {
            let index     = .transparentKeys[position] & DrawIndexMask
            let box       = world.boxes[.drawItems[index].instance]
            let nearDepth = (box.center - eye).dot(forward) - box.extent.dot(absForward)
            if box.isEmpty() or nearDepth <= farthest
            {
                break
            }

            backgroundDraws += 1
        }

        return {true, backgroundDraws, glossy}
    }

    // Compacts resident draws, resolves their pipelines, and builds the sort keys for each pass.
    mtd prepareDraws(world: *const RenderWorld, eye, forward: Vector3, picking: bool, screenSpace: bool, advanceLevels: bool = true) fail
    {
        // Coverage and the set of light integrals select the forward pipelines.
        let multisample     = .settings.samples > 1
        let hasSun          = .settings.solarSky.enabled and not .settings.neutralLighting and .solarSun.live
        var punctualOnly    = .settings.environmentIntensity == 0 and not hasSun
        var pointLightsOnly = .lighting and
                              not .settings.neutralLighting and
                              not .settings.shadows.enabled and
                              not hasSun and
                              world.lightCount() > 0
        for light in world.lights.records where light.live
        {
            if light.extentX > 0 or light.kind == .Tube or light.kind == .Rect or light.kind == .Disk
            {
                punctualOnly    = false
                pointLightsOnly = false
                break
            }

            pointLightsOnly = pointLightsOnly and light.kind == .Point
        }

        .multisample     = multisample
        .punctualOnly    = punctualOnly
        .pointLightsOnly = pointLightsOnly
        .visibilityFrame = .supportsVisibilityBuffer()
        let softwareRaster = .visibilityFrame and .softwareRasterFor(ref .settings)
        .meshFrame       = .meshClustersFor(ref .settings, screenSpace)

        .drawKeys.clear()
        .transparentKeys.clear()
        .drawPipelines.clear()
        .fadeDraws.clear()
        if advanceLevels
        {
            .levelFades.beginFrame()
        }

        .drawnTriangles  = 0
        .drawnRegions    = 0
        .shadowTriangles = 0
        var kept = 0_u64
        for item, index in .drawItems where item.primitive < .primitives.count and .primitives[item.primitive].indexCount
        {
            let gpu         = ref .primitives[item.primitive]
            let material    = gpu.material
            let mirrored    = world.mirrored[item.instance]
            let deformed    = world.isDeformed(item.instance) and .deformation.deforms(item.primitive)
            let cellFade    = world.cellFades[item.instance]
            let transparent = .materials[material].transparent
            let shading     = try .pipelineFor(gpu, transparent ? .Transparent : .Opaque, mirrored, deformed, cellFade != 0)
            let depth       = transparent ? PipelineCache.Missing : try .pipelineFor(gpu, .Depth, mirrored, deformed, cellFade != 0)
            let gbuffer     = not transparent and screenSpace ? try .pipelineFor(gpu, .GBuffer, mirrored, deformed, cellFade != 0) : PipelineCache.Missing
            let visibility  = not transparent and .visibilityFrame ? try .pipelineFor(gpu, .Visibility, mirrored, deformed, cellFade != 0) : PipelineCache.Missing
            if not try .materialPipelineReady(shading, ref .pipelines) or
               not try .materialPipelineReady(depth, ref .pipelines) or
               not try .materialPipelineReady(gbuffer, ref .pipelines) or
               not try .materialPipelineReady(visibility, ref .pipelines)
            {
                continue
            }

            let pageLevel = .meshPageDrawLevels.isEmpty() ? NoLevel : .meshPageDrawLevels[index]
            if pageLevel != NoLevel
            {
                .drawnRegions += 1
            }

            let choice = pageLevel == NoLevel ? .cameraLevels(world, item.instance, item.primitive, advanceLevels) : LevelChoice{level: pageLevel}
            let level  = choice.level
            // Use one complementary screen mask per group. Nested mesh transitions
            // keep advancing but draw only one of their levels during a cell fade.
            let fading = choice.next != NoLevel and cellFade == 0
            .drawnTriangles  += (level == NoLevel ? gpu.indexCount : .meshLevels[level].indexCount) / 3
            .drawItems[kept] = deref item
            var key = 0_u64
            if transparent
            {
                let center   = world.transforms[item.instance].transformPoint(gpu.center)
                let distance = (center - eye).dot(forward)
                key = cast(u64, ~orderedBits(distance)) << 32
                .transparentKeys.add(key | kept)
            }
            else
            {
                key = ((cast(u64, shading) & PipelineMask) << PipelineShift) | ((cast(u64, item.primitive) & PrimitiveMask) << PrimitiveShift)
                .drawKeys.add(key | kept)
            }

            let pick = picking ? try .pipelineFor(gpu, .Picking, mirrored, deformed, cellFade != 0) : PipelineCache.Missing
            .drawPipelines.add(DrawPipelines{depth, shading, gbuffer, level, fading ? -choice.fade : cellFade, 0, pick, visibility})

            // An opaque cluster small enough for the meshlets of one mesh draw takes the mesh stages
            // in the depth prepass and the forward pass alike.
            if .meshFrame and
               not transparent and
               not deformed and
               not fading and
               level != NoLevel and
               .meshLevels[level].indexCount <= MeshClusterTable.MaxIndices
            {
                let state = .drawPipelines.backPtr()
                state.meshDepth   = try .meshPipelineFor(depth)
                state.meshShading = try .meshPipelineFor(shading)
            }

            // The resolve shades the draws whose triangles it can fetch: the buffers of an
            // undeformed primitive, drawn whole. The others keep their forward shading.
            if visibility != PipelineCache.Missing and
               not deformed and
               level == NoLevel and
               not fading and cellFade == 0 and
               .visibilityStorage(gpu)
            {
                let resolve = try .pipelineFor(gpu, .VisibilityResolve, mirrored, false)
                if try .materialPipelineReady(resolve, ref .pipelines)
                {
                    // Masked coverage needs the material's alpha: it stays on the hardware.
                    let state = .drawPipelines.backPtr()
                    state.resolve  = resolve
                    state.software = softwareRaster and ShaderKey{.materials[material].key}.alphaMode() != .Mask
                }
            }

            // A crossfade draws the incoming level too, over the pixels the outgoing one leaves.
            if fading
            {
                .fadeDraws.add(FadeDraw{cast(u32, kept), choice.next, choice.fade, key})
                .drawnTriangles += .meshLevels[choice.next].indexCount / 3
            }

            kept += 1
        }

        .drawItems.resize(kept)

        // The incoming draws follow the compacted ones, sorted with them.
        for fade in .fadeDraws
        {
            let index = cast(u64, .drawItems.count)
            var state = .drawPipelines[fade.source]
            state.level = fade.level
            state.fade  = fade.fade
            let item = .drawItems[fade.source]
            .drawItems.add(item)
            .drawPipelines.add(state)
            if state.depth == PipelineCache.Missing
            {
                .transparentKeys.add(fade.key | index)
            }
            else
            {
                .drawKeys.add(fade.key | index)
            }
        }
    }

    // Historical depth nominates candidates. Only an opaque draw retained in this
    // frame may prove that a candidate's entire projected bounds remain hidden.
    mtd cullOccludedDraws(world: *const RenderWorld, frame: *const CameraFrame, picking: bool)
    {
        .viewState.occludedDraws = 0
        let feedback = ref .viewState.occlusion
        if picking or feedback.candidates.isEmpty() or not .hasStreamingDemand()
        {
            return
        }

        const MaxOccluders = 32
        .drawOccluders.clear()
        var smallest = 0_u64
        for key in .drawKeys
        {
            let index = key & DrawIndexMask
            let item  = .drawItems[index]
            let gpu   = ref .primitives[item.primitive]
            if not gpu.occluder.count or
               .drawPipelines[index].fade != 0 or
               world.isDeformed(item.instance) or
               .drawPipelines[index].level != NoLevel or
               feedback.candidates.contains(item.id())
            {
                continue
            }

            let proof = gpu.occluder.project(world.transforms[item.instance], frame.viewProjection, world.mirrored[item.instance], ShaderKey{gpu.key}.has(ShaderKey.DoubleSidedBit))
            if proof.score <= 0
            {
                continue
            }

            if .drawOccluders.count < MaxOccluders
            {
                if .drawOccluders.isEmpty() or proof.score < .drawOccluders[smallest].score
                {
                    smallest = .drawOccluders.count
                }

                .drawOccluders.add(proof)
                continue
            }

            // Most surfaces lose to the retained ones. Find a new cutoff only on replacement.
            if proof.score > .drawOccluders[smallest].score
            {
                .drawOccluders[smallest] = proof
                smallest = 0
                for existing, i in .drawOccluders where existing.score < .drawOccluders[smallest].score
                {
                    smallest = i
                }
            }
        }

        if .drawOccluders.isEmpty()
        {
            return
        }

        let padding = Vector2{4_f32 / frame.width, 4_f32 / frame.height}
        var kept    = 0_u64
        for key in .drawKeys
        {
            let index = key & DrawIndexMask
            let item  = .drawItems[index]
            if feedback.candidates.contains(item.id()) and not world.isDeformed(item.instance)
            {
                let gpu     = ref .primitives[item.primitive]
                let level   = .drawPipelines[index].level
                let box     = level == NoLevel ? gpu.drawBounds : .meshLevels[level].drawBounds
                let bounds  = OccludedDrawBounds.of(box, world.transforms[item.instance], frame.viewProjection)
                var covered = false
                for ref proof in .drawOccluders where proof.covers(bounds, padding)
                {
                    covered = true
                    break
                }

                if covered
                {
                    .viewState.occludedDraws += 1
                    .drawnTriangles -= (level == NoLevel ? gpu.indexCount : .meshLevels[level].indexCount) / 3
                    continue
                }
            }

            .drawKeys[kept] = key
            kept += 1
        }

        .drawKeys.resize(kept)
    }
}

// Draw indices fill the low 32 bits and are assigned in order. A stable radix sort of the high
// bytes keeps the full key order, including ties in material or distance.
internal func sortDrawKeys(keys, scratch: *Array!{u64})
{
    if keys.count < 4096
    {
        keys.sort()
        return
    }

    var counts: [4, 256] u64
    var varying  = 0_u32
    let firstKey = cast(u32, keys[0] >> 32)
    var previous = 0_u64
    for key in keys.toSlice()
    {
        let index = key & Renderer.DrawIndexMask
        if index < previous
        {
            keys.sort()
            return
        }

        previous = index
        let group = cast(u32, key >> 32)
        varying |= group ^ firstKey
        counts[0, group & 255]         += 1
        counts[1, (group >> 8) & 255]  += 1
        counts[2, (group >> 16) & 255] += 1
        counts[3, group >> 24]         += 1
    }

    if not varying
    {
        return
    }

    scratch.resize(keys.count)
    var source  = keys.toSlice()
    var target  = scratch.toSlice()
    var swapped = false
    for byte in 4
    {
        let shift = cast(u32, byte * 8)
        if not ((varying >> shift) & 255)
        {
            continue
        }

        // Convert the selected byte's counts into offsets and scatter in input order.
        var sum = 0_u64
        for digit in 256
        {
            let count = counts[byte, digit]
            counts[byte, digit] = sum
            sum += count
        }

        for key in source
        {
            let digit  = (key >> (32 + shift)) & 255
            let offset = ref counts[byte, digit]
            target[deref offset] = key
            deref offset         += 1
        }

        swap(ref source, ref target)
        swapped = not swapped
    }

    if swapped
    {
        swap(keys, scratch)
    }
}

// Returns bits of `value` that sort as the value does, negative values included.
internal func orderedBits(value: f32)->u32
{
    let bits = cast #bit (u32, value)
    return (bits & 0x8000_0000) ? ~bits : bits | 0x8000_0000
}

// Reports whether texture slot `slot` holds sRGB color, read through an sRGB texture.
internal func isColorSlot(slot: u64)->bool
{
    const ColorSlots = (1_u64 << cast(u64, TextureSlot.BaseColor)) |
                       (1_u64 << cast(u64, TextureSlot.Emissive)) |
                       (1_u64 << cast(u64, TextureSlot.SheenColor)) |
                       (1_u64 << cast(u64, TextureSlot.SpecularColor)) |
                       (1_u64 << cast(u64, TextureSlot.DiffuseTransmissionColor))
    return (ColorSlots & (1_u64 << slot)) != 0
}

// Records the channels and interpretation each material needs from its images.
private func imageUsage(scene: *const Scene)->Array!{ImageUsage}
{
    var result: #returntype
    result.resize(scene.images.count)
    for material in scene.materials
    {
        for reference, slot in material.textures
        {
            let image = scene.imageOf(reference)
            if image >= scene.images.count
            {
                continue
            }

            let usage = ref result[image]
            usage.nonRed = usage.nonRed or not isRedSlot(slot)
            if isColorSlot(slot)
            {
                usage.color = true
                usage.alpha = usage.alpha or (slot == cast(u64, TextureSlot.BaseColor) and material.alphaMode != .Opaque)
            }
            else
            {
                usage.data      = true
                usage.nonNormal = usage.nonNormal or not isNormalSlot(slot)
            }
        }
    }

    return result
}

// Reports whether a material slot reads a tangent-space normal.
internal func isNormalSlot(slot: u64)->bool
{
    return slot == cast(u64, TextureSlot.Normal) or slot == cast(u64, TextureSlot.ClearcoatNormal)
}

// Reports whether a material slot reads only the red channel of its texture.
private func isRedSlot(slot: u64)->bool
{
    const RedSlots = (1_u64 << cast(u64, TextureSlot.Occlusion)) |
                     (1_u64 << cast(u64, TextureSlot.Clearcoat)) |
                     (1_u64 << cast(u64, TextureSlot.Transmission)) |
                     (1_u64 << cast(u64, TextureSlot.Iridescence)) |
                     (1_u64 << cast(u64, TextureSlot.Opacity))
    return (RedSlots & (1_u64 << slot)) != 0
}

// Returns the device sampler state of a glTF sampler.
//
// Trilinear sampling also filters anisotropically, up to what the device supports: glTF leaves
// anisotropy to the viewer, and every reference viewer enables it.
private func samplerDesc(sampler: Sampler)->SamplerDesc
{
    func address(wrap: TextureWrap)->AddressMode
    {
        switch wrap
        {
        case .Repeat:         return .Repeat
        case .ClampToEdge:    return .ClampToEdge
        case .MirroredRepeat: return .MirroredRepeat
        }
    }

    func filter(value: TextureFilter)->FilterMode => value == .Nearest ? .Nearest : .Linear

    var result = SamplerDesc{addressU: address(sampler.wrapS),
                             addressV: address(sampler.wrapT),
                             magFilter: filter(sampler.magFilter),
                             minFilter: filter(sampler.minFilter)}
    switch sampler.mipmapFilter
    {
    case .None:    result.mipFilter = .None
    case .Nearest: result.mipFilter = .Nearest
    case .Linear:  result.mipFilter = .Linear
    }

    if result.minFilter == .Linear and result.mipFilter == .Linear
    {
        result.maxAnisotropy = 16
    }

    return result
}

// Returns the GLSL `#define` lines that select the code of `key`.
private func shaderDefines(key: ShaderKey)->String
{
    const SlotNames: [TextureSlotCount] string = ["BASE_COLOR", "METALLIC_ROUGHNESS", "NORMAL", "OCCLUSION", "EMISSIVE",
                                                  "CLEARCOAT", "CLEARCOAT_ROUGHNESS", "CLEARCOAT_NORMAL",
                                                  "SHEEN_COLOR", "SHEEN_ROUGHNESS", "TRANSMISSION", "THICKNESS",
                                                  "SPECULAR", "SPECULAR_COLOR", "IRIDESCENCE", "IRIDESCENCE_THICKNESS",
                                                  "ANISOTROPY", "DIFFUSE_TRANSMISSION", "DIFFUSE_TRANSMISSION_COLOR", "OPACITY"]
    const FeatureNames: [12] string = ["UNLIT", "IOR", "SPECULAR", "CLEARCOAT", "SHEEN", "TRANSMISSION", "VOLUME",
                                       "IRIDESCENCE", "ANISOTROPY", "DISPERSION", "DIFFUSE_TRANSMISSION", "TEXTURE_TRANSFORM"]
    const PassNames: [11] string = ["PASS_DEPTH", "PASS_OPAQUE", "PASS_TRANSPARENT", "PASS_DEPTH\n#define PASS_SHADOW",
                                    "PASS_GBUFFER", "PASS_SHADOW_FILTER", "PASS_PICKING", "PASS_DEPTH\n#define PASS_TRANSMISSION_DEPTH",
                                    "PASS_TRANSPARENT\n#define PASS_ALPHA_CAPTURE", "PASS_DEPTH\n#define PASS_VISIBILITY",
                                    "PASS_OPAQUE\n#define PASS_VISIBILITY_RESOLVE"]
    const AlphaNames: [3] string = ["ALPHA_OPAQUE", "ALPHA_MASK", "ALPHA_BLEND"]

    var result: String
    if key.bits == key.fallback().bits or key.pass() == .ShadowFilter
    {
        result += "#define FALLBACK_MATERIAL\n"
    }

    if key.has(ShaderKey.DielectricBit)
    {
        result += "#define MATERIAL_DIELECTRIC\n"
    }

    if key.has(ShaderKey.SharedOcclusionRoughnessBit)
    {
        result += "#define SHARED_OCCLUSION_ROUGHNESS\n"
    }

    if key.has(ShaderKey.SharedTransmissionColorBit)
    {
        result += "#define SHARED_TRANSMISSION_COLOR\n"
    }

    if key.has(ShaderKey.ViewTexturesBit)
    {
        result += "#define VIEW_TEXTURES\n"
    }

    let mask = key.textureMask()
    for name, slot in SlotNames where mask & (1 << cast(u32, slot))
    {
        result += Format.toString("#define HAS_%_MAP\n", name)
    }

    let features = cast(u32, key.features())
    for name, bit in FeatureNames where features & (1 << cast(u32, bit))
    {
        result += Format.toString("#define MATERIAL_%\n", name)
    }

    result += Format.toString("#define %\n#define %\n", PassNames[cast(u64, key.pass())], AlphaNames[cast(u64, key.alphaMode())])
    result += Format.toString("#define TEXCOORD_SETS %\n", key.extraTexCoords() + 1)
    if key.has(ShaderKey.VertexColorBit)
    {
        result += "#define HAS_VERTEX_COLOR\n"
    }

    if key.has(ShaderKey.DoubleSidedBit)
    {
        result += "#define DOUBLE_SIDED\n"
    }

    if key.has(ShaderKey.FlatNormalBit)
    {
        result += "#define FLAT_NORMALS\n"
    }

    if key.has(ShaderKey.MultisampleBit)
    {
        result += "#define ALPHA_TO_COVERAGE\n"
    }

    if key.has(ShaderKey.DeformedBit)
    {
        result += "#define DEFORMED\n"
    }

    if key.has(ShaderKey.LevelFadeBit)
    {
        result += "#define LEVEL_FADE\n"
    }

    return result
}

// Returns the linear radiance, pre-exposed, behind the uncovered samples of the transmission copy.
//
// A background color is a display color: decoded from sRGB, it is the radiance the output pass
// would show as that color, up to the tone curve, which is close to the identity in that range.
// An environment background covers every sample, so its color is never read.
private func backgroundRadiance(background: Vector4, environment: bool)->Vector4
{
    func decode(value: f32)->f32 => value <= 0.04045 ? value / 12.92 : Math.pow((value + 0.055) / 1.055, 2.4)
    if environment
    {
        return {}
    }

    return {decode(background.x), decode(background.y), decode(background.z), 1}
}

// Interleaves the coordinate sets after the first and the colors of `primitive` into the second
// vertex stream. Returns the stream, the number of further sets, and whether it holds colors.
internal func buildExtras(primitive: *const Primitive)->(Array!{f32}, u32, bool)
{
    let count = primitive.positions.count
    var sets  = 0_u32
    while sets < 3 and primitive.texCoords(sets + 1).count == count
    {
        sets += 1
    }

    let colors = primitive.colors.count == count
    var result: Array!{f32}
    if not sets and not colors
    {
        return (result, 0, false)
    }

    result.reserve(count * (sets * 2 + (colors ? 4 : 0)))
    for index in count
    {
        for set in sets
        {
            let texCoord = primitive.texCoords(set + 1)[index]
            result.add(texCoord.x)
            result.add(texCoord.y)
        }

        if colors
        {
            let color = primitive.colors[index]
            result.add(color.x)
            result.add(color.y)
            result.add(color.z)
            result.add(color.w)
        }
    }

    return (result, sets, colors)
}

// Interleaves the attributes of `primitive`, computing the normals it lacks. A primitive without
// normals is shaded flat ([[ShaderKey.FlatNormalBit]]). Tangents come from the scene, where
// [[Prism.Primitive.generateTangents]] makes the missing ones; without them the tangent is zero,
// which the shaders read as no tangent frame.
internal func buildVertices(primitive: *const Primitive)->Array!{Vertex}
{
    let count     = primitive.positions.count
    let texCoords = primitive.texCoords()
    var result: #returntype
    result.resize(count)
    for ref vertex, index in result
    {
        vertex.position = primitive.positions[index]
        if index < primitive.normals.count
        {
            vertex.normal = primitive.normals[index]
        }

        if index < texCoords.count
        {
            vertex.texCoord = texCoords[index]
        }

        if index < primitive.tangents.count
        {
            vertex.tangent = primitive.tangents[index]
        }
    }

    if primitive.normals.count != count
    {
        computeNormals(ref result, primitive.indices)
    }

    return result
}

// Gives each vertex the area-weighted sum of the face normals around it.
private func computeNormals(vertices: *Array!{Vertex}, indices: Array!{u32})
{
    for triangle in indices.count / 3
    {
        let a      = indices[triangle * 3]
        let b      = indices[triangle * 3 + 1]
        let c      = indices[triangle * 3 + 2]
        let normal = (vertices[b].position - vertices[a].position).cross(vertices[c].position - vertices[a].position)
        vertices[a].normal += normal
        vertices[b].normal += normal
        vertices[c].normal += normal
    }

    for ref vertex in deref vertices
    {
        let length = vertex.normal.length()
        vertex.normal = length > 0 ? vertex.normal * (1 / length) : Vector3{0, 1, 0}
    }
}
