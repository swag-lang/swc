#global internal

using Core, Core.Math

// Push constants of `shaders/bloom.comp`.
struct BloomConstants
{
    tables:  [4] u32     // Chain buffer, source texture and sampler entries, then 0 to downsample or 1 to upsample.
    sizes:   [4] s32     // Width and height of the level read, then of the level written.
    offsets: [4] u32     // First texel of the level read, of the level written, and of the level added.
}

// Push constants of `shaders/exposure.histogram.comp`.
struct HistogramConstants
{
    tables: [4] u32     // Histogram buffer, source texture and sampler entries.
    size:   [4] s32     // Width and height of the source.
    range:  Vector4     // Lowest log2 luminance, range in stops, base weight and center/highlight weight.
}

// Push constants of `shaders/exposure.local.comp`.
struct LocalExposureConstants
{
    tables:     [4] u32     // Local exposure buffer, source texture and sampler entries.
    sizes:      [4] s32     // Source size, then local map size.
    parameters: Vector4     // Local map spacing in source pixels, then bilateral range strength.
}

// Push constants of `shaders/exposure.resolve.comp`.
struct ExposureConstants
{
    tables: [4] u32     // Histogram and state buffer entries, then 1 to take the metered value at once.
    range:  Vector4     // Lowest log2 luminance, width of the range, manual exposure scale, compensation.
    limits: Vector4     // Lowest and highest EV100, share of the change applied this frame, low percentile.
    extra:  Vector4     // High percentile.
}

// One level of the bloom chain: its size and its first texel in the chain buffer.
struct BloomLevel
{
    width:  u32
    height: u32
    offset: u32     // First texel in the chain buffer; `PostProcess.SourceTexture` for the source texture.
}

// Post-processing of the linear scene color before the output pass: bloom and metered exposure.
//
// A graphics pass halves the resolved scene color into a renderer-owned texture, the post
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
    sourcePipeline:     PipelineHandle     // Halves the scene color into `source`.
    bloomPipeline:      PipelineHandle
    histogramPipeline:  PipelineHandle
    localPipeline:      PipelineHandle
    resolvePipeline:    PipelineHandle
    sampler:            SamplerHandle     // Nearest sampler the compute shaders fetch through.
    samplerEntry:       Descriptor
    source:             TextureHandle     // Half-resolution scene color.
    sourceEntry:        Descriptor
    chain:              BufferHandle     // Downsampled levels from 1, then upsampled levels from 0.
    chainEntry:         Descriptor
    chainTexels:        u64     // Texels `chain` holds.
    levels:             Array!{BloomLevel}
    upsampled:          Array!{u32}      // First texel of each upsampled level, from 0 to the one before the last.
    histogram:          BufferHandle     // 64 bin counts, cleared by the resolve.
    histogramEntry:     Descriptor
    exposure:           BufferHandle     // EV100, exposure scale and the global log-luminance average.
    exposureEntry:      Descriptor
    localExposure:      BufferHandle     // Edge-preserving local log luminance.
    localExposureEntry: Descriptor
    localSourceWidth:   u32
    localSourceHeight:  u32
    localWidth:         u32
    localHeight:        u32
    meteredFrames:      u32      // Metering updates since the scene last changed.
    clock:              Time.Stopwatch     // Time since the previous metered frame.

    // Recorders of the current frame's passes.
    sourcePass:   PostSourcePass
    bloomPass:    BloomPass
    exposurePass: ExposurePass
    localPass:    LocalExposurePass
}

impl PostProcess
{
    const SourceShader     = #include("shaders/postsource.frag")
    const BloomShader      = #include("shaders/bloom.comp")
    const HistogramShader  = #include("shaders/exposure.histogram.comp")
    const LocalShader      = #include("shaders/exposure.local.comp")
    const ResolveShader    = #include("shaders/exposure.resolve.comp")
    const FullScreenShader = #include("shaders/fullscreen.vert")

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

