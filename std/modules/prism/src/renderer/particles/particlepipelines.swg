#global internal

using Core, Core.Math

struct ParticlePipelines
{
    sorted:  [32] PipelineHandle
    capture:   PipelineHandle
    paneTiles: PipelineHandle
    paneMasks: PipelineHandle
    gpuReset:  PipelineHandle
    gpuCompact: PipelineHandle
    gpuMeasure: PipelineHandle
    gpuPrefix:  PipelineHandle
}

impl ParticlePipelines
{
    mtd prepare(device: IDevice, samples: u32, capture: bool)->PipelineHandle fail
    {
        let pipeline = capture ? ref .capture : ref .sorted[Math.trailingZeros(samples)]
        if not pipeline.isValid()
        {
            let shaders = Renderer.particleShaders(capture)
            var desc    = PipelineDesc{shaders: {shaders.vertex, shaders.fragment, swagVertex: shaders.swagVertex,
                                                 swagFragment: shaders.swagFragment, name: "particle"},
                                       cullMode: .None,
                                       depthWrite: false, blend: .Alpha, pushConstantBytes: #sizeof(ForwardConstants),
                                       attachments: {color: .Rgba16Float, samples: samples}}
            if capture
            {
                desc.blend       = .Additive
                desc.attachments = {color: AlphaResources.weightFormat(device.features()), samples: 1,
                                    colorCount: 2, extraColors: [.R16Float, .Rgba8, .Rgba8]}
            }

            deref pipeline = try device.createPipeline(desc)
        }

        return deref pipeline
    }

    mtd preparePaneMasks(device: IDevice) fail
    {
        if .paneMasks.isValid()
        {
            return
        }

        let reduce = try createPanePipeline(device, true)
        defer #fail device.destroyPipeline(reduce)
        .paneMasks = try createPanePipeline(device, false)
        .paneTiles = reduce
    }

    private func createPanePipeline(device: IDevice, tiles: bool)->PipelineHandle fail
    {
        let source = paneSource(tiles)
        let bytes = tiles ? #sizeof(Shading.ParticlePaneTilesPush) : #sizeof(Shading.ParticlePaneMaskPush)
        return try device.createComputePipeline({shaders: paneShaders(source.toString(), tiles), pushConstantBytes: cast(u32, bytes)})
    }

    func paneSource(tiles: bool)->String
    {
        var source = String.from("#version 450\n")
        if tiles
        {
            source += "#define PARTICLE_PANE_TILES\n"
        }

        source += #run shaderText(#include("shaders/particlelayers.comp"))
        return #move source
    }

    func paneShaders(glsl: string, tiles: bool)->ShaderSources
    {
        const Particle = #run swagFile("particle.swg", #include("shaders/particle.swg"))
        const Layers   = #run swagFile("particlelayers.swg", #include("shaders/particlelayers.swg"))
        const Reduce   = #run kept(swagStage("reduceParticlePaneTiles", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle, Layers]))
        const Classify = #run kept(swagStage("classifyParticlePaneLayers", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle, Layers]))
        return {glslCompute: glsl, swagCompute: tiles ? Reduce : Classify,
                name: tiles ? "particle-pane-tiles.comp" : "particle-pane-masks.comp"}
    }

    mtd prepareGpuDraws(device: IDevice) fail
    {
        if .gpuCompact.isValid()
        {
            return
        }

        const Reset = #run kept(swagStage("resetGpuParticleDraw", [SwagCommon, GpuParticleWindSource, ParticleRecordSource, GpuParticleSource]))
        const Compact = #run kept(swagStage("compactGpuParticles", [SwagCommon, GpuParticleWindSource, ParticleRecordSource, GpuParticleSource]))
        let bytes = #sizeof(Shading.GpuParticleCull)
        let reset = try gpuParticlePipeline(device, Reset, "particle-draw-reset", bytes)
        defer #fail device.destroyPipeline(reset)
        .gpuCompact = try gpuParticlePipeline(device, Compact, "particle-cull-compact", bytes)
        .gpuReset   = reset
    }

    mtd prepareGpuCoverage(device: IDevice) fail
    {
        if .gpuPrefix.isValid()
        {
            return
        }

        const Measure = #run kept(swagStage("measureGpuParticleCoverage", [SwagCommon, GpuParticleWindSource, ParticleRecordSource, GpuParticleSource]))
        const Prefix  = #run kept(swagStage("prefixGpuParticleCoverage", [SwagCommon, GpuParticleWindSource, ParticleRecordSource, GpuParticleSource]))
        let bytes = #sizeof(Shading.GpuParticleCull)
        let measure = try gpuParticlePipeline(device, Measure, "particle-coverage-measure", bytes)
        defer #fail device.destroyPipeline(measure)
        .gpuPrefix  = try gpuParticlePipeline(device, Prefix, "particle-coverage-prefix", bytes)
        .gpuMeasure = measure
    }

    mtd release(device: IDevice)
    {
        for pipeline in .sorted
        {
            device.destroyPipeline(pipeline)
        }

        device.destroyPipeline(.capture)
        device.destroyPipeline(.paneMasks)
        device.destroyPipeline(.gpuReset)
        device.destroyPipeline(.gpuCompact)
        device.destroyPipeline(.gpuMeasure)
        device.destroyPipeline(.gpuPrefix)
        device.destroyPipeline(.paneTiles)
        deref me = {}
    }
}
