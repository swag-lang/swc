#global internal

using Core, Core.Math, Swag

func packPair(a, b: f32)->u32
    => cast(u32, Gpu.CpuTexel.floatToHalf(Math.clamp(a, 0, 65504))) |
(cast(u32, Gpu.CpuTexel.floatToHalf(Math.clamp(b, 0, 65504))) << 16)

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
// dispatches over one storage buffer. It downsamples, then upsamples the weighted levels
// with a tent filter. Above 1080 lines, weight moves from the finest level to one additional
// coarsest level to keep the glow's spread across the view. The lobes of the settings give each
// level a weight of its own instead. The output pass divides by the total weight to keep the
// energy of the frame.
// Exposure metering counts the post source into a center and highlight-weighted 64-bin
// log-luminance histogram, then one workgroup turns it into the exposure of the frame, kept in a
// small buffer that the output pass reads and the next frame adapts from; the GPU never waits for
// the CPU, nor the CPU for it.
//
// Levels live in buffers, not storage images, because the device contract has no storage
// textures yet; filters read texels and interpolate themselves.
struct PostProcess
{
    sourcePipeline:    PipelineHandle     // General filter and fallback while the odd pipeline cooks.
    oddSourcePipeline: PipelineHandle
    frameSource:       PipelineHandle     // Halves the scene color into the post source this frame.
    bloomPipeline:     PipelineHandle
    spreadPipeline:    PipelineHandle
    histogramPipeline: PipelineHandle
    sceneHistogramPipeline: PipelineHandle
    directMeter:       bool
    localPipeline:     PipelineHandle
    resolvePipeline:   PipelineHandle
    sampler:           SamplerHandle     // Linear sampler for the bloom boxes. Metering uses texelFetch.
    samplerEntry:      Descriptor
    chainTexels:       u64     // Texels in the transient bloom chain.
    levels:            Array!{BloomLevel}
    bloomOffset:       u32     // First texel of the final result.
    splitBloom:        bool    // The half-size bloom level is in its own storage buffer.
    quarterBloom:      bool    // The first downsample is the finest level that the device can run.
    bloomWeights:      Array!{f32}     // Weight of each level. Those of a shaped glow sum to one.
    bloomWeight:       s32     // Their sum.
    histogram:         BufferHandle     // Stripes of counts and weighted offsets, cleared by the resolve.
    histogramEntry:    Descriptor
    exposure:          BufferHandle     // EV100, exposure scale and the global log-luminance average.
    exposureEntry:     Descriptor
    meteredFrames:     u32     // Metering updates since the scene last changed; the first one takes the meter at once.
    clock:             Time.Stopwatch     // Time since the previous metered frame.
    frameSeconds:      f32 = -1     // Elapsed display time. A negative value uses the clock.

    // Recorders of the current frame's passes.
    sourcePass:   PostSourcePass
    bloomPass:    BloomPass
    exposurePass: ExposurePass
    localPass:    LocalExposurePass
}

impl PostProcess
{
    const SourceSwag    = #run swagShader("halveScene", "postsource.swg", #include("shaders/postsource.swg"))
    const OddSourceSwag = #run swagShader("halveOddScene", "postsource.swg", #include("shaders/postsource.swg"))

    // The compute stages of the optional effects.
    const BloomShaders = ShaderSources{
        compute: #run swagShader("spreadBloom", "bloom.swg", #include("shaders/bloom.swg")),
        name: "bloom.comp"}
    const BloomSpreadShaders = ShaderSources{
        compute: #run swagShader("spreadBloomWeighted", "bloom.swg", #include("shaders/bloom.swg")),
        name: "bloom.weighted.comp"}
    const HistogramFile = #run swagFile("exposure.histogram.swg", #include("shaders/exposure.histogram.swg"))
    const HalfSourceFile = #run swagFile("postsource.swg", #include("shaders/postsource.swg"))
    const HistogramShaders = ShaderSources{
        compute: #run stageOf("countExposure", [SwagCommon, HalfSourceFile, HistogramFile]),
        name: "exposure.histogram.comp"}
    const SceneHistogramShaders = ShaderSources{
        compute: #run stageOf("countSceneExposure", [SwagCommon, HalfSourceFile, HistogramFile]),
        name: "exposure.scene.comp"}
    const LocalShaders = ShaderSources{
        compute: #run swagShader("mapLocalExposure", "exposure.local.swg", #include("shaders/exposure.local.swg")),
        name: "exposure.local.comp"}
    const ResolveShaders = ShaderSources{
        compute: #run swagShader("resolveExposure", "exposure.resolve.swg", #include("shaders/exposure.resolve.swg")),
        name: "exposure.resolve.comp"}

