#global private

using Core, Core.Math, Gpu.Vulkan

// Paints `inside` over the pixels of `rect` (left, top, right, bottom) and `outside` elsewhere.
const PaintFragment = #run testStage("paintSquare", """
    struct SquarePush
    {
        inside:  F32x4
        outside: F32x4
        rect:    F32x4
    }

    #[Swag.Shader.Fragment]
    func paintSquare(push: SquarePush)->F32x4
    {
        let at = Swag.Shader.fragmentPosition().xy
        return Swag.vecAll(at >= push.rect.xy) and Swag.vecAll(at < push.rect.zw) ? push.inside : push.outside
    }
    """)

// Push constants of `PaintFragment`.
struct PaintConstants
{
    inside:  Vector4
    outside: Vector4
    rect:    Vector4
}

// Draws a known scene color with `PaintFragment`.
struct PaintPass
{
    pipeline:  PipelineHandle
    color:     GraphResource
    constants: PaintConstants
}

impl IRenderPass for PaintPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginPass(graph.target(.color), {})
        commands.setPipeline(.pipeline)
        commands.setPushConstants(.constants)
        commands.draw(3)
        commands.endPass()
    }
}

// Creates the pipeline of `PaintFragment`, drawing into a 16-bit float target.
func paintPipeline(gpu: IDevice)->PipelineHandle
{
    return expect gpu.createPipeline({shaders: {CoverScreenSwag, PaintFragment, name: "test.PaintFragment"},
                                      cullMode: .None,
                                      depthTest: false,
                                      attachments: {color: .Rgba16Float, samples: 1},
                                      pushConstantBytes: cast(u32, #sizeof(PaintConstants))})
}

// Paints the scene color, runs the post-processing `settings` asks for and the output
// pass with the clamp curve into `display`, as a frame of the renderer does.
func showPainted(gpu: IDevice, renderer: *Renderer, graph: *RenderGraph, display: TargetHandle, paint: PaintPass, settings: RenderSettings, size: u32 = 64, deferred: maybe Gpu.IPipelineAdoption = null, height = 0_u32)
{
    let rows = height == 0 ? size : height
    expect renderer.post.prepareFrame(gpu, size, rows, settings, deferred)

    var painter = paint
    var output:    ToneMapPass
    var recorders: Array!{IRenderPass}
    graph.begin()
    let scene = graph.createTarget("scene", {width: size, height: rows, format: .Rgba16Float, sampled: true}, descriptors: true)
    let shown = graph.importTarget("display", display)
    painter.color = scene
    graph.write(graph.addPass("paint"), scene)
    recorders.add(ref painter)

    var lit = scene
    if settings.resolution.sharpness > 0
    {
        expect renderer.upscaler.prepareSharpen(gpu)
        lit = renderer.upscaler.declareSharpen(graph, scene, size, rows, settings.resolution.sharpness, renderer.clampEntry.index)
        recorders.add(ref renderer.upscaler.sharpen)
    }

    output = {pipeline: renderer.toneMapPipeline, sceneColor: lit, display: shown, sampler: renderer.clampEntry.index}
    output.constants.toneAndGrain = packToneAndGrain(settings.autoExposure.filmCurve.x > 0 ? ToneMapper.PbrNeutral : ToneMapper.Clamp)
    renderer.post.declare(graph, lit, settings, ref output, ref recorders)

    let mapped = graph.addPass("output")
    graph.read(mapped, lit)
    if output.bloom.isValid()
    {
        graph.read(mapped, output.bloom)
    }

    if output.exposure.isValid()
    {
        graph.read(mapped, output.exposure)
    }

    if output.localExposure.isValid()
    {
        graph.read(mapped, output.localExposure)
    }

    graph.write(mapped, shown)
    recorders.add(ref output)
    expect graph.execute(gpu, recorders.toSlice())
}

// A ready general source still filters odd frames while the specialized pipeline cooks.
// Both stages produce the same texels for the three odd parities and the one-pixel axes.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let paint = PaintPass{pipeline, constants: {inside: {4096, 0.125, 3.5, 1}, outside: {0.003, 0.25, 0.5, 1},
                                               rect: {0, 0, 2, 3}}}
    var settings: RenderSettings
    settings.autoExposure = {enabled: true, adaptationSpeed: 0}
    expect renderer.post.prepareFrame(gpu, 66, 54, settings)

    func sourcePixels(device: *VulkanDevice, gpu: IDevice, renderer: *Renderer, paint: PaintPass, settings: RenderSettings,
                      width, height: u32)->Array!{u8}
    {
        let display = expect gpu.createTarget({width, height})
        defer gpu.destroyTarget(display)
        var graph: RenderGraph
        defer graph.release(gpu)
        showPainted(gpu, renderer, ref graph, display, paint, settings, width, deferred: device, height: height)
        var image = expect Prism.readTexture(gpu, {graph.texture(renderer.post.sourcePass.source)})
        return #move image.pixels
    }

    const Sizes: [6] [2] u32 = [[66, 54], [67, 54], [66, 55], [67, 55], [1, 55], [67, 1]]
    var reference: Array!{Array!{u8}}
    device.waitForShaderCooks()
    let lanes = device.pipelineConcurrency()
    scope
    {
        device.setPipelineConcurrency(0)
        defer device.setPipelineConcurrency(lanes)
        let before = device.stats()
        for size in Sizes
        {
            var pixels = sourcePixels(device, gpu, ref renderer, paint, settings, size[0], size[1])
            reference.add(#move pixels)
            Swag.require(renderer.post.sourcePass.pipeline == renderer.post.sourcePipeline)
            Swag.require(not renderer.post.oddSourcePipeline.isValid())
        }

        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }

    device.waitForShaderCooks()
    for size, index in Sizes
    {
        let pixels = sourcePixels(device, gpu, ref renderer, paint, settings, size[0], size[1])
        let odd = index > 0 and index < 4
        let expected = odd ? renderer.post.oddSourcePipeline : renderer.post.sourcePipeline
        Swag.require(expected.isValid() and renderer.post.sourcePass.pipeline == expected)
        Swag.require(reference[index].toSlice() == pixels.toSlice())
    }

    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A global-only meter can read the scene without a half-size attachment. Until the
// direct pipeline is ready, it follows the same exposure trajectory using the shared source.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    const Width  = 66_u32
    const Height = 54_u32
    const Positions: [4] Vector4 = [{0, 0, 2, 2}, {31, 31, 33, 33}, {63, 51, 65, 53}, {64, 52, 66, 54}]
    let display = expect gpu.createTarget({width: Width, height: Height})
    defer gpu.destroyTarget(display)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    var graph: RenderGraph
    defer graph.release(gpu)
    var paint = PaintPass{pipeline, constants: {inside: {1024, 3.5, 64, 1}, outside: {0.003, 0.19, 0.14, 1}}}
    var settings: RenderSettings
    settings.bloom.intensity = 0
    settings.autoExposure = {enabled: true, localStrength: 0.125, lowPercentile: 0, highPercentile: 1}
    expect renderer.post.prepareFrame(gpu, Width, Height, settings)
    settings.autoExposure.localStrength = 0
    renderer.post.frameSeconds = 1.0_f32 / 60

    var reference: Array!{Array!{u8}}
    var trajectory: [Positions.count] f32
    let lanes = device.pipelineConcurrency()
    scope
    {
        device.setPipelineConcurrency(0)
        defer device.setPipelineConcurrency(lanes)
        let before = device.stats()
        for rect, index in Positions
        {
            paint.constants.rect = rect
            showPainted(gpu, ref renderer, ref graph, display, paint, settings, Width, deferred: device, height: Height)
            Swag.require(not renderer.post.directMeter)
            Swag.require(renderer.post.exposurePass.source == renderer.post.sourcePass.source)
            trajectory[index] = readFloats(gpu, renderer.post.exposure, 0, 4)[0]
            var image = expect Prism.readTarget(gpu, display)
            reference.add(#move image.pixels)
        }

        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }

    device.waitForShaderCooks()
    renderer.post.resetExposure()
    for rect, index in Positions
    {
        paint.constants.rect = rect
        showPainted(gpu, ref renderer, ref graph, display, paint, settings, Width, deferred: device, height: Height)
        Swag.require(renderer.post.directMeter)
        for resource in graph.resources
        {
            Swag.require(resource.name != "post source")
        }
        let ev = readFloats(gpu, renderer.post.exposure, 0, 4)[0]
        Swag.require(Math.abs(ev - trajectory[index]) < 0.0005)
        let image = expect Prism.readTarget(gpu, display)
        for channel, offset in image.pixels
        {
            Swag.require(Math.abs(cast(s32, channel) - cast(s32, reference[index][offset])) <= 1)
        }
    }

    settings.bloom = {intensity: 0.1, levels: 4}
    settings.autoExposure.localStrength = 0.25
    showPainted(gpu, ref renderer, ref graph, display, paint, settings, Width, height: Height)
    Swag.require(not renderer.post.directMeter)
    Swag.require(renderer.post.bloomPass.source == renderer.post.exposurePass.source and
                 renderer.post.localPass.source == renderer.post.exposurePass.source)
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// The complete odd-sized chain exceeds the storage range. Splitting the final level
// preserves the displayed pixels and the stored bloom values. Tighter limits use a smaller
// bloom output or keep only metering.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu)
    {
        reportSkippedCase()
        return
    }

    const Size = 131_u32
    const FinalBytes = (Size / 2) * (Size / 2) * #sizeof(Vector4)
    let display = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(display)
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let paint = PaintPass{pipeline, constants: {inside: {6, 2, 1, 1}, outside: {0.24, 0.19, 0.14, 1},
                                               rect: {63, 53, 65, 55}}}
    var settings: RenderSettings
    settings.bloom = {intensity: 0.25, levels: 5}
    settings.autoExposure = {enabled: true, adaptationSpeed: 0, localStrength: 0.25}

    var regular: RenderGraph
    defer regular.release(gpu)
    showPainted(gpu, ref renderer, ref regular, display, paint, settings, Size)
    let reference = expect Prism.readTarget(gpu, display)
    let full = readFloats(gpu, regular.buffer(renderer.post.bloomPass.chain), renderer.post.bloomOffset * #sizeof(Vector4), FinalBytes / 4, .ShaderRead)

    var noBloom = settings
    noBloom.bloom.intensity = 0
    showPainted(gpu, ref renderer, ref regular, display, paint, noBloom, Size)
    let unbloomed = expect Prism.readTarget(gpu, display)
    Swag.require(reference.pixels.toSlice() != unbloomed.pixels.toSlice())

    let uniform = PaintPass{pipeline, constants: {outside: {0.25, 0.125, 0.0625, 1}}}
    showPainted(gpu, ref renderer, ref regular, display, uniform, settings, Size)
    let uniformFull = expect Prism.readTarget(gpu, display)

    let limit = gpu.features().maxStorageBufferBytes
    defer Gpu.Diagnostics.setStorageBufferLimit(device, limit)
    Gpu.Diagnostics.setStorageBufferLimit(device, FinalBytes)
    var bounded: RenderGraph
    defer bounded.release(gpu)
    showPainted(gpu, ref renderer, ref bounded, display, paint, settings, Size)

    var output: BufferHandle
    for resource in bounded.resources where resource.name == "bloom output"
    {
        output = resource.buffer
    }

    Swag.require(output.isValid(), "the final level needs its own binding under the split limit")
    let split = readFloats(gpu, output, 0, FinalBytes / 4, .ShaderRead)
    Swag.require(split.toSlice() == full.toSlice())
    let splitImage = expect Prism.readTarget(gpu, display)
    Swag.require(splitImage.pixels.toSlice() == reference.pixels.toSlice())

    const QuarterBytes = (32 * 32 + 16 * 16 + 8 * 8 + 4 * 4) * #sizeof(Vector4)
    Gpu.Diagnostics.setStorageBufferLimit(device, QuarterBytes)
    var quarter: RenderGraph
    defer quarter.release(gpu)
    showPainted(gpu, ref renderer, ref quarter, display, paint, settings, Size)
    Swag.require(renderer.post.chainTexels * #sizeof(Vector4) == QuarterBytes,
                 "use the quarter-size bloom while its complete chain fits")
    let coarse = expect Prism.readTarget(gpu, display)
    Swag.require(coarse.pixels.toSlice() != unbloomed.pixels.toSlice())

    showPainted(gpu, ref renderer, ref quarter, display, uniform, settings, Size)
    let uniformQuarter = expect Prism.readTarget(gpu, display)
    Swag.require(uniformFull.pixels.toSlice() == uniformQuarter.pixels.toSlice(),
                 "quarter-size bloom keeps the energy of a uniform input")
    let coarseBuffer = quarter.buffer(renderer.post.bloomPass.chain)
    let sums = readFloats(gpu, coarseBuffer, 0, 4, .ShaderRead)
    Swag.require(Math.abs(sums[0] - 1) < 0.0001 and Math.abs(sums[1] - 0.5) < 0.0001 and Math.abs(sums[2] - 0.25) < 0.0001)

    Gpu.Diagnostics.setStorageBufferLimit(device, 16 * 1024)
    var shortest: RenderGraph
    defer shortest.release(gpu)
    showPainted(gpu, ref renderer, ref shortest, display, uniform, settings, Size)
    Swag.require(renderer.post.levels.count == 2)
    let uniformShortest = expect Prism.readTarget(gpu, display)
    Swag.require(uniformFull.pixels.toSlice() == uniformShortest.pixels.toSlice())

    Gpu.Diagnostics.setStorageBufferLimit(device, 16 * 1024 - 1)
    showPainted(gpu, ref renderer, ref bounded, display, paint, settings, Size)
    let fallback = expect Prism.readTarget(gpu, display)
    Swag.require(fallback.pixels.toSlice() == unbloomed.pixels.toSlice())
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

// A delayed stage leaves the painted frame available. Metering, bloom and local
// exposure enter the graph separately as the pipelines they need become ready.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    if not PostProcess.isSupported(gpu) or not Swag.workerCount()
    {
        reportSkippedCase()
        return
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let display = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let paint = PaintPass{pipeline: pipeline, constants: {inside: {0.8, 0.8, 0.8, 1}, outside: {0.25, 0.25, 0.25, 1}, rect: {24, 24, 40, 40}}}
    var settings: RenderSettings
    let stages = [ComputePipelineDesc{shaders: PostProcess.HistogramShaders, pushConstantBytes: cast(u32, #sizeof(Shading.HistogramPush))},
                  ComputePipelineDesc{shaders: PostProcess.ResolveShaders, pushConstantBytes: cast(u32, #sizeof(Shading.ExposurePush))},
                  ComputePipelineDesc{shaders: PostProcess.BloomShaders, pushConstantBytes: cast(u32, #sizeof(Shading.BloomPush))},
                  ComputePipelineDesc{shaders: PostProcess.LocalShaders, pushConstantBytes: cast(u32, #sizeof(Shading.LocalExposurePush))}]

    // Disable workers before the cold activation, including the shared graphics stage.
    device.waitForShaderCooks()
    let lanes = device.pipelineConcurrency()
    scope
    {
        device.setPipelineConcurrency(0)
        defer device.setPipelineConcurrency(lanes)
        let before = device.stats()
        settings.bloom = {intensity: 0.5, levels: 4}
        showPainted(gpu, ref renderer, ref graph, display, paint, settings, deferred: device)
        let pixel = (expect Prism.readTarget(gpu, display)).pixelColor(4, 4)
        Swag.require(Math.abs(cast(s32, pixel.r) - srgbCode(0.25)) <= 2)
        Swag.require(not renderer.post.sourcePipeline.isValid() and not renderer.post.sampler.isValid())
        let after = device.stats()
        Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
    }
    device.waitForShaderCooks()

    for desc, held in stages
    {
        renderer.post.release(gpu)
        settings.bloom.intensity = 0.5
        settings.autoExposure = {enabled: true, localStrength: 1, adaptationSpeed: 0}
        var gate = Sync.Event.create()
        let job  = Gpu.Diagnostics.startGatedCompute(device, desc, ref gate)
        scope
        {
            defer
            {
                gate.signal()
                Gpu.Diagnostics.waitForGatedCompute(job)
            }

            let before = device.stats()
            showPainted(gpu, ref renderer, ref graph, display, paint, settings, deferred: device)
            var pixel = (expect Prism.readTarget(gpu, display)).pixelColor(4, 4)
            Swag.require(pixel.r > 0)

            // Wait only for the stages ready to run. The held stage stays outside the graph.
            let post = ref renderer.post
            let active = ref settings
            Threading.waitUntil("the unblocked post pipelines finish", func|post, gpu, device, held, active|()->bool
            {
                expect post.prepareFrame(gpu, 64, 64, deref active, device)
                return post.sourcePipeline.isValid() and
                       (held == 0 or post.histogramPipeline.isValid()) and
                       (held == 1 or post.resolvePipeline.isValid()) and
                       (held == 2 or post.bloomPipeline.isValid()) and
                       (held == 3 or post.localPipeline.isValid())
            })

            showPainted(gpu, ref renderer, ref graph, display, paint, settings, deferred: device)
            pixel = (expect Prism.readTarget(gpu, display)).pixelColor(4, 4)
            Swag.require(pixel.r > 0)
            Swag.require(renderer.post.sourcePipeline.isValid())
            Swag.require(renderer.post.bloomPipeline.isValid() == (held != 2))
            Swag.require(renderer.post.exposure.isValid() == (held >= 2))
            Swag.require(renderer.post.localPipeline.isValid() == (held != 3))
            if held < 2
            {
                Swag.require(renderer.post.meteredFrames == 0)
            }

            let after = device.stats()
            Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
        }

        if held == 1
        {
            // A completed build with no adoptable result keeps the same fallback.
            Gpu.Diagnostics.setComputeBuilt(device, job, false)
            defer Gpu.Diagnostics.setComputeBuilt(device, job, true)
            let before = device.stats()
            showPainted(gpu, ref renderer, ref graph, display, paint, settings, deferred: device)
            Swag.require(not renderer.post.exposure.isValid() and renderer.post.bloomPipeline.isValid())
            Swag.require((expect Prism.readTarget(gpu, display)).pixelColor(4, 4).r > 0)
            let after = device.stats()
            Swag.require(after.blockingCompiles == before.blockingCompiles and after.awaitedPipelines == before.awaitedPipelines)
        }

        showPainted(gpu, ref renderer, ref graph, display, paint, settings, deferred: device)
        Swag.require(renderer.post.bloomPipeline.isValid() and renderer.post.localPipeline.isValid())
        let state = readFloats(gpu, renderer.post.exposure, 0, 4)
        Swag.require(state[1] > 0 and Math.isFinite(state[1]))
        Swag.require(renderer.post.meteredFrames > 0)

        let warm = device.stats()
        settings.bloom.intensity = 0
        settings.autoExposure.enabled = false
        showPainted(gpu, ref renderer, ref graph, display, paint, settings, deferred: device)
        Swag.require(renderer.post.meteredFrames == 0)
        settings.bloom.intensity = 0.5
        settings.autoExposure.enabled = true
        showPainted(gpu, ref renderer, ref graph, display, paint, settings, deferred: device)
        Swag.require(renderer.post.meteredFrames == 1)
        let after = device.stats()
        Swag.require(after.adoptedPipelines == warm.adoptedPipelines and after.blockingCompiles == warm.blockingCompiles and after.awaitedPipelines == warm.awaitedPipelines)
    }
}

// Bloom moves light from a bright square to its surroundings and keeps its energy: the chain's
// upsampled level zero, divided by the level count, keeps the average of the frame, and the
// displayed frame with all of it replaced by the blur keeps the sum of the painted one. The
// corner cases below exercise the same property at the edges.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let display  = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)

    // An 8 by 8 square of 0.8 in the middle of black: a sum of 51.2, an average of 0.0125.
    var settings: RenderSettings
    settings.bloom = {intensity: 1, levels: 4}
    let paint = PaintPass{pipeline: pipeline, constants: {inside: {0.8, 0.8, 0.8, 1}, outside: {0, 0, 0, 1}, rect: {28, 28, 36, 36}}}
    showPainted(gpu, ref renderer, ref graph, display, paint, settings)

    let post = ref renderer.post
    Swag.require(post.levels.count == 4 and post.levels[3].width == 4)
    Swag.require(post.chainTexels == 32 * 32 + 16 * 16 + 8 * 8 + 4 * 4)
    let level        = post.levels[0]
    let texels       = cast(u64, level.width) * level.height
    let summed       = readFloats(gpu, graph.buffer(post.bloomPass.chain), cast(u64, post.bloomOffset) * #sizeof(Vector4), texels * 4)
    var average: f64 = 0
    for index in texels
    {
        average += summed[index * 4] / cast(f64, post.levels.count)
    }

    average /= cast(f64, texels)
    Swag.require(Math.abs(average - 0.0125) < 0.0125 * 0.005)

    // The displayed frame is the blur alone: its sum is the painted one, its center dimmer and
    // its corners lit.
    let image    = expect Prism.readTarget(gpu, display)
    var sum: f64 = 0
    for y in 64
    {
        for x in 64
        {
            sum += srgbValue(image.pixelColor(x, y).r)
        }
    }

    Swag.require(Math.abs(sum - 51.2) < 51.2 * 0.02)
    Swag.require(srgbValue(image.pixelColor(32, 32).r) < 0.8 * 0.5)
    Swag.require(image.pixelColor(20, 20).r > 0)

    // A small intensity keeps most of the frame as it was.
    settings.bloom.intensity = 0.04
    showPainted(gpu, ref renderer, ref graph, display, paint, settings)
    let kept = expect Prism.readTarget(gpu, display)
    Swag.require(Math.abs(cast(s32, kept.pixelColor(32, 32).r) - srgbCode(0.8 * 0.96 + 0.04 * srgbValue(image.pixelColor(32, 32).r))) <= 2)
}

// The tail of a fixed angular light keeps its spread through changes in view height.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    const Levels = 6_u32
    let settings = RenderSettings{bloom: {intensity: 1, levels: Levels}}

    var tails: [5] f64
    for size, index in [540_u32, 720, 1080, 1440, 2160]
    {
        let display = expect gpu.createTarget({width: size, height: size})
        defer gpu.destroyTarget(display)
        var graph: RenderGraph
        defer graph.release(gpu)
        let center = cast(f32, size) * 0.5
        let half   = cast(f32, size) * (6.0_f32 / 1080)
        let paint  = PaintPass{pipeline: pipeline, constants: {inside: {1, 1, 1, 1}, rect: {center - half, center - half, center + half, center + half}}}
        showPainted(gpu, ref renderer, ref graph, display, paint, settings, size)

        let post = ref renderer.post
        let side = post.levels[0].width
        let data = readFloats(gpu, graph.buffer(post.bloomPass.chain), cast(u64, post.bloomOffset) * #sizeof(Vector4), side * side * 4)
        let radius = cast(f64, side) * (50.0_f64 / 1080)
        var total, tail: f64
        for y in side
        {
            let dy = cast(f64, y) + 0.5 - cast(f64, side) / 2
            for x in side
            {
                let dx    = cast(f64, x) + 0.5 - cast(f64, side) / 2
                let value = data[(y * side + x) * 4]
                total += value
                if dx * dx + dy * dy > radius * radius
                {
                    tail += value
                }
            }
        }

        let painted = cast(f64, half * 2) * (half * 2)
        Swag.check(Math.abs(total * 4 / Levels - painted) < painted * 0.005, "the weighted bloom changes the painted energy")
        tails[index] = tail / total
    }

    Swag.check(Math.abs(tails[0] - tails[2]) < tails[2] * 0.12,
               Format.toString("the angular bloom tail at 540p differs from 1080p: % and %", tails[0], tails[2]))
    Swag.check(Math.abs(tails[1] - tails[2]) < tails[2] * 0.20,
               Format.toString("the angular bloom tail at 720p differs from 1080p: % and %", tails[1], tails[2]))
    Swag.check(Math.abs(tails[3] - tails[2]) < tails[2] * 0.20,
               Format.toString("the angular bloom tail at 1440p differs from 1080p: % and %", tails[3], tails[2]))
    Swag.check(Math.abs(tails[4] - tails[2]) < tails[2] * 0.12,
               Format.toString("the angular bloom tail at 2160p differs from 1080p: % and %", tails[4], tails[2]))
}

// Metered exposure weights the half-resolution source into the histogram as
// its shader does on the CPU, then resolves the EV100 that its shader gives there;
// the output pass applies the matching scale. Without adaptation, a second frame of another
// image meters it at once.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    var renderer = expect Renderer.create(gpu, {quality: .Reference})

    // A 65x65 exposure source gives a full tile and clipped centers on both edges.
    const Size = 131
    let display = expect gpu.createTarget({width: Size, height: Size})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)

    var settings: RenderSettings
    settings.autoExposure = {enabled: true, localStrength: 0, adaptationSpeed: 0}

    // Requires the GPU exposure to match the CPU reference on the source the GPU halved.
    func requireMetered(gpu: IDevice, renderer: *Renderer, graph: *const RenderGraph, settings: AutoExposure)->f32
    {
        let source = expect Prism.readTexture(gpu, {graph.texture(renderer.post.sourcePass.source)})
        let push   = countingPush(source.width, source.height)
        var bins, moments: [PostProcess.HistogramBins] u32
        for y in source.height
        {
            for x in source.width
            {
                let texel     = texelAt(source, x, y)
                let luminance = 0.2126 * texel.x + 0.7152 * texel.y + 0.0722 * texel.z
                let sample    = Shading.exposureSample(ref push, [cast(s32, x), cast(s32, y)], luminance)
                bins[sample.bin]    += sample.weight
                moments[sample.bin] += sample.moment
            }
        }

        var metering    = meteringPush(settings, 1)
        metering.extra.y = 1 / cast(f32, push.tables.w)
        let expected = Shading.meteredExposure(ref metering, bins, moments, 0, 0).ev
        let state    = readFloats(gpu, renderer.post.exposure, 0, 4)
        Swag.require(Math.abs(state[0] - expected) < 0.001)
        Swag.require(Math.abs(state[1] - Exposure.fromEv100(expected).scale) < 0.0001)
        return state[1]
    }

    // A uniform frame meters to the EV100 of its luminance.
    let uniform = PaintPass{pipeline: pipeline, constants: {inside: {0.5, 0.5, 0.5, 1}, outside: {0.5, 0.5, 0.5, 1}}}
    showPainted(gpu, ref renderer, ref graph, display, uniform, settings, Size)
    let scale = requireMetered(gpu, ref renderer, ref graph, settings.autoExposure)
    Swag.require(Math.abs(Exposure{scale}.ev100() - Math.log2(4_f32)) < 0.001)
    Swag.require(Math.abs(cast(s32, (expect Prism.readTarget(gpu, display)).pixelColor(10, 10).r) - srgbCode(0.5 * scale)) <= 2)

    // Camera gains change the displayed channels without changing the histogram or the EV.
    settings.autoExposure.colorGain = {0.5, 1, 2}
    showPainted(gpu, ref renderer, ref graph, display, uniform, settings, Size)
    Swag.require(requireMetered(gpu, ref renderer, ref graph, settings.autoExposure) == scale)
    let balanced = (expect Prism.readTarget(gpu, display)).pixelColor(10, 10)
    Swag.require(Math.abs(cast(s32, balanced.r) - srgbCode(0.25 * scale)) <= 2)
    Swag.require(Math.abs(cast(s32, balanced.g) - srgbCode(0.5 * scale)) <= 2)
    Swag.require(Math.abs(cast(s32, balanced.b) - srgbCode(scale)) <= 2)
    settings.autoExposure.saturation = 0
    showPainted(gpu, ref renderer, ref graph, display, uniform, settings, Size)
    let gray = (expect Prism.readTarget(gpu, display)).pixelColor(10, 10)
    Swag.require(gray.r == gray.g and gray.g == gray.b and gray.r > 0)
    settings.autoExposure.saturation = 1
    settings.autoExposure.colorGain = {1, 1, 1}

    // Anchor a metered gray at the pivot of the film response, then exercise
    // a separate shadow grade without changing the meter or the camera.
    settings.autoExposure.filmCurve = {0.88, 0.55, 0.26}
    let pivot = 0.18 / (0.5 * scale)
    settings.autoExposure.colorGain = {pivot, pivot, pivot}
    showPainted(gpu, ref renderer, ref graph, display, uniform, settings, Size)
    let filmGray = (expect Prism.readTarget(gpu, display)).pixelColor(10, 10)
    Swag.require(Math.abs(cast(s32, filmGray.r) - srgbCode(0.18)) <= 2)
    settings.autoExposure.shadowRange = 1
    settings.autoExposure.shadowGain = {0.1, 1, 2}
    settings.autoExposure.saturation = 0.75
    settings.autoExposure.localContrast = {1, 1, 1}
    settings.autoExposure.localStrength = 1
    showPainted(gpu, ref renderer, ref graph, display, uniform, settings, Size)
    let graded = (expect Prism.readTarget(gpu, display)).pixelColor(10, 10)
    Swag.require(graded.r < graded.g and graded.g < graded.b)

    // Paint the same exposed gray directly. The manual path keeps the grade without the meter.
    settings.autoExposure.enabled = false
    let exposed = Vector4{0.5 * scale, 0.5 * scale, 0.5 * scale, 1}
    let fixed = PaintPass{pipeline: pipeline, constants: {inside: exposed, outside: exposed}}
    showPainted(gpu, ref renderer, ref graph, display, fixed, settings, Size)
    let manual = (expect Prism.readTarget(gpu, display)).pixelColor(10, 10)
    Swag.check(Math.abs(cast(s32, manual.r) - graded.r) <= 2 and Math.abs(cast(s32, manual.g) - graded.g) <= 2 and
               Math.abs(cast(s32, manual.b) - graded.b) <= 2, "switching off the meter changed the color grade")
    settings.autoExposure = {enabled: true, localStrength: 0, adaptationSpeed: 0}

    // Half the frame a hundred times brighter: the average of the middle percentiles lies between.
    let split = PaintPass{pipeline: pipeline, constants: {inside: {2, 2, 2, 1}, outside: {0.02, 0.02, 0.02, 1}, rect: {66, 0, Size, Size}}}
    showPainted(gpu, ref renderer, ref graph, display, split, settings, Size)
    let splitScale = requireMetered(gpu, ref renderer, ref graph, settings.autoExposure)
    let ev         = Exposure{splitScale}.ev100()
    Swag.require(ev > Math.log2(0.16_f32) + 1 and ev < Math.log2(16_f32) - 1)
    let shown = expect Prism.readTarget(gpu, display)
    Swag.require(Math.abs(cast(s32, shown.pixelColor(4, 10).r) - srgbCode(0.02 * splitScale)) <= 2)
    Swag.require(Math.abs(cast(s32, shown.pixelColor(128, 128).r) - srgbCode(2 * splitScale)) <= 2)

    // Local exposure lifts the dark half and protects the bright half without changing the
    // global meter shared by the frame.
    settings.autoExposure.localStrength = 0.25
    showPainted(gpu, ref renderer, ref graph, display, split, settings, Size)
    let locallyExposed = expect Prism.readTarget(gpu, display)
    Swag.require(locallyExposed.pixelColor(4, 10).r > shown.pixelColor(4, 10).r)
    Swag.require(locallyExposed.pixelColor(128, 128).r < shown.pixelColor(128, 128).r)
    let localState = readFloats(gpu, renderer.post.exposure, 0, 4)
    Swag.require(Math.abs(localState[1] - splitScale) < 0.0001)

    renderer.post.resetExposure()
    showPainted(gpu, ref renderer, ref graph, display, split, settings, Size)
    let remetered = requireMetered(gpu, ref renderer, ref graph, settings.autoExposure)
    Swag.require(Math.abs(remetered - splitScale) < 0.0001)

    // A two-stop boundary through a coarse grid cell must not draw a fringe on either flat field.
    let edge = PaintPass{pipeline: pipeline, constants: {inside: {0.64, 0.64, 0.64, 1}, outside: {0.16, 0.16, 0.16, 1}, rect: {65, 0, Size, Size}}}
    settings.autoExposure.localStrength = 0.5
    showPainted(gpu, ref renderer, ref graph, display, edge, settings, Size)
    let edgeImage = expect Prism.readTarget(gpu, display)

    func meanColumn(image: *const Pixel.Image, x: s32)->f32
    {
        var total: f32
        for y in 48_s32 until 80
        {
            total += image.pixelColor(x, y).r
        }

        return total / 32
    }

    let darkFringe   = Math.abs(meanColumn(ref edgeImage, 64) - meanColumn(ref edgeImage, 20))
    let brightFringe = Math.abs(meanColumn(ref edgeImage, 65) - meanColumn(ref edgeImage, 111))
    Swag.check(darkFringe < 0.75 and brightFringe < 0.75,
               Format.toString("the local exposure fringe spans % display levels in shade and % on the lit side", darkFringe, brightFringe))
}

// Read every histogram bin before the exposure resolve. An odd source gives clipped tiles
// with both a uniform black source and a source that places positive weight in every bin.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device

    for allBlack in [true, false]
    {
        const Width  = 35_u32
        const Height = 21_u32
        var post: PostProcess
        defer post.release(gpu)
        expect post.prepareFrame(gpu, Width, Height, {autoExposure: {enabled: true}})
        var texels:   [Width * Height] Vector4
        var expected: [PostProcess.HistogramBins * 2] u32
        let counting = countingPush(Width, Height)
        for y in Height
        {
            for x in Width
            {
                let index     = y * Width + x
                let bin       = allBlack or x < Width / 2 ? 0 : index % PostProcess.HistogramBins
                let stop      = PostProcess.MinLog2 + (cast(f32, bin) - 0.5) * PostProcess.RangeLog2 / cast(f32, PostProcess.HistogramBins - 1)
                let luminance = bin == 0 ? 0 : Math.pow(2_f32, stop)
                texels[index] = {luminance, luminance, luminance, 1}
                let sample = Shading.exposureSample(ref counting, [cast(s32, x), cast(s32, y)], luminance)
                expected[bin]                            += sample.weight
                expected[PostProcess.HistogramBins + bin] += sample.moment
            }
        }

        let pixels = Swag.makeSlice(cast([*] const u8, ref texels[0]), #sizeof(texels))
        let source = expect gpu.createTexture({width: Width, height: Height, format: .Rgba32Float, mipmaps: false}, pixels)
        defer gpu.destroyTexture(source)
        let sourceEntry = expect gpu.createTextureDescriptor(source)
        defer gpu.destroyDescriptor(sourceEntry)

        var constants    = counting
        constants.tables = [post.histogramEntry.index, sourceEntry.index, post.samplerEntry.index, counting.tables.w]
        var commands: CommandList
        commands.barrier(Barrier.ofBuffer(post.histogram, .AnyRead, .ShaderWrite))
        commands.setPipeline(post.histogramPipeline)
        commands.setPushConstants(constants)
        commands.dispatch((Width + 15) / 16, (Height + 15) / 16)
        commands.barrier(Barrier.ofBuffer(post.histogram, .ShaderWrite, .AnyRead))
        let lists: [1] *const CommandList = [ref commands]
        expect gpu.wait(expect gpu.submit(SubmitDesc{lists: lists}))

        let raw = readFloats(gpu, post.histogram, 0, PostProcess.HistogramWords)
        let actual = cast([*] const u32, raw.toSlice().buffer)
        for bin in PostProcess.HistogramBins
        {
            var count, moment: u32
            for stripe in PostProcess.HistogramStripes
            {
                let first = stripe * PostProcess.HistogramBins * 2 + bin
                count  += actual[first]
                moment += actual[first + PostProcess.HistogramBins]
            }

            Swag.require((expected[bin] > 0) == (not allBlack or bin == 0))
            Swag.require(count == expected[bin])
            Swag.require(Math.abs(cast(s64, moment) - cast(s64, expected[PostProcess.HistogramBins + bin])) <= 1)
        }
    }
}

// A constant HDR frame stays constant through odd levels, partial workgroups
// and clamped edges, including when a single coarsest texel lights the frame.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    let display      = expect gpu.createTarget({width: 67, height: 67})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    let pipeline = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)

    var settings: RenderSettings
    settings.bloom = {intensity: 1, levels: 6}

    // A flat field must also survive sharpening at radiances above 1000.
    settings.resolution.sharpness = 1
    let paint = PaintPass{pipeline: pipeline, constants: {outside: {4096, 0.25, 0.5, 1}}}
    showPainted(gpu, ref renderer, ref graph, display, paint, settings, 67)

    let post = ref renderer.post
    Swag.require(post.levels.count == 6 and post.levels.back().width == 1)
    let summed = readFloats(gpu, graph.buffer(post.bloomPass.chain), cast(u64, post.bloomOffset) * #sizeof(Vector4), 33 * 33 * 4)

    // The half-resolution source rounds to 16-bit floats, up to one step below the painted level.
    const Rounding = 1.0_f32 / 2048
    for i in 33 * 33
    {
        Swag.require(Math.abs(summed[i * 4] / 4096 - 6) < 6 * Rounding)
        Swag.require(Math.abs(summed[i * 4 + 1] - 1.5) < 1.5 * Rounding)
        Swag.require(Math.abs(summed[i * 4 + 2] - 3) < 3 * Rounding)
    }
}

// A unit impulse has the same energy at every corner and in the middle.
// Read each accumulated level before tone mapping, including odd reductions.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    let pipeline     = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    var settings: RenderSettings
    settings.bloom = {intensity: 1, levels: 6}
    let sizes: [3] u32 = [18, 32, 67]
    for size in sizes
    {
        let display = expect gpu.createTarget({width: size, height: size})
        defer gpu.destroyTarget(display)
        var graph: RenderGraph
        defer graph.release(gpu)
        for corner in 5
        {
            let x     = cast(f32, corner == 4 ? size / 2 : (corner & 1 ? size - 1 : 0))
            let y     = cast(f32, corner == 4 ? size / 2 : (corner & 2 ? size - 1 : 0))
            let paint = PaintPass{pipeline: pipeline, constants: {inside: {1, 1, 1, 1}, rect: {x, y, x + 1, y + 1}}}
            showPainted(gpu, ref renderer, ref graph, display, paint, settings, size)

            let post = ref renderer.post
            let data = readFloats(gpu, graph.buffer(post.bloomPass.chain), 0, post.chainTexels * 4)
            for level, i in post.levels
            {
                let first    = i == 0 ? post.bloomOffset : level.offset
                let count    = level.width * level.height
                var sum: f64 = 0
                for j in count
                {
                    sum += data[(first + j) * 4]
                }

                let energy = sum * cast(f64, size * size) / cast(f64, count) / cast(f64, post.levels.count - i)
                Swag.require(Math.abs(energy - 1) < 0.005)
            }
        }
    }
}

// Repeated reads of the complete chain catch dependencies between partial
// workgroups that a comparison of the last, coarsest level cannot see.
#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = openTestDevice()
    defer closeTestDevice(device)
    let gpu: IDevice = device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    let pipeline     = paintPipeline(gpu)
    defer gpu.destroyPipeline(pipeline)
    let display = expect gpu.createTarget({width: 903, height: 903})
    defer gpu.destroyTarget(display)
    var graph: RenderGraph
    defer graph.release(gpu)
    var settings: RenderSettings
    settings.bloom = {intensity: 1, levels: 6}
    let paint = PaintPass{pipeline: pipeline, constants: {inside: {4096, 0.125, 3.5, 1}, outside: {0.003, 0.25, 0.5, 1}, rect: {881, 879, 903, 903}}}
    var first: Array!{f32}
    for iteration in 3
    {
        showPainted(gpu, ref renderer, ref graph, display, paint, settings, 903)
        let post = ref renderer.post
        let data = readFloats(gpu, graph.buffer(post.bloomPass.chain), 0, post.chainTexels * 4)
        if iteration == 0
        {
            first.add(data.toSlice())
            continue
        }

        for value, i in data
        {
            Swag.require(value == first[i], "repeated bloom dispatches must produce identical raw levels")
        }
    }
}