    // Compiles the pipelines and creates the metering buffers on `device`.
    func create(device: IDevice)->PostProcess fail
    {
        var result: #returntype
        defer #fail result.release(device)

        let samplers: [1] string = ["sceneColor"]
        result.sourcePipeline = try device.createPipeline({shaders: {cast(string, FullScreenShader), cast(string, SourceShader)},
                                                           samplers: samplers,
                                                           cullMode: .None,
                                                           depthTest: false,
                                                           attachments: {color: .Rgba16Float, samples: 1}})
        result.bloomPipeline = try device.createComputePipeline({shaders: {glslCompute: cast(string, BloomShader)},
                                                                 pushConstantBytes: cast(u32, #sizeof(BloomConstants))})
        result.histogramPipeline = try device.createComputePipeline({shaders: {glslCompute: cast(string, HistogramShader)},
                                                                     pushConstantBytes: cast(u32, #sizeof(HistogramConstants))})
        result.localPipeline = try device.createComputePipeline({shaders: {glslCompute: cast(string, LocalShader)},
                                                                 pushConstantBytes: cast(u32, #sizeof(LocalExposureConstants))})
        result.resolvePipeline = try device.createComputePipeline({shaders: {glslCompute: cast(string, ResolveShader)},
                                                                   pushConstantBytes: cast(u32, #sizeof(ExposureConstants))})

        result.sampler      = try device.createSampler({magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge})
        result.samplerEntry = try device.createSamplerDescriptor(result.sampler)

        var bins: [HistogramBins] u32
        result.histogram      = try device.createBuffer(BufferDesc{size: #sizeof(bins), usage: .Storage | .CopySource}, Swag.makeSlice(cast([*] const u8, ref bins[0]), #sizeof(bins)))
        result.histogramEntry = try device.createBufferDescriptor(result.histogram, 0, 0)

        let state = Vector4{0, 1, 0, 0}
        result.exposure      = try device.createBuffer(BufferDesc{size: #sizeof(Vector4), usage: .Storage | .CopySource}, Swag.makeSlice(cast([*] const u8, ref state), #sizeof(Vector4)))
        result.exposureEntry = try device.createBufferDescriptor(result.exposure, 0, 0)
        return result
    }

    // Releases what `create` and `prepare` made.
    mtd release(device: IDevice)
    {
        .releaseFrameSize(device)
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

    // Makes the post source, and the bloom chain when `bloom` asks for one, match a scene color
    // of `width` by `height`.
    mtd prepare(device: IDevice, width, height: u32, bloom: BloomSettings, autoExposure: AutoExposure) fail
    {
        let sourceWidth  = Math.max(width / 2, 1)
        let sourceHeight = Math.max(height / 2, 1)
        if not .source.isValid() or
           .levels.isEmpty() or
           .levels[0].width != sourceWidth or
           .levels[0].height != sourceHeight
        {
            .releaseFrameSize(device)
            .source      = try device.createTexture({width: sourceWidth, height: sourceHeight, format: .Rgba16Float, mipmaps: false, renderable: true}, [])
            .sourceEntry = try device.createTextureDescriptor(.source)
        }

        bloomLevels(width, height, Math.max(bloom.levels, 1), ref .levels)

        // Upsampled levels follow the downsampled ones, the same size as each but the last.
        .upsampled.clear()
        var texels = 0_u64
        for index in 1 until .levels.count
        {
            texels += cast(u64, .levels[index].width) * .levels[index].height
        }

        for index in 0 until .levels.count - 1
        {
            .upsampled.add(cast(u32, texels))
            texels += cast(u64, .levels[index].width) * .levels[index].height
        }

        if texels > .chainTexels
        {
            device.destroyDescriptor(.chainEntry)
            device.destroyBuffer(.chain)
            .chain       = try device.createBuffer(BufferDesc{size: texels * #sizeof(Vector4), usage: .Storage | .CopySource}, [])
            .chainEntry  = try device.createBufferDescriptor(.chain, 0, 0)
            .chainTexels = texels
        }

        if autoExposure.enabled and autoExposure.lockAfterFrames == 0 and autoExposure.localStrength > 0 and not .localExposure.isValid()
        {
            let localWidth  = Math.max((sourceWidth + LocalMapStep - 1) / LocalMapStep, 1)
            let localHeight = Math.max((sourceHeight + LocalMapStep - 1) / LocalMapStep, 1)
            let cells       = cast(u64, localWidth) * localHeight
            let buffer      = try device.createBuffer(BufferDesc{size: cells * #sizeof(Vector4), usage: .Storage}, [])
            defer #fail device.destroyBuffer(buffer)
            let descriptor = try device.createBufferDescriptor(buffer, 0, 0)
            .localExposure      = buffer
            .localExposureEntry = descriptor
            .localSourceWidth   = sourceWidth
            .localSourceHeight  = sourceHeight
            .localWidth         = localWidth
            .localHeight        = localHeight
        }
    }

    // Declares the passes `settings` asks for between the passes that draw `sceneColor` and the
    // output pass, fills what `output` reads of them, and adds their recorders to `recorders`.
    //
    // `manualScale` is the exposure the forward pass applied.
    mtd declare(graph: *RenderGraph, sceneColor: GraphResource, settings: RenderSettings, output: *ToneMapPass, recorders: *Array!{IRenderPass})
    {
        let auto = settings.autoExposure
        let bloom = settings.bloom.intensity > 0 and .levels.count > 1
        let metering = auto.enabled and (auto.lockAfterFrames == 0 or .meteredFrames < auto.lockAfterFrames)
        if auto.enabled
        {
            output.exposure = graph.importBuffer("exposure", .exposure)
            output.uniforms.resources[2] = .exposureEntry.index
        }
        else
        {
            .resetExposure()
        }

        if not bloom and not metering
        {
            return
        }

        let source = graph.importTexture("post source", .source)
        .sourcePass = {pipeline: .sourcePipeline, sceneColor: sceneColor, source: source}
        let halved = graph.addPass("post source")
        graph.read(halved, sceneColor)
        graph.write(halved, source)
        recorders.add(ref .sourcePass)

        if bloom
        {
            let chain = graph.importBuffer("bloom chain", .chain)
            .bloomPass = {pipeline: .bloomPipeline,
                          chain: chain,
                          tables: [.chainEntry.index, .sourceEntry.index, .samplerEntry.index],
                          levels: .levels.toSlice(),
                          upsampled: .upsampled.toSlice()}
            let blurred = graph.addPass("bloom", .Compute)
            graph.read(blurred, source)
            graph.write(blurred, chain)
            recorders.add(ref .bloomPass)

            output.bloom                 = chain
            output.uniforms.bloomLevels  = cast(s32, .levels.count)
            output.uniforms.resources[0] = .chainEntry.index
            output.uniforms.resources[1] = .upsampled[0]
            output.uniforms.post         = {settings.bloom.intensity, cast(f32, .levels[0].width), cast(f32, .levels[0].height), 0}
        }

        if metering
        {
            let histogram = graph.importBuffer("exposure histogram", .histogram)
            let level     = .levels[0]
            .exposurePass = {histogramPipeline: .histogramPipeline, resolvePipeline: .resolvePipeline, histogram: histogram}
            .exposurePass.counting.tables = [.histogramEntry.index, .sourceEntry.index, .samplerEntry.index, 0]
            .exposurePass.counting.size   = [cast(s32, level.width), cast(s32, level.height), 0, 0]
            .exposurePass.counting.range  = {MinLog2, RangeLog2, HistogramWeightBase, HistogramWeightAccent}
            .exposurePass.resolving       = .exposureConstants(settings)
            let metered = graph.addPass("exposure", .Compute)
            graph.read(metered, source)
            graph.write(metered, histogram)
            graph.write(metered, output.exposure)
            recorders.add(ref .exposurePass)

            if auto.lockAfterFrames == 0 and auto.localStrength > 0 and .localExposure.isValid()
            {
                let local = graph.importBuffer("local exposure", .localExposure)
                .localPass = {pipeline: .localPipeline,
                              tables: [.localExposureEntry.index, .sourceEntry.index, .samplerEntry.index],
                              sizes: [cast(s32, .localSourceWidth), cast(s32, .localSourceHeight), cast(s32, .localWidth), cast(s32, .localHeight)],
                              parameters: {cast(f32, LocalMapStep), 2, 0, 0}}
                let mapped = graph.addPass("local exposure", .Compute)
                graph.read(mapped, source)
                graph.write(mapped, local)
                recorders.add(ref .localPass)

                output.localExposure         = local
                output.uniforms.resources[3] = .localExposureEntry.index
                output.uniforms.localGrid    = [cast(s32, .localWidth), cast(s32, .localHeight)]
                output.uniforms.local        = {Math.clamp(settings.autoExposure.localStrength, 0, 1),
                                                cast(f32, .localSourceWidth), cast(f32, .localSourceHeight), cast(f32, LocalMapStep)}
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
    mtd releaseFrameSize(device: IDevice)
    {
        device.destroyDescriptor(.sourceEntry)
        device.destroyTexture(.source)
        device.destroyDescriptor(.chainEntry)
        device.destroyBuffer(.chain)
        device.destroyDescriptor(.localExposureEntry)
        device.destroyBuffer(.localExposure)
        .sourceEntry        = {}
        .source             = {}
        .chainEntry         = {}
        .chain              = {}
        .chainTexels        = 0
        .localExposureEntry = {}
        .localExposure      = {}
        .localSourceWidth   = 0
        .localSourceHeight  = 0
        .localWidth         = 0
        .localHeight        = 0
        .levels.clear()
    }

    internal mtd resetExposure()
    {
        .meteredFrames = 0
        .clock.reset()
    }

    // Returns the constants of the exposure resolve of this frame, and restarts its clock.
    mtd exposureConstants(settings: RenderSettings)->ExposureConstants
    {
        let seconds = cast(f32, .clock.elapsedMicroseconds()) / 1_000_000
        .clock.restart()
        let auto = settings.autoExposure

        var result: #returntype
        result.tables = [.histogramEntry.index, .exposureEntry.index, .meteredFrames == 0 ? 1 : 0, 0]
        result.range  = {MinLog2, RangeLog2, settings.exposure.scale, auto.compensation}
        result.limits = {auto.minEv100, auto.maxEv100, adaptation(seconds, auto.adaptationSpeed), auto.lowPercentile}
        result.extra  = {auto.highPercentile, 0, 0, 0}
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
}

impl IRenderPass for PostSourcePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.beginTexturePass({graph.texture(.source)}, {})
        commands.setPipeline(.pipeline)
        bindColor(graph, commands, 0, .sceneColor)
        commands.draw(3)
        commands.endPass()
    }
}

// Runs the downsamples, then the upsamples, of the bloom chain.
struct BloomPass
{
    pipeline:  PipelineHandle
    chain:     GraphResource
    tables:    [3] u32     // Chain buffer, source texture and sampler entries.
    levels:    [..] const BloomLevel = []
    upsampled: [..] const u32        = []     // First texel of each upsampled level.
}

impl IRenderPass for BloomPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        let chain = graph.buffer(.chain)
        let last  = .levels.count - 1

        func step(commands: *CommandList, chain: BufferHandle, constants: BloomConstants, written: BloomLevel)
        {
            commands.setPushConstants(constants)
            commands.dispatch((written.width + 7) / 8, (written.height + 7) / 8)

            // The next step reads what this one wrote.
            var barrier = Barrier.ofBuffer(chain, .ShaderWrite, .ShaderWrite)
            barrier.beforeStages = .Compute
            barrier.afterStages  = .Compute
            commands.barrier(barrier)
        }

        var constants: BloomConstants
        constants.tables = [.tables[0], .tables[1], .tables[2], 0]
        commands.setPipeline(.pipeline)
        for index in 1 to last
        {
            let read    = .levels[index - 1]
            let written = .levels[index]
            constants.sizes   = [cast(s32, read.width), cast(s32, read.height), cast(s32, written.width), cast(s32, written.height)]
            constants.offsets = [read.offset, written.offset, 0, 0]
            step(commands, chain, constants, written)
        }

        // The coarsest level is its own upsampled result; each finer one adds the coarser one.
        constants.tables[3] = 1
        for index in reversed(last)
        {
            let coarser = .levels[index + 1]
            let read    = index + 1 == last ? coarser.offset : .upsampled[index + 1]
            let written = BloomLevel{.levels[index].width, .levels[index].height, .upsampled[index]}
            constants.sizes   = [cast(s32, coarser.width), cast(s32, coarser.height), cast(s32, written.width), cast(s32, written.height)]
            constants.offsets = [read, written.offset, .levels[index].offset, 0]
            step(commands, chain, constants, written)
        }
    }
}

// Counts the post source into the histogram, then resolves the exposure of the frame.
struct ExposurePass
{
    histogramPipeline: PipelineHandle
    resolvePipeline:   PipelineHandle
    histogram:         GraphResource
    counting:          HistogramConstants
    resolving:         ExposureConstants
}

impl IRenderPass for ExposurePass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        commands.setPipeline(.histogramPipeline)
        commands.setPushConstants(.counting)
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
    tables:     [3] u32
    sizes:      [4] s32
    parameters: Vector4
}

impl IRenderPass for LocalExposurePass
{
    mtd impl record(_: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var constants: LocalExposureConstants
        constants.tables     = [.tables[0], .tables[1], .tables[2], 0]
        constants.sizes      = .sizes
        constants.parameters = .parameters

        commands.setPipeline(.pipeline)
        commands.setPushConstants(constants)
        commands.dispatch((cast(u32, .sizes[2]) + 7) / 8, (cast(u32, .sizes[3]) + 7) / 8)
    }
}
