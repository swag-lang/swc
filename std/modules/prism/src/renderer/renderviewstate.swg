#global internal

using Core, Core.Math

struct RenderViewSlot
{
    state:      maybe *RenderViewState
    generation: u64
}

// GPU resources and histories that must follow one logical camera even when other views draw.
#[Swag.NoCopy, Swag.ReflectPublic]
struct RenderViewState
{
    solarEnvironment:           maybe *Environment
    solarRetryAt:               u64
    solarHour:                  f32
    solarAtmosphere:            SolarAtmosphere
    solarColor:                 Vector3
    solarSun:                   RenderLight
    histories:                  RenderGraphHistories
    recordingHistory:           GraphRecordingHistory  // Learned pass costs and probes for this view.
    upscaler:                   Upscaler               // Upscale and sharpening of the frame to the output size (std.prism.034).
    depthOfField:               DepthOfField           // Optical defocus of the resolved color.
    motionBlur:                 MotionBlur             // Shutter blur of the resolved color.
    dynamicResolution:          DynamicResolution      // Render scale of the frames to come.
    fogTile:                    u32                    // Tile of the last planned fog grid, for its resolution hysteresis.
    measuredFrame:              u64                    // Profiler frame whose time the render scale last took.
    fixedPacing:                bool                   // Whether the time the frames took is ignored ([[Prism.FramePacing]]).
    culling:                    ViewCulling            // Slot-ordered camera visibility for the current frame.
    occlusion:                  StreamingOcclusion     // GPU depth feedback for streaming priority.
    virtualTextureFeedback:     Streaming.VirtualTextureFeedback // Missing pages reported by this view.
    drawItems:                  Array!{DrawItem}       // Camera draws followed by the casters of each shadow view.
    particleUploads:            Array!{ParticleUpload}
    gpuParticleArguments:       GpuParticleBuffer
    gpuParticleStatsAvailable:  bool
    drawSlots:                  DrawSlotTable          // Instance of each position of the sorted draw lists, per frame slot.
    gpuCulling:                 GpuCulling             // Buckets and lists of the instances culled on the GPU, per frame slot.
    meshClusters:               MeshClusterTable       // Clusters drawn through the mesh stages, per frame slot.
    shadowCulling:              ShadowCulling          // Buckets and lists of the shadow casters culled on the GPU, per frame slot.
    shadowPipelines:            PipelineCache          // Shadow variants of a view with its own bias.
    shadowMeshPipelines:        PipelineCache          // Mesh shadow variants when the view bakes its bias.
    drawsVisibility:            bool                   // Whether the last frame drew its opaque surfaces into the visibility buffer,
    joinsVisibility:            bool                   // and captured it with the G-buffer.
    shadowBias:                 Vector2                // Constant and slope bias baked into shadow pipelines.
    shadowBiasValid:            bool
    shadows:                    ShadowMaps                 // Shadow views of the current frame and their atlas.
    globalIllumination:         GlobalIllumination         // Probe volume of the diffuse indirect light (std.prism.023).
    post:                       PostProcess                // Bloom and metered exposure, created by the first frame that asks for them.
    emissiveLighting:           EmissiveLighting           // Light of the emissive triangles in the raster frame, created by its first frame.
    frameProfiler:              FrameProfiler              // Measures the jobs and passes of each frame.
    worldLifetime:              u64                        // World that supplied the view's histories.
    temporal:                   TemporalState              // The previous frame, for the screen-space passes.
    previousPoseUpload:         u64                        // Pose upload read by the last submitted frame of this view.
    previousTransforms:         PreviousTransformTable     // Transform of each instance slot in that frame, on the GPU, for the G-buffer pass.
    transparentVisibilityFrame: u64                        // Last temporal frame that wrote transparent visibility.
    glassHistoryFrame:          u64                        // Last temporal frame that wrote reflected radiance for glass.
    glassHistoryOrigin:         u32                        // Packed origin of that frame's cropped glass grid.
    glassHistoryGrid:           u32                        // Packed cells of that frame's whole glass grid.
    screenSpace:                ScreenSpaceLighting        // Screen-space lighting, where the device runs it.
    contactShadows:             ScreenContactShadows       // Screen-space contact shadows of one scene directional light.
    tracedReflections:          TracedReflections          // Reflections traced through `rayStructures`, beside the screen-space ones.
    levelFades:                 LevelFades                 // Level each draw of a primitive with levels shows, and its crossfades.
    drawnTriangles:             u64                        // Triangles of the camera's draws of the last frame.
    occludedDraws:              u64                        // Camera draws omitted after verifying current occlusion.
    shadowTriangles:            u64                        // Triangles of the casters of every shadow view of the last frame.
    requestedScale:             f32                        // Override of the settings for the renderer's default view.
}

impl RenderViewState
{
    func create()->RenderViewState => {frameProfiler: FrameProfiler.create()}

    // Sets the clocks for the view independently of its resolution and streaming pacing.
    mtd setFixedFrame(seconds: f32, timing: maybe *const RenderViewTiming = null)
    {
        .fixedPacing = seconds > 0
        let elapsed  = .fixedPacing ? seconds : -1
        .levelFades.frameSeconds = timing ? timing.displaySeconds : elapsed
        .post.frameSeconds       = .levelFades.frameSeconds
        .screenSpace.fogSeconds  = timing ? timing.simulationSeconds : elapsed
    }

    mtd restart(preserveExposure = false)
    {
        .histories.reset()
        .gpuParticleStatsAvailable = false
        .temporal.reset()
        .previousPoseUpload = 0
        .emissiveLighting.restart()
        if not preserveExposure
        {
            .post.resetExposure()
        }

        .levelFades.clear()
        .gpuCulling.cut.classicStride = 0
        .shadows.resetPlacement()
        .occlusion.reset()
        .virtualTextureFeedback.reset()
        .gpuCulling.history = false
        .gpuCulling.occlusionPolicy.reset()
        .gpuCulling.resetDemandView()
    }

    mtd resetScene(device: IDevice)
    {
        .restart()
        .temporal                   = {}
        .transparentVisibilityFrame = 0
        .glassHistoryFrame          = 0
        .fogTile                    = 0
        .screenSpace.resetScene(device)
        .shadows.release(device)
        .globalIllumination.release(device)
        .occlusion.release(device)
        .virtualTextureFeedback.release(device)
        .drawSlots.release(device)
        .previousTransforms.release(device)
        .gpuCulling.release(device)
        .meshClusters.release(device)
        .shadowCulling.release(device)
    }

    mtd release(device: IDevice)
    {
        .frameProfiler.release(device)
        .occlusion.release(device)
        .virtualTextureFeedback.release(device)
        for ref upload in .particleUploads
        {
            upload.release(device)
        }

        .particleUploads.clear()
        .gpuParticleArguments.release(device)
        .histories.release(device)
        .screenSpace.release(device)
        .upscaler.release(device)
        .depthOfField.release(device)
        .motionBlur.release(device)
        .contactShadows.release(device)
        .tracedReflections.release(device)
        .shadows.release(device)
        .shadowPipelines.release(device)
        .shadowMeshPipelines.release(device)
        .globalIllumination.release(device)
        .post.release(device)
        .emissiveLighting.release(device)
        .drawSlots.release(device)
        .previousTransforms.release(device)
        .gpuCulling.release(device)
        .meshClusters.release(device)
        .shadowCulling.release(device)
    }
}
