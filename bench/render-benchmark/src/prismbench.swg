using Core, Core.Math

// Selects Prism's built-in quality preset or keeps the individual benchmark options.
enum BenchmarkQuality
{
    Custom
    Low
    Medium
    High
    UltraHigh
    Reference
}

// Camera, lighting and clear color of a measure, given as options after the positional arguments.
//
// Without `-target`, the camera frames the bounds of the scene and turns by `-yaw` and `-pitch`
// from the front view. With it, `-target x y z`, `-distance` and `-radius` place the camera
// exactly, so that another renderer can be given the same view. The lighting options give Prism
// the settings of the reference renderer: an environment panorama with its intensity and
// rotation, the exposure and tone mapper, no headlight, and the pose of the first animation frame.
// Pass `-camera-index` to take the pose and lens from a perspective camera in the file.
//
// `-sky` selects a lighting rig instead: a constant sky, a sun and point lights, in photometric
// units, under the exposure `-exposure`. See [[measureRig]]. `-before-sun` and `-before-frames`
// first render the rig with the sun elsewhere, so that the measured frames show how the light
// follows a change of the sun.
struct Options
{
    cameraIndex:          s32              = -1              // Authored perspective camera index, or -1 to use the orbit options.
    quality:              BenchmarkQuality = .Custom         // RenderSettings preset; overrides quality-related options.
    target:               Array!{f32}                        // Point the camera looks at, x y z.
    distance:             f32                                // Distance from the target, with `-target`.
    radius:               f32              = 1               // Radius of the scene around the target, which places the depth range.
    yaw:                  f32              = -30             // Degrees around the world Y axis.
    pitch:                f32              = 15              // Degrees above the horizon.
    fov:                  f32              = 45              // Vertical field of view, in degrees.
    background:           Array!{f32}                        // Clear color r g b a, display values.
    backgroundMode:       Prism.BackgroundMode               // Show the clear color or the lighting panorama behind the scene.
    environment:          String                             // Equirectangular radiance panorama that lights the scene; empty for Prism's studio.
    environmentIntensity: f32              = 1               // Scale of the environment's radiance.
    environmentRotation:  f32                                // Degrees the environment turns counter-clockwise about +Y, seen from above.
    exposure:             f32              = 1               // Factor applied to scene radiance before tone mapping.
    toneMapper:           Prism.ToneMapper = .PbrNeutral     // Curve from exposed radiance to the display range.
    localStrength:        f32              = -1              // Local tone mapping strength with metered exposure; negative for the preset's value.
    renderScale:          f32              = -1              // Largest share of the output dimensions to render; nonpositive for the preset's value.
    solarHour:            f32              = -1              // Enable the procedural sky at this hour; negative for the scene's lighting.
    fog:                  bool                               // Whether the renderer draws volumetric fog at the active preset's budget.
    headlight:            f32                                // Irradiance of the camera-following light; zero for none.
    shadows:              bool             = true            // Whether punctual lights cast shadows.
    shadowAtlasSize:      u32                                // Depth atlas side in texels, or the renderer default when zero.
    screenSpace:          bool                               // Whether the screen-space lighting runs: occlusion, reflections and diffuse light.
    screenDiffuse:        bool             = true            // Whether screen-space diffuse rays run when screen-space lighting is on.
    screenReflections:    bool             = true            // Whether screen-space reflection rays run when screen-space lighting is on.
    tracedReflections:    bool                               // Whether reflections are traced through the scene too, with `-screen-space`, where the device traces rays.
    tracedOcclusion:      bool                               // Whether the ambient occlusion traces the scene instead of searching the depth, with `-screen-space`, in frames that trace it.
    tracedShadows:        bool                               // Whether the brightest directional light's shadow is traced in place of its shadow map, with `-screen-space`, in frames that trace the scene.
    tracedShadowRays:     u32              = 1               // Rays per texel and frame of a traced shadow.
    tracedShadowHalf:     bool                               // Whether a traced shadow casts its rays at half resolution.
    screenOcclusion:      bool             = true            // Whether the rig keeps ambient occlusion with its screen-space passes.
    contactShadows:       bool                               // Whether the rig adds contact shadows for its main directional light.
    contactDistance:      f32              = -1              // World-space reach ceiling, or the renderer default when negative.
    contactViewFraction:  f32              = -1              // Share of the view height, with zero for world-space reach only and a negative value for the renderer default.
    contactSamples:       u32                                // Samples per contact ray, or the renderer default when zero.
    refineContactShadows: bool                               // Whether the rig verifies ambiguous contact intersections.
    fullContactShadows:   bool                               // Whether the rig traces one contact ray per pixel.
    directScreenShadows:  bool                               // Whether a rig's direct frames keep the screen's shadows, contact or traced, with `-screen-space`: its light passes are off and the probe volume traces the scene without lighting it.
    emissiveLights:       bool                               // Whether emissive triangles light opaque surfaces through ReSTIR.
    samples:              u32              = 4               // Samples per pixel of the scene color.
    antiAliasing:         bool                               // Whether temporal anti-aliasing resolves a jittered frame, with `-screen-space`.
    pipelineStatistics:   bool                               // Whether to capture per-pass pipeline counters along with timings.
    screenRoughness:      f32              = -1              // Roughest surface whose traced reflections keep the screen-space hits; negative for Prism's default.
    animation:            Pose             = .Rest           // Pose the scene is drawn in.
    matte:                String                             // Where to save one more frame, cleared to opaque white, after the measured ones.
    sky:                  Array!{f32}                        // Radiance r g b of a constant sky, in candela per square meter.
    sun:                  Array!{f32}                        // Direction toward the sun x y z, then its illuminance r g b in lux.
    sceneLights:          bool             = true            // Whether a rig keeps the lights of the scene's file beside its own.
    points:               Array!{f32}                        // Point lights: position x y z, then intensity r g b in candela, per light.
    stops:                Array!{f32}                        // Exposure offsets, in stops, of the linear frames saved by a rig.
    gi:                   bool                               // Whether Prism's GPU probe volume computes diffuse indirect light.
    #[CommandLine.ArgParams(hidden: true)]
    giSpecified:          bool                               // Whether the command line overrides the preset.
    giSpacing:            f32                                // Finest probe spacing in meters; nonpositive for Prism's default.
    giHysteresis:         f32              = -1              // Hysteresis of the probe volume; negative for Prism's default.
    giBudget:             u32                                // Rays the probe volume traces per frame; zero for Prism's default.
    giCascades:           u32                                // Probe cascades from one through four; zero for the Prism default.
    giProxyError:         f32              = -1              // Error of the level a streamed primitive is traced through, as a fraction of the finest probe spacing; negative for Prism's default.
    probeRayQueries:      bool                               // Build ray-query structures for GI probes without rendering traced reflections.
    beforeSun:            Array!{f32}                        // Direction toward the sun x y z of the frames before the change, with `-before-frames`.
    beforeFrames:         u32                                // Frames rendered with the sun along `-before-sun` before the measured ones.
    load:                 Loading          = .Measure        // How the scene's images reach the GPU in a loading measure.
    uploadBudget:         u32                                // MiB of streamed levels, and of streamed geometry, a frame writes in a loading measure; zero for the renderer's defaults.
    deferMeshes:          bool                               // Whether a loading measure also streams the geometry left in its files (`ImportOptions.deferMeshBuffers`).
    deferMaterialPipelines: bool                              // Prepare camera material pipelines in the background in a loading measure, as View does.
    memoryBudget:         u32                                // MiB of GPU memory streamed images hold in a loading measure; zero for the renderer's default.
    orbitFrames:          u32                                // Frames of a turn around the scene after full detail in a loading measure, the budget checked on each.
    settleFrames:         u32                                // Frames at full detail before saving a loading measure's image.
    meshLevelError:       f32              = -1              // Screen pixels the error of a drawn level of detail may cover in a loading measure; negative for the renderer's default.
    farFactor:            f32              = 1               // Factor on the distance of the camera from the scene in a loading measure, to measure it from afar.
    meshMemoryBudget:     u32                                // MiB of GPU memory streamed geometry holds in a loading measure; zero for the renderer's default.
    meshFade:             f32              = -1              // Length of a crossfade between levels of detail in a loading measure, in seconds or with `-meshFadeFrames` frames; negative for the renderer's default.
    meshFadeFrames:       bool                               // Whether `-meshFade` counts frames rather than seconds.
    popFactor:            f32                                // Factor on the level error at full detail in a loading measure, to measure the change of level it makes; zero for none.
    meshShadowLevelError: f32              = -1              // Shadow texels the error of a caster's level of detail may cover in a loading measure; negative for the renderer's default.
    cacheDirectory:       String                             // Local tier of the renderer's cook cache; empty for its default.
    sharedCache:          String                             // Shared tier of the cook cache, such as a directory on a network share; empty for none.
    cookOnDemand:         bool             = true            // Whether what no tier holds is cooked; otherwise the sources are used as they are.
    shaderCache:          String                             // Cache directory of the device in a loading measure, whose `shaders` directory is the local tier of cooked shaders; empty for its default.
    bakedShaders:         String                             // Baked shader set of the device in a loading measure; empty for its default.
    compileShaders:       bool             = true            // Whether the device of a loading measure compiles the shaders no tier holds.
    motion:               MotionPath       = .None           // Camera path of a motion measure, after the steady frames. See [[measureMotion]].
    motionSequence:       bool                               // Save every moving frame and skip the settled reference captures.
    motionFps:            u32              = 30              // Clip sampling rate, in poses per second.
    motionFrames:         u32              = 48              // Frames of the path, one pose each.
    motionYaw:            f32              = 0.6             // Degrees the camera turns per frame of a turn.
    motionTravel:         f32              = 0.02            // Share of the distance to its target the camera moves sideways per frame of a travel.
    clip:                 s32              = -1              // Animation clip a motion measure poses the scene and its authored camera with, or -1 for none.
    clipTime:             f32                                // Seconds into `-clip` of the still frames, where the path starts.
}

