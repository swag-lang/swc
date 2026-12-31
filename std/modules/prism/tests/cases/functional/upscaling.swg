#global private

using Core, Core.Math

// Cluster detail follows the raster samples of each preset and the measured
// pressure of the view. A reference capture keeps the output projection.
#test
{
    let camera = OrbitCamera{distance: 4, verticalFov: Angle.fromDegrees(45)}
    for quality in [RenderQuality.Low, RenderQuality.Medium, RenderQuality.High, RenderQuality.UltraHigh, RenderQuality.Reference]
    {
        var settings: RenderSettings
        settings.setQuality(quality)
        var frame = CameraFrame{outputWidth: 2560, outputHeight: 1440}
        expect frame.prepare(camera, ref settings, {compute: true, storageTextures: true, storageBuffers: true, sampledDepth: true,
                                                  maxColorImages: 2, maxBindlessTextures: 32, maxBindlessStorageTextures: 32,
                                                  maxBindlessBuffers: 32}, false)
        let pixels = frame.lodPixels * frame.clusterScale
        let height = quality == .Reference ? frame.outputHeight : frame.height
        Swag.require(Math.abs(pixels - Renderer.viewPixels(camera, height)) < 0.001)
        if quality == .Low
        {
            Swag.require(frame.height == 540)
        }
    }
}

// A single long frame cannot evict detail. Sustained pressure still lowers
// demand at the resolution floor, and spare time restores the authored view.
#test
{
    var detail: FrameDetail
    for _ in DynamicResolution.SettleFrames
    {
        detail.observe(100, 10, 1024, false)
    }

    detail.observe(100, 10, 1024, false)
    detail.observe(5, 10, 1024, false)
    Swag.require(detail.scale == 1)
    for _ in 3
    {
        detail.observe(40, 10, 1024, false)
    }

    Swag.require(detail.scale == 0.5)
    for _ in DynamicResolution.SettleFrames + DynamicResolution.RaiseFrames
    {
        detail.observe(2, 10, 1024, false)
    }

    Swag.require(detail.scale == 1)
}

// A sustained GPU overload consumes the feedback delay in target intervals.
#test
{
    var detail = FrameDetail{settle: 0}
    detail.observe(160, 10, 1024, false)
    Swag.require(detail.scale == 1)
    detail.observe(160, 10, 1024, false)
    Swag.require(detail.scale == 0.25)
    detail.observe(160, 10, 1024, false)
    Swag.require(not detail.settle)
    detail.observe(160, 10, 1024, false)
    detail.observe(160, 10, 1024, false)
    Swag.require(detail.scale == 0.0625)
}

// An overlay that draws one pass at each stage after the scene: into the output color after the
// upscale, and into the display after the output pass.
struct LateOverlay
{
    context: OverlayContext
}

impl IRenderOverlay for LateOverlay
{
    mtd impl declare(_: IDevice, context: *const OverlayContext, graph: *OverlayGraph) fail
    {
        .context = deref context
        discard graph.addOutputDraw("output marker", me)
        discard graph.addScreenDraw("hud", me)
    }

    mtd impl release(_: IDevice) {}
}

impl IOverlayRecorder for LateOverlay
{
    mtd impl record(commands: *CommandList)
    {
        commands.draw(3)
    }
}

// Returns the index of the live pass of the last frame of `renderer` named `name`, or the count
// of passes when none is.
func passIndex(renderer: *const Renderer, name: string)->u64
{
    for pass, index in renderer.graph.passes where pass.live and pass.name == name
    {
        return index
    }

    return renderer.graph.passes.count
}

