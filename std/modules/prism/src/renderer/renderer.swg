#global public

using Core, Core.Math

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

    using viewState:        RenderViewState
    frameJobs:              Threading.TaskGraph      // The frame of several views drawn in turn.
    viewBatchMutex:         Swag.Mutex               // Protects admission and release of the batch owner.
    viewBatch:              ViewBatch                // The live host or stand-alone batch of views.
    enteredView:            EnteredView              // The view of that frame whose state the renderer holds.
    frameSlots:             [2] FrameSlot            // The frames of the renderer's own view: the last one and the one before.
    frameSlot:              u32                      // Slot of the last frame.
    lastMeasure:            FrameMeasure             // The frame the profiler published last, once the last frame joined.
    dropRetainedShadows:    bool                     // Whether the next frame draws the shadows it would retain again,
    renewRetainedShadows:   bool                     // or draws them again in turn, while they still serve.
    worldBounds:            WorldBounds              // What the instances of the last lit world take.
    retexturedCasters:      HashSet!{u32}            // Materials whose casters read a texture the streaming replaced since the last shadow views.
    deviceThread:           maybe *Swag.Executor     // Runs the device jobs of a frame; null for the thread that renders.
    viewPreparation:        ViewPreparation          // What the preparation of the view being drawn hands to its passes.
    viewPasses:             maybe *ViewPasses        // The passes of the view being drawn, once a view was.
    recordedDraws:          FrameDraws               // The draws the passes of that view record, until the next view declares its own.
    cameraFrames:           Array!{CameraFrame}
    graph:                  RenderGraph     // Shared transient resources and pass recording.
    views:                  Array!{RenderViewSlot}
    activeView:             RenderViewHandle
    acceptedViewSerial:     u64     // Last draw accepted by renderViews.
    sharedViewFrame:        bool     // A batch without overlays takes one slot in the frame ring.
    compositionPipeline:    PipelineHandle
    targetTextures:         [..] const ViewTexture = []     // Material overrides of the current view.
    viewOutputs:            HashTable!{u64, u64}
    viewHandles:            HashSet!{u32}
    viewSlots:              HashSet!{u64}
    viewInputTargets:       HashSet!{u64}
    viewDescriptors:        HashTable!{u64, Descriptor}     // One descriptor per sampled target for the batch.
    viewCompositionSources: HashTable!{u64, Descriptor}
    viewCompositionEntries: Array!{u32}
    alphaCaptures:          Array!{u32}
    batchOverlays:          Array!{IRenderOverlay}

    device:                              IDevice
    pipelines:                           PipelineCache
    meshPipelines:                       PipelineCache     // Mesh-stage permutations of `pipelines`, under the same keys ([[MeshClusterTable]]).
    splitLightPipelines:                 PipelineCache     // Shared visibility lighting variants.
    requestedVisibilityLights:           Array!{VisibilityLightRequest} // Variants in preparation.
    visibilityLight:                     PipelineHandle    // The variant that shades the view, invalid until there is one.
    visibilityLightHeld:                 ShaderKey         // Key of `visibilityLight`.
    splitVisibility:                     bool = true       // Whether standard visibility surfaces use shared lighting.
    splitVisibilityActive:               bool              // The current view can store and shade those surfaces.
    materialOnce:                        bool = true       // Whether the resolve of a visible pixel also fills the material images of the G-buffer.
    materialOnceActive:                  bool              // The current view does so: its raster writes the depth, the identity and the motion alone.
    toneMapPipeline:                     PipelineHandle
    colorLutTexture:                     TextureHandle
    colorLutEntry:                       Descriptor
    colorLutSize:                        u32
    resolvePipeline:                     PipelineHandle     // Tone-mapped resolve of the multisampled scene color.
    backgroundPipeline:                  PipelineHandle
    transparentVisibilityPipelines:      [TransparentVisibilityPass.Modes] PipelineHandle
    transparentVisibilityFilterPipeline: PipelineHandle
    glassReflectionPipeline:             PipelineHandle
    glassHistoryPipeline:                PipelineHandle
    glassSpatialPipeline:                PipelineHandle
    glassReflectionLights:               GlassReflectionLights
    glassRefractionPipeline:             PipelineHandle
    alphaClearPipeline:                  PipelineHandle
    alphaResolvePipeline:                PipelineHandle
    particlePipelines:                   ParticlePipelines
    copyPipeline:                        PipelineHandle
    downsamplePipeline:                  PipelineHandle     // Builds the levels of the transmission copy; none without storage textures.
    water:                               WaterPipelines
    transmissionRefreshPipeline:         PipelineHandle
    defaultSampler:                      SamplerHandle     // Trilinear and repeating, for textures without a glTF sampler.
    clampSampler:                        SamplerHandle     // Trilinear and clamped, for the transmission copy.
    clampEntry:                          Descriptor        // Sampler table entry of `clampSampler`, for the full-screen passes and thin shadow maps.
    baker:                               EnvironmentBaker
    fallbackEnvironment:                 maybe *Environment
    lightingFallbacks:                   bool = true
    brdfRetryAt, studioRetryAt:          u64
    panoramaSelected:                    bool     // Explicit sky radiance, as opposed to the automatic studio fill.
    environment:                         maybe *Environment     // Environment of following frames, one of `environments`; the studio when the first frame finds none.
    environments:                        Array!{CachedEnvironment}
    frameAtmosphere:                     Shading.AtmosphereConstants  // The visible atmosphere evaluated from the current world lights.
    frameEnvironment:                    maybe *Environment           // Panorama or solar sky selected for the current frame.
    primitives:                          Array!{GpuPrimitive}         // Every primitive, mesh by mesh.
    cellMeshRefs:                        Array!{u64}                  // Per-mesh references held by registered streaming cells.
    cellImageRefs:                       Array!{u64}                  // Per-image references held by registered streaming cells.
    explicitMeshStreams:                 HashSet!{u32}                // Meshes active through the renderer independently of cells.
    explicitImageStreams:                HashSet!{u32}                // Images active through the renderer independently of cells.
    meshFirst:                           Array!{u32}                  // First primitive of each mesh in `primitives`, then their count.
    materials:                           Array!{GpuMaterial}          // Each scene material, then the default material.
    materialShaderSources:               Array!{String}               // Shader code owned for the lifetime of the pipeline keys.
    materialShaderIndices:               HashTable!{String, u32}      // One-based pipeline shader index by source.
    shaderMaps:                          Array!{Shading.U32x4} // Linear texture and sampler pairs, packed by material.
    shaderMapBuffers:                    [2] ElementArray = [{concurrentRead: true}, {concurrentRead: true}]
    shaderMapsDirty:                      [2] DirtyRecords
    materialTable:                       Array!{Shading.MaterialConstants}     // Shader parameters of each material, indexed like `materials`.
    marks:                               SceneMarks                   // Points and lines of the scene, drawn apart from its triangles.
    animatedMaterials:                   Array!{AnimatedMaterial}     // Materials the clips of the uploaded scene change.
    variant:                             u32  = NoVariant             // Material variant `primitives` show.
    imagePublication:                    u64                          // Last change of a streamed material binding.
    materialRevision:                    u64                          // Values of the world `animatedMaterials` hold, zero for the authored ones.
    terrainHeightChanges:                 Swag.AtomicValue!{u64}     // Published changes to streamed terrain height inputs.
    samplers:                            Array!{SamplerHandle}        // Device sampler of each scene sampler.
    colorTextures:                       Array!{TextureHandle}        // sRGB copy of each scene image a material reads as a color.
    dataTextures:                        Array!{TextureHandle}        // Linear copy of each scene image a material reads as data.
    samplerEntries:                      Array!{Descriptor}           // Sampler table entry of each of `samplers`.
    colorEntries:                        Array!{Descriptor}           // Texture table entry of each of `colorTextures`.
    dataEntries:                         Array!{Descriptor}           // Texture table entry of each of `dataTextures`.
    imagePlaceholders:                   [5] ImageReplacement         // Shared neutral textures of file-backed images.
    packSources:                         Array!{*Streaming.Pack.Source}
    virtualTextureMounts:                HashTable!{u32, *VirtualTextureMount} // Virtual base-color overrides by material index.
    virtualTextureAssets:                Array!{*VirtualTextureMount}        // Unique owners of shared atlas allocations.
    virtualTextureCaches:                Streaming.VirtualTextureCaches      // Fine pages shared by compatible packs.
    virtualTextureUsers:                 [3] SubmitTicket                    // Most recent atlas users, ordered on each queue.
    virtualTextureRanges:                Array!{VirtualTexturePageRange}     // Active shader page ID ranges, sorted by first page ID.
    virtualTextureLoader:                maybe *Streaming.Loader              // Reads fine virtual pages on a worker.
    virtualTextureReads:                 u32                                  // Page requests outstanding at most, for the tests; zero to follow the machine.
    virtualTextureLoads:                 Array!{VirtualTexturePageLoad}      // Bounded claims from live views.
    virtualTextureEpoch:                 u64                                 // Discards feedback from earlier sets of mounts.
    nextVirtualTexturePage:              u32 = 1                             // Page ID zero always means no request.
    packFiles:                           maybe *Streaming.FileSource
    defaultMaterial:                     u32
    streamingProxyBound:                 f32  = -1
    probeSceneBounds:                    Bounds
    probeRayQueries:                     bool
    topPending:                          bool             // The top level of the traced scene was still preparing in the last traced frame.
    defaultEntry:                        Descriptor       // Sampler table entry of `defaultSampler`.
    mapSampler:                          MapSampler            // The sampler of material textures without a glTF sampler, for the scene uploaded last.
    mapSamplers:                         Array!{MapSampler}    // Those of the other anisotropies used so far, which earlier materials may still read.
    decalGrid:                           ElementArray     // World-space projection lists in material paint order.
    bakedIrradianceTable:                BakedIrradianceTable
    bakedLightVolume:                    BakedLightVolumeTable
    reflectionCaptureTable:              ReflectionCaptureTable
    reflectionCaptureSources:            ReflectionCaptureSources
    reflectionCaptureBudget:             u64 = Swag.U64.Max
    wetnessFields:                       ElementArray         // Wetness sources of the current view.
    wetnessLayout:                       Array!{Vector4}      // Uploaded rows of the wetness source table.
    wetnessScratch:                      Array!{Vector4}      // Rows assembled for the next view.
    wetnessReceivers:                    bool                 // The material table contains a lit wetness receiver.
    materialBuffers:                     [2] ElementArray = [{concurrentRead: true}, {concurrentRead: true}] // Raster and probe shaders read the active frame slot.
    materialsDirty:                      [2] DirtyRecords     // Records of `materialTable` that each of `materialBuffers` does not hold yet.
    drawTables:                          [2] DrawTable        // The draw table of the last frame, and the one the frame before may read.
    drawTableSlot:                       u32                  // Which of `drawTables` and `materialBuffers` the last frame wrote.
    cullPrimitives:                      Array!{bool}         // Whether the instance culling pass draws each primitive ([[CullFilter]]).
    cullMeshes:                          Array!{bool}         // Whether it draws every primitive of each mesh.
    cullRevision:                        u64                  // Changes with the two lists above.
    cullsFixedStreams:                   bool                 // The camera cull can report demand for fixed streamed primitives.
    cullInstancePrimitives:              u64                  // Most primitives the culling pass draws for one instance.
    seedCullRevision:                    u64                  // Last revision of the culling lists of a [[ClusterSeedSet]].
    seedsBefore:                         ClusterSeedSet       // The lists of a set [[Renderer.refreshClusterSeeds]] decides again, to compare.
    batchSeeds:                          ClusterSeedSet       // The seeds of the views of [[Prism.Renderer.renderViews]], decided before each batch streams.
    instanceCullReady:                   Swag.AtomicFlag
    clusterCutReady:                     Swag.AtomicFlag
    instanceCullPipelines:               [2] PipelineHandle          // `renderer/visibility/shaders/instancecull.swg`: reset and culling, created by the first frame that culls on the GPU.
    compactInstanceDemandPipeline:       PipelineHandle
    occlusionPyramidPipeline:            PipelineHandle              // `renderer/visibility/shaders/hzb.swg` for the occlusion culling of instances, and of the clusters of the mesh stages, created by the first frame that occludes.
    visibilityInGBuffer:                 bool                        // Capture draw and triangle IDs with the opaque surface.
    visibilityFrame:                     bool                        // Whether the frame draws its opaque surfaces into the visibility buffer.
    visibilityWanted:                    bool                        // Whether the frames draw into it once every opaque draw has its pipelines for it.
    visibilityJoinsGBuffer:              bool                        // Whether those frames capture it with the opaque surface ([[visibilityInGBuffer]]).
    shadesForward:                       bool                        // Whether a frame had to leave the visibility buffer: its draws then keep their own forward shading ready.
    meshFrame:                           bool                        // Whether the frame draws its opaque clusters through the mesh stages,
    meshRuns:                            u64                         // and how many of its CPU draws do ([[MeshClusterTable]]).
    visibilityDraws:                     ElementArray                // What the resolve reads of each draw of the frame, by position.
    visibilityBlocks:                    ElementArray                // The bucket of each block of identifiers past the CPU draws ([[VisibilityPass.LookupBlock]]).
    visibilityBlockWords:                Array!{u32}                 // Staging of `visibilityBlocks`.
    visibilityRecords:                   Array!{VisibilityDraw}      // Staging of `visibilityDraws`.
    visibilityGroups:                    Array!{u32}                 // Pipelines of the resolve permutations of the frame.
    visibilityRaster:                    VisibilityRaster            // Software rasterization of the small triangles of the visibility buffer.
    visibilityTiles:                     VisibilityTiles             // Classification of the pixels of the visibility buffer by resolve permutation.
    drawSamples:                         u32 = 1                     // Effective samples of the pipelines resolved for this view.
    deformation:                         DeformationResources        // Skinning and morphing data of the primitives and of the frame.
    frames:                              FrameRing                   // Frames the GPU may still run, whose slot the overlays index.
    overlayRecorders:                    Array!{OverlayRecorder}     // Recorders of the passes the overlays declared.
    overlayOutput:                       OverlayLatePasses           // Draws of the overlays into the output color, after the upscale.
    overlayScreen:                       OverlayLatePasses           // Draws of the overlays into the display, after the output pass.
    lighting:                            bool                        // Whether the device reads the light grid: frames shade punctual lights.
    lightGrid:                           LightGrid                   // Lights of the current frame, by cluster.
    retainShadowAtlas:                   bool                        // Single-view rendering checks caster revisions before reusing atlas tiles.
    punctualOnly:                        bool                        // The frame has only punctual lights and a black environment.
    pointLightsOnly:                     bool                        // The frame has only punctual point lights and does not draw shadow maps.
    thinShadows:                         bool                        // The uploaded scene includes casters that filter direct light.
    rayStructures:                       RayTracingScene             // Acceleration structures of `rayScene`, on devices with ray queries.
    postProcessing:                      bool                        // Whether the current frame runs `post`.
    rayScene:                            RayScene                    // The uploaded scene for the traced passes, on devices with compute.
    cookCache:                           maybe *Cook.Cache           // Where cooked results are kept; null when nothing is.
    internal activity:                   maybe *ViewActivityLog
    internal cookGeneration:             u64
    cooking:                             CookChoices     // What is cooked into `cookCache`.
    assetDecodeBudget:                    u64  = Cook.DefaultMemoryBudget
    deferredPipelines:                   maybe *VulkanDevice     // Builds material permutations off the render thread.
    pipelineAdoption:                    maybe Gpu.IPipelineAdoption
    interactiveAccelerationWarmup:       bool     // The view can present software-traced frames while Vulkan starts its builder.
    streamOnUpload:                      bool = true
    imageStreaming:                      maybe *ImageStreaming     // Images streamed from their files, created by the first upload that has one.
    internal uploadedTextureBytes:       u64
    imageUploadBudget:                   u64  = 16 * 1024 * 1024     // Bytes of streamed image levels a frame writes, beyond its first change. A minimum, unless the owner set it.
    imageUploadFixed:                    bool     // The owner set `imageUploadBudget`.
    streamPaceFrame:                     u64      // Frame that `streamPaceMs` starts with.
    streamPaceMs:                        [2] f64  // Time that the last two frames worked, the last one first.
    streamCopyBytes:                     u64      // Bytes that the device copies in the time of this frame that streaming may take. Zero until measured.
    instanceDemand:                      InstanceDemandBatch      // The last batch that measured streamed assets through instance culling.
    meshStreaming:                       maybe *MeshStreaming        // Primitives streamed from their files, created by the first upload that has one.
    retiredMeshes:                       Array!{*MeshStreaming}      // Those of earlier scenes, until their loads in flight have ended.
    fixedFrameSeconds:                   f32     // Duration of every frame, or zero when the clock measures it (FramePacing).
    streamScheduler:                     maybe *StreamingScheduler
    profileCapture:                      maybe *ProfileSnapshot
    firstPresentation:                   maybe *const Swag.AtomicFlag
    streamFailure:                       Swag.Error
    settledStreaming:                    u64     // [[Renderer.streamingState]] that a step without a scheduler left as it was, zero when it changed.
    streamPending:                       bool
    imageBudgetPending:                  bool     // A changed cap has not reached a published residency plan.
    meshBudgetPending:                   bool
    streamUploads:                       Array!{StreamingUpload}
    streamReserveNext:                   u64            // Next visible base for an expired window after a stalled attempt.
    streamTrim:                          StreamTrim     // Reclamation still owed after a refused base upload.
    streamVisible:                       Array!{DrawItem}     // Camera draws whose bounds the feedback did not occlude.
    streamMeasures:                      Array!{DrawMeasure}  // What the camera shows of each of its draws, for the demand of a frame.
    streamDepth:                         PipelineHandle
    meshUploadBudget:                    u64  = 16 * 1024 * 1024       // Bytes of streamed geometry a frame writes. A first small upload always fits. A minimum, unless the owner set it.
    meshUploadFixed:                     bool     // The owner set `meshUploadBudget`.
    imageMemoryBudget:                   u64  = 1024 * 1024 * 1024     // Bytes of GPU memory the streamed images hold: set, or derived from `deviceMemory`.
    imageBudgetSet:                      bool     // Whether [[Prism.Renderer.setImageMemoryBudget]] chose `imageMemoryBudget`.
    meshLevels:                          Array!{GpuMeshLevel}          // Levels of detail of the cooked primitives, a run per primitive.
    drawnRegions:                        u32
    meshPageDraws:                       Array!{DrawItem}
    meshPageDrawLevels:                  Array!{u32}
    visibilityChecks:                    Array!{u32}     // Capture variants checked per primitive during draw preparation.
    meshClusterRefine:                   Array!{f32}
    meshClusterDraws:                    Array!{u32}
    meshClusterResident:                 Array!{f32}
    meshClusterDemand:                   Array!{u32}
    meshClusterPlan:                     ClusterPlanner
    meshClusterUploads:                  Array!{u64}                  // Clusters read and admitted by the upload budget, by mesh then number.
    clusterPages:                        ClusterPagePool              // Geometry of the resident clusters of the cluster hierarchies (std.prism.012).
    clusterTables:                       ClusterCutTables             // Their hierarchies and residency, on the GPU.
    poolClusterPages:                    bool                         // Whether a frame of the scene cut on the GPU, so that the GPU keeps the residency.
    eagerMeshBytes:                      u64                          // Geometry bytes uploaded directly with the scene.
    meshLevelBytes:                      u64                          // Geometry bytes of streamed levels and resident clusters.
    meshLevelError:                      f32  = 1                     // Screen pixels the error of a drawn level of detail may cover.
    meshShadowError:                     f32  = 1                     // Shadow texels the error of a caster's level of detail may cover.
    meshLevelErrorSet:                   bool                         // Whether the host set `meshLevelError`, which then ignores the settings.
    meshShadowErrorSet:                  bool                         // Whether the host set `meshShadowError`.
    meshMemoryBudget:                    u64  = 512 * 1024 * 1024     // Geometry budget for streaming decisions, set or derived from `deviceMemory`.
    meshBudgetSet:                       bool                         // Whether [[Prism.Renderer.setMeshMemoryBudget]] chose `meshMemoryBudget`.
    deviceMemory:                        DeviceMemory                 // The memory of the device when the last frame began.
    deviceStreamingShare:                u64                          // GPU bytes available to streaming detail at the last memory sample.
    deviceBudgetBase:                    StreamingBudgets             // Whole assets charged within the budgets at that sample.
    fadeDraws:                           Array!{FadeDraw}             // Second draws of the crossfades of the frame, kept between frames.
    casterOffsets:                       bool = true                  // Whether casters move away from the light by the error of their level; off only to measure what it prevents.
    lodEye:                              Vector3                      // Eye of the current frame, for the screen measures of its draws.
    clusterScale:                         f32 = 1
    lodDepth:                            Vector4                      // Clip W for the camera LOD error bound.
    lodPixels:                           f32                          // Pixels a unit of length covers at a distance of one in the current frame.

    // Draw lists of the current frame, kept between frames to allocate nothing in a steady state.
    drawPipelines:   Array!{DrawPipelines}     // Pipelines of each kept draw of the camera, the first of `drawItems`.
    casterDraws:     Array!{CasterDraw}        // State of each caster of the shadow views, the draws of `drawItems` that follow them.
    pickingTarget:   TargetHandle
    pickingMarks:    Array!{MarkDraw}     // Marks under the pixel picked.
    pickingSize:     struct {width: u32, height: u32}
    drawKeys:        Array!{u64}     // Opaque draws: pipeline, primitive, then index in `drawItems`.
    opaqueRuns:     Array!{u32}     // Starts of compatible opaque runs and their final end, when planned.
    transparentKeys: Array!{u64}     // Transparent draws: distance, farthest first, then index.
    drawSortScratch, transparentSortScratch: Array!{u64}
    shadowCasters:                          Array!{ShadowCaster}     // The casters of the shadow view being listed, before [[listShadowCasters]] orders them.
    shadowCasterKeys, shadowCasterScratch:  Array!{u64}
    drawOccluders:   Array!{DrawOccluder}
}