// Applies a preset after the individual options that affect quality. The benchmark renders at the
// preset's largest size: dynamic resolution, which the presets turn on, would make its images and
// times depend on the frame time of the machine.
func applyQuality(settings: *Prism.RenderSettings, options: *const Options)
{
    switch options.quality
    {
    case .Custom:    return
    case .Low:       settings.setQuality(.Low)
    case .Medium:    settings.setQuality(.Medium)
    case .High:      settings.setQuality(.High)
    case .UltraHigh: settings.setQuality(.UltraHigh)
    case .Reference: settings.setQuality(.Reference)
    }

    settings.resolution.dynamic = false

    if options.giSpecified
    {
        settings.globalIllumination.enabled = options.gi
    }

    if options.giBudget
    {
        settings.globalIllumination.rayBudget = options.giBudget
    }
}

// Returns the cook cache settings of the renderer: they borrow the strings of `options`.
func cookOptionsOf(options: *const Options)->Prism.CookOptions
{
    return {directory: options.cacheDirectory, shared: options.sharedCache, onDemand: options.cookOnDemand}
}

// What `-load` measures: the time from the start of the import to the first frame and to the
// first frame with every image at full detail, through the renderer.
enum Loading
{
    Measure      // No loading measure: the frames of the scene through a view.
    Decoded      // Images decoded at import; the device builds their levels.
    Blocks       // Images transcoded at import to the block format of the device, every level uploaded.
    Streamed     // Image files streamed by the renderer after the upload, by level for KTX2.
}

// How the camera moves in a motion measure.
enum MotionPath
{
    None       // No motion measure.
    Turn       // About the eye, by `-motionYaw` each frame.
    Travel     // Sideways, looking the same way.
    Clip       // Along `-clip`, which also moves the scene, at thirty frames per second.
}

// Pose of a measured scene.
enum Pose
{
    Rest           // The nodes as the file places them, without animation.
    FirstFrame     // The clips the glTF Sample Viewer selects, at time zero.
}

// Places the camera that `options` describe in front of `scene`.
func placeCamera(scene: Prism.Scene, options: Options)->Prism.OrbitCamera fail
{
    var camera: Prism.OrbitCamera
    if options.cameraIndex >= 0
    {
        if not camera.fitScene(ref scene, cast(u32, options.cameraIndex))
        {
            fail Errors.BadParameterError{"-camera-index must name a visible perspective camera"}
        }

        return camera
    }

    camera.verticalFov = Angle.fromDegrees(options.fov)
    if options.target.isEmpty()
    {
        camera.fit(scene.bounds())
    }
    else
    {
        if options.target.count != 3 or options.distance <= 0 or options.radius <= 0
        {
            fail Errors.BadParameterError{"-target needs x y z, and -distance and -radius must be positive"}
        }

        camera.target      = {options.target[0], options.target[1], options.target[2]}
        camera.distance    = options.distance
        camera.sceneRadius = options.radius
    }

    camera.orbit(Angle.fromDegrees(options.yaw), Angle.fromDegrees(options.pitch))
    return camera
}

// Returns the render settings that `options` describe.
func renderSettings(options: Options)->Prism.RenderSettings
{
    var result: Prism.RenderSettings
    result.exposure                         = {options.exposure}
    result.toneMapper                       = options.toneMapper
    result.background                       = options.backgroundMode
    result.environmentIntensity             = options.environmentIntensity
    result.environmentRotation              = Angle.fromDegrees(options.environmentRotation)
    result.solarSky.enabled                 = false
    result.headlight                        = options.headlight
    result.shadows.enabled                  = options.shadows
    result.screenSpace.enabled              = options.screenSpace
    result.screenSpace.diffuse.enabled      = options.screenSpace
    result.tracedReflections.enabled        = options.tracedReflections
    result.emissiveLights                   = options.emissiveLights
    result.samples                          = Math.max(options.samples, 1)
    result.screenSpace.antiAliasing.enabled = options.antiAliasing
    result.globalIllumination               = probeSettings(options)
    applyQuality(ref result, ref options)
    result.screenSpace.diffuse.enabled     = result.screenSpace.diffuse.enabled and options.screenDiffuse
    result.screenSpace.reflections.enabled = result.screenSpace.reflections.enabled and options.screenReflections
    result.screenSpace.occlusion.traced    = options.tracedOcclusion
    result.shadows.traced                  = {enabled: options.tracedShadows, rays: options.tracedShadowRays, resolution: options.tracedShadowHalf ? .Half : .Full}
    result.volumetricFog.enabled           = options.fog

    if options.localStrength >= 0
    {
        result.autoExposure.localStrength = options.localStrength
    }

    if options.renderScale > 0
    {
        result.resolution.maxScale = options.renderScale
    }

    if options.solarHour >= 0
    {
        result.solarSky = {enabled: true, hour: options.solarHour}
    }

    return result
}