// Returns the viewport of the frame constants of the last forward pass of `device`.
func frameViewport(device: RecordingDevice)->Vector4
{
    let uniforms = device.frameRecordOf(device.lastPassInto(.Rgba16Float))
    Swag.require(uniforms.count >= #sizeof(Shading.FrameConstants))
    var result: Vector4
    Memory.copy(ref result, (unwrap uniforms.buffer) + #offsetof(Shading.FrameConstants.viewport), #sizeof(Vector4))
    return result
}

// Resolution settings that allow every scale from 0.25 to 1, with dynamic resolution on.
func dynamicSettings(targetMs: f32)->ResolutionSettings
{
    return {maxScale: 1, minScale: 0.25, dynamic: true, targetMs: targetMs}
}

// One stall cannot set the scale, even when followed by a real overload.
#test
{
    let settings = dynamicSettings(10)
    var control: DynamicResolution
    Swag.require(control.scale == 1)

    // At scale one, frames twice the budget: the pixels must halve, a scale under 0.71.
    for _ in DynamicResolution.SettleFrames
    {
        Swag.require(not control.update(20, settings))
    }

    Swag.require(not control.update(100, settings))
    Swag.require(not control.update(8, settings) and control.scale == 1)
    Swag.require(not control.update(100, settings))
    Swag.require(not control.update(20, settings))
    Swag.require(control.update(20, settings))
    Swag.require(control.scale == 0.7, "the scale fits the pixels of the budget, on its steps")

    // The frames measured before the change reached the GPU say nothing of the new scale.
    for _ in DynamicResolution.SettleFrames
    {
        Swag.require(not control.update(40, settings) and control.scale == 0.7)
    }

    // Frames well within the budget raise the scale one step, after a while.
    for _ in DynamicResolution.RaiseFrames / 2 - 1
    {
        Swag.require(not control.update(4, settings))
    }

    Swag.require(control.update(4, settings) and Math.isEqualEpsilon(control.scale, 0.75, 1e-5))

    // Frames that would leave no room once raised keep the scale where it is.
    for _ in DynamicResolution.SettleFrames
    {
        discard control.update(9.5, settings)
    }

    for _ in DynamicResolution.RaiseFrames * 2
    {
        Swag.require(not control.update(9.5, settings))
    }

    Swag.require(Math.isEqualEpsilon(control.scale, 0.75, 1e-5))
}

// A scale change can save scene pixels while the output-sized passes keep their cost.
#test
{
    let settings = dynamicSettings(16.6)
    var control: DynamicResolution
    for _ in DynamicResolution.SettleFrames + 2
    {
        Swag.require(not control.updateMeasured(24, 12, settings))
    }

    Swag.require(control.updateMeasured(24, 12, settings))
    Swag.require(Math.isEqualEpsilon(control.scale, 0.6, 1e-5))

    for _ in DynamicResolution.SettleFrames
    {
        Swag.require(not control.updateMeasured(24, 12, settings))
    }

    for _ in DynamicResolution.RaiseFrames
    {
        Swag.require(not control.updateMeasured(16.32, 12, settings))
    }

    control.reset(0.6, settings)
    for _ in DynamicResolution.SettleFrames + DynamicResolution.RaiseFrames - 1
    {
        Swag.require(not control.updateMeasured(14, 10, settings))
    }

    Swag.require(control.updateMeasured(14, 10, settings))
    Swag.require(Math.isEqualEpsilon(control.scale, 0.65, 1e-5))

    control.reset(1, settings)
    for _ in DynamicResolution.SettleFrames + 6
    {
        Swag.require(not control.updateMeasured(24, 24, settings))
    }

    Swag.require(control.scale == 1)
}

// GPU timings arrive three frames after their scale was chosen.
#test
{
    const Delay = 3
    for target in [16.6_f32, 33.3_f32]
    {
        let settings = dynamicSettings(target)
        let fixed = 12 * target / 16.6
        let scene = fixed
        var control: [2] DynamicResolution
        var delayed: [2] [Delay] f32 = [[2 * fixed, 2 * fixed, 2 * fixed],
                                        [2 * fixed, 2 * fixed, 2 * fixed]]
        var missed: [2] u32
        var changes: [2] u32
        for frame in 96
        {
            for mode in 2
            {
                let scale     = control[mode].scale
                let elapsed   = fixed + scene * scale * scale
                let slot      = frame % Delay
                let measured  = delayed[mode][slot]
                delayed[mode][slot] = elapsed
                missed[mode]  += cast(u32, elapsed > target)
                changes[mode] += cast(u32, control[mode].updateMeasured(measured, mode == 0 ? 0 : fixed, settings))
            }
        }

        Console.printf("Dynamic resolution target % ms: deadlines missed % with whole-frame scaling and % with output cost\n",
                       target, missed[0], missed[1])
        Swag.require(missed[1] < missed[0] and changes[1] == 1)
        Swag.require(Math.isEqualEpsilon(control[1].scale, 0.6, 1e-5))
    }
}

// The scale estimate includes output work measured along the graphics queue.
#test
{
    var profiler: FrameProfiler
    profiler.published = true
    profiler.latest.frameIndex = 42
    profiler.latest.gpuMs = 24
    profiler.latest.gpuTimed = true
    profiler.latest.passes.add([PassTiming{name: "forward", gpuMs: 8},
                                PassTiming{name: "temporal upscale", gpuMs: 6},
                                PassTiming{name: "sharpen", gpuMs: 2},
                                PassTiming{name: "output", gpuMs: 4},
                                PassTiming{name: "temporal upscale", queue: .Compute, gpuMs: 4}])

    let measured = FrameMeasure.of(ref profiler)
    Swag.require(measured.valid and measured.frameIndex == 42 and measured.frameMs == 24 and measured.outputMs == 12)

    profiler.latest.gpuTimed = false
    let untimed = FrameMeasure.of(ref profiler)
    Swag.require(not untimed.valid and untimed.outputMs == 0)
}

// A small margin allows a return to native after a longer confirmation.
#test
{
    let settings = dynamicSettings(10)
    var control: DynamicResolution
    control.reset(0.95, settings)
    for _ in DynamicResolution.SettleFrames + DynamicResolution.RaiseFrames - 1
    {
        Swag.require(not control.update(8, settings))
    }

    Swag.require(control.update(8, settings) and control.scale == 1)
}

// Moving quickly needs more confirmation and limits the loss to a step.
// A sustained overload still reaches the preset floor, never below it.
#test
{
    var preset: RenderSettings
    preset.setQuality(.High)
    let settings = preset.resolution
    for turn in [false, true]
    {
        var control: DynamicResolution
        var camera = OrbitCamera{distance: 4, verticalFov: Angle.fromDegrees(45)}
        for frame in DynamicResolution.SettleFrames + 8
        {
            if turn
            {
                camera.yaw += Angle.fromDegrees(3)
            }
            else
            {
                camera.target.z -= 0.2
            }

            control.observeCamera(camera)
            let changed = control.update(80, settings)
            Swag.require(changed == (frame == DynamicResolution.SettleFrames + 7))
        }

        Swag.require(Math.isEqualEpsilon(control.scale, 0.95, 1e-5))
        for _ in 80
        {
            control.observeCamera(camera)
            discard control.update(80, settings)
        }

        Swag.require(control.scale == settings.minScale)
    }
}

// The scale stays within the bounds of the settings, its steps counting down from the largest
// scale, and does not move without dynamic resolution.
#test
{
    var settings = dynamicSettings(10)
    settings.maxScale = 0.8
    settings.minScale = 0.625
    var control: DynamicResolution
    Swag.require(control.update(0, settings) and control.scale == 0.8, "a scale above the bounds comes down to them at once")
    Swag.require(Math.isEqualEpsilon(DynamicResolution.snapped(0.63, settings), 0.65, 1e-5))
    Swag.require(DynamicResolution.snapped(0.1, settings) == 0.5 and DynamicResolution.snapped(2, settings) == 0.8)

    // A frame far over the budget stops at the smallest scale.
    for _ in DynamicResolution.SettleFrames
    {
        discard control.update(100, settings)
    }

    Swag.require(not control.update(100, settings))
    Swag.require(not control.update(100, settings))
    Swag.require(control.update(100, settings) and control.scale == 0.5)

    settings.dynamic = false
    control.reset(0.62, settings)
    for _ in 100
    {
        Swag.require(not control.update(1, settings))
    }

    Swag.require(Math.isEqualEpsilon(control.scale, 0.6, 1e-5))
}

// The largest render size is a number of pixels: a target larger than it renders below its own
// size, a smaller one at it, and zero lifts the limit.
#test
{
    var settings: ResolutionSettings
    Swag.require(Math.isEqualEpsilon(settings.forTarget(3840, 2160).maxScale, 2.0 / 3.0, 1e-5))
    Swag.require(settings.forTarget(1920, 1080).maxScale == 1 and settings.forTarget(2560, 1440).maxScale == 1)

    settings.maxScale = 0.5
    Swag.require(settings.forTarget(3840, 2160).maxScale == 0.5, "the share of the target's size lowers the budget's further")

    settings.maxScale  = 1
    settings.maxPixels = 16
    Swag.require(settings.forTarget(3840, 2160).maxScale == ResolutionSettings.MinScale, "the render scale stays at or above its floor")

    settings.maxPixels = 0
    Swag.require(settings.forTarget(7680, 4320).maxScale == 1)
}

// The render size follows the render scale, which the quality presets bound by a number of pixels
// and the renderer's own request moves; the output size is the target's.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    Swag.require(renderer.renderScale() == 1)
    let full = renderer.renderSize(640, 360)
    Swag.require(full.width == 640 and full.height == 360)

    renderer.settings.setQuality(.Medium)
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    Swag.require(renderer.renderScale() == 1)
    let small = renderer.renderSize(640, 360)
    Swag.require(small.width == 640 and small.height == 360, "a target within the budget renders at its own size")
    let large = renderer.renderSize(3840, 2160)
    Swag.require(large.width == 1280 and large.height == 720, "a larger target renders at the budget")

    renderer.setRenderScale(0.8)
    let reduced = renderer.renderSize(640, 360)
    Swag.require(reduced.width == 512 and reduced.height == 288)

    // A request below the settings' bounds stops at them; zero follows the settings again.
    renderer.setRenderScale(0.1)
    Swag.require(renderer.renderScale() == 0.6)
    renderer.setRenderScale(0)
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    Swag.require(renderer.renderScale() == 1)

    // Every target keeps at least one pixel each way.
    renderer.settings.resolution = {maxScale: 0.25, minScale: 0.25}
    let tiny = renderer.renderSize(1, 2)
    Swag.require(tiny.width == 1 and tiny.height == 1)
}

// Enlarging a view keeps its scene pixel budget within the configured bounds. The small
// steps of a drag and its reversal use the same budget.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Medium})
    var world: RenderWorld
    renderer.setRenderScale(0.75)
    renderScreenSpace(ref device, ref renderer, 1, 80, 60, ref world)
    Swag.require(renderer.temporal.width == 60 and renderer.temporal.height == 45)

    for step in 1 to 5
    {
        let width  = 80 + cast(u32, step) * 4
        let height = 60 + cast(u32, step) * 3
        renderScreenSpace(ref device, ref renderer, 1, width, height, ref world)
        Swag.require(renderer.temporal.width <= 60 and renderer.temporal.height <= 45)
        Swag.require(renderer.temporal.width >= 55, "rounding does not accumulate during a drag")
        Swag.require(renderer.temporal.outputWidth == width and renderer.temporal.outputHeight == height)
    }

    renderScreenSpace(ref device, ref renderer, 1, 120, 90, ref world)
    Swag.require(renderer.temporal.width == 72 and renderer.temporal.height == 54, "Medium keeps at least 60 percent of each dimension")
    renderScreenSpace(ref device, ref renderer, 1, 160, 120, ref world)
    Swag.require(renderer.temporal.width == 96 and renderer.temporal.height == 72, "the configured floor still applies")

    renderScreenSpace(ref device, ref renderer, 1, 80, 60, ref world)
    Swag.require(renderer.temporal.width == 60 and renderer.temporal.height == 45)
}

