#global internal

using Core, Core.Math, Swag

func packPair(a, b: f32)->u32
    => cast(u32, CpuTexel.floatToHalf(Math.clamp(a, 0, 65504))) |
(cast(u32, CpuTexel.floatToHalf(Math.clamp(b, 0, 65504))) << 16)

// One level of the bloom chain: its size and its first texel in the chain buffer.
struct BloomLevel
{
    width:  u32
    height: u32
    offset: u32     // First texel in the chain buffer; `PostProcess.SourceTexture` for the source texture.
}

// Post-processing of the linear scene color before the output pass: bloom and metered exposure.
//
// A graphics pass halves the resolved scene color into a transient texture, the post
// source, with the 13-tap filter of Jimenez 2014. Bloom runs the rest of his chain as compute
// dispatches over one storage buffer: downsamples to `BloomSettings.levels` levels, then
// upsamples from the coarsest, each adding the tent-filtered coarser result to its own level, so
// the upsampled level zero holds the sum of every level blurred to its own width. The output
// pass divides it by the level count, which keeps the energy of the frame, and mixes it in.
// Exposure metering counts the post source into a center and highlight-weighted 64-bin
// log-luminance histogram, then one workgroup turns it into the exposure of the frame, kept in a
// small buffer that the output pass reads and the next frame adapts from; the GPU never waits for
// the CPU, nor the CPU for it.
//
// Levels live in buffers, not storage images, because the device contract has no storage
// textures yet; filters read texels and interpolate themselves.
struct PostProcess
{
    sourcePipeline:    PipelineHandle     // Halves the scene color into `source`.
    bloomPipeline:     PipelineHandle
    histogramPipeline: PipelineHandle
    localPipeline:     PipelineHandle
    resolvePipeline:   PipelineHandle
    sampler:           SamplerHandle     // Linear sampler for the bloom boxes. Metering uses texelFetch.
    samplerEntry:      Descriptor
    chainTexels:       u64     // Texels in the transient bloom chain.
    levels:            Array!{BloomLevel}
    bloomOffset:       u32     // First texel of the final result.
    histogram:         BufferHandle     // 64 bin counts, cleared by the resolve.
    histogramEntry:    Descriptor
    exposure:          BufferHandle     // EV100, exposure scale and the global log-luminance average.
    exposureEntry:     Descriptor
    meteredFrames:     u32     // Metering updates since the scene last changed; the first one takes the meter at once.
    clock:             Time.Stopwatch     // Time since the previous metered frame.
    fixedFrame:        f32     // Seconds every frame lasts in place of the clock's, or zero.

    // Recorders of the current frame's passes.
    sourcePass:   PostSourcePass
    bloomPass:    BloomPass
    exposurePass: ExposurePass
    localPass:    LocalExposurePass
}

impl PostProcess
{
    const SourceShader     = #run shaderText(#include("shaders/postsource.frag"))
    const SourceSwag       = #run swagShader("halveScene", "postsource.swg", #include("shaders/postsource.swg"))
    const FullScreenShader = #run shaderText(#include("../shaders/fullscreen.vert"))

    // The compute shaders, in both languages.
    const BloomShaders = ShaderSources{
        glslCompute: #run shaderText(#include("shaders/bloom.comp")),
        swagCompute: #run swagShader("spreadBloom", "bloom.swg", #include("shaders/bloom.swg")),
        name: "bloom.comp"}
    const HistogramShaders = ShaderSources{
        glslCompute: #run shaderText(#include("shaders/exposure.histogram.comp")),
        swagCompute: #run swagShader("countExposure", "exposure.histogram.swg", #include("shaders/exposure.histogram.swg")),
        name: "exposure.histogram.comp"}
    const LocalShaders = ShaderSources{
        glslCompute: #run shaderText(#include("shaders/exposure.local.comp")),
        swagCompute: #run swagShader("mapLocalExposure", "exposure.local.swg", #include("shaders/exposure.local.swg")),
        name: "exposure.local.comp"}
    const ResolveShaders = ShaderSources{
        glslCompute: #run shaderText(#include("shaders/exposure.resolve.comp")),
        swagCompute: #run swagShader("resolveExposure", "exposure.resolve.swg", #include("shaders/exposure.resolve.swg")),
        name: "exposure.resolve.comp"}