// An explicit probe budget and GI switch take priority over the quality preset.
#test
{
    let high = renderSettings({quality: .High})
    Swag.require(high.globalIllumination.enabled and high.globalIllumination.rayBudget == 131072)

    var options: Options
    let parsed = expect CommandLine.parse(ref options, ["-quality", "High", "-gi", "false", "-gi-budget", "16384"])
    options.giSpecified = parsed.isSet(ref options.gi)
    let overridden = renderSettings(options)
    Swag.require(not overridden.globalIllumination.enabled)
    Swag.require(overridden.globalIllumination.rayBudget == 16384)

    var loading: Options
    discard expect CommandLine.parse(ref loading, ["-defer-material-pipelines", "true"])
    Swag.require(loading.deferMaterialPipelines)

    let reference = renderSettings({quality: .Reference})
    Swag.require(not reference.globalIllumination.enabled)
    let referenceWithGi = renderSettings({quality: .Reference, gi: true, giSpecified: true})
    Swag.require(referenceWithGi.globalIllumination.enabled)
}

// Returns the probe options shared by the authored scene and the benchmark rigs.
func probeSettings(options: Options)->Prism.GlobalIlluminationSettings
{
    var result: #returntype
    result.enabled = options.gi
    if options.giSpacing > 0
    {
        result.probeSpacing = options.giSpacing
    }

    if options.giHysteresis >= 0
    {
        result.hysteresis = options.giHysteresis
    }

    if options.giBudget
    {
        result.rayBudget = options.giBudget
    }

    if options.giCascades
    {
        result.cascades = options.giCascades
    }

    if options.giProxyError >= 0
    {
        result.proxyError = options.giProxyError
    }

    return result
}

// Returns whether clips `a` and `b` drive a common property of a common node.
func overlap(a, b: Prism.Animation)->bool
{
    for x in a.channels
    {
        for y in b.channels
        {
            if x.drives(y.target, y.path) and x.slot == y.slot
            {
                return true
            }
        }
    }

    return false
}

// Returns the players that pose `scene` as the glTF Sample Viewer does at time zero: every clip
// that drives no property a clip before it drives.
func firstFramePlayers(scene: Prism.Scene)->Array!{Prism.AnimationPlayer}
{
    var result: Array!{Prism.AnimationPlayer}
    for clip, index in scene.animations
    {
        var disjoint = true
        for player in result
        {
            if overlap(scene.animations[player.clip], clip)
            {
                disjoint = false
                break
            }
        }

        if disjoint
        {
            result.add(Prism.AnimationPlayer{clip: cast(u32, index), paused: true})
        }
    }

    return result
}