// A resize ignores timings in flight, then the new measurements can lower the scene budget.
#test
{
    let settings = dynamicSettings(10)
    var control: DynamicResolution
    Swag.require(not control.resize(80, 60, settings))
    Swag.require(control.resize(160, 120, settings) and control.scale == 0.5)
    for _ in DynamicResolution.SettleFrames
    {
        Swag.require(not control.update(40, settings))
    }

    Swag.require(not control.update(40, settings))
    Swag.require(not control.update(40, settings))
    Swag.require(control.update(40, settings) and control.scale == 0.25)
    Swag.require(control.resize(80, 60, settings) and control.scale == 0.5, "the resize follows the new pixel budget")
}

// A device without storage textures renders at the target's size whatever the settings.
#test
{
    var device: RecordingDevice
    device.featureSet.storageTextures = false
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.resolution.maxScale = 0.5
    let size = renderer.renderSize(64, 48)
    Swag.require(renderer.renderScale() == 1 and size.width == 64 and size.height == 48)
}

// Raw surface views display the G-buffer directly. Do not shift its samples or
// reuse an obsolete lit history when returning to the shaded view.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.antiAliasing.enabled = true
    renderer.settings.resolution = {maxScale: 0.5, minScale: 0.25}
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    for view in [ScreenSpaceDebugView.Clusters, ScreenSpaceDebugView.Normals, ScreenSpaceDebugView.Roughness]
    {
        renderer.settings.screenSpace.debugView = view
        renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
        Swag.require(renderer.temporal.jitter.x == 0 and renderer.temporal.jitter.y == 0)
        Swag.require(livePasses(ref renderer, "screen-space debug view") == 1)
        Swag.require(livePasses(ref renderer, "forward") == 0 and livePasses(ref renderer, "temporal upscale") == 0)
    }

    renderer.settings.screenSpace.debugView = .None
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    Swag.require(livePasses(ref renderer, "temporal upscale") == 1 and not renderer.temporal.outputValid)
}

