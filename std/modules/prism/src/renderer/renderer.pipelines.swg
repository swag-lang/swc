#global public

using Core, Core.Math

impl Renderer
{
    // Starts building the pipelines of every fixed pass the device runs on its shared task pool,
    // whatever the settings of the frames select: the passes of the renderer, of its environment
    // baker, screen-space lighting and its final gather, upscaling, post-processing, probe updates,
    // joint palettes and virtual shadow pages.
    // Material permutations, the probe trace variant and scene-dependent transmission or
    // emissive passes wait for the scene that needs them.
    internal func preparePipelines(device: *VulkanDevice)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        let features   = device.caps
        let background = backgroundShader()
        device.preparePipeline(toneMapDesc())
        device.preparePipeline(resolveDesc())
        device.preparePipeline(copyDesc())
        device.preparePipeline(backgroundDesc(background))
        device.preparePipeline(compositionDesc())
        EnvironmentBaker.preparePipelines(device)
        if device.shaders().canCompile() and AlphaResources.supports(features, 1, 1)
        {
            let alpha = alphaShaders()
            device.prepareComputePipeline({shaders: alphaClearShaders(alpha.clear)})
            device.preparePipeline(alphaResolveDesc(alpha.resolveVertex, alpha.resolveFragment))
        }

        if features.compute and features.storageTextures and TextureFormat.Rgba16Float.supportsStorage()
        {
            device.prepareComputePipeline({shaders: DownsampleShaders})
            device.prepareComputePipeline({shaders: TransmissionRefreshShaders})
        }

        if features.sampledDepth
        {
            device.prepareComputePipeline({shaders: StreamingOcclusion.DepthShaders})
        }

        prepareVisibilityPipelines(device)
        VisibilityTiles.queuePipelines(device)
        VisibilityRaster.queuePipelines(device)

        if features.compute and features.storageBuffers
        {
            device.prepareComputePipeline({shaders: DeformationResources.PaletteShaders})
        }

        if PostProcess.isSupported(device)
        {
            PostProcess.preparePipelines(device)
        }

        if ScreenSpaceLighting.supports(features)
        {
            ScreenSpaceLighting.preparePipelines(device, FullScreenShader)
            GlassReflectionPass.preparePipelines(device)
        }

        if Upscaler.supports(features)
        {
            Upscaler.preparePipelines(device, FullScreenShader)
        }

        if GlobalIllumination.supports(features)
        {
            GlobalIllumination.preparePipelines(device)
        }

        if TracedReflections.supports(features)
        {
            TracedReflections.preparePipelines(device)
        }

        VirtualShadowMaps.queuePipelines(device)
    }
}

internal impl Renderer
{
    const DownsampleShaders = ShaderSources{
        glslCompute: #run shaderText(#include("shaders/downsample.comp")),
        swagCompute: #run swagShader("downsampleLevel", "downsample.swg", #include("shaders/downsample.swg")),
        name: "downsample.comp"}

    const TransmissionRefreshShaders = ShaderSources{
        glslCompute: #run shaderText(#include("shaders/transmissionrefresh.comp")),
        swagCompute: #run swagShader("refreshTransmission", "transmissionrefresh.swg", #include("shaders/transmissionrefresh.swg")),
        name: "transmissionrefresh.comp"}

    const FullScreenShader = #run shaderText(#include("shaders/fullscreen.vert"))

    // Returns the fragment stage of the environment drawn behind the scene.
    func backgroundShader()->String
    {
        var result = String.from("#version 450\n")
        result += PreludeSource
        result += Environment.glslSource()
        result += BackgroundShader
        return result
    }