    // Level offset that names the source texture instead of a level of the chain.
    const SourceTexture = Shading.SourceTexture

    const BloomGroup = 8_u32

    // Bins of the exposure histogram, the first for black.
    const HistogramBins     = 64_u32
    const HistogramStripes  = 8_u32
    const HistogramWords    = HistogramBins * 2 * HistogramStripes

    // Metered range of exposed luminance, in stops: 2^-16 to 2^16.
    const MinLog2               = -16.0_f32
    const RangeLog2             = 32.0_f32
    const HistogramWeightBase   = 16.0_f32
    const HistogramWeightAccent = 8.0_f32     // Largest extra weight of the center, and of the highlights.
    const LocalMapStep          = 8_u32

    // Bounds the offset accumulator even when every texel lands in the same bin.
    func histogramFractionScale(width, height: u32)->u32
    {
        let maxWeight = cast(u64, HistogramWeightBase + 2 * HistogramWeightAccent)
        let total     = Math.max(cast(u64, width) * height * maxWeight, 1_u64)
        return cast(u32, Math.min(256_u64, cast(u64, Swag.U32.Max) / total))
    }

    // Reports whether `device` runs the passes: compute and storage buffers.
    func isSupported(device: IDevice)->bool
    {
        let features = device.features()
        return features.compute and features.storageBuffers
    }

