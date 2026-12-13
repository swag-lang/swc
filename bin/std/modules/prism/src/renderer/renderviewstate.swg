#global internal

using Core, Core.Math

struct RenderViewSlot
{
    state:      maybe *RenderViewState
    generation: u64
}

// GPU resources and histories that must follow one logical camera even when other views draw.
#[Swag.NoCopy]
struct RenderViewState
{
    solarEnvironment:    CachedEnvironment
    solarHour:           f32
    solarSun:            RenderLight
    environmentRevision: u64     // Changes when the solar panorama is replaced.
    transmissionCopy:    TextureHandle     // Copy of the opaque scene that transmission refracts.
    transmissionSize:    Vector2
    transmissionLevels:  Array!{Descriptor}     // Storage entry of each level of the transmission copy, with `downsamplePipeline`.
    graph:               RenderGraph
    upscaler:            Upscaler              // Upscale and sharpening of the frame to the output size (std.prism.034).
    dynamicResolution:   DynamicResolution     // Render scale of the frames to come.
    measuredFrame:       u64                   // Profiler frame whose time the render scale last took.
    shadowPipelines:     PipelineCache         // Shadow variants of a view with its own bias.
    shadowBias:          Vector2               // Constant and slope bias baked into shadow pipelines.
    shadowBiasValid:     bool
    shadows:             ShadowMaps               // Shadow views of the current frame and their atlas.
    globalIllumination:  GlobalIllumination       // Probe volume of the diffuse indirect light (std.prism.023).
    post:                PostProcess              // Bloom and metered exposure, created by the first frame that asks for them.
    pathTracer:          PathTracer               // The path traced mode, created by its first frame.
    emissiveLighting:    EmissiveLighting         // Light of the emissive triangles in the raster frame, created by its first frame.
    frameProfiler:       FrameProfiler            // Measures the jobs and passes of each frame.
    temporal:            TemporalState            // The previous frame, for the screen-space passes.
    screenSpace:         ScreenSpaceLighting      // Screen-space lighting, where the device runs it.
    contactShadows:      ScreenContactShadows     // Screen-space contact shadows of one scene directional light.
    tracedReflections:   TracedReflections        // Reflections traced through `rayStructures`, beside the screen-space ones.
    levelFades:          LevelFades               // Level each draw of a primitive with levels shows, and its crossfades.
    drawnTriangles:      u64                      // Triangles of the camera's draws of the last frame.
    shadowTriangles:     u64                      // Triangles of the casters of every shadow view of the last frame.
    requestedScale:      f32                      // Override of the settings for the renderer's default view.
}

impl RenderViewState
{
    func create()->RenderViewState => {frameProfiler: FrameProfiler.create()}

    mtd restart()
    {
        .graph.resetHistories()
        .temporal.reset()
        .pathTracer.restart()
        .emissiveLighting.restart()
        .post.resetExposure()
        .levelFades.clear()
        .shadows.resetCascadeEye()
    }

    mtd resetScene(device: IDevice)
    {
        .restart()
        .shadows.release(device)
        .globalIllumination.release(device)
    }

    mtd resetGeometry(device: IDevice)
    {
        for ref view in .shadows.views where view.filterTarget.isValid()
        {
            view.releaseFilter(device)
        }

        .levelFades.clear()
        .shadows.resetCascadeEye()
    }

    mtd release(device: IDevice)
    {
        .frameProfiler.release(device)
        .graph.release(device)
        .screenSpace.release(device)
        .upscaler.release(device)
        .contactShadows.release(device)
        .tracedReflections.release(device)
        .destroyTransmissionCopy(device)
        .shadows.release(device)
        .shadowPipelines.release(device)
        .globalIllumination.release(device)
        .post.release(device)
        .pathTracer.release(device)
        .emissiveLighting.release(device)
    }

    mtd destroyTransmissionCopy(device: IDevice)
    {
        for level in .transmissionLevels
        {
            device.destroyDescriptor(level)
        }

        .transmissionLevels.clear()
        device.destroyTexture(.transmissionCopy)
        .transmissionCopy = {}
    }
}