impl Renderer
{
    // Creates a renderer on `device` and prepares its initial pipelines and environment BRDF table.
    //
    // [[Prism.RendererMode.Thumbnail]] starts with one sample per pixel, studio and headlight
    // illumination, and no solar sky, shadows or screen-space lighting. The caller chooses the
    // camera and target. The first frame uses the studio unless an environment is set with
    // [[Prism.Renderer.setEnvironment]] or the solar sky is enabled.
    //
    // In [[Prism.RendererMode.Standard]], memory pressure can cause approximate reflectance,
    // with the last usable environment or neutral lighting for the first frame. Rendering
    // retries the requested table and automatic sky as memory becomes available.
    func create(device: IDevice, options: RendererOptions = {})->Renderer fail
    {
        let thumbnail   = options.mode == .Thumbnail
        let features    = device.features()
        let preparation = catch cast(maybe Gpu.IPipelinePreparation, device) orelse null

        // The fixed passes cook in parallel from now on: those below wait for their own stages,
        // and the first frame finds the others cooked.
        if let service = preparation where options.preparePipelines and not thumbnail
        {
            preparePipelines(service, features)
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

        let cooking = CookChoices{options.cook.enabled and options.cook.textures and not thumbnail, options.cook.meshes and not thumbnail,
                                  options.cook.onDemand, options.cook.rawMeshPages}
        var result = Renderer{device: device,
                              baker: try EnvironmentBaker.create(device, bakerOptions(device, options, cookCache), allowApproximation: not thumbnail),
                              lightingFallbacks: not thumbnail,
                              cookCache: cookCache,
                              cooking: cooking,
                              assetDecodeBudget: options.cook.cookMemoryBudget,
                              streamOnUpload: options.streamOnUpload,
                              fixedFrameSeconds: fixedFrameSecondsOf(options.pacing),
                              frames: FrameRing.create(2),
                              viewState: RenderViewState.create()}
        owned = true
        result.viewState.setFixedFrame(result.fixedFrameSeconds)
        result.lighting = device.features().storageBuffers
        result.settings.setQuality(thumbnail ? RenderQuality.Reference : options.quality)
        if thumbnail
        {
            result.settings.samples          = 1
            result.settings.solarSky.enabled = false
            result.settings.shadows.enabled  = false
            result.settings.headlight        = 1
        }

        if options.deferMaterialPipelines and not thumbnail
        {
            result.pipelineAdoption = catch cast(maybe Gpu.IPipelineAdoption, device) orelse null
            if device is VulkanDevice as vulkan
            {
                result.deferredPipelines = vulkan
            }
        }

        result.toneMapPipeline = try device.createPipeline(toneMapDesc())
        result.resolvePipeline = try device.createPipeline(resolveDesc())
        result.copyPipeline    = try device.createPipeline(copyDesc())

        if AlphaResources.supports(features, 1, 1) and
           ((preparation?.canCookStage() orelse false) or result.bakedAlphaStagesAvailable(features.maxStorageBufferBytes))
        {
            try result.createAlphaPipelines()
        }

        // Without storage textures, the device's blits build the levels of the transmission copy.
        if features.compute and features.storageTextures and TextureFormat.Rgba16Float.supportsStorage()
        {
            result.downsamplePipeline = try device.createComputePipeline({shaders: DownsampleShaders,
                                                                          pushConstantBytes: cast(u32, #sizeof(Shading.DownsamplePush))})
            result.transmissionRefreshPipeline = try device.createComputePipeline({shaders: TransmissionRefreshShaders,
                                                                                   pushConstantBytes: cast(u32, #sizeof(Shading.TransmissionRefreshPush))})
        }

        result.backgroundPipeline = try device.createPipeline(backgroundDesc())

        result.defaultSampler = try device.createSampler({maxAnisotropy: DefaultAnisotropy})
        result.defaultEntry   = try device.createSamplerDescriptor(result.defaultSampler)
        result.mapSampler     = {DefaultAnisotropy, result.defaultSampler, result.defaultEntry}
        result.clampSampler   = try device.createSampler({addressU: .ClampToEdge, addressV: .ClampToEdge})
        result.clampEntry     = try device.createSamplerDescriptor(result.clampSampler)
        if result.lighting
        {
            try result.lightGrid.prepare(device)
        }

        result.followDeviceMemory(settle: false)
        result.release()
        return result
    }

    // Returns the duration of a frame under `pacing`, or zero when the clock measures it.
    internal func fixedFrameSecondsOf(pacing: FramePacing)->f32
    {
        let fixed = pacing == .Fixed or (pacing == .Automatic and Env.hasArgument("swag.test"))
        return fixed ? FramePacing.FrameSeconds : 0
    }

    // Returns the options of the environment baker of a renderer created with `options`.
    internal func bakerOptions(device: IDevice, options: RendererOptions, cache: maybe *Cook.Cache)->EnvironmentBakerOptions
        where result from cache
    {
        var result: EnvironmentBakerOptions
        result.cache = options.cook.environments ? cache : null
        result.cookMemoryBudget = options.cook.cookMemoryBudget
        if options.brdfTableSize
        {
            result.brdfTableSize = options.brdfTableSize
        }
        else if device is CpuDevice
        {
            result.brdfTableSize = CpuBrdfTableSize
        }

        if options.brdfTableSamples
        {
            result.brdfTableSamples = options.brdfTableSamples
        }
        else if device is CpuDevice
        {
            result.brdfTableSamples = CpuBrdfTableSamples
        }

        return result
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
        var local = cookDirectory(options)

        // A shared miss can outlive the view that triggered it. Without a local
        // copy of the newly cooked pack, the next view cannot reopen its cuts.
        // Keep only this renderer's results, under the usual eviction budget.
        let temporary = local.isEmpty() and
                        options.enabled and
                        options.onDemand and
                        options.meshes and
                        options.shared.count != 0
        if temporary
        {
            local = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("prism-stream-%", Guid128.random()))
        }

        var tiers: Array!{Cook.Tier}
        if local.count
        {
            tiers.add({path: local})
        }

        if options.enabled and options.shared.count
        {
            tiers.add({path: options.shared, access: options.sharedAccess, shared: true, compression: options.sharedCompression})
        }

        if tiers.isEmpty()
        {
            return null
        }

        let result = Memory.new!{Cook.Cache}()
        result.open({tiers: tiers.toSlice(),
                     localBudget: options.localBudget,
                     cookMemoryBudget: options.cookMemoryBudget,
                     sharedTimeout: options.sharedTimeout,
                     adaptiveLocal: options.adaptiveLocal,
                     copyShared: options.copyShared and not temporary,
                     racyWindow: options.racyWindow,
                     localFreeSpaceReserve: options.localFreeSpaceReserve})
        if temporary
        {
            result.temporaryDirectory = #move local
        }

        return result
    }

    mtd opDrop()
    {
        .cookCache?.beginSharedClose()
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
        .splitLightPipelines.release(.device)
        .marks.release(.device)
        .device.destroyPipeline(.toneMapPipeline)
        .device.destroyDescriptor(.colorLutEntry)
        .device.destroyTexture(.colorLutTexture)
        .device.destroyPipeline(.resolvePipeline)
        .device.destroyPipeline(.backgroundPipeline)
        .device.destroyPipeline(.copyPipeline)
        .device.destroyPipeline(.transmissionRefreshPipeline)
        .water.release(.device)
        .device.destroyPipeline(.compositionPipeline)
        for pipeline in .transparentVisibilityPipelines
        {
            .device.destroyPipeline(pipeline)
        }

        .device.destroyPipeline(.transparentVisibilityFilterPipeline)
        .device.destroyPipeline(.glassReflectionPipeline)
        .device.destroyPipeline(.glassHistoryPipeline)
        .device.destroyPipeline(.glassSpatialPipeline)
        .glassReflectionLights.data.release(.device)
        .device.destroyPipeline(.glassRefractionPipeline)
        .device.destroyPipeline(.alphaClearPipeline)
        .device.destroyPipeline(.alphaResolvePipeline)
        .particlePipelines.release(.device)
        if .downsamplePipeline.id
        {
            .device.destroyPipeline(.downsamplePipeline)
        }

        for sampler in .mapSamplers
        {
            .device.destroyDescriptor(sampler.entry)
            .device.destroySampler(sampler.handle)
        }

        .mapSamplers.clear()
        .device.destroyDescriptor(.defaultEntry)
        .device.destroySampler(.defaultSampler)
        .device.destroyPipeline(.streamDepth)
        .device.destroyPipeline(.compactInstanceDemandPipeline)

        for pipeline in .instanceCullPipelines where pipeline.isValid()
        {
            .device.destroyPipeline(pipeline)
        }

        if .occlusionPyramidPipeline.isValid()
        {
            .device.destroyPipeline(.occlusionPyramidPipeline)
        }

        for ref buffer in .shaderMapBuffers
        {
            buffer.release(.device)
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

        Memory.delete(.fallbackEnvironment)
        if let streaming = .imageStreaming
        {
            ImageStreaming.close(streaming)
        }

        if let streaming = .meshStreaming
        {
            MeshStreaming.close(streaming)
        }

        .collectRetiredMeshes(wait: true)

        if let scheduler = .streamScheduler
        {
            scheduler.executor.close()
            Memory.delete(scheduler)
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

    // Releases the GPU copy of the uploaded scene.
    mtd release()
    {
        .finishFrames()
        .releaseScene()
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
    // The shipping tool cooks the fallback stages through [[Prism.Renderer.bakeFallbackStages]]
    // (`tools/std/prism/shaders/bake-shaders.swgs`): with that set, a material whose own
    // permutation is cooked nowhere draws at once, and a program without a compiler draws every
    // material.
    mtd bakeFallbacks() fail
    {
        .finishFrames()
        for key in fallbackKeys(ScreenSpaceLighting.supports(.device.features()))
        {
            if .pipelines.find(key) == PipelineCache.Missing
            {
                discard .pipelines.add(key, try .compile(key))
            }
        }
    }

    // Cooks the stock indexed fallback stages for the declared device capabilities.
    //
    // The shader store supplies the compiler and tiers. A headless worker can use a
    // [[Prism.ShaderCache]]. The stages match [[Prism.Renderer.bakeFallbacks]], which also
    // creates their native pipelines. Fails when a required stage cannot be obtained.
    func bakeFallbackStages(store: Gpu.IShaderStore, features: DeviceFeatures) fail
    {
        // fallbackKeys supplies stock indexed recipes with the same draw-record layout.
        var seen: HashTable!{u64, bool}
        for key in fallbackKeys(ScreenSpaceLighting.supports(features))
        {
            if seen.contains(key.bits)
            {
                continue
            }

            discard seen.add(key.bits, true)
            let stages = stockForwardStages(key, features, features.storageBuffers)
            let name   = MaterialPipelineNames[cast(u64, key.pass())]
            let sources: [2] Gpu.ShaderTextSource = [
                {text: stages.vertex, stage: .Vertex, fileName: name},
                {text: stages.fragment, stage: .Fragment, fileName: name}]
            for source in sources
            {
                let cooked = store.cookStage(source)
                if cooked.origin == .Missing
                {
                    fail Gpu.ShaderCompilationError{Errors.mkString(Format.toString("cannot bake the % stage of '%' (%)",
                                                                                    source.stage.name(), name, cooked.error))}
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
    mtd const renderSize(width, height: u32)->struct {width: u32, height: u32}
    {
        let scale = .settings.resolution.forTarget(width, height).clampScale(.dynamicResolution.scale)
        return CameraFrame.renderSize(width, height, scale, .supportsUpscaling())
    }
}

internal impl Renderer
{
    // Returns the keys of the neutral permutations, some of them several times. `hasGBuffer` tells whether the device has the
    // passes of the screen-space lighting.
    func fallbackKeys(hasGBuffer: bool)->Array!{ShaderKey}
    {
        var result: #returntype
        var passes: Array!{ShadingPass}
        passes.add([ShadingPass.Depth, ShadingPass.Opaque, ShadingPass.Transparent, ShadingPass.Shadow, ShadingPass.ShadowFilter, ShadingPass.Picking, ShadingPass.TransmissionDepth])
        if hasGBuffer
        {
            passes.add(ShadingPass.GBuffer)
        }

        let alphas: [3] AlphaMode = [.Opaque, .Mask, .Blend]
        for pass in passes
        {
            for alpha in alphas
            {
                for variant in 256
                {
                    // Packed cluster pages are drawn undeformed, and never blended.
                    let paged = (variant & 128) != 0
                    if paged and
                       ((variant & 4) or
                        alpha == .Blend or
                        pass == .Transparent or
                        pass == .TransmissionDepth or
                        pass == .ShadowFilter)
                    {
                        continue
                    }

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

                    if paged
                    {
                        key.bits |= ShaderKey.PagedBit
                    }

                    // The transparent pass only draws what blends or transmits.
                    let isPane = pass == .Transparent and alpha != .Blend
                    if not isPane
                    {
                        result.add(key)
                    }

                    if pass == .Transparent or pass == .ShadowFilter
                    {
                        key.bits |= cast(u64, MaterialFeatures.Transmission) << ShaderKey.FeatureShift
                        result.add(key)
                    }
                }
            }
        }

        return result
    }

    // Reports whether the device runs the upscalers, so that frames may render below the target's
    // size.
    mtd const supportsUpscaling()->bool => Upscaler.supports(.device.features())

    // Returns the draws as they are now, as the passes that record read them once the next frame
    // may prepare its own ([[Renderer.recordedDraws]]).
    mtd const capturedDraws()->FrameDraws
    {
        let previousPose = .deformation.arrays[.deformation.previous].serial
        return {items: .drawItems.toSlice(), pipelines: .drawPipelines.toSlice(), casters: .casterDraws.toSlice(), keys: .drawKeys.toSlice(),
                opaqueRuns: .opaqueRuns.toSlice(), transparentKeys: .transparentKeys.toSlice(), constants: .forwardConstants(), drawSlots: .drawSlots.entry,
                deformation: .deformation.captured(previousPose == .previousPoseUpload), culled: .gpuCulling.captured(),
                visibilityDraws: .visibilityFrame ? .visibilityDraws.descriptor.index : 0, visibilityGroups: .visibilityGroups.toSlice(),
                visibilityBlocks: .visibilityFrame ? .visibilityBlocks.descriptor.index : 0,
                visibilityChunks: .visibilityRaster.chunks.descriptor.index, softwareRaster: .visibilityFrame and .visibilityRaster.active,
                meshClusters: .meshFrame ? .meshClusters.entry : 0}
    }

    mtd const forwardConstants()->Shading.ForwardPush
    {
        var result: #returntype
        result.drawTable     = .drawTables[.drawTableSlot].binding()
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