    // Returns the description of the pass that halves the scene color into the source.
    func sourceDesc(odd = false)->PipelineDesc
    {
        return {shaders: {vertex: CoverScreenSwag, fragment: odd ? OddSourceSwag : SourceSwag, name: odd ? "postsource.odd.frag" : "postsource.frag"},
                cullMode: .None,
                depthTest: false,
                attachments: {color: .Rgba16Float, samples: 1, depth: false},
                pushConstantBytes: cast(u32, #sizeof(Shading.PostSourcePush))}
    }

    private mtd createMeteringBuffers(device: IDevice) fail
    {
        var bins: [HistogramWords] u32
        let histogram = try device.createBuffer(BufferDesc{size: #sizeof(bins), usage: .Storage | .CopySource}, Swag.makeSlice(cast([*] const u8, ref bins[0]), #sizeof(bins)))
        defer #fail device.destroyBuffer(histogram)
        let histogramEntry = try device.createBufferDescriptor(histogram, 0, 0)
        defer #fail device.destroyDescriptor(histogramEntry)

        let state = Vector4{0, 1, 0, 0}
        let exposure = try device.createBuffer(BufferDesc{size: #sizeof(Vector4), usage: .Storage | .CopySource}, Swag.makeSlice(cast([*] const u8, ref state), #sizeof(Vector4)))
        defer #fail device.destroyBuffer(exposure)
        let exposureEntry = try device.createBufferDescriptor(exposure, 0, 0)

        .histogram      = histogram
        .histogramEntry = histogramEntry
        .exposure       = exposure
        .exposureEntry  = exposureEntry
    }

    // Requests only the pipelines used by this view. The graph can draw with the
    // stages already available while a deferred pipeline cooks.
    mtd prepareFrame(device: IDevice, width, height: u32, settings: RenderSettings, adoption: maybe Gpu.IPipelineAdoption = null) fail
    {
        let limits = device.features()
        .prepare(width, height, settings.bloom, limits: ref limits)
        let bloom = .levels.count > 1
        let meter = settings.autoExposure.enabled
        .directMeter = false
        if not bloom and not meter
        {
            return
        }

        if meter and not bloom and not settings.autoExposure.adaptsLocally() and ((width | height) & 1) == 0
        {
            if not .sceneHistogramPipeline.isValid()
            {
                .sceneHistogramPipeline = try requestComputePipeline(device, adoption, SceneHistogramShaders, cast(u32, #sizeof(Shading.HistogramPush)))
            }

            // Keep the shared source while the direct pipeline compiles.
            .directMeter = .sceneHistogramPipeline.isValid()
        }

        if not .directMeter
        {
            let odd = width > 1 and height > 1 and ((width | height) & 1) != 0
            if odd and not .oddSourcePipeline.isValid()
            {
                let desc = sourceDesc(odd: true)
                .oddSourcePipeline = adoption ? adoption.adoptGraphicsPipeline(desc) : try device.createPipeline(desc)
            }

            .frameSource = odd ? .oddSourcePipeline : {}
            if not .frameSource.isValid()
            {
                if not .sourcePipeline.isValid()
                {
                    .sourcePipeline = adoption ? adoption.adoptGraphicsPipeline(sourceDesc()) : try device.createPipeline(sourceDesc())
                }

                .frameSource = .sourcePipeline
            }
        }

        if bloom and not .bloomPipeline.isValid()
        {
            .bloomPipeline = try requestComputePipeline(device, adoption, BloomShaders, cast(u32, #sizeof(Shading.BloomPush)))
        }

        if .hasWeightedBloom() and not .spreadPipeline.isValid()
        {
            .spreadPipeline = try requestComputePipeline(device, adoption, BloomSpreadShaders, cast(u32, #sizeof(Shading.BloomPush)))
            if not .spreadPipeline.isValid()
            {
                // Keep the regular bloom while the weighted stage is cooking.
                .prepare(width, height, settings.bloom, allowSpread: false, limits: ref limits)
            }
        }

        if meter
        {
            if not .directMeter and not .histogramPipeline.isValid()
            {
                .histogramPipeline = try requestComputePipeline(device, adoption, HistogramShaders, cast(u32, #sizeof(Shading.HistogramPush)))
            }

            if not .resolvePipeline.isValid()
            {
                .resolvePipeline = try requestComputePipeline(device, adoption, ResolveShaders, cast(u32, #sizeof(Shading.ExposurePush)))
            }

            if settings.autoExposure.adaptsLocally() and not .localPipeline.isValid()
            {
                .localPipeline = try requestComputePipeline(device, adoption, LocalShaders, cast(u32, #sizeof(Shading.LocalExposurePush)))
            }
        }

        let meterReady = meter and (.directMeter or .histogramPipeline.isValid()) and .resolvePipeline.isValid()
        if (not .directMeter and not .frameSource.isValid()) or (not meterReady and (not bloom or not .bloomPipeline.isValid()))
        {
            return
        }

        if not .sampler.isValid()
        {
            let sampler = try device.createSampler({magFilter: .Linear, minFilter: .Linear, mipFilter: .None, addressU: .ClampToEdge, addressV: .ClampToEdge})
            defer #fail
            {
                device.destroyDescriptor(.samplerEntry)
                device.destroySampler(sampler)
                .samplerEntry = {}
                .sampler      = {}
            }
            .samplerEntry = try device.createSamplerDescriptor(sampler)
            .sampler      = sampler
        }

        if meterReady and not .exposure.isValid()
        {
            try .createMeteringBuffers(device)
        }
    }

    // Releases the stages and resources created by `prepareFrame`.
    mtd release(device: IDevice)
    {
        device.destroyDescriptor(.samplerEntry)
        device.destroyDescriptor(.histogramEntry)
        device.destroyDescriptor(.exposureEntry)
        device.destroySampler(.sampler)
        device.destroyBuffer(.histogram)
        device.destroyBuffer(.exposure)
        device.destroyPipeline(.sourcePipeline)
        device.destroyPipeline(.oddSourcePipeline)
        device.destroyPipeline(.bloomPipeline)
        device.destroyPipeline(.spreadPipeline)
        device.destroyPipeline(.histogramPipeline)
        device.destroyPipeline(.sceneHistogramPipeline)
        device.destroyPipeline(.localPipeline)
        device.destroyPipeline(.resolvePipeline)
        .samplerEntry      = {}
        .histogramEntry    = {}
        .exposureEntry     = {}
        .sampler           = {}
        .histogram         = {}
        .exposure          = {}
        .sourcePipeline    = {}
        .oddSourcePipeline = {}
        .frameSource       = {}
        .bloomPipeline     = {}
        .spreadPipeline    = {}
        .histogramPipeline = {}
        .sceneHistogramPipeline = {}
        .directMeter = false
        .localPipeline     = {}
        .resolvePipeline   = {}
        .resetExposure()
    }

    // Fills `levels` with the bloom levels of a scene color of `width` by `height`, at most `wanted`: level
    // zero at half resolution, each next one halved, none smaller than one texel. The first
    // texel of each level from one counts from the start of the chain buffer. Stop before
    // exceeding the optional storage budget for those smaller levels.
    func bloomLevels(width, height, wanted: u32, levels: *Array!{BloomLevel}, coarseLimit = Swag.U32.Max)
        where ends levels
    {
        levels.clear()
        var level = BloomLevel{Math.max(width / 2, 1), Math.max(height / 2, 1), SourceTexture}
        levels.add(level)
        var texels = 0_u32
        while levels.count < wanted and level.width > 1 and level.height > 1
        {
            level    = {level.width / 2, level.height / 2, texels}
            let size = cast(u64, level.width) * level.height
            if texels + size > coarseLimit
            {
                break
            }

            texels += cast(u32, size)
            levels.add(level)
        }
    }

    private func bloomDispatchFits(width, height: u32, limits: maybe *const DeviceFeatures)->bool
    {
        return not limits or ((width + BloomGroup - 1) / BloomGroup <= limits.maxDispatchGroups[0] and
                              (height + BloomGroup - 1) / BloomGroup <= limits.maxDispatchGroups[1] and
                              limits.maxDispatchGroups[2] >= 1)
    }

    // Returns the level whose blur has a standard deviation of `radius` widths of a frame of `width`. The
    // one of level zero is about 2.35 texels of the frame, and each next one doubles it.
    private func lobeLevel(width: u32, radius: f32)->f32 => Math.max(0, Math.log2(Math.max(radius * width, 1) / 2.35))

    // Returns the levels that the widest of `lobes` needs.
    private func lobeLevels(width: u32, lobes: [..] const BloomLobe)->u32
    {
        var last = 1_f32
        for lobe in lobes
        {
            last = Math.max(last, lobeLevel(width, lobe.radius))
        }

        return cast(u32, Math.ceil(last)) + 1
    }

    // Shares the weight of each lobe between the two levels around it. Nothing reads the levels before `first`.
    private mtd shapeBloom(width: u32, lobes: [..] const BloomLobe, first: u32)
    {
        for ref weight in .bloomWeights
        {
            deref weight = 0
        }

        var total = 0_f32
        let last  = cast(f32, .levels.count - 1)
        for lobe in lobes
        {
            let level = Math.clamp(lobeLevel(width, lobe.radius), cast(f32, first), last)
            let fine  = cast(u32, level)
            let part  = level - cast(f32, fine)
            .bloomWeights[fine] += lobe.weight * (1 - part)
            if part > 0
            {
                .bloomWeights[fine + 1] += lobe.weight * part
            }

            total += lobe.weight
        }

        for ref weight in .bloomWeights
        {
            deref weight /= Math.max(total, 1e-6)
        }

        .bloomWeight = 1
    }

    private mtd const hasWeightedBloom()->bool
    {
        for weight in .bloomWeights where weight != 1
        {
            return true
        }

        return false
    }

    // Keeps the metering source at half resolution. If the largest bloom output is too large,
    // use the next level and stop building smaller ones before the chain exceeds its binding.
    mtd prepare(width, height: u32, bloom: BloomSettings, allowSpread = true, limits: maybe *const DeviceFeatures = null)
        where ends .levels
    {
        const ReferenceHeight = 1080_u32
        let sourceWidth  = Math.max(width / 2, 1)
        let sourceHeight = Math.max(height / 2, 1)
        let finalTexels  = cast(u64, sourceWidth) * sourceHeight
        let maxTexels    = limits ? limits.maxStorageBufferBytes / #sizeof(Vector4) : Swag.U64.Max
        let indexedLimit = Math.min(maxTexels, cast(u64, Swag.S32.Max))
        let halfFits     = finalTexels <= indexedLimit and bloomDispatchFits(sourceWidth, sourceHeight, limits)
        let bloomFits    = halfFits or bloomDispatchFits(sourceWidth / 2, sourceHeight / 2, limits)
        let shaped       = allowSpread and bloom.lobes.count > 0
        let wanted       = bloom.intensity > 0 and bloomFits ? (shaped ? lobeLevels(width, bloom.lobes) : bloom.levels) : 1
        let adaptSpread  = halfFits and allowSpread and not shaped and wanted > 1
        let extend       = adaptSpread and height > ReferenceHeight and wanted < 32
        let coarseLimit  = halfFits ? Swag.U32.Max : cast(u32, indexedLimit)
        bloomLevels(width, height, wanted + cast(u32, extend), ref .levels, coarseLimit)
        .bloomWeights.clear()
        for _ in .levels.count { .bloomWeights.add(1) }
        .bloomWeight = cast(s32, .levels.count) - cast(s32, not halfFits)
        if shaped and .levels.count > 1
        {
            .shapeBloom(width, bloom.lobes, cast(u32, not halfFits))
        }
        else if adaptSpread and .levels.count > 1
        {
            // One mip step covers a factor of two in angular spread. Below the
            // reference size, transfer weight from the existing coarsest level.
            // Fade the adjustment when that level can scarcely resolve a halo.
            let shift      = Math.log2(cast(f32, height) / ReferenceHeight)
            let coarseSpan = cast(f32, Math.min(width, height)) / cast(f32, 1_u64 << .levels.count)
            let minimum    = -Math.clamp((coarseSpan - 4) * 0.25, 0.0_f32, 1.0_f32)
            let maximum    = .levels.count > wanted ? 1.0_f32 : 0.0_f32
            let moved      = Math.clamp(shift, minimum, maximum)
            .bloomWeights[0]                 = 1 - moved
            .bloomWeights[.levels.count - 1] = moved < 0 ? 1 + moved : maximum > 0 ? moved : 1
            .bloomWeight -= cast(s32, maximum > 0)
        }

        .bloomOffset  = 0
        .chainTexels  = 0
        .splitBloom   = false
        .quarterBloom = false
        if .levels.count > 1
        {
            let last   = .levels.back()
            let coarse = last.offset + last.width * last.height
            // When the half-size output fits, its smaller levels together occupy less than it.
            .quarterBloom = not halfFits
            .splitBloom   = halfFits and coarse + finalTexels > maxTexels
            let chainOnly = .quarterBloom or .splitBloom
            .bloomOffset  = chainOnly ? 0 : coarse
            .chainTexels  = chainOnly ? cast(u64, coarse) : coarse + finalTexels
        }
    }

    // Declares the passes `settings` asks for between the passes that draw `sceneColor` and the
    // output pass, fills what `output` reads of them, and adds their recorders to `recorders`.
    mtd declare(graph: *RenderGraph, sceneColor: GraphResource, settings: RenderSettings, output: *ToneMapPass, recorders: *Array!{IRenderPass}, cut: GraphResource = {}, depth: GraphResource = {})
        where recorders keeps me
        where ends graph
        where ends recorders
    {
        let auto        = settings.autoExposure
        let sourceReady = (.directMeter or .frameSource.isValid()) and .sampler.isValid()
        let bloom       = sourceReady and .bloomPipeline.isValid() and settings.bloom.intensity > 0 and .levels.count > 1
        let metering    = sourceReady and .exposure.isValid() and auto.enabled
        output.setGrade(auto)
        if metering
        {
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

        let level = .levels[0]
        output.constants.post.y = cast(f32, level.width)
        output.constants.post.z = cast(f32, level.height)
        var source = sceneColor
        if not .directMeter
        {
            source = graph.createTexture("post source", {width: level.width, height: level.height,
                                                             format: .Rgba16Float, mipmaps: false, renderable: true})
            .sourcePass = {pipeline: .frameSource, sceneColor: sceneColor, source: source, sampler: .samplerEntry.index}
            let halved = graph.addPass("post source")
            graph.read(halved, sceneColor)
            graph.write(halved, source)
            recorders.add(ref .sourcePass)
        }

        if metering
        {
            let histogram = graph.importBuffer("exposure histogram", .histogram)
            let pipeline = .directMeter ? .sceneHistogramPipeline : .histogramPipeline
            .exposurePass = {histogramPipeline: pipeline, resolvePipeline: .resolvePipeline, histogram: histogram, source: source, cut: cut}
            let fractionScale              = histogramFractionScale(level.width, level.height)
            .exposurePass.counting.tables   = [.histogramEntry.index, 0, .samplerEntry.index, fractionScale]
            .exposurePass.counting.size     = [cast(s32, level.width), cast(s32, level.height), cast(s32, HistogramStripes), 0]
            .exposurePass.counting.range    = [MinLog2, RangeLog2, HistogramWeightBase,
                                               Math.clamp(auto.meterFocus * HistogramWeightBase, 0, HistogramWeightAccent)]
            .exposurePass.resolving         = .exposureConstants(settings)
            .exposurePass.resolving.extra.y = fractionScale > 0 ? 1 / cast(f32, fractionScale) : 0
            let metered = graph.addPass("exposure", .Compute)
            graph.read(metered, source)
            if auto.meterSurfaces and depth.isValid()
            {
                .exposurePass.depth = depth
                graph.use(metered, depth, .DepthRead)
            }
            if cut.isValid()
            {
                graph.read(metered, cut)
            }

            graph.write(metered, histogram)
            graph.write(metered, output.exposure)
            recorders.add(ref .exposurePass)

            if auto.adaptsLocally() and .localPipeline.isValid()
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

                output.localExposure       = local
                output.constants.spacing   = cast(f32, LocalMapStep)
                output.constants.contrast  = auto.localContrast.z > 0 ?
                                             packPair(auto.localContrast.x, auto.localContrast.y) : packPair(Math.clamp(auto.localStrength, 0, 1), 0)
            }
        }

        if bloom
        {
            let chain = graph.createBuffer("bloom chain", {size: .chainTexels * #sizeof(Vector4), usage: .Storage | .CopySource})
            var destination: GraphResource
            if .splitBloom
            {
                let bytes = cast(u64, level.width) * level.height * #sizeof(Vector4)
                destination = graph.createBuffer("bloom output", {size: bytes, usage: .Storage | .CopySource})
            }

            .bloomPass = {pipeline: .bloomPipeline,
                          spreadPipeline: .spreadPipeline,
                          chain: chain,
                          destination: destination,
                          source: source,
                          levels: .levels.toSlice(),
                          firstLevel: cast(u32, .quarterBloom),
                          bloomOffset: .bloomOffset,
                          weights: .bloomWeights.toSlice()}
            let blurred = graph.addPass("bloom", .Compute)
            graph.read(blurred, source)
            if metering and auto.localContrast.z > 0 and output.localExposure.isValid()
            {
                // The bloom spreads the picture that the local exposure leaves.
                .bloomPass.local = [.exposureEntry.index, output.constants.contrast]
                graph.read(blurred, output.exposure)
            }

            graph.write(blurred, chain)
            if destination.isValid()
            {
                graph.write(blurred, destination)
            }

            recorders.add(ref .bloomPass)

            output.bloom = destination.isValid() ? destination : chain
            output.constants.bloomLevels = .quarterBloom ? -.bloomWeight : .bloomWeight
            output.constants.bloomTexel  = .bloomOffset
            output.constants.post.x      = settings.bloom.adds ? -settings.bloom.intensity : settings.bloom.intensity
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
        if .frameSeconds >= 0 and .clock.isRunning()
        {
            seconds = .frameSeconds
        }

        .clock.restart()
        let auto = settings.autoExposure

        var result: #returntype
        result.tables  = [.histogramEntry.index, .exposureEntry.index, .meteredFrames == 0 ? 1 : 0, HistogramStripes]
        result.range   = [MinLog2, RangeLog2, settings.exposure.scale, auto.compensation]
        result.limits  = [auto.minEv100, auto.maxEv100, adaptation(seconds, auto.adaptationSpeed), auto.lowPercentile]
        result.extra   = [auto.highPercentile, 0]
        result.gray    = -Math.log2(1.2 * Math.max(auto.middleGray, 1e-4))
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
    pipeline:       PipelineHandle
    spreadPipeline: PipelineHandle
    chain:          GraphResource
    destination:    GraphResource
    source:         GraphResource
    levels:         [..] const BloomLevel = []
    firstLevel:     u32
    bloomOffset:    u32
    weights:        [..] const f32 = []
    local:          [2] u32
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
            let group = PostProcess.BloomGroup
            commands.dispatch((written.width + group - 1) / group, (written.height + group - 1) / group)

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
        constants.tables = [graph.bufferDescriptor(.chain).index, graph.textureDescriptor(.source).index, 0, 0]
        constants.local  = [.local[0], .local[1]]
        commands.setPipeline(.pipeline)
        for index in 1 to last
        {
            let read    = .levels[index - 1]
            let written = .levels[index]
            constants.sizes   = [cast(s32, read.width), cast(s32, read.height), cast(s32, written.width), cast(s32, written.height)]
            constants.offsets = [read.offset, written.offset, 0, 0]
            step(commands, chain, constants, written, index != last or last != .firstLevel)
        }

        // The coarsest level enters the first upsample. The finest enters the last one.
        let final        = .destination.isValid() ? graph.bufferDescriptor(.destination).index + 1 : 1
        var active       = .pipeline
        for index in reversed(last - .firstLevel)
        {
            let level       = index + .firstLevel
            let coarser     = .levels[level + 1]
            let written     = .levels[level]
            let destination = index == 0 ? .bloomOffset : written.offset
            constants.sizes   = [cast(s32, coarser.width), cast(s32, coarser.height), cast(s32, written.width), cast(s32, written.height)]
            let coarseWeight  = level + 1 == last ? .weights[last] : 1
            let weight        = .weights[level]
            let pipeline      = coarseWeight != 1 or weight != 1 ? .spreadPipeline : .pipeline
            if active != pipeline
            {
                commands.setPipeline(pipeline)
                active = pipeline
            }

            constants.tables[2] = cast #bit (u32, coarseWeight)
            constants.offsets   = [coarser.offset, destination, written.offset, cast #bit (u32, weight)]
            constants.tables[3] = index == 0 ? final : 1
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
    cut:               GraphResource
    depth:             GraphResource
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
        if .depth.isValid()
        {
            let desc = ref graph.resources[.depth.id - 1].desc
            counting.depth = [graph.depthDescriptor(.depth).index, desc.width, desc.height, 0]
        }
        commands.setPushConstants(counting)
        commands.dispatch(cast(u32, .counting.size[0] + 15) / 16, cast(u32, .counting.size[1] + 15) / 16)

        var barrier = Barrier.ofBuffer(graph.buffer(.histogram), .ShaderWrite, .ShaderWrite)
        barrier.beforeStages = .Compute
        barrier.afterStages  = .Compute
        commands.barrier(barrier)

        commands.setPipeline(.resolvePipeline)
        var resolving = .resolving
        if .cut.isValid()
        {
            resolving.cut = {graph.textureDescriptor(.cut).index}
        }

        commands.setPushConstants(resolving)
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