// A frame rendered at half the target's size draws its scene passes at that size, jittered over
// the phases of the upscale; the temporal upscaler resolves the jitter in place of the
// anti-aliasing, into a history at the output size, and the sharpening draws the result into the
// output color that the output pass reads. The second frame reads the history.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    renderer.settings.screenSpace.enabled = true
    renderer.settings.screenSpace.antiAliasing.enabled = true
    renderer.settings.resolution = {maxScale: 0.5, minScale: 0.25, sharpness: 0.5}
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)

    Swag.require(livePasses(ref renderer, "temporal upscale") == 1 and livePasses(ref renderer, "anti-aliasing") == 0)
    Swag.require(renderer.upscaler.temporalPipeline.id != 0 and renderer.upscaler.spatialPipeline.id == 0)
    Swag.require(renderer.temporal.width == 32 and renderer.temporal.height == 24)
    Swag.require(renderer.temporal.outputWidth == 64 and renderer.temporal.outputHeight == 48)
    Swag.require(renderer.temporal.jitterPhases == 32 and (renderer.temporal.jitter.x != 0 or renderer.temporal.jitter.y != 0))

    let gbuffer = accessOf(ref renderer, "g-buffer", "g-buffer", .ColorTarget)
    Swag.require(gbuffer != null and gbuffer.desc.width == 32 and gbuffer.desc.height == 24)
    let upscaled = accessOf(ref renderer, "temporal upscale", "upscaled scene", .StorageWrite)
    Swag.require(upscaled != null and upscaled.textureDesc.width == 64 and upscaled.textureDesc.height == 48)
    Swag.require(accessOf(ref renderer, "temporal upscale", "upscale weights", .StorageWrite) != null)
    Swag.require(accessOf(ref renderer, "temporal upscale", "upscaled scene", .Sampled) == null, "the first frame has no history")

    let output = accessOf(ref renderer, "output", "output color", .Sampled)
    Swag.require(output != null and output.desc.width == 64 and output.desc.height == 48)
    Swag.require(passIndex(ref renderer, "temporal upscale") < passIndex(ref renderer, "sharpen"))
    Swag.require(passIndex(ref renderer, "sharpen") < passIndex(ref renderer, "output"))

    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    Swag.require(accessOf(ref renderer, "temporal upscale", "upscaled scene", .Sampled) != null, "the second frame reads the history")
}