    // Returns the description of the output pass, which tone maps the scene color.
    func toneMapDesc()->PipelineDesc
    {
        return {shaders: {FullScreenShader, ToneMapShader, swagVertex: CoverScreenSwag, swagFragment: ToneMapSwag, name: "tonemap.frag"},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(Shading.TonemapPush))}
    }

    // Returns the description of the tone-mapped resolve of the multisampled scene color.
    func resolveDesc()->PipelineDesc
    {
        return {shaders: {FullScreenShader, ResolveShader, swagVertex: CoverScreenSwag, swagFragment: ResolveSwag, name: "sceneresolve.frag"},
                cullMode: .None,
                depthTest: false,
                depthWrite: false,
                attachments: {color: .Rgba16Float, samples: 1, depth: false},
                pushConstantBytes: cast(u32, #sizeof(ResolveConstants))}
    }

    // Returns the description of the pass that copies the opaque scene for transmission.
    func copyDesc()->PipelineDesc
    {
        return {shaders: {FullScreenShader, CopyShader, swagVertex: CoverScreenSwag, swagFragment: CopySwag, name: "copy.frag"},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(Shading.CopyPush))}
    }

    // Returns the description of the environment drawn behind the scene, of fragment stage
    // `fragment`.
    func backgroundDesc(fragment: string)->PipelineDesc
    {
        return {shaders: {BackgroundVertex, fragment, swagVertex: CoverFarPlaneSwag, swagFragment: BackgroundSwag, name: "background.frag"},
                pushConstantBytes: cast(u32, #sizeof(ForwardConstants)),
                cullMode: .None,
                depthCompare: .LessEqual,
                depthWrite: false}
    }

    // Returns the description of the pass that composes views into a destination.
    func compositionDesc()->PipelineDesc
    {
        return {shaders: {ComposeVertex, ComposeShader, swagVertex: PlaceViewSwag, swagFragment: ComposeViewSwag, name: "compose.frag"},
                cullMode: .None, depthTest: false, depthWrite: false, pushConstantBytes: cast(u32, #sizeof(Shading.ComposePush))}
    }

    // Returns the pipeline cache index that draws `gpu` in `pass`, compiling it on first use.
    // A `deformed` draw skins and morphs its vertices first; a `paged` draw reads a packed cluster
    // page of the page pool ([[ClusterPagePool]]).
    mtd pipelineFor(gpu: *GpuPrimitive, requested: ShadingPass, mirrored: bool, deformed: bool, cellFade: bool = false, paged: bool = false, baseOnly = false, plainGBuffer = false)->u32 fail
    {
        // A joint capture has a single pipeline and readiness state for both consumers.
        let pass = requested == .Visibility and .visibilityInGBuffer ? ShadingPass.GBuffer : requested
        let integratedCapture = pass == .GBuffer and .visibilityInGBuffer and not plainGBuffer

        // Integrated capture and the ordinary G-buffer keep separate cached indices.
        // A paged primitive is never deformed: its paged pipelines take the deformed slots.
        let family   = integratedCapture ? ShadingPass.Visibility : pass
        let slot     = (cast(u64, family) * 2 + (mirrored ? 1 : 0)) * 2 + (deformed or paged ? 1 : 0)
        let textures = .materials[gpu.material].viewTextures
        var bits     = gpu.key | textures
        if cellFade
        {
            bits |= ShaderKey.LevelFadeBit
        }

        if textures & (1_u64 << cast(u32, TextureSlot.BaseColor))
        {
            bits &= ~ShaderKey.SharedTransmissionColorBit
        }

        if pass == .Shadow and not .materials[gpu.material].frontFaceShadow
        {
            bits |= ShaderKey.DoubleSidedBit
        }

        var key = ShaderKey.forPass(bits, pass, mirrored, .multisample)
        if integratedCapture
        {
            key.bits |= ShaderKey.VisibilityBit
        }

        // Cutouts can discard neighboring samples before filtering their normal.
        // Clearcoat still needs the triangle's own normal-map derivatives.
        let normalMap = 1_u32 << cast(u32, TextureSlot.Normal)
        if pass == .VisibilityResolve and
           .visibilityInGBuffer and
           key.textureMask() & normalMap and
           key.alphaMode() == .Opaque and
           not (key.features() & .Clearcoat)
        {
            key.bits |= ShaderKey.GBufferNormalBit
        }

        let shades = pass == .Opaque or
                     pass == .Transparent or
                     pass == .AlphaCapture or
                     pass == .VisibilityResolve
        if textures and shades
        {
            key.bits |= ShaderKey.ViewTexturesBit
        }

        if deformed
        {
            key.bits |= ShaderKey.DeformedBit
        }

        if paged
        {
            key.bits |= ShaderKey.PagedBit
        }

        if .globalIllumination.active and shades
        {
            key.bits |= ShaderKey.ProbesBit
        }

        if .punctualOnly and shades
        {
            key.bits |= ShaderKey.PunctualOnlyBit
        }

        if .thinShadows and shades
        {
            key.bits |= ShaderKey.FilteredLightBit
        }

        if .lighting and shades and not .settings.shadows.enabled
        {
            key.bits |= ShaderKey.NoShadowMapsBit
            if .pointLightsOnly
            {
                key.bits |= ShaderKey.PointLightsOnlyBit
            }
        }

        if let device = .deferredPipelines where pass != .Picking
        {
            let samples = pass == .Shadow or pass == .ShadowFilter or pass == .GBuffer or pass == .Visibility ? 1 : device.supportedSamples(.settings.samples)
            key.bits |= ShaderKey.samplesBits(samples)
        }

        // Keep persistent views' caster variants separate for backends that bake the bias.
        if pass == .Shadow and .activeView.isValid()
        {
            let cache = ref .viewState.shadowPipelines
            return try .drawableMaterial(cache, key, cache.find(key), baseOnly)
        }

        let previous = gpu.pipelines[slot]
        if previous != PipelineCache.Missing and .pipelines.key(previous).bits == key.bits
        {
            return try .drawableMaterial(ref .pipelines, key, previous, baseOnly)
        }

        let index = try .drawableMaterial(ref .pipelines, key, .pipelines.find(key), baseOnly)
        if .pipelines.key(index).bits == key.bits
        {
            gpu.pipelines[slot] = index
        }

        return index
    }

    // Build the shared drawable variant before adding exact material permutations
    // to the worker queue. Otherwise a cold scene can show only its sky while
    // resident geometry waits behind many expensive cooks.
    mtd drawableMaterial(cache: *PipelineCache, key: ShaderKey, exact: u32, baseOnly: bool)->u32 fail
    {
        let missing = PipelineCache.Missing
        if key.has(ShaderKey.MirroredBit) and .device is VulkanDevice
        {
            // Use the canonical material and its fallback readiness. The draw index still encodes winding.
            let normal   = ShaderKey{key.bits & ~ShaderKey.MirroredBit}
            let original = exact == missing ? cache.find(normal) : cache.canonicalIndex(exact)
            let drawable = try .drawableMaterial(cache, normal, original, baseOnly)
            return exact != missing and drawable == original ? exact : cache.mirroredIndex(drawable)
        }

        if not .deferredPipelines or
           not .deferredPipelines.options.shaderFallbacks or
           not ShaderKey.samplesOf(key.bits) or
           key.pass() == .VisibilityResolve
        {
            return exact != missing ? exact : cache.add(key, try .compile(key))
        }

        if exact != missing and try .materialPipelineReady(exact, cache, optional: true)
        {
            return exact
        }

        let shader = key.fallback()
        let state  = ShaderKey.DoubleSidedBit | ShaderKey.MirroredBit | ShaderKey.SamplesMask

        // Use the same entry before and after the image becomes resident.
        // Its shader reads coverage through the material table, so a new
        // sampled texture does not invalidate this already drawable pipeline.
        let neutral  = ShaderKey{shader.bits | (key.bits & state)}
        var fallback = cache.find(neutral)
        if fallback == missing
        {
            let pipeline = ShaderKey{neutral.bits | ShaderKey.NeutralBit}
            fallback = cache.add(neutral, try .compile(pipeline, essential: true))
        }

        if neutral.bits == key.bits
        {
            return fallback
        }

        let neutralPipeline = try .deferredPipelines.pipeline(cache.handle(fallback))
        if not neutralPipeline.cookError.isEmpty() and neutralPipeline.stageError
        {
            return exact != missing ? exact : cache.add(key, try .compile(key))
        }

        if not baseOnly and
           exact == missing and
           try .materialPipelineReady(fallback, cache, optional: true)
        {
            discard cache.add(key, try .compile(key))
        }

        return fallback
    }

    // Creates the forward pipeline of `pipelineKey`.
    //
    // Interactive Vulkan views queue the variant for its attachments. Devices using fallbacks
    // can draw from a baked neutral shader pair ([[ShaderKey.fallback]]).
    mtd compile(pipelineKey: ShaderKey, mesh = false, essential = false)->PipelineHandle fail
    {
        let key             = ShaderKey{pipelineKey.bits & ~ShaderKey.SamplesMask}
        let deferredSamples = ShaderKey.samplesOf(pipelineKey.bits)
        let pass            = key.pass()
        let neutralLayout   = (key.bits & ~(ShaderKey.DoubleSidedBit | ShaderKey.MirroredBit)) == key.fallback().bits
        let fallbackOnly    = key.has(ShaderKey.NeutralBit) or
                              (mesh and
                               neutralLayout and
                               (.deferredPipelines?.options.shaderFallbacks orelse false))
        let queue   = deferredSamples != 0
        let shaders = .forwardShaders(fallbackOnly ? key.fallback() : key, mesh, doubleSidedTask: fallbackOnly and key.has(ShaderKey.DoubleSidedBit))
        var neutral: ShaderTexts
        if not mesh and not fallbackOnly and key.fallback().bits != key.bits
        {
            neutral = .forwardShaders(key.fallback())
        }

        let attributes = forwardAttributes(key)

        // Shadow maps keep both faces unless the material requests front faces only.
        let shadow    = pass == .Shadow
        let paneDepth = pass == .TransmissionDepth
        let gbuffer   = pass == .GBuffer
        var desc      = PipelineDesc{shaders: {shaders.vertex, shaders.fragment, swagVertex: shaders.swagVertex, swagFragment: shaders.swagFragment, name: MaterialPipelineNames[cast(u64, pass)]},
                                     fallback: {neutral.vertex, neutral.fragment, swagVertex: neutral.swagVertex, swagFragment: neutral.swagFragment},
                                     attributes: attributes.toSlice(),
                                     cullMode: key.has(ShaderKey.DoubleSidedBit) ? .None : .Back,
                                     frontFace: key.has(ShaderKey.MirroredBit) ? .Clockwise : .CounterClockwise,
                                     depthCompare: pass == .Opaque ? .Equal : .Less,
                                     depthWrite: pass == .Depth or
                                                 pass == .Picking or
                                                 shadow or
                                                 paneDepth or
                                                 gbuffer or
                                                 (pass == .Transparent and key.alphaMode() != .Blend),
                                     colorWrite: pass != .Depth and not shadow and not paneDepth,
                                     alphaToCoverage: pass == .Depth and key.has(ShaderKey.MultisampleBit),
                                     blend: pass == .Transparent ? .Alpha : .Opaque}
        desc.pushConstantBytes = #sizeof(ForwardConstants)
        desc.dynamicFrontFace  = pass != .VisibilityResolve and (.device is VulkanDevice)

        if shadow
        {
            desc.attachments      = {noColor: true, samples: 1}
            desc.dynamicDepthBias = .device is VulkanDevice
            if not desc.dynamicDepthBias
            {
                desc.depthBias = .settings.shadows.depthBias
                desc.slopeBias = .settings.shadows.slopeBias
            }
        }

        if paneDepth
        {
            desc.attachments = {noColor: true, samples: 1}
        }

        if pass == .AlphaCapture
        {
            desc.attachments = {color: AlphaResources.weightFormat(.device.features()), samples: 1, colorCount: 2, extraColors: [.R16Float, .Rgba8, .Rgba8]}
            desc.blend       = .Additive
        }

        if pass == .ShadowFilter
        {
            desc.attachments = {color: .Rgba16Float, samples: 1}
            desc.cullMode    = .None
            desc.depthWrite  = true
        }

        // The visibility buffer stores the draw and triangle of the nearest surface with its depth.
        if pass == .Visibility
        {
            desc.attachments = {color: VisibilityPass.Format, samples: 1}
            desc.depthWrite  = true
        }

        // A resolve covers the scene color once per permutation, each pixel for one of them: it
        // reads no vertex and leaves depth alone.
        if pass == .VisibilityResolve
        {
            desc.attributes        = []
            desc.cullMode          = .None
            desc.depthTest         = false
            desc.depthWrite        = false
            desc.pushConstantBytes = #sizeof(VisibilityResolveConstants)
        }

        if pass == .Picking
        {
            desc.attachments = {color: .Rgba32Float, samples: 1}
        }

        // The G-buffer stores normals and motion, with diffuse reflectance on devices with a third output.
        if gbuffer
        {
            let target = ScreenSpaceLighting.gbufferDesc(0, 0, .device.features().maxColorImages >= 3, key.has(ShaderKey.VisibilityBit))
            desc.attachments = {color: target.format, samples: target.samples, colorCount: target.colorCount, extraColors: target.extraFormats}
        }

        if deferredSamples and not desc.attachments.samples
        {
            desc.attachments = {color: .Rgba16Float, samples: deferredSamples}
        }

        // A paged permutation fetches its vertices itself, from the packed page of each cluster
        // (shaders/clusterpage.glsl).
        if key.has(ShaderKey.PagedBit)
        {
            desc.attributes        = []
            desc.pushConstantBytes = #sizeof(PagedConstants)
        }

        // The mesh permutation fetches its vertices itself, from the cluster records
        // (shaders/meshclusters.glsl). Indexed draws cover its preparation.
        if mesh
        {
            desc.shaders = {glslTask: shaders.task, glslMesh: shaders.mesh, glslFragment: shaders.fragment, name: MaterialPipelineNames[cast(u64, pass)],
                            swagTask: shaders.swagTask, swagMesh: shaders.swagMesh, swagFragment: shaders.swagFragment}
            desc.fallback          = {}
            desc.attributes        = []
            desc.pushConstantBytes = #sizeof(MeshForwardConstants)
            return .deferredPipelines ? try .deferredPipelines.queueMaterialPipeline(desc) : try .device.createPipeline(desc)
        }

        if key.has(ShaderKey.DeformedBit)
        {
            var storage: DeformedPipelineDesc
            let prepared = .deformation.preparePipeline(desc, ref storage)
            return queue ? try .deferredPipelines!.queueMaterialPipeline(prepared, essential) : try .device.createPipeline(prepared)
        }

        return queue ? try .deferredPipelines!.queueMaterialPipeline(desc, essential) : try .device.createPipeline(desc)
    }

    // Keep an optional effect on its existing fallback while its shader cooks.
    mtd optionalCompute(desc: ComputePipelineDesc)->PipelineHandle fail
    {
        if let device = .deferredPipelines
        {
            return device.adoptCompute(desc)
        }

        return try .device.createComputePipeline(desc)
    }

    mtd materialPipelineReady(index: u32, cache: *const PipelineCache, optional = false)->bool fail
    {
        if optional and
           .deferredPipelines and
           index != PipelineCache.Missing and
           cache.key(index).pass() == .VisibilityResolve and
           not .visibilityTiles.ready()
        {
            return false
        }

        return not .deferredPipelines or
               index == PipelineCache.Missing or
               try .deferredPipelines.materialPipelineReady(cache.handle(index), optional)
    }

    mtd createAlphaPipelines() fail
    {
        let shaders = alphaShaders()
        let clear   = try .device.createComputePipeline({shaders: alphaClearShaders(shaders.clear), pushConstantBytes: cast(u32, #sizeof(Shading.AlphaClearPush))})
        defer #fail .device.destroyPipeline(clear)
        .alphaResolvePipeline = try .device.createPipeline(alphaResolveDesc(shaders.resolveVertex, shaders.resolveFragment))
        .alphaClearPipeline   = clear
    }
}

impl Renderer
{
    // Returns the GLSL text of the stage that empties the exact alpha layers.
    func alphaClearSource()->String
    {
        var result = String.from(AlphaShaderHeader)
        result += AlphaLayerSource
        result += #run shaderText(#include("shaders/alphaclear.comp"))
        return result
    }

    // Returns the description of the resolve of the exact alpha layers.
    func alphaResolveDesc(vertex, fragment: string)->PipelineDesc
    {
        return {shaders: {vertex, fragment, swagVertex: CoverAlphaSwag, swagFragment: ResolveAlphaSwag, name: "alpharesolve.frag"},
                cullMode: .None, depthTest: false, depthWrite: false, blend: .Alpha,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.AlphaResolvePush))}
    }

    // Returns the stages of the exact alpha layers: the compute stage that clears them, then the
    // vertex and fragment stages of their resolve.
    func alphaShaders()->{clear, resolveVertex, resolveFragment: String}
    {
        var header = String.from(AlphaShaderHeader)
        header += AlphaLayerSource
        var resolveVertex = String.from("#version 450\n")
        resolveVertex += AlphaResolvePass.ShaderLayout
        resolveVertex += #run shaderText(#include("shaders/alpharesolve.vert"))
        var resolveFragment = #move header
        resolveFragment += AlphaResolvePass.ShaderLayout
        resolveFragment += #run shaderText(#include("shaders/alpharesolve.frag"))
        return {alphaClearSource(), #move resolveVertex, #move resolveFragment}
    }

    // Returns the stage that empties the exact alpha layers, from its GLSL text.
    func alphaClearShaders(glsl: string)->ShaderSources
    {
        const Clear = #run kept(swagStage("clearAlphaLayers", [SwagCommon, SwagAlphaLayers, swagFile("alphaclear.swg", #include("shaders/alphaclear.swg"))]))
        return {glslCompute: glsl, swagCompute: Clear, name: "alphaclear.comp"}
    }
}

private impl Renderer
{
    const SwagAlphaResolve = #run swagFile("alpharesolve.swg", #include("shaders/alpharesolve.swg"))
    const CoverAlphaSwag   = #run kept(swagStage("coverAlphaRegion", [SwagCommon, SwagFullScreen, SwagAlphaLayers, SwagAlphaResolve]))
    const ResolveAlphaSwag = #run kept(swagStage("resolveAlphaLayers", [SwagCommon, SwagFullScreen, SwagAlphaLayers, SwagAlphaResolve]))

    const VertexShader = #run shaderText(#include("shaders/forward.vert"))

    const FragmentShader = #run shaderText(#include("shaders/forward.frag"))

    const MaterialRecordSource = #run shaderText(#include("shaders/materialrecord.glsl"))
    const MaterialSource       = #run shaderText(#include("shaders/material.glsl"))

    const FrameRecordSource = #run shaderText(#include("shaders/framerecord.glsl"))
    const DrawRecordSource  = #run shaderText(#include("shaders/drawrecord.glsl"))
    const WindFieldSource   = #run shaderText(WindSample.shaderSource(.Glsl))
    const WindVertexSource  = #run shaderText(#include("shaders/windvertex.glsl"))

    const PreludeSource = #run preludeSource()

    func preludeSource()->string
    {
        var result = String.from(WindFieldSource)
        result += FrameRecordSource
        result += DrawRecordSource
        result += shaderText(#include("shaders/prelude.glsl"))
        result += WindVertexSource
        return kept(result)
    }

    const BrdfSource = #run shaderText(#include("../lighting/shaders/brdf.glsl"))

    const BackgroundVertex = #run shaderText(#include("shaders/background.vert"))

    const BackgroundShader = #run shaderText(#include("shaders/background.frag"))
    const BackgroundSwag   = #run kept(swagStage("paintBackground", [SwagCommon, SwagIbl, SwagFrame, swagFile("background.swg", #include("shaders/background.swg"))]))

    const CopyShader = #run shaderText(#include("shaders/copy.frag"))
    const CopySwag   = #run swagShader("copyScene", "copy.swg", #include("shaders/copy.swg"))

    const ToneMapShader = #run shaderText(#include("shaders/tonemap.frag"))
    const ToneMapSwag   = #run swagShader("presentScene", "tonemap.swg", #include("shaders/tonemap.swg"))

    const ResolveShader = #run shaderText(#include("shaders/sceneresolve.frag"))
    const ResolveSwag   = #run swagShader("resolveScene", "sceneresolve.swg", #include("shaders/sceneresolve.swg"))

    const ProbesSource = #run shaderText(#include("../lighting/shaders/probes.glsl"))

    const ProbesForward = #run shaderText(#include("../lighting/shaders/probesforward.glsl"))

    const ForwardOcclusion = #run shaderText(#include("shaders/forwardocclusion.glsl"))

    const ForwardGlass = #run shaderText(#include("shaders/glassreflections.glsl"))

    const ComposeVertex = #run shaderText(#include("shaders/compose.vert"))

    const ComposeShader = #run shaderText(#include("shaders/compose.frag"))

    const SwagCompose     = #run swagFile("compose.swg", #include("shaders/compose.swg"))
    const PlaceViewSwag   = #run kept(swagStage("placeView", [SwagCommon, SwagFullScreen, SwagCompose]))
    const ComposeViewSwag = #run kept(swagStage("composeView", [SwagCommon, SwagFullScreen, SwagCompose]))

    const VisibilitySource = #run shaderText(#include("shaders/visibility.glsl"))

    const MeshClustersSource = #run shaderText(#include("shaders/meshclusters.glsl"))

    const TaskShader = #run shaderText(#include("shaders/forward.task"))

    const MeshShader = #run shaderText(#include("shaders/forward.mesh"))
}

internal impl Renderer
{
    // Returns the forward shaders of `key`, with task and mesh stages instead of the vertex stage
    // when `mesh` is set. The neutral task still needs the two-sided raster state for cone culling.
    mtd forwardShaders(key: ShaderKey, mesh = false, doubleSidedTask = false)->ShaderTexts
    {
        // The shading passes read the light grid from a storage buffer of the bindless table.
        let pass   = key.pass()
        let lights = .lighting and
                     (pass == .Opaque or
                      pass == .Transparent or
                      pass == .AlphaCapture or
                      pass == .VisibilityResolve)
        let header    = pass == .AlphaCapture ? AlphaShaderHeader : "#version 450\n"
        let depthOnly = pass == .Shadow and key.alphaMode() == .Opaque
        var defines   = String.from(depthOnly ? "#define PRISM_DEPTH_ONLY\n" : "")
        defines += PreludeSource
        if lights
        {
            defines += "#define PRISM_LIGHTS\n"
        }

        if lights and key.has(ShaderKey.PunctualOnlyBit)
        {
            defines += "#define PRISM_PUNCTUAL_ONLY\n"
        }

        if lights and key.has(ShaderKey.NoShadowMapsBit)
        {
            defines += "#define PRISM_NO_SHADOW_MAPS\n"
        }

        if lights and key.has(ShaderKey.PointLightsOnlyBit)
        {
            defines += "#define PRISM_POINT_LIGHTS_ONLY\n"
        }

        if lights and (key.has(ShaderKey.FilteredLightBit) or key.bits == key.fallback().bits)
        {
            defines += "#define PRISM_FILTERED_SHADOWS\n"
        }

        defines += shaderDefines(key)
        if pass == .GBuffer and key.has(ShaderKey.VisibilityBit)
        {
            defines += "#define GBUFFER_VISIBILITY\n"
        }

        if lights and key.has(ShaderKey.ProbesBit)
        {
            defines += "#define PRISM_PROBES\n"
        }

        var result: #returntype
        var stages = swagSurfaceStages(key, .device.features().maxColorImages >= 3, lights, .device.features().fragmentStores, mesh, doubleSidedTask or key.has(ShaderKey.DoubleSidedBit))
        result.swagVertex   = #move stages.vertex
        result.swagFragment = #move stages.fragment
        result.swagTask     = #move stages.task
        result.swagMesh     = #move stages.mesh

        if pass == .VisibilityResolve
        {
            // A resolve covers the tiles of its permutation and fetches the surface of each pixel
            // the classification decoded (shaders/visibility.glsl).
            result.vertex   = String.from(VisibilityTiles.VertexSource)
            result.fragment = String.from(header)
            result.fragment += "#define PRISM_VISIBILITY_PUSH\n"
            result.fragment += defines
            result.fragment += ClusterPagePool.Source
            result.fragment += VisibilityRaster.DrawsSource
            result.fragment += VisibilitySource
        }
        else if mesh
        {
            // The task stage culls the clusters of a run and the mesh stage places their meshlets
            // as the vertex stage does (shaders/forward.task, shaders/forward.mesh).
            var stage = String.from("#define PRISM_MESH_PUSH\n")
            stage += defines
            if key.has(ShaderKey.PagedBit)
            {
                stage += ClusterPagePool.Source
            }

            stage       += MeshClustersSource
            result.task = String.from(header)
            result.task += "#define PRISM_FORWARD_TASK\n"
            if doubleSidedTask
            {
                result.task += "#define DOUBLE_SIDED\n"
            }

            result.task     += stage
            result.task     += TaskShader
            result.mesh     = String.from(header)
            result.mesh     += "#define PRISM_FORWARD_MESH\n"
            result.mesh     += stage
            result.mesh     += MeshShader
            result.fragment = String.from(header)
            result.fragment += "#define PRISM_FORWARD_FRAGMENT\n"
            result.fragment += "#define PRISM_MESH_PUSH\n"
            result.fragment += defines
        }
        else
        {
            result.vertex = String.from(header)
            result.vertex += "#define PRISM_FORWARD_VERTEX\n"
            if key.has(ShaderKey.DeformedBit)
            {
                result.vertex += "#define PRISM_DEFORMED_PUSH\n"
            }

            if key.has(ShaderKey.PagedBit)
            {
                result.vertex += "#define PRISM_PAGE_PUSH\n"
            }

            result.vertex += defines
            if key.has(ShaderKey.DeformedBit)
            {
                result.vertex += DeformationResources.VertexSource
            }

            if key.has(ShaderKey.PagedBit)
            {
                result.vertex += ClusterPagePool.Source
            }

            result.vertex   += VertexShader
            result.fragment = String.from(header)
            result.fragment += "#define PRISM_FORWARD_FRAGMENT\n"
            result.fragment += defines
        }

        // An opaque caster has no material or coverage test. Keep its exact
        // position calculation without exporting the surface to the rasterizer.
        if depthOnly
        {
            result.fragment = String.from("#version 450\nvoid main() {}\n")
            return result
        }

        if pass == .AlphaCapture
        {
            result.fragment += AlphaLayerSource
            result.fragment += #run shaderText(#include("shaders/alphacapture.glsl"))
        }

        if pass == .GBuffer and .device.features().maxColorImages >= 3
        {
            result.fragment += "#define GBUFFER_REFLECTANCE\n"
        }

        result.fragment += BrdfSource
        result.fragment += Environment.glslSource()
        if lights
        {
            // The transparent surfaces, which no depth marks, mark the pages of the virtual shadow
            // maps they read, where fragment shaders can write.
            if (pass == .Transparent or pass == .AlphaCapture) and .device.features().fragmentStores
            {
                result.fragment += "#define PRISM_VIRTUAL_MARKS\n#define PRISM_SURFACE_MARKS\n"
            }

            result.fragment += LightGrid.glslSource()
        }

        if lights and key.has(ShaderKey.ProbesBit)
        {
            result.fragment += ProbesForward
            result.fragment += ProbesSource
            if (pass == .Transparent or pass == .AlphaCapture) and key.alphaMode() == .Blend
            {
                result.fragment += "#define PRISM_TRANSPARENT_OCCLUSION\n"
                result.fragment += TransparentVisibilityPass.EmissionSource
                result.fragment += ForwardOcclusion
            }
        }

        result.fragment += #run shaderText(#include("shaders/depthguide.glsl"))
        if pass == .Transparent and (key.features() & .Transmission)
        {
            result.fragment += ForwardGlass
        }

        if pass == .Transparent or pass == .AlphaCapture
        {
            result.fragment += "#ifdef prismTexture3D\n"
            if not lights
            {
                result.fragment += LightGrid.heightIntegralSource()
            }

            result.fragment += #run shaderText(#include("postprocess/shaders/fogtail.glsl"))
            result.fragment += "#endif\n"
        }

        result.fragment += #run shaderText(#include("shaders/blendedfog.glsl"))

        result.fragment += MaterialRecordSource
        result.fragment += TerrainMacroSource
        result.fragment += MaterialSource
        result.fragment += FragmentShader
        return result
    }
}

// Returns the GLSL `#define` lines that select the code of `key`.
private func shaderDefines(key: ShaderKey)->String
{
    const SlotNames: [TextureSlotCount] string = ["BASE_COLOR", "METALLIC_ROUGHNESS", "NORMAL", "OCCLUSION", "EMISSIVE",
                                                  "CLEARCOAT", "CLEARCOAT_ROUGHNESS", "CLEARCOAT_NORMAL",
                                                  "SHEEN_COLOR", "SHEEN_ROUGHNESS", "TRANSMISSION", "THICKNESS",
                                                  "SPECULAR", "SPECULAR_COLOR", "IRIDESCENCE", "IRIDESCENCE_THICKNESS",
                                                  "ANISOTROPY", "DIFFUSE_TRANSMISSION", "DIFFUSE_TRANSMISSION_COLOR", "OPACITY"]
    const FeatureNames: [12] string = ["UNLIT", "IOR", "SPECULAR", "CLEARCOAT", "SHEEN", "TRANSMISSION", "VOLUME",
                                       "IRIDESCENCE", "ANISOTROPY", "DISPERSION", "DIFFUSE_TRANSMISSION", "TEXTURE_TRANSFORM"]
    const PassNames: [11] string = ["PASS_DEPTH", "PASS_OPAQUE", "PASS_TRANSPARENT", "PASS_DEPTH\n#define PASS_SHADOW",
                                    "PASS_GBUFFER", "PASS_SHADOW_FILTER", "PASS_PICKING", "PASS_DEPTH\n#define PASS_TRANSMISSION_DEPTH",
                                    "PASS_TRANSPARENT\n#define PASS_ALPHA_CAPTURE", "PASS_DEPTH\n#define PASS_VISIBILITY",
                                    "PASS_OPAQUE\n#define PASS_VISIBILITY_RESOLVE"]
    const AlphaNames: [3] string = ["ALPHA_OPAQUE", "ALPHA_MASK", "ALPHA_BLEND"]

    var result: String
    if key.bits == key.fallback().bits or key.pass() == .ShadowFilter
    {
        result += "#define FALLBACK_MATERIAL\n"
    }

    if key.has(ShaderKey.DielectricBit)
    {
        result += "#define MATERIAL_DIELECTRIC\n"
    }

    if key.has(ShaderKey.SurfaceLayersBit)
    {
        result += "#define PRISM_SURFACE_LAYERS\n"
    }

    if key.has(ShaderKey.GBufferNormalBit)
    {
        result += "#define REUSE_GBUFFER_NORMAL\n"
    }

    if key.has(ShaderKey.SharedOcclusionRoughnessBit)
    {
        result += "#define SHARED_OCCLUSION_ROUGHNESS\n"
    }

    if key.has(ShaderKey.SharedTransmissionColorBit)
    {
        result += "#define SHARED_TRANSMISSION_COLOR\n"
    }

    if key.has(ShaderKey.ViewTexturesBit)
    {
        result += "#define VIEW_TEXTURES\n"
    }

    if key.has(ShaderKey.FiberBit)
    {
        result += "#define MATERIAL_FIBER\n"
    }

    let mask = key.textureMask()
    for name, slot in SlotNames where mask & (1 << cast(u32, slot))
    {
        result += Format.toString("#define HAS_%_MAP\n", name)
    }

    let features = cast(u32, key.features())
    for name, bit in FeatureNames where features & (1 << cast(u32, bit))
    {
        result += Format.toString("#define MATERIAL_%\n", name)
    }

    result += Format.toString("#define %\n#define %\n", PassNames[cast(u64, key.pass())], AlphaNames[cast(u64, key.alphaMode())])
    result += Format.toString("#define TEXCOORD_SETS %\n", key.extraTexCoords() + 1)
    if key.has(ShaderKey.VertexColorBit)
    {
        result += "#define HAS_VERTEX_COLOR\n"
    }

    if key.has(ShaderKey.DoubleSidedBit)
    {
        result += "#define DOUBLE_SIDED\n"
    }

    if key.has(ShaderKey.FlatNormalBit)
    {
        result += "#define FLAT_NORMALS\n"
    }

    if key.has(ShaderKey.MultisampleBit)
    {
        result += "#define ALPHA_TO_COVERAGE\n"
    }

    if key.has(ShaderKey.DeformedBit)
    {
        result += "#define DEFORMED\n"
    }

    if key.has(ShaderKey.LevelFadeBit)
    {
        result += "#define LEVEL_FADE\n"
    }

    if key.has(ShaderKey.PagedBit)
    {
        result += "#define CLUSTER_PAGES\n"
    }

    return result
}

// Returns the streams of the vertices of a forward pass: the one that every primitive has, then the one of its other coordinates and of
// its color.
internal func forwardAttributes(key: ShaderKey)->Array!{VertexAttribute}
{
    var result: #returntype
    result.add([{location: 0, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.position))},
                {location: 1, format: .Float3, slot: 0, offset: cast(u32, #offsetof(Vertex.normal))},
                {location: 2, format: .Float2, slot: 0, offset: cast(u32, #offsetof(Vertex.texCoord))},
                {location: 3, format: .Float4, slot: 0, offset: cast(u32, #offsetof(Vertex.tangent))}])
    var offset = 0_u32
    for set in key.extraTexCoords()
    {
        result.add({location: 4 + set, format: .Float2, slot: 1, offset: offset})
        offset += 8
    }

    if key.has(ShaderKey.VertexColorBit)
    {
        result.add({location: 7, format: .Float4, slot: 1, offset: offset})
    }

    return result
}


internal impl Renderer
{
    func particleShaders(capture: bool)->ShaderTexts
    {
        const Vertex = #run shaderText(#include("particles/shaders/particle.vert"))
        const Fragment = #run shaderText(#include("particles/shaders/particle.frag"))
        const Particle = #run swagFile("particle.swg", #include("particles/shaders/particle.swg"))
        const Place = #run kept(swagStage("placeParticle", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle]))
        const Paint = #run kept(swagStage("paintParticle", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle]))
        const Capture = #run kept(swagStage("captureParticle", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle]))
        var result: #returntype
        result.vertex   = String.from("#version 450\n")
        result.vertex  += PreludeSource
        result.vertex  += Vertex
        result.fragment = String.from(capture ? AlphaShaderHeader : "#version 450\n")
        result.fragment += "#define PASS_TRANSPARENT\n#define ALPHA_BLEND\n#define PRISM_LIGHTS\n#define PRISM_FILTERED_SHADOWS\n"
        result.fragment += PreludeSource
        if capture
        {
            result.fragment += "#define PASS_ALPHA_CAPTURE\n"
            result.fragment += AlphaLayerSource
            result.fragment += #run shaderText(#include("shaders/alphacapture.glsl"))
        }

        result.fragment += BrdfSource
        result.fragment += Environment.glslSource()
        result.fragment += LightGrid.glslSource()
        result.fragment += ProbesForward
        result.fragment += ProbesSource
        result.fragment += #run shaderText(#include("postprocess/shaders/fogtail.glsl"))
        result.fragment += #run shaderText(#include("shaders/blendedfog.glsl"))
        result.fragment += Fragment
        result.swagVertex = String.from(Place)
        result.swagFragment = String.from(capture ? Capture : Paint)
        return result
    }
}