    // Level offset that names the source texture instead of a level of the chain.
    const SourceTexture = 0xFFFFFFFF_u32

    // Bins of the exposure histogram, the first for black.
    const HistogramBins = 64_u32

    // Metered range of exposed luminance, in stops: 2^-16 to 2^16.
    const MinLog2               = -16.0_f32
    const RangeLog2             = 32.0_f32
    const HistogramWeightBase   = 16.0_f32
    const HistogramWeightAccent = 8.0_f32
    const LocalMapStep          = 8_u32

    // Reports whether `device` runs the passes: compute and storage buffers.
    func isSupported(device: IDevice)->bool
    {
        let features = device.features()
        return features.compute and features.storageBuffers
    }

    // Reports whether `create` made the passes.
    mtd const isCreated()->bool => .sourcePipeline.isValid()

    // Returns the description of the pass that halves the scene color into the source.
    func sourceDesc()->PipelineDesc
    {
        return {shaders: {FullScreenShader, SourceShader, swagVertex: CoverScreenSwag, swagFragment: SourceSwag, name: "postsource.frag"},
                cullMode: .None,
                depthTest: false,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.PostSourcePush))}
    }

    // Starts building the pipelines of the passes on the shared task pool of `device`.
    internal func preparePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        device.preparePipeline(sourceDesc())
        for shaders in [BloomShaders, HistogramShaders, LocalShaders, ResolveShaders]
        {
            device.prepareComputePipeline({shaders: shaders})
        }
    }

    // Compiles the pipelines and creates the metering buffers on `device`.
    func create(device: IDevice)->PostProcess fail
    {
        var result: #returntype
        defer #fail result.release(device)

        result.sourcePipeline = try device.createPipeline(sourceDesc())
        result.bloomPipeline  = try device.createComputePipeline({shaders: BloomShaders,
                                                                  pushConstantBytes: cast(u32, #sizeof(Shading.BloomPush))})
        result.histogramPipeline = try device.createComputePipeline({shaders: HistogramShaders,
                                                                     pushConstantBytes: cast(u32, #sizeof(Shading.HistogramPush))})
        result.localPipeline = try device.createComputePipeline({shaders: LocalShaders,
                                                                 pushConstantBytes: cast(u32, #sizeof(Shading.LocalExposurePush))})
        result.resolvePipeline = try device.createComputePipeline({shaders: ResolveShaders,
                                                                   pushConstantBytes: cast(u32, #sizeof(Shading.ExposurePush))})

        result.sampler      = try device.createSampler({magFilter: .Linear, minFilter: .Linear, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge})
        result.samplerEntry = try device.createSamplerDescriptor(result.sampler)

        var bins: [HistogramBins] u32
        result.histogram      = try device.createBuffer(BufferDesc{size: #sizeof(bins), usage: .Storage | .CopySource}, Swag.makeSlice(cast([*] const u8, ref bins[0]), #sizeof(bins)))
        result.histogramEntry = try device.createBufferDescriptor(result.histogram, 0, 0)

        let state = Vector4{0, 1, 0, 0}
        result.exposure      = try device.createBuffer(BufferDesc{size: #sizeof(Vector4), usage: .Storage | .CopySource}, Swag.makeSlice(cast([*] const u8, ref state), #sizeof(Vector4)))
        result.exposureEntry = try device.createBufferDescriptor(result.exposure, 0, 0)
        return result
    }

    // Releases what `create` made.
    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.samplerEntry)
        device.destroyDescriptor(.histogramEntry)
        device.destroyDescriptor(.exposureEntry)
        device.destroySampler(.sampler)
        device.destroyBuffer(.histogram)
        device.destroyBuffer(.exposure)
        device.destroyPipeline(.sourcePipeline)
        device.destroyPipeline(.bloomPipeline)
        device.destroyPipeline(.histogramPipeline)
        device.destroyPipeline(.localPipeline)
        device.destroyPipeline(.resolvePipeline)
        .samplerEntry      = {}
        .histogramEntry    = {}
        .exposureEntry     = {}
        .sampler           = {}
        .histogram         = {}
        .exposure          = {}
        .sourcePipeline    = {}
        .bloomPipeline     = {}
        .histogramPipeline = {}
        .localPipeline     = {}
        .resolvePipeline   = {}
    }

    // Returns the bloom levels of a scene color of `width` by `height`, at most `wanted`: level
    // zero at half resolution, each next one halved, none smaller than one texel. The first
    // texel of each level from one counts from the start of the chain buffer.
    func bloomLevels(width, height, wanted: u32, levels: *Array!{BloomLevel})
        where ends levels
    {
        levels.clear()
        var level = BloomLevel{Math.max(width / 2, 1), Math.max(height / 2, 1), SourceTexture}
        levels.add(level)
        var texels = 0_u32
        while levels.count < wanted and level.width > 1 and level.height > 1
        {
            level  = {level.width / 2, level.height / 2, texels}
            texels += level.width * level.height
            levels.add(level)
        }
    }

    // Sizes the bloom chain for a scene color of `width` by `height`.
    mtd prepare(width, height: u32, bloom: BloomSettings)
        where ends .levels
    {
        bloomLevels(width, height, bloom.intensity > 0 ? bloom.levels : 1, ref .levels)
        .bloomOffset = 0
        .chainTexels = 0
        if .levels.count > 1
        {
            let last = .levels.back()
            .bloomOffset = last.offset + last.width * last.height
            .chainTexels = .bloomOffset + cast(u64, .levels[0].width) * .levels[0].height
        }
    }

    // Declares the passes `settings` asks for between the passes that draw `sceneColor` and the
    // output pass, fills what `output` reads of them, and adds their recorders to `recorders`.
    //
    // `manualScale` is the exposure the forward pass applied.
    mtd declare(graph: *RenderGraph, sceneColor: GraphResource, settings: RenderSettings, output: *ToneMapPass, recorders: *Array!{IRenderPass})
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let auto     = settings.autoExposure
        let bloom    = settings.bloom.intensity > 0 and .levels.count > 1
        let metering = auto.enabled
        if auto.enabled
        {
            output.constants.shadowRange = auto.shadowRange
            let gain  = auto.colorGain
            let power = auto.colorPower
            let dark  = auto.shadowGain
            let curve = auto.shadowPower
            let film  = auto.filmCurve
            output.constants.grade = [packPair(gain.x, power.x), packPair(gain.y, power.y), packPair(gain.z, power.z),
                                      packPair(dark.x, curve.x), packPair(dark.y, curve.y), packPair(dark.z, curve.z),
                                      packPair(film.x, film.y), packPair(film.z, auto.localContrast.z)]
            output.exposure = graph.importBuffer("exposure", .exposure)
            output.constants.exposure = .exposureEntry.index
        }
        else
        {
            .resetExposure()
        }

        if not bloom and not metering
        {
            return
        }

        let level  = .levels[0]
        let source = graph.createTexture("post source", {width: level.width, height: level.height,
                                                         format: .Rgba16Float, mipmaps: false, renderable: true})
        .sourcePass = {pipeline: .sourcePipeline, sceneColor: sceneColor, source: source, sampler: .samplerEntry.index}
        let halved = graph.addPass("post source")
        graph.read(halved, sceneColor)
        graph.write(halved, source)
        recorders.add(ref .sourcePass)

        if bloom
        {
            let chain = graph.createBuffer("bloom chain", {size: .chainTexels * #sizeof(Vector4), usage: .Storage | .CopySource})
            .bloomPass = {pipeline: .bloomPipeline,
                          chain: chain,
                          source: source,
                          sampler: .samplerEntry,
                          levels: .levels.toSlice(),
                          bloomOffset: .bloomOffset}
            let blurred = graph.addPass("bloom", .Compute)
            graph.read(blurred, source)
            graph.write(blurred, chain)
            recorders.add(ref .bloomPass)

            output.bloom = chain
            output.constants.bloomLevels = cast(s32, .levels.count)
            output.constants.bloomTexel  = .bloomOffset
            output.constants.post        = [settings.bloom.intensity, cast(f32, .levels[0].width), cast(f32, .levels[0].height), 0]
        }

        if metering
        {
            output.constants.post.w = auto.saturation - 1
            let histogram = graph.importBuffer("exposure histogram", .histogram)
            .exposurePass = {histogramPipeline: .histogramPipeline, resolvePipeline: .resolvePipeline, histogram: histogram, source: source}
            .exposurePass.counting.tables = [.histogramEntry.index, 0, .samplerEntry.index, 0]
            .exposurePass.counting.size   = [cast(s32, level.width), cast(s32, level.height), 0, 0]
            .exposurePass.counting.range  = [MinLog2, RangeLog2, HistogramWeightBase, HistogramWeightAccent]
            .exposurePass.resolving       = .exposureConstants(settings)
            let metered = graph.addPass("exposure", .Compute)
            graph.read(metered, source)
            graph.write(metered, histogram)
            graph.write(metered, output.exposure)
            recorders.add(ref .exposurePass)

            if auto.localStrength > 0
            {
                let width  = (level.width + LocalMapStep - 1) / LocalMapStep
                let height = (level.height + LocalMapStep - 1) / LocalMapStep
                let local  = graph.createBuffer("local exposure", {size: cast(u64, width) * height * #sizeof(Vector4), usage: .Storage})
                .localPass = {pipeline: .localPipeline,
                              source: source,
                              local: local,
                              sampler: .samplerEntry,
                              sizes: [cast(s32, level.width), cast(s32, level.height), cast(s32, width), cast(s32, height)],
                              parameters: [cast(f32, LocalMapStep), 2, 0, 0]}
                let mapped = graph.addPass("local exposure", .Compute)
                graph.read(mapped, source)
                graph.write(mapped, local)
                recorders.add(ref .localPass)

                output.localExposure          = local
                output.constants.localGrid    = [cast(s32, width), cast(s32, height)]
                output.constants.sourceWidth  = cast(f32, level.width)
                output.constants.sourceHeight = cast(f32, level.height)
                output.constants.spacing      = cast(f32, LocalMapStep)
                output.constants.contrast     = auto.localContrast.z > 0 ?
                                                packPair(auto.localContrast.x, auto.localContrast.y) : packPair(Math.clamp(auto.localStrength, 0, 1), 0)
            }
        }
    }

    // Returns the share of a change of exposure applied after `seconds` at a rate of `speed` per
    // second: the exposure approaches its target exponentially, which does not depend on how the
    // time is split into frames. A speed of zero or less applies the whole change.
    func adaptation(seconds, speed: f32)->f32
    {
        if speed <= 0
        {
            return 1
        }

        return 1 - Math.exp(-seconds * speed)
    }

    // Returns the EV100 that `bins`, a histogram of exposed luminance as
    // `shaders/exposure.histogram.comp` counts it, meters under `settings`, before adaptation,
    // or `current` for a black frame. The reference of `shaders/exposure.resolve.comp`.
    func meterEv100(bins: [..] const u32, settings: AutoExposure, manualScale, current: f32)->f32
    {
        Swag.assert(bins.count == HistogramBins, "the histogram has 64 bins")
        var total = 0.0_f32
        for index in 1 until bins.count
        {
            total += cast(f32, bins[index])
        }

        if total <= 0
        {
            return current
        }

        let low  = total * settings.lowPercentile
        let high = total * settings.highPercentile
        var seen, sumWeight, sumLog: f32
        for index in 1 until bins.count
        {
            let count  = cast(f32, bins[index])
            let weight = Math.clamp(seen + count, low, high) - Math.clamp(seen, low, high)
            sumWeight += weight
            sumLog    += weight * (MinLog2 + (cast(f32, index) - 0.5) / 63 * RangeLog2)
            seen      += count
        }

        let average = sumWeight > 0 ? sumLog / sumWeight : MinLog2
        return Math.clamp(average - Math.log2(manualScale) + 3, settings.minEv100, settings.maxEv100) - settings.compensation
    }

    // Returns the bin `shaders/exposure.histogram.comp` counts a texel of exposed `luminance` in.
    func histogramBin(luminance: f32)->u32
    {
        if luminance <= 0
        {
            return 0
        }

        let t = Math.clamp((Math.log2(luminance) - MinLog2) / RangeLog2, 0, 1)
        return Math.min(cast(u32, t * 63), 62) + 1
    }

    // Returns the fixed-point weight of a source texel: the center and highlights each add up to
    // half a base sample, so the histogram keeps useful integer precision without float atomics.
    func histogramWeight(x, y, width, height: u32, luminance: f32)->u32
    {
        let centeredX     = (cast(f32, x) + 0.5) / cast(f32, width) * 2 - 1
        let centeredY     = (cast(f32, y) + 0.5) / cast(f32, height) * 2 - 1
        let radialSquared = (centeredX * centeredX + centeredY * centeredY) * 0.5
        let centerT       = Math.clamp((radialSquared - 0.0225) / 0.70, 0, 1)
        let center        = 1 - centerT * centerT * (3 - 2 * centerT)

        var highlight = 0.0_f32
        if luminance > 0
        {
            let logLuminance   = Math.log2(luminance)
            let highlightStart = Math.log2(0.18_f32)
            let highlightRange = Math.log2(4.0_f32) - highlightStart
            let highlightT     = Math.clamp((logLuminance - highlightStart) / highlightRange, 0, 1)
            highlight = highlightT * highlightT * (3 - 2 * highlightT)
        }

        let centerWeight    = cast(u32, center * HistogramWeightAccent + 0.5)
        let highlightWeight = cast(u32, highlight * HistogramWeightAccent + 0.5)
        return cast(u32, HistogramWeightBase) + centerWeight + highlightWeight
    }
}

private impl PostProcess
{
    internal mtd resetExposure()
    {
        .meteredFrames = 0
        .clock.reset()
    }

    // Returns the constants of the exposure resolve of this frame, and restarts its clock.
    mtd exposureConstants(settings: RenderSettings)->Shading.ExposurePush
    {
        var seconds = cast(f32, .clock.elapsedMicroseconds()) / 1_000_000
        if .fixedFrame > 0 and .clock.isRunning()
        {
            seconds = .fixedFrame
        }

        .clock.restart()
        let auto = settings.autoExposure

        var result: #returntype
        result.tables  = [.histogramEntry.index, .exposureEntry.index, .meteredFrames == 0 ? 1 : 0, 0]
        result.range   = [MinLog2, RangeLog2, settings.exposure.scale, auto.compensation]
        result.limits  = [auto.minEv100, auto.maxEv100, adaptation(seconds, auto.adaptationSpeed), auto.lowPercentile]
        result.extra   = [auto.highPercentile, 0, 0, 0]
        .meteredFrames = Math.min(.meteredFrames, Swag.U32.Max - 1) + 1
        return result
    }
}

// Halves the resolved scene color into the post source.
struct PostSourcePass
{
    pipeline:   PipelineHandle
    sceneColor: GraphResource
    source:     GraphResource
    sampler:    u32     // Linear clamped sampler the scene color is read with, in the sampler table.
}

impl IRenderPass for PostSourcePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginTexturePass({graph.texture(.source)}, {})
        commands.setPipeline(.pipeline)
        let color = ColorSource.of(graph, .sceneColor, .sampler)
        commands.setPushConstants(Shading.PostSourcePush{color.texture, color.sampler})
        commands.draw(3)
        commands.endPass()
    }
}

// Runs the downsamples, then the upsamples, of the bloom chain.
struct BloomPass
{
    pipeline:    PipelineHandle
    chain:       GraphResource
    source:      GraphResource
    sampler:     Descriptor
    levels:      [..] const BloomLevel = []
    bloomOffset: u32
}

impl IRenderPass for BloomPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let chain = graph.buffer(.chain)
        let last  = .levels.count - 1

        func step(commands: *CommandList, chain: BufferHandle, constants: Shading.BloomPush, written: BloomLevel, more: bool)
        {
            commands.setPushConstants(constants)
            commands.dispatch((written.width + 7) / 8, (written.height + 7) / 8)

            // The graph supplies the final transition to the output pass.
            if not more
            {
                return
            }

            var barrier = Barrier.ofBuffer(chain, .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }

        var constants: Shading.BloomPush
        constants.tables = [graph.bufferDescriptor(.chain).index, graph.textureDescriptor(.source).index, .sampler.index, 0]
        commands.setPipeline(.pipeline)
        for index in 1 to last
        {
            let read    = .levels[index - 1]
            let written = .levels[index]
            constants.sizes   = [cast(s32, read.width), cast(s32, read.height), cast(s32, written.width), cast(s32, written.height)]
            constants.offsets = [read.offset, written.offset, 0, 0]
            step(commands, chain, constants, written, true)
        }

        // The coarsest level is its own upsampled result; each finer one adds the coarser one.
        constants.tables[3] = 1
        for index in reversed(last)
        {
            let coarser     = .levels[index + 1]
            let written     = .levels[index]
            let destination = index == 0 ? .bloomOffset : written.offset
            constants.sizes   = [cast(s32, coarser.width), cast(s32, coarser.height), cast(s32, written.width), cast(s32, written.height)]
            constants.offsets = [coarser.offset, destination, written.offset, 0]
            step(commands, chain, constants, written, index != 0)
        }
    }
}

// Counts the post source into the histogram, then resolves the exposure of the frame.
struct ExposurePass
{
    histogramPipeline: PipelineHandle
    resolvePipeline:   PipelineHandle
    histogram:         GraphResource
    source:            GraphResource
    counting:          Shading.HistogramPush
    resolving:         Shading.ExposurePush
}

impl IRenderPass for ExposurePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.setPipeline(.histogramPipeline)
        var counting = .counting
        counting.tables[1] = graph.textureDescriptor(.source).index
        commands.setPushConstants(counting)
        commands.dispatch(cast(u32, .counting.size[0] + 15) / 16, cast(u32, .counting.size[1] + 15) / 16)

        var barrier = Barrier.ofBuffer(graph.buffer(.histogram), .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)

        commands.setPipeline(.resolvePipeline)
        commands.setPushConstants(.resolving)
        commands.dispatch(1)
    }
}

// Builds a low-resolution bilateral log-luminance map for local exposure compensation.
struct LocalExposurePass
{
    pipeline:   PipelineHandle
    source:     GraphResource
    local:      GraphResource
    sampler:    Descriptor
    sizes:      Shading.S32x4
    parameters: Shading.F32x4
}

impl IRenderPass for LocalExposurePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants: Shading.LocalExposurePush
        constants.tables     = [graph.bufferDescriptor(.local).index, graph.textureDescriptor(.source).index, .sampler.index, 0]
        constants.sizes      = .sizes
        constants.parameters = .parameters

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((cast(u32, .sizes[2]) + 7) / 8, (cast(u32, .sizes[3]) + 7) / 8)
    }
}