// A scale change keeps the output history and validates it against depth at the previous size.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    renderer.settings.screenSpace.enabled = true
    renderer.settings.resolution = {maxScale: 1, minScale: 0.25}
    renderer.setRenderScale(0.5)
    renderScreenSpace(ref device, ref renderer, 2, 64, 48, ref world)
    Swag.require(renderer.temporal.valid and renderer.temporal.width == 32)

    renderer.setRenderScale(0.75)
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    Swag.require(renderer.temporal.width == 48 and renderer.temporal.height == 36)
    Swag.require(not renderer.temporal.valid and renderer.temporal.outputValid)
    Swag.require(accessOf(ref renderer, "temporal upscale", "upscaled scene", .Sampled) != null)
    let depth = accessOf(ref renderer, "temporal upscale", "linear depth", .Sampled)
    Swag.require(depth != null and depth.textureDesc.width == 32 and depth.textureDesc.height == 24)

    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    Swag.require(renderer.temporal.valid and renderer.temporal.outputValid)
    Swag.require(accessOf(ref renderer, "temporal upscale", "upscaled scene", .Sampled) != null)

    // At the target's size, the frame is not upscaled.
    renderer.setRenderScale(1)
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    Swag.require(livePasses(ref renderer, "temporal upscale") == 0 and renderer.temporal.width == 64)
}