// Returns the cost of the recent frames of `stats` as one line of JSON: the frame, CPU, GPU and
// critical path times, then each GPU pass and each CPU job by name, as their median and 95th
// percentile in milliseconds, and the totals of the last frame measured.
//
// A job that belongs to another is named `parent/job`. Passes or jobs of one name in a frame,
// such as the shadow views or the culling batches, count as one, their sum.
func profileJson(stats: Prism.FrameStats, device: Prism.DeviceFeatures = {})->String fail
{
    func timing(recent: Prism.TimingStats)->String
    {
        return Format.toString("{\"median\":%{f4},\"p95\":%{f4},\"samples\":%}",
                               recent.median,
                               recent.p95,
                               recent.samples)
    }

    var result = String.from("{")
    if device.identity.count
    {
        var encoder:  Serialization.Encoder!{Serialization.Write.Json}
        var identity: ConcatBuffer
        let writer:   Serialization.IEncoder = ref encoder
        try writer.start(ref identity)
        writer.writeString(device.identity)
        try writer.end()
        result += Format.toString("\"device\":%,\"ray_query\":%,\"async_compute\":%,",
                                  identity.toString(),
                                  device.rayQuery,
                                  device.asyncCompute)
    }

    result += Format.toString("\"gpu_timed\":%,\"frame\":%,\"cpu\":%,\"gpu\":%,\"critical_path\":%,",
                              stats.gpuTimed ? "true" : "false",
                              timing(stats.recentFrame),
                              timing(stats.recentCpu),
                              timing(stats.recentGpu),
                              timing(stats.recentCriticalPath))
    result += Format.toString("\"last\":{\"frame_ms\":%{f4},\"cpu_ms\":%{f4},\"jobs_ms\":%{f4},\"wait_ms\":%{f4},\"gpu_ms\":%{f4},\"passes_ms\":%{f4}},",
                              stats.frameMs,
                              stats.cpuMs,
                              stats.jobsMs,
                              stats.waitMs,
                              stats.gpuMs,
                              stats.passesMs)

    if stats.gpuStart.isValid()
    {
        result += Format.toString("\"gpu_start_ns\":%,\"gpu_clock_deviation_ns\":%,",
                                  stats.gpuStart.monotonicNs,
                                  stats.gpuStart.maxDeviationNs)
    }

    struct PipelineSample
    {
        name:     String
        queue:    Prism.QueueKind
        counters: Prism.PipelineStatistics
    }

    var samples: Array!{PipelineSample}
    for pass in stats.passes where pass.pipeline.measured
    {
        samples.add({name: String.from(pass.name), queue: pass.queue, counters: pass.pipeline})
    }

    if not samples.isEmpty()
    {
        var encoder: Serialization.Encoder!{Serialization.Write.Json}
        var encoded: ConcatBuffer
        let writer:  Serialization.IEncoder = ref encoder
        try writer.start(ref encoded)
        try writer.write(ref samples, #typeof(samples))
        try writer.end()
        result += Format.toString("\"pipeline_statistics\":%,", encoded.toString())
    }

    var names: Array!{String}
    result += "\"passes\":{"
    for pass in stats.passes where not names.contains(String.from(pass.name))
    {
        result += Format.toString("%\"%\":%", names.isEmpty() ? "" : ",", pass.name, timing(pass.recent))
        names.add(String.from(pass.name))
    }

    names.clear()
    result += "},\"jobs\":{"
    for job in stats.jobs
    {
        let name = job.parent ? Format.toString("%/%", stats.jobs[job.parent - 1].name, job.name) : String.from(job.name)
        if not names.contains(name)
        {
            result += Format.toString("%\"%\":%", names.isEmpty() ? "" : ",", name, timing(job.recent))
            names.add(name)
        }
    }

    result += "}}"
    return result
}

// Measures one scene: import, environment bake, first frame, then steady frames, and saves the
// last frame.
//
// Prints a line `profile` followed by [[profileJson]], then one line: `ok` followed by
// `key=value` pairs, or `error <stage> <message>`.
func measureScene(path, output: string, width, height, frames: u32, options: Options, stage: *string) fail
{
    var watch: Time.Stopwatch

    deref stage = "import"
    watch.start()
    var scene    = try Prism.Scene.load(path)
    let imported = watch.elapsedMicroseconds()

    let triangles  = scene.triangleCount()
    let nodes      = scene.nodes.count
    let meshes     = scene.meshes.count
    let materials  = scene.materials.count
    let images     = scene.images.count
    let lights     = scene.lights.count
    let animations = scene.animations.count

    deref stage = "camera"
    let camera = try placeCamera(scene, options)

    deref stage = "device"
    watch.restart()
    let view = try Prism.View.open(shaderFallbacks: false)
    defer Prism.View.close(view)

    // Keep timing readouts out of images compared against a reference.
    view.setHud({visible: false})
    view.setRenderSettings(renderSettings(options))
    view.setPipelineStatistics(options.pipelineStatistics)
    let opened = watch.elapsedMicroseconds()

    var background = Vector4{0.05, 0.05, 0.06, 1}
    if options.background.count == 4
    {
        background = {options.background[0], options.background[1], options.background[2], options.background[3]}
    }

    // The environment is baked by a frame of its own, before the scene is given, so that its
    // cost is not counted in the first frame of the scene.
    var baked = 0_u64
    if not options.environment.isEmpty()
    {
        deref stage = "environment"
        watch.restart()
        var panorama = try Pixel.Image.load(options.environment.toString())
        view.setEnvironment(#move panorama)
        discard try view.render(camera, 1, 1, background)
        baked = watch.elapsedMicroseconds()
    }

    var posed = 0_u64
    if options.animation == .FirstFrame
    {
        let players = firstFramePlayers(scene)
        posed = players.count
        view.setAnimation(players.toSlice())
    }

    view.setScene(#move scene)

    // The first frame uploads the scene: geometry, textures and their mipmaps.
    deref stage = "first frame"
    watch.restart()
    var image = try view.render(camera, width, height, background)
    let first = watch.elapsedMicroseconds()

    deref stage = "frames"
    var samples: Array!{u64}
    for _ in frames
    {
        watch.restart()
        image = try view.render(camera, width, height, background)
        samples.add(watch.elapsedMicroseconds())
    }

    samples.sort()
    let median = samples.isEmpty() ? 0 : samples[samples.count / 2]
    let best   = samples.isEmpty() ? 0 : samples[0]

    deref stage = "save"
    try image.save(output)

    // The profile covers the measured frames, before the matte adds one.
    Console.println("profile ", try profileJson(view.frameStats()))

    // A frame over white beside a frame over black gives the coverage of every pixel, as the
    // background shows through it: transmissive surfaces show the background they refract.
    if not options.matte.isEmpty()
    {
        deref stage = "matte"
        var matte = try view.render(camera, width, height, {1, 1, 1, 1})
        try matte.save(options.matte.toString())
    }

    Console.println("ok import_us=", imported, " device_us=", opened, " environment_us=", baked, " first_frame_us=", first, " frame_median_us=", median, " frame_best_us=", best, " triangles=", triangles, " nodes=", nodes, " meshes=", meshes, " materials=", materials, " images=", images, " lights=", lights, " animations=", animations, " posed_clips=", posed)
}

// A render after a wait can request more pipelines and publishes completed cooks only
// after preparing its draw list. Require a second stable render to consume that publication.
private struct CapturePipelineProgress
{
    settled: bool
}

private impl CapturePipelineProgress
{
    mtd update(before, after, pending: u32)->bool
    {
        let current = before == after and pending == 0
        let ready = .settled and current
        .settled = current
        return ready
    }
}

#test
{
    var progress: CapturePipelineProgress
    Swag.require(not progress.update(12, 13, 0))
    Swag.require(not progress.update(13, 13, 0))
    Swag.require(not progress.update(13, 13, 1))
    Swag.require(not progress.update(13, 13, 0))
    Swag.require(progress.update(13, 13, 0))
}

// Mesh readiness can regress while the images are still loading. Check the current
// streaming state at the frame that declares full detail, not only an earlier idle point.
private struct MeshLoadingProgress
{
    levels, regions: u32
    idleFrames: u32
}

private impl MeshLoadingProgress
{
    mtd update(stats: Prism.MeshStreamingStats, frames: u64)->bool
    {
        let loads = stats.loader.queued + stats.loader.reading + stats.loader.waiting + stats.loader.decoding + stats.loader.ready + stats.pendingPacks
        let settled = stats.residentLevels == .levels and stats.residentRegions == .regions
        .levels  = stats.residentLevels
        .regions = stats.residentRegions
        .idleFrames = loads == 0 and settled ? .idleFrames + 1 : 0
        return stats.primitives == 0 or
               (stats.resident + stats.failed == stats.primitives and .idleFrames >= 2 and frames > 2)
    }
}

#test
{
    var progress: MeshLoadingProgress
    var stats = Prism.MeshStreamingStats{primitives: 1, resident: 1, residentLevels: 1}
    Swag.require(not progress.update(stats, 1))
    Swag.require(not progress.update(stats, 2))
    Swag.require(progress.update(stats, 3))
    stats.loader.queued = 1
    Swag.require(not progress.update(stats, 4))
    stats.loader.queued = 0
    stats.residentRegions = 1
    Swag.require(not progress.update(stats, 5))
    Swag.require(not progress.update(stats, 6))
    Swag.require(progress.update(stats, 7))
}

// Measures how long `path` takes to load as `options.load` says: from the start of the import to
// the end of the first frame, read back, and to the end of the first frame drawn with every image
// at full detail. Decoded and block images are at full detail in the first frame; streamed ones
// reach it over the following frames, drawn back to back: full detail is then every image holding
// the levels the memory budget (`-memoryBudget`) gives it, `visible_detail_us` tells when the
// images the frame draws first did, and `data_ready_us` when the loader had read and decoded
// every level. `-orbitFrames` then turns the camera around the scene in that many frames, and
// `peak_resident` is the most GPU memory the streamed images held over every frame. The full
// detail frame is saved to `output`. With `-defer-meshes`, full detail also waits for every
// streamed primitive and for the levels of detail the view needs, and `meshes_ready_us` tells
// when the last one was written; `drawn_triangles` counts the triangles of the full detail frame
// and `mesh_resident_bytes` the GPU memory of the streamed geometry. With `-gi` as well, each
// streamed primitive is traced through its proxy level (`-giProxyError`): `proxies_traced_us`
// tells when the probes traced every one, zero when that came after full detail, and the line
// counts the `traced_triangles` and `traced_bytes` of the traced scene, and the
// `traced_updates` that added proxies with their CPU time `traced_update_us`. `-farFactor` places the
// camera that many times farther, `-meshLevelError` sets the pixels a level's error may cover,
// `-meshShadowLevelError` the shadow texels, `-meshFade` (with `-meshFadeFrames`) the length of a
// crossfade between levels, and `-meshMemoryBudget` the MiB the streamed geometry holds:
// `mesh_peak_resident` is the most it held over the turn, `shadow_triangles` the triangles of
// the shadow casters, and `-sun` adds the sun of a rig. `-popFactor` multiplies the level error at
// full detail, the camera still, and reports how the frames change until the levels settle
// ([[measureLevelChange]]). A `profile` line gives the timings of the last frame.
func measureLoading(path, output: string, width, height: u32, options: Options, stage: *string) fail
{
    var watch: Time.Stopwatch
    watch.start()

    deref stage = "device"
    let vulkan = try Prism.openVulkanDevice({validation: Env.variable("SWAG_PRISM_VALIDATION") == "1",
                                              cacheDirectory: options.shaderCache, bakedShaders: options.bakedShaders,
                                              compileShaders: options.compileShaders})
    let device: Prism.IDevice = vulkan
    defer Prism.closeDevice(device)
    let target = try device.createTarget({width: width, height: height})
    defer device.destroyTarget(target)
    let deviceOpened = watch.elapsedMicroseconds()
    var renderer     = try Prism.Renderer.create(device, {cook: cookOptionsOf(options), quality: .Reference,
                                                          deferMaterialPipelines: options.deferMaterialPipelines})
    renderer.settings = renderSettings(options)
    renderer.profiler().setPipelineStatistics(options.pipelineStatistics)
    renderer.settings.tracedReflections.enabled = options.tracedReflections or options.probeRayQueries
    deref stage = "environment"
    try applyLightingEnvironment(ref renderer, options)

    if options.uploadBudget
    {
        renderer.setImageUploadBudget(cast(u64, options.uploadBudget) * 1024 * 1024)
        renderer.setMeshUploadBudget(cast(u64, options.uploadBudget) * 1024 * 1024)
    }

    if options.memoryBudget
    {
        renderer.setImageMemoryBudget(cast(u64, options.memoryBudget) * 1024 * 1024)
    }

    if options.meshLevelError >= 0
    {
        renderer.setMeshLevelError(options.meshLevelError)
    }

    if options.meshShadowLevelError >= 0
    {
        renderer.setMeshShadowLevelError(options.meshShadowLevelError)
    }

    if options.meshMemoryBudget
    {
        renderer.setMeshMemoryBudget(cast(u64, options.meshMemoryBudget) * 1024 * 1024)
    }

    if options.meshFade >= 0
    {
        renderer.setMeshLevelFade(options.meshFade, options.meshFadeFrames ? .Frames : .Seconds)
    }

    let opened = watch.elapsedMicroseconds()

    deref stage = "import"
    watch.restart()
    var importOptions: Prism.ImportOptions
    importOptions.deferImageFiles  = options.load == .Streamed
    importOptions.deferMeshBuffers = options.deferMeshes
    if options.load == .Blocks
    {
        importOptions.textureCompression = device.features().preferredTextureCompression()
    }

    var scene    = try Prism.Scene.load(path, importOptions)
    let imported = watch.elapsedMicroseconds()
    var camera   = try placeCamera(scene, options)
    camera.distance    *= options.farFactor
    camera.sceneRadius *= Math.max(options.farFactor, 1)
    var world: Prism.RenderWorld
    world.extract(scene)
    if not options.sun.isEmpty() or not options.points.isEmpty()
    {
        discard try addRigLights(ref world, options)
    }

    deref stage = "upload"
    try renderer.upload(scene)
    if options.probeRayQueries and not options.tracedReflections
    {
        renderer.settings.tracedReflections.enabled = false
    }

    let uploaded = watch.elapsedMicroseconds()

    deref stage = "first frame"
    let background   = Vector4{0.05, 0.05, 0.06, 1}
    var image        = try renderFrame(device, ref renderer, world, camera, target, background)
    let first        = watch.elapsedMicroseconds()
    let firstShaders = vulkan.stats()

    // Full detail: every image holds the levels the memory budget gives it, and nothing loads.
    deref stage = "full detail"
    var frames         = 1_u64
    var ready          = first
    var visible        = first
    var loaded         = false
    var shown          = false
    var peak           = renderer.imageStreamingStats().resident
    var meshes         = first
    var placed         = false
    var meshProgress: MeshLoadingProgress
    let traceLoading = Env.variable("SWAG_PRISM_LOADING_TRACE") == "1"
    var traced         = 0_u64
    var proxied        = false
    for
    {
        let meshStats = renderer.meshStreamingStats()

        // The probes trace every primitive once each holds its proxy and none waits for an update.
        if not proxied and
           meshStats.proxies + meshStats.failed == meshStats.primitives and
           meshStats.stagedProxies == 0
        {
            traced  = watch.elapsedMicroseconds()
            proxied = true
        }

        // A newly opened pack can select pages before their requests reach the loader.
        // Require two stable frames each time the current state becomes ready.
        let meshReady = meshProgress.update(meshStats, frames)
        if meshReady and not placed and meshStats.primitives != 0
        {
            meshes = watch.elapsedMicroseconds()
        }
        placed = meshReady

        let stats = renderer.imageStreamingStats()
        peak = Math.max(peak, stats.resident)
        let idle = stats.loader.queued + stats.loader.reading + stats.loader.waiting + stats.loader.decoding == 0
        if not loaded and idle
        {
            ready  = watch.elapsedMicroseconds()
            loaded = true
        }

        if not shown and stats.visible != 0 and stats.visibleSettled == stats.visible
        {
            visible = frames > 1 ? watch.elapsedMicroseconds() : first
            shown   = true
        }

        if traceLoading
        {
            let shaders = vulkan.stats()
            let profile = renderer.frameStats()
            Console.printf("loading-frame frame=% elapsed_us=% mesh_ready=% mesh_idle_frames=% mesh_resident=% mesh_primitives=% mesh_levels=% mesh_regions=% mesh_pending_regions=% mesh_pending_packs=% mesh_queued=% mesh_reading=% mesh_waiting=% mesh_decoding=% mesh_ready_queue=% drawn_triangles=% drawn_regions=% images=% images_settled=% images_visible=% images_visible_settled=% image_queued=% image_reading=% image_waiting=% image_decoding=% pending_material_pipelines=% prepared_pipelines=% adopted_pipelines=% stream_admission_blocked=% profile_frame=% cpu_ms=% wait_ms=% gpu_ms=% gpu_timed=% streaming_ms=%\n",
                           frames, watch.elapsedMicroseconds(), placed, meshProgress.idleFrames, meshStats.resident, meshStats.primitives,
                           meshStats.residentLevels, meshStats.residentRegions, meshStats.pendingRegions, meshStats.pendingPacks,
                           meshStats.loader.queued, meshStats.loader.reading, meshStats.loader.waiting, meshStats.loader.decoding,
                           meshStats.loader.ready, meshStats.drawnTriangles, meshStats.drawnRegions, stats.images, stats.settled,
                           stats.visible, stats.visibleSettled, stats.loader.queued, stats.loader.reading, stats.loader.waiting,
                           stats.loader.decoding, shaders.pendingPipelines, shaders.preparedPipelines, shaders.adoptedPipelines,
                           not vulkan.canQueueStreamTransfer(), profile.frameIndex, profile.cpuMs, profile.waitMs,
                           profile.gpuMs, profile.gpuTimed, profile.jobMs("streaming"))
        }

        if placed and stats.settled == stats.images and idle
        {
            break
        }

        try renderer.render(world, camera, target, background)
        frames += 1
    }

    let full = frames > 1 ? watch.elapsedMicroseconds() : first
    let fullMeshStats = renderer.meshStreamingStats()
    let fullShaders = vulkan.stats()

    // The permutations drawn with their fallback until their shaders cooked off the frame: the
    // saved frame draws with their own.
    deref stage = "shaders"
    var cookWatch: Time.Stopwatch
    cookWatch.start()
    if options.deferMaterialPipelines
    {
        var progress: CapturePipelineProgress
        for
        {
            let before = vulkan.stats().preparedPipelines
            vulkan.waitForShaderCooks()
            try renderer.render(world, camera, target, background)
            let after = vulkan.stats()
            if progress.update(before, after.preparedPipelines, after.pendingPipelines)
            {
                break
            }
        }
    }
    else
    {
        while vulkan.stats().pendingPipelines
        {
            vulkan.waitForShaderCooks()
            try renderer.render(world, camera, target, background)
        }
    }

    let cooked = cookWatch.elapsedMicroseconds()
    deref stage = "settle"
    for _ in options.settleFrames
    {
        try renderer.render(world, camera, target, background)
    }

    image = try Prism.readTarget(device, target)
    let captured = watch.elapsedMicroseconds()

    deref stage = "level change"
    let pop = try measureLevelChange(device, ref renderer, world, camera, target, background, options)

    // A turn around the scene: the images the camera faces change, within the same budget.
    deref stage = "orbit"
    var orbit = camera
    watch.restart()
    var meshPeak   = renderer.meshStreamingStats().residentBytes
    var orbitFades = 0_u64
    for _ in options.orbitFrames
    {
        orbit.orbit(Angle.fromDegrees(360.0 / options.orbitFrames), Angle.fromDegrees(0))
        try renderer.render(world, orbit, target, background)
        peak       = Math.max(peak, renderer.imageStreamingStats().resident)
        meshPeak   = Math.max(meshPeak, renderer.meshStreamingStats().residentBytes)
        orbitFades += renderer.meshStreamingStats().fading
    }

    let orbited   = watch.elapsedMicroseconds()
    let shaders   = vulkan.stats()
    let stats     = renderer.imageStreamingStats()
    let meshStats = renderer.meshStreamingStats()
    let cookStats = renderer.cookStats()

    deref stage = "save"
    try image.save(output)
    Console.println("profile ", try profileJson(renderer.frameStats(), device.features()))
    Console.println("ok load=",
                    options.load,
                    " deferred_material_pipelines=",
                    options.deferMaterialPipelines,
                    " device_us=",
                    opened,
                    " vulkan_device_us=",
                    deviceOpened,
                    " import_us=",
                    imported,
                    " upload_us=",
                    uploaded,
                    " first_frame_us=",
                    first,
                    " data_ready_us=",
                    frames > 1 ? ready : first,
                    " full_detail_us=",
                    full,
                    " capture_readback_us=",
                    captured,
                    " frames_to_full=",
                    frames,
                    " settle_frames=",
                    options.settleFrames,
                    " visible_detail_us=",
                    visible,
                    " streamed=",
                    stats.images,
                    " failed=",
                    stats.failed,
                    " changes=",
                    stats.changes,
                    " evicted=",
                    stats.evicted,
                    " resident=",
                    stats.resident,
                    " peak_resident=",
                    peak,
                    " orbit_us=",
                    orbited,
                    " resident_bc1=",
                    stats.bc1,
                    " resident_bc5=",
                    stats.bc5,
                    " resident_bc7=",
                    stats.bc7,
                    " bytes_read=",
                    stats.loader.bytesRead,
                    " peak_staging=",
                    stats.loader.peakStagingBytes,
                    " meshes_ready_us=",
                    meshes,
                    " streamed_primitives=",
                    meshStats.primitives,
                    " failed_primitives=",
                    meshStats.failed,
                    " mesh_bytes_read=",
                    meshStats.loader.bytesRead,
                    " cooked_primitives=",
                    meshStats.cooked,
                    " mesh_levels=",
                    meshStats.levels,
                    " mesh_resident_levels=",
                    meshStats.residentLevels,
                    " mesh_resident_bytes=",
                    meshStats.residentBytes,
                    " mesh_regions=",
                    meshStats.regions,
                    " mesh_resident_regions=",
                    meshStats.residentRegions,
                    " mesh_drawn_regions=",
                    fullMeshStats.drawnRegions,
                    " drawn_triangles=",
                    fullMeshStats.drawnTriangles,
                    " shadow_triangles=",
                    meshStats.shadowTriangles,
                    " mesh_budget=",
                    meshStats.memoryBudget,
                    " mesh_peak_resident=",
                    meshPeak,
                    " proxies=",
                    meshStats.proxies,
                    " proxies_traced_us=",
                    traced,
                    " proxy_bytes=",
                    meshStats.proxyBytes,
                    " traced_triangles=",
                    meshStats.tracedTriangles,
                    " traced_bytes=",
                    meshStats.tracedBytes,
                    " traced_updates=",
                    meshStats.tracedUpdates,
                    " traced_update_us=",
                    meshStats.tracedUpdateTime,
                    " mesh_evicted=",
                    meshStats.evicted,
                    " mesh_released=",
                    meshStats.released,
                    " orbit_fading_draws=",
                    orbitFades,
                    pop,
                    " cook_local_hits=",
                    cookStats.localHits,
                    " cook_shared_hits=",
                    cookStats.sharedHits,
                    " cook_misses=",
                    cookStats.misses,
                    " cook_published=",
                    cookStats.published,
                    " sources_hashed=",
                    cookStats.sources.hashed,
                    " source_bytes_hashed=",
                    cookStats.sources.bytesHashed,
                    " source_lookups=",
                    cookStats.sources.lookups,
                    " full_frame_pending_material_pipelines=",
                    fullShaders.pendingPipelines,
                    " full_frame_prepared_pipelines=",
                    fullShaders.preparedPipelines,
                    " full_frame_adopted_pipelines=",
                    fullShaders.adoptedPipelines,
                    " first_frame_shader_compiles=",
                    firstShaders.shaderCompiles,
                    " first_frame_blocking_compiles=",
                    firstShaders.blockingCompiles,
                    " first_frame_fallback_pipelines=",
                    firstShaders.fallbackPipelines,
                    " shader_compiles=",
                    shaders.shaderCompiles,
                    " blocking_compiles=",
                    shaders.blockingCompiles,
                    " shaders_found=",
                    shaders.shadersFound,
                    " fallback_pipelines=",
                    shaders.fallbackPipelines,
                    " swapped_pipelines=",
                    shaders.swappedPipelines,
                    " failed_cooks=",
                    shaders.failedCooks,
                    " shaders_cooked_us=",
                    cooked)
}

// Measures the change of level of detail that multiplying the level error by `-popFactor` makes,
// the camera still, until no draw is in a crossfade; returns its fields for the report: the
// frames it took, the largest change of a pixel and of the mean of an 8 by 8 block of pixels
// between two frames (what the eye sees of a dither), the frames with draws in a crossfade and the
// most of them, and the median time of a still frame before and of a frame of the change.
func measureLevelChange(device: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, background: Vector4, options: Options)->String fail
{
    if options.popFactor <= 0
    {
        return {}
    }

    // Returns the largest change of a channel at a pixel and of the mean of a channel over a
    // block of 8 by 8 pixels, in codes.
    func changeOf(a, b: Pixel.Image)->struct {pixel: u32, block: f32}
    {
        var result: #returntype
        for blockY in a.height / 8
        {
            for blockX in a.width / 8
            {
                var sums: [3] s32
                for y in 8
                {
                    for x in 8
                    {
                        let p = a.pixelColor(cast(s32, blockX * 8 + x), cast(s32, blockY * 8 + y))
                        let q = b.pixelColor(cast(s32, blockX * 8 + x), cast(s32, blockY * 8 + y))
                        let d: [3] s32 = [cast(s32, p.r) - q.r, cast(s32, p.g) - q.g, cast(s32, p.b) - q.b]
                        for channel in 3
                        {
                            sums[channel] += d[channel]
                            result.pixel  = Math.max(result.pixel, cast(u32, Math.abs(d[channel])))
                        }
                    }
                }

                for channel in 3
                {
                    result.block = Math.max(result.block, Math.abs(cast(f32, sums[channel])) / 64)
                }
            }
        }

        return result
    }

    var watch: Time.Stopwatch
    var still: Array!{u64}
    var previous = try renderFrame(device, renderer, world, camera, target, background)
    for _ in 8
    {
        watch.restart()
        previous = try renderFrame(device, renderer, world, camera, target, background)
        still.add(watch.elapsedMicroseconds())
    }

    let error = options.meshLevelError >= 0 ? options.meshLevelError : 1
    renderer.setMeshLevelError(error * options.popFactor)
    var changing: Array!{u64}
    var maxPixel   = 0_u32
    var maxBlock   = 0_f32
    var fadeFrames = 0_u32
    var maxFading  = 0_u32
    var frames     = 0_u32
    var triangles  = renderer.meshStreamingStats().drawnTriangles
    for _ in 1000
    {
        watch.restart()
        let image = try renderFrame(device, renderer, world, camera, target, background)
        changing.add(watch.elapsedMicroseconds())
        let change = changeOf(image, previous)
        let stats  = renderer.meshStreamingStats()
        maxPixel   = Math.max(maxPixel, change.pixel)
        maxBlock   = Math.max(maxBlock, change.block)
        maxFading  = Math.max(maxFading, stats.fading)
        fadeFrames += stats.fading ? 1 : 0
        frames     += 1
        previous   = image
        let loads = stats.loader.queued + stats.loader.reading + stats.loader.waiting + stats.loader.decoding
        if frames > 2 and stats.fading == 0 and loads == 0 and stats.drawnTriangles == triangles
        {
            break
        }

        triangles = stats.drawnTriangles
    }

    renderer.setMeshLevelError(error)
    still.sort()
    changing.sort()
    return Format.toString(" pop_frames=% pop_max_pixel=% pop_max_block=% pop_fade_frames=% pop_max_fading=% still_frame_us=% change_frame_us=% pop_triangles=%",
                           frames,
                           maxPixel,
                           maxBlock,
                           fadeFrames,
                           maxFading,
                           still[still.count / 2],
                           changing[changing.count / 2],
                           triangles)
}

// Returns a transform that places a light at `position`, shining along `direction`.
//
// A light shines along the -Z axis of its transform; with row vectors, the third row is that axis.
func lightTransform(position, direction: Vector3)->Matrix4x4
{
    let back   = (direction * -1).normalized()
    let axis   = Math.abs(back.y) < 0.999 ? Vector3{0, 1, 0} : Vector3{1, 0, 0}
    let right  = axis.cross(back).normalized()
    let up     = back.cross(right)
    var result = Matrix4x4.createIdentity()
    result.m[0, 0] = right.x
    result.m[0, 1] = right.y
    result.m[0, 2] = right.z
    result.m[1, 0] = up.x
    result.m[1, 1] = up.y
    result.m[1, 2] = up.z
    result.m[2, 0] = back.x
    result.m[2, 1] = back.y
    result.m[2, 2] = back.z
    result.m[3, 0] = position.x
    result.m[3, 1] = position.y
    result.m[3, 2] = position.z
    return result
}

// Returns an equirectangular image of the same radiance in every direction.
func constantSky(radiance: Vector3)->Pixel.Image
{
    const Columns = 64
    const Rows    = 32
    var result = Pixel.Image.create(Columns, Rows, .RGBF32)
    let texels = cast([*] f32, result.pixels.storage())
    for texel in Columns * Rows
    {
        texels[texel * 3]     = radiance.x
        texels[texel * 3 + 1] = radiance.y
        texels[texel * 3 + 2] = radiance.z
    }

    return result
}

// Adds the sun and the point lights of `options` to `world`, and returns the sun's handle, zero
// without a sun.
func addRigLights(world: *Prism.RenderWorld, options: Options)->Prism.LightHandle fail
{
    var result: Prism.LightHandle
    if options.sun.count != 0 and options.sun.count != 6
    {
        fail Errors.BadParameterError{"-sun needs a direction x y z and an illuminance r g b"}
    }

    if options.points.count % 6 != 0
    {
        fail Errors.BadParameterError{"-points needs a position x y z and an intensity r g b per light"}
    }

    if options.sun.count == 6
    {
        let toward = Vector3{options.sun[0], options.sun[1], options.sun[2]}
        let color  = Vector3{options.sun[3], options.sun[4], options.sun[5]}
        result = world.addLight({kind: .Directional, color: color, intensity: 1}, lightTransform({}, toward * -1))
    }

    for light in options.points.count / 6
    {
        let first    = light * 6
        let values   = options.points
        let position = Vector3{values[first], values[first + 1], values[first + 2]}
        let color    = Vector3{values[first + 3], values[first + 4], values[first + 5]}
        discard world.addLight({kind: .Point, color: color, intensity: 1}, lightTransform(position, {0, -1, 0}))
    }

    return result
}

// Sets the environment of a loading measurement, which can retain textures in their files.
func applyLightingEnvironment(renderer: *Prism.Renderer, options: Options) fail
{
    if not options.sky.isEmpty()
    {
        if options.sky.count != 3 or not options.environment.isEmpty()
        {
            fail Errors.BadParameterError{"-sky takes three radiance values and cannot be combined with -environment"}
        }

        try renderer.setEnvironment(constantSky({options.sky[0], options.sky[1], options.sky[2]}))
        renderer.settings.background = .Environment
    }
    else if not options.environment.isEmpty()
    {
        let panorama = try Pixel.Image.load(options.environment.toString())
        try renderer.setEnvironment(panorama)
    }
}

// Renders one frame of `world` into `target` and reads it back.
func renderFrame(device: Prism.IDevice, renderer: *Prism.Renderer, world: *const Prism.RenderWorld, camera: Prism.OrbitCamera, target: Prism.TargetHandle, background: Vector4)->Pixel.Image fail
{
    try renderer.render(world, camera, target, background)
    return try Prism.readTarget(device, target)
}

// Measures one scene under the lighting rig of `options`, through the renderer rather than a
// [[Prism.View]], since the rig needs an environment of its own.
//
// The environment is the constant sky of `-sky`, also drawn behind the scene; the sun and the
// point lights are added to the world, and the headlight is off. The frame mapped with PBR Neutral
// is saved to `output`. For each stop `s` of `-stops`, the linear frame exposed `2^s` times more,
// clipped and encoded in sRGB, is saved to `<output>.full.<i>.pam`, so that the caller can
// rebuild the radiance. The same frames lit by the sun and point lights alone, the environment
// and the probe volume turned off, are saved to `<output>.direct.pam` and `<output>.direct.<i>.pam`.
// With `-gi`, the probe volume gives the bounced light of the full frames; the steady frames let
// it converge before the frames are saved.
func measureRig(path, output: string, width, height, frames: u32, options: Options, stage: *string) fail
{
    var watch: Time.Stopwatch

    deref stage = "import"
    watch.start()
    var scene = try Prism.Scene.load(path, {deferMeshBuffers: options.deferMeshes, deferImageFiles: options.deferMeshes})
    if not options.sceneLights
    {
        for ref light in scene.lights
        {
            light.intensity = 0
        }
    }

    let imported = watch.elapsedMicroseconds()

    let triangles = scene.triangleCount()
    let nodes     = scene.nodes.count
    let meshes    = scene.meshes.count
    let materials = scene.materials.count
    let images    = scene.images.count

    deref stage = "camera"
    let camera = try placeCamera(scene, options)
    if options.sky.count != 3
    {
        fail Errors.BadParameterError{"-sky needs a radiance r g b"}
    }

    deref stage = "device"
    watch.restart()
    let device = try Prism.openDevice({shaderFallbacks: false})
    defer Prism.closeDevice(device)
    let target = try device.createTarget({width: width, height: height})
    defer device.destroyTarget(target)
    var renderer = try Prism.Renderer.create(device, {cook: cookOptionsOf(options), quality: .Reference})
    renderer.profiler().setPipelineStatistics(options.pipelineStatistics)
    try renderer.setEnvironment(constantSky({options.sky[0], options.sky[1], options.sky[2]}))

    // The probe volume is asked for before the upload, which then builds the traced scene.
    var settings: Prism.RenderSettings
    settings.exposure                         = {options.exposure}
    settings.background                       = .Environment
    settings.solarSky.enabled                 = false
    settings.shadows.enabled                  = options.shadows
    settings.globalIllumination               = probeSettings(options)
    settings.screenSpace.enabled              = options.screenSpace
    settings.screenSpace.diffuse.enabled      = options.screenSpace
    settings.tracedReflections.enabled        = options.tracedReflections or options.probeRayQueries
    settings.emissiveLights                   = options.emissiveLights
    settings.samples                          = Math.max(options.samples, 1)
    settings.screenSpace.antiAliasing.enabled = options.antiAliasing
    applyQuality(ref settings, ref options)
    settings.screenSpace.diffuse.enabled     = settings.screenSpace.diffuse.enabled and options.screenDiffuse
    settings.screenSpace.reflections.enabled = settings.screenSpace.reflections.enabled and options.screenReflections
    settings.screenSpace.occlusion.traced    = options.tracedOcclusion
    settings.screenSpace.occlusion.enabled   = settings.screenSpace.occlusion.enabled and options.screenOcclusion
    if options.shadowAtlasSize != 0
    {
        settings.shadows.atlasSize = options.shadowAtlasSize
    }
    settings.contactShadows.enabled         = options.contactShadows
    settings.contactShadows.refineIntersections = options.refineContactShadows
    if options.contactDistance >= 0
    {
        settings.contactShadows.maxDistance = options.contactDistance
    }
    if options.contactViewFraction >= 0
    {
        settings.contactShadows.viewFraction = options.contactViewFraction
    }
    if options.contactSamples != 0
    {
        settings.contactShadows.samples = options.contactSamples
    }
    if options.fullContactShadows
    {
        settings.contactShadows.resolution = .Full
    }
    settings.shadows.traced                  = {enabled: options.tracedShadows, rays: options.tracedShadowRays, resolution: options.tracedShadowHalf ? .Half : .Full}
    settings.volumetricFog.enabled           = options.fog
    if options.screenRoughness >= 0
    {
        settings.tracedReflections.screenRoughness = options.screenRoughness
    }

    renderer.settings = settings

    var world: Prism.RenderWorld
    world.extract(scene)
    let sun = try addRigLights(ref world, options)
    try renderer.upload(scene)
    if options.probeRayQueries and not options.tracedReflections
    {
        // Keep the structures built for GI traversal while excluding a traced reflection pass
        // from the software-versus-hardware probe comparison.
        renderer.settings.tracedReflections.enabled = false
    }

    let opened     = watch.elapsedMicroseconds()
    let background = Vector4{0, 0, 0, 0}

    // The first frame uploads the scene: geometry, textures and their mipmaps.
    deref stage = "first frame"
    watch.restart()
    var image = try renderFrame(device, ref renderer, world, camera, target, background)
    let first = watch.elapsedMicroseconds()

    // Geometry and images left in the file reach their full detail before the measured frames.
    deref stage = "full detail"
    var quiet = 0_u32
    while options.deferMeshes and quiet < 8
    {
        if watch.elapsedMicroseconds() > 400_000_000
        {
            fail Errors.OverflowError{"the scene took too long to reach its full detail"}
        }

        image = try renderFrame(device, ref renderer, world, camera, target, background)
        let shown  = renderer.imageStreamingStats()
        let drawn  = renderer.meshStreamingStats()
        let images = shown.loader.queued + shown.loader.reading + shown.loader.waiting + shown.loader.decoding
        let packs  = drawn.loader.queued + drawn.loader.reading + drawn.loader.waiting + drawn.loader.decoding + drawn.loader.ready + drawn.pendingPacks
        let ready  = images == 0 and
                     packs == 0 and
                     shown.visibleSettled == shown.visible and
                     drawn.resident + drawn.failed == drawn.primitives
        quiet = ready ? quiet + 1 : 0
    }

    // The sun before the change, then the rig's: the first light of the rig is its sun.
    if options.beforeFrames
    {
        deref stage = "frames before"
        if options.beforeSun.count != 3 or not sun.isValid()
        {
            fail Errors.BadParameterError{"-before-frames needs -before-sun x y z and a rig with a sun"}
        }

        world.setLightTransform(sun, lightTransform({}, Vector3{options.beforeSun[0], options.beforeSun[1], options.beforeSun[2]} * -1))
        for _ in options.beforeFrames
        {
            image = try renderFrame(device, ref renderer, world, camera, target, background)
        }

        world.setLightTransform(sun, lightTransform({}, Vector3{options.sun[0], options.sun[1], options.sun[2]} * -1))
    }

    deref stage = "frames"
    var samples: Array!{u64}
    for _ in frames
    {
        watch.restart()
        image = try renderFrame(device, ref renderer, world, camera, target, background)
        samples.add(watch.elapsedMicroseconds())
    }

    samples.sort()
    let median = samples.isEmpty() ? 0 : samples[samples.count / 2]
    let best   = samples.isEmpty() ? 0 : samples[0]

    deref stage = "save"
    try image.save(output)
    Console.println("profile ", try profileJson(renderer.frameStats(), device.features()))

    // The full frames, then the frames of the punctual lights alone.
    for pass in 2
    {
        let name = pass == 0 ? "full" : "direct"
        settings.environmentIntensity = pass == 0 ? 1 : 0
        if pass == 1
        {
            // The direct light has no bounce: the probe volume and the light of the screen are off.
            settings.globalIllumination.enabled = false
            settings.screenSpace.enabled        = false
            settings.emissiveLights             = false
            if options.directScreenShadows and options.screenSpace
            {
                // The screen's shadows stay: its passes run without their light, and the probe
                // volume traces the scene without lighting it, so that a traced shadow runs too.
                settings.screenSpace.enabled             = true
                settings.screenSpace.occlusion.enabled   = false
                settings.screenSpace.reflections.enabled = false
                settings.screenSpace.diffuse.enabled     = false
                settings.tracedReflections.enabled       = false
                settings.globalIllumination.enabled      = options.gi
                settings.globalIllumination.intensity    = 0
            }

            settings.toneMapper = .PbrNeutral
            settings.exposure   = {options.exposure}
            renderer.settings   = settings
            image = try renderFrame(device, ref renderer, world, camera, target, background)
            try image.save(Format.toString("%.direct.pam", output))
        }

        // The linear frames hold the exposure asked for and the light of the pixel alone.
        settings.toneMapper           = .Clamp
        settings.autoExposure.enabled = false
        settings.bloom.intensity      = 0
        for stop, index in options.stops
        {
            settings.exposure = {options.exposure * Math.exp2(stop)}
            renderer.settings = settings

            // A temporal history needs a few frames to forget the last exposure.
            for _ in settings.screenSpace.antiAliasing.enabled ? 8 : 1
            {
                image = try renderFrame(device, ref renderer, world, camera, target, background)
            }

            try image.save(Format.toString("%.%.%.pam", output, name, index))
        }
    }

    Console.println("ok import_us=", imported, " device_us=", opened, " first_frame_us=", first, " frame_median_us=", median, " frame_best_us=", best, " triangles=", triangles, " nodes=", nodes, " meshes=", meshes, " materials=", materials, " images=", images)
}

// Arguments: scene path, output image path, width, height, steady frame count, then the
// options of [[Options]].
#main
{
    var options: Options
    let parsed = expect CommandLine.parse(ref options, Env.arguments()[1 to], {capturePositionals: true})
    options.giSpecified = parsed.isSet(ref options.gi)
    let args   = parsed.positionals
    Swag.require(args.count == 5)
    let width  = expect StrConv.toU32(args[2])
    let height = expect StrConv.toU32(args[3])
    let frames = expect StrConv.toU32(args[4])

    var stage = "import"
    var outcome: Swag.Error
    catch
    {
        if options.motion != .None
        {
            try measureMotion(args[0], args[1], width, height, frames, options, ref stage)
        }
        else if options.load != .Measure
        {
            try measureLoading(args[0], args[1], width, height, options, ref stage)
        }
        else if options.sky.isEmpty()
        {
            try measureScene(args[0], args[1], width, height, frames, options, ref stage)
        }
        else
        {
            try measureRig(args[0], args[1], width, height, frames, options, ref stage)
        }
    } into outcome
    if not outcome.isEmpty()
    {
        Console.println("error ", stage, " ", Errors.message(outcome.value()))
    }
}