// Without the screen-space passes, which hold the motion of the frame, or when asked, the frame
// is upscaled spatially; anti-aliasing then resolves the jitter at the render size first.
#test
{
    for variant in 2
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(gpu, {quality: .Reference})
        renderer.settings.screenSpace.enabled = variant == 1
        renderer.settings.screenSpace.antiAliasing.enabled = variant == 1
        renderer.settings.resolution = {maxScale: 0.5, minScale: 0.25, upscaling: .Spatial}
        renderScreenSpace(ref device, ref renderer, 1, 64, 48)
        Swag.require(livePasses(ref renderer, "spatial upscale") == 1 and livePasses(ref renderer, "temporal upscale") == 0)
        Swag.require(renderer.upscaler.spatialPipeline.id != 0 and renderer.upscaler.temporalPipeline.id == 0)
        Swag.require(renderer.upscaler.sharpenPipeline.id == 0)
        Swag.require(livePasses(ref renderer, "anti-aliasing") == variant)
        Swag.require(livePasses(ref renderer, "sharpen") == 0, "a sharpness of zero leaves the upscaled image as it is")
        let upscaled = accessOf(ref renderer, "output", "upscaled scene", .Sampled)
        Swag.require(upscaled != null and upscaled.textureDesc.width == 64 and upscaled.textureDesc.height == 48)
    }
}

// The passes after the upscale work at the output size: output overlays draw into the output
// color after the sharpening and before the output pass, screen overlays into the display after
// it, and the overlays learn both sizes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    renderer.settings.screenSpace.enabled = true
    renderer.settings.resolution = {maxScale: 0.5, minScale: 0.25}
    let scene = screenCube()
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 64, height: 48})
    defer gpu.destroyTarget(target)

    var stages:   LateOverlay
    let overlays: [1] IRenderOverlay = [ref stages]
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)
    Swag.require(stages.context.width == 32 and stages.context.height == 24)
    Swag.require(stages.context.outputWidth == 64 and stages.context.outputHeight == 48)

    let marker = accessOf(ref renderer, "output marker", "output color", .ColorTarget)
    Swag.require(marker != null and marker.desc.width == 64 and marker.desc.samples == 1)
    Swag.require(accessOf(ref renderer, "hud", "display", .ColorTarget) != null)
    Swag.require(passIndex(ref renderer, "sharpen") < passIndex(ref renderer, "output marker"))
    Swag.require(passIndex(ref renderer, "output marker") < passIndex(ref renderer, "output"))
    Swag.require(passIndex(ref renderer, "output") < passIndex(ref renderer, "hud"))

    renderer.settings.depthOfField = {enabled: true, aperture: 1.4, focusDistance: camera.distance}
    renderer.settings.resolution.sharpness = 0.75
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1}, overlays)

    let composite = passIndex(ref renderer, "depth of field composite")
    let copy      = passIndex(ref renderer, "sharpen")
    Swag.require(composite < copy and copy < passIndex(ref renderer, "output marker"))
    Swag.require(renderer.upscaler.sharpen.strength == 0, "the overlay copy leaves the lens composite intact")
    Swag.require(accessOf(ref renderer, "sharpen", "defocused scene", .Sampled) != null)
    Swag.require(accessOf(ref renderer, "output marker", "output color", .ColorTarget) != null)
    Swag.require(passIndex(ref renderer, "output marker") < passIndex(ref renderer, "output"))
    Swag.require(passIndex(ref renderer, "output") < passIndex(ref renderer, "hud"))
}

// Temporal upscaling biases the levels of the material maps by the logarithm of the render
// scale; a frame at the target's size does not.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(gpu, {quality: .Reference})
    var world: RenderWorld
    renderer.settings.screenSpace.enabled = true
    renderer.settings.resolution = {maxScale: 0.5, minScale: 0.25}
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    let viewport = frameViewport(device)
    Swag.require(viewport.x == 32 and viewport.y == 24 and Math.isEqualEpsilon(viewport.w, -1, 1e-6))

    renderer.settings.resolution.maxScale = 1
    renderer.setRenderScale(1)
    renderScreenSpace(ref device, ref renderer, 1, 64, 48, ref world)
    let native = frameViewport(device)
    Swag.require(native.x == 64 and native.w == 0)
}
