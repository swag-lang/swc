#global public

using Core, Core.Math

// Creates a compute pipeline, or asks `adoption` for it when one is given.
internal func requestComputePipeline(device: IDevice, adoption: maybe Gpu.IPipelineAdoption, shaders: ShaderSources, pushBytes: u32 = ScreenDispatch.PushConstantBytes)->PipelineHandle fail
{
    let desc = ComputePipelineDesc{shaders: shaders, pushConstantBytes: pushBytes}
    return adoption ? adoption.adoptComputePipeline(desc) : try device.createComputePipeline(desc)
}

// Reports whether `device` is still building the pipelines of one of these effects, and asks for those it lacks.
//
// False as well when the device cannot prepare one, or failed to: the creation that follows reports why.
internal func buildsPipelines(device: IDevice, compute: [..] const ComputePipelineDesc, graphics: [..] const PipelineDesc = [])->bool
{
    let service = catch cast(maybe Gpu.IPipelineReadiness, device) orelse null
    if not service
    {
        return false
    }

    var pending = false
    for desc in compute
    {
        pending = service.computePipelineStatus(desc) == .Pending or pending
    }

    for desc in graphics
    {
        pending = service.graphicsPipelineStatus(desc) == .Pending or pending
    }

    return pending
}

// Asks for the pipelines of a pass together, so that they are built side by side, and fails while one is missing on a
// device thread that must not wait ([[Gpu.VulkanDevice.leavePipelinesToLanes]]).
internal func requirePipelines(device: IDevice, compute: [..] const ComputePipelineDesc, graphics: [..] const PipelineDesc = []) fail
{
    if device is VulkanDevice as vulkan where vulkan.leavesPipelinesToLanes() and buildsPipelines(device, compute, graphics)
    {
        fail Gpu.PipelinePendingError{"the pipelines of a pass are still being built"}
    }
}

impl Renderer
{
    // Starts building common fixed pipelines on the device's background pipeline lanes.
    // Material permutations, scene-dependent passes and the optional bloom and exposure
    // pipelines are requested by the scenes and views that use them.
    internal func preparePipelines(device: Gpu.IPipelinePreparation, features: DeviceFeatures)
        where ends any DebugDraw.Hud.groups
        where ends device
    {
        device.prepareGraphics(toneMapDesc())
        device.prepareGraphics(resolveDesc())
        device.prepareGraphics(copyDesc())
        device.prepareGraphics(backgroundDesc())
        device.prepareGraphics(compositionDesc())
        EnvironmentBaker.preparePipelines(device)
        if device.canCookStage() and AlphaResources.supports(features, 1, 1)
        {
            device.prepareCompute({shaders: AlphaClearShaders})
            device.prepareGraphics(alphaResolveDesc())
        }

        if features.compute and features.storageTextures and TextureFormat.Rgba16Float.supportsStorage()
        {
            device.prepareCompute({shaders: DownsampleShaders})
            device.prepareCompute({shaders: TransmissionRefreshShaders})
        }

        if features.sampledDepth
        {
            device.prepareCompute({shaders: StreamingOcclusion.DepthShaders})
        }

        prepareVisibilityPipelines(device, features)
        VisibilityTiles.queuePipelines(device, features)
        VisibilityRaster.queuePipelines(device, features)

        if features.compute and features.storageBuffers
        {
            device.prepareCompute({shaders: DeformationResources.PaletteShaders})
        }

        if ScreenSpaceLighting.supports(features)
        {
            ScreenSpaceLighting.preparePipelines(device, features)
            GlassReflectionPass.preparePipelines(device)
        }

        if Upscaler.supports(features)
        {
            Upscaler.preparePipelines(device)
        }

        if GlobalIllumination.supports(features)
        {
            GlobalIllumination.preparePipelines(device)
        }

        if TracedReflections.supports(features)
        {
            TracedReflections.preparePipelines(device)
        }

        VirtualShadowMaps.queuePipelines(device, features)
        if features.compute and features.storageBuffers
        {
            for pass in LightGrid.ClusterPassCount
            {
                device.prepareCompute({shaders: LightGrid.clusterShaders(pass), pushConstantBytes: cast(u32, #sizeof(Shading.LightClusterPush))})
            }
        }
    }
}

internal impl Renderer
{
    const DownsampleShaders = ShaderSources{
        compute: #run swagShader("downsampleLevel", "downsample.swg", #include("shaders/downsample.swg")),
        name: "downsample.comp"}

    const TransmissionRefreshShaders = ShaderSources{
        compute: #run swagShader("refreshTransmission", "transmissionrefresh.swg", #include("shaders/transmissionrefresh.swg")),
        name: "transmissionrefresh.comp"}

    // Returns the description of the output pass, which tone maps the scene color.
    func toneMapDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverOutputSwag, fragment: ToneMapSwag, name: "tonemap.frag"},
                cullMode: .None,
                depthTest: false,
                pushConstantBytes: cast(u32, #sizeof(Shading.TonemapPush))}
    }

    // Returns the description of the tone-mapped resolve of the multisampled scene color.
    func resolveDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverScreenSwag, fragment: ResolveSwag, name: "sceneresolve.frag"},
                cullMode: .None,
                depthTest: false,
                depthWrite: false,
                attachments: {color: .Rgba16Float, samples: 1, depth: false},
                pushConstantBytes: cast(u32, #sizeof(ResolveConstants))}
    }

    // Returns the description of the pass that copies the opaque scene for transmission.
    func copyDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverScreenSwag, fragment: CopySwag, name: "copy.frag"},
                cullMode: .None,
                depthTest: false,
                attachments: {color: .Rgba16Float, samples: 1, depth: false},
                pushConstantBytes: cast(u32, #sizeof(Shading.CopyPush))}
    }

    // Returns the description of the environment drawn behind the scene.
    func backgroundDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverFarPlaneSwag, fragment: BackgroundSwag, name: "background.frag"},
                pushConstantBytes: cast(u32, #sizeof(Shading.BackgroundPush)),
                cullMode: .None,
                depthCompare: .LessEqual,
                depthWrite: false}
    }

    // Returns the description of the pass that composes views into a destination.
    func compositionDesc()->PipelineDesc
    {
        return {shaders: {vertex: PlaceViewSwag, fragment: ComposeViewSwag, name: "compose.frag"},
                cullMode: .None, depthTest: false, depthWrite: false, pushConstantBytes: cast(u32, #sizeof(Shading.ComposePush))}
    }

    // Returns the pipeline cache index that draws `gpu` in `pass`, compiling it on first use.
    // A `deformed` draw skins and morphs its vertices first; a `paged` draw reads a packed cluster
    // page of the page pool ([[ClusterPagePool]]).
    mtd pipelineFor(gpu: *GpuPrimitive, requested: ShadingPass, mirrored: bool, deformed: bool, cellFade: bool = false, paged: bool = false, baseOnly = false, plainGBuffer = false, motionOnly = false, profileParent: ProfileJob = {})->u32 fail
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

        let samples = .deferredPipelines?.supportedSamples(.drawSamples) orelse .drawSamples
        Swag.assert(not motionOnly or integratedCapture, "the motion alone is captured with the identity")
        var key = ShaderKey.forPass(bits, motionOnly ? .Visibility : pass, mirrored, samples > 1)
        key.drawPages = .viewPreparation.drawPages
        key.virtualBaseColor = not .virtualTextureMounts.isEmpty() and
                               .materialTable[gpu.material].virtualBaseColor != 0 and
                               not (textures & (1_u64 << cast(u32, TextureSlot.BaseColor)))
        if motionOnly
        {
            key = ShaderKey.motionOf(key)
        }
        else if integratedCapture
        {
            key.bits |= ShaderKey.VisibilityBit
        }

        // Cutouts can discard neighboring samples before filtering their normal.
        // Clearcoat still needs the triangle's own normal-map derivatives.
        let normalMap = 1_u32 << cast(u32, TextureSlot.Normal)
        if pass == .VisibilityResolve and
           .visibilityJoinsGBuffer and
           key.textureMask() & normalMap and
           key.alphaMode() == .Opaque and
           not (key.features() & .Clearcoat)
        {
            key.bits |= ShaderKey.GBufferNormalBit
        }

        if pass == .Opaque and .viewPreparation.opaqueSunOnly
        {
            key.bits |= ShaderKey.OpaqueSunOnlyBit
        }

        let shades = pass == .Opaque or
                     pass == .Transparent or
                     pass == .AlphaCapture or
                     pass == .VisibilityResolve
        if shades or (pass == .GBuffer and not motionOnly) or .materials[gpu.material].displaced
        {
            key.materialShader = .materials[gpu.material].materialShader
            key.relief         = .materials[gpu.material].relief
        }

        if pass == .VisibilityResolve
        {
            // The resolve decodes three vertices in each pixel: leave out what the surface does not need. A cutout keeps the color in its
            // key, which tells the software rasterization what its coverage can read.
            key.wind = gpu.sways
            if not .materials[gpu.material].readsColor and key.alphaMode() != .Mask
            {
                key.bits &= ~ShaderKey.VertexColorBit
            }
        }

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

        key.storedSurface = .splitVisibilityActive and not .materials[gpu.material].displaced and key.storesStandardSurface()
        if key.storedSurface and .materialTable[gpu.material].iris.x > 0
        {
            key.storedSurface = false
        }

        // The resolve then fills the G-buffer, which holds no normal for it to read.
        if key.storedSurface and .materialOnceActive
        {
            key.bits = (key.bits & ~ShaderKey.GBufferNormalBit) | ShaderKey.GuidesBit
        }

        if .globalIllumination.active and shades and not key.storedSurface
        {
            key.bits |= ShaderKey.ProbesBit
        }

        if .punctualOnly and shades and not key.storedSurface
        {
            key.bits |= ShaderKey.PunctualOnlyBit
        }

        if .thinShadows and shades and not key.storedSurface
        {
            key.bits |= ShaderKey.FilteredLightBit
        }

        if .lighting and shades and not key.storedSurface and not .settings.shadows.enabled
        {
            key.bits |= ShaderKey.NoShadowMapsBit
            if .pointLightsOnly
            {
                key.bits |= ShaderKey.PointLightsOnlyBit
            }
        }

        if .deferredPipelines and pass != .Picking
        {
            let singleSample = pass == .Shadow or pass == .ShadowFilter or
                               pass == .GBuffer or pass == .Visibility or
                               pass == .TransmissionDepth or pass == .AlphaCapture
            let passSamples = singleSample ? 1 : samples
            key.bits |= ShaderKey.samplesBits(passSamples)
        }

        // Keep persistent views' caster variants separate for backends that bake the bias.
        if pass == .Shadow and .activeView.isValid()
        {
            let cache = ref .viewState.shadowPipelines
            return try .drawableMaterial(cache, ref .materials[gpu.material], gpu.shown, key, cache.find(key), baseOnly, profileParent)
        }

        let previous = gpu.pipelines[slot]
        if previous != PipelineCache.Missing and .pipelines.key(previous).matches(key)
        {
            return try .drawableMaterial(ref .pipelines, ref .materials[gpu.material], gpu.shown, key, previous, baseOnly, profileParent)
        }

        let index = try .drawableMaterial(ref .pipelines, ref .materials[gpu.material], gpu.shown, key, .pipelines.find(key), baseOnly, profileParent)
        if .pipelines.key(index).matches(key)
        {
            gpu.pipelines[slot] = index
        }

        return index
    }

    // Returns the variant to draw for `key`, and requests the exact one. The shared fallback goes first
    // in the queue: otherwise a cold scene can show only its sky while resident geometry waits behind
    // many expensive cooks.
    //
    // A surface that is already in the picture, `shown`, stays there with the fallback. Another one waits for
    // its own pipeline when its shaders are in the cache.
    mtd drawableMaterial(cache: *PipelineCache, material: *GpuMaterial, shown: bool, key: ShaderKey, exact: u32, baseOnly: bool, profileParent: ProfileJob = {})->u32 fail
    {
        let missing = PipelineCache.Missing
        if key.has(ShaderKey.MirroredBit) and .device.features().dynamicFrontFace
        {
            // Use the canonical material and its fallback readiness. The draw index still encodes winding.
            let normal   = ShaderKey{key.bits & ~ShaderKey.MirroredBit, key.drawPages, key.virtualBaseColor, key.materialShader, key.storedSurface, key.relief, key.wind}
            let original = exact == missing ? cache.find(normal) : cache.canonicalIndex(exact)
            let drawable = try .drawableMaterial(cache, material, shown, normal, original, baseOnly, profileParent)
            return exact != missing and drawable == original ? exact : cache.mirroredIndex(drawable)
        }

        if not .deferredPipelines or
           not .deferredPipelines.usesFallbackShaders() or
           not ShaderKey.samplesOf(key.bits)
        {
            return exact != missing ? exact : cache.add(key, try .compile(key, profileParent: profileParent))
        }

        // The resolve has no neutral permutation: the forward pass shades the surface until it is there.
        let resolves = key.pass() == .VisibilityResolve
        let camera   = resolves or isCameraPass(key.pass())
        let last     = ref material.readyPipelines[cast(u32, key.pass()) * 2 + (key.has(ShaderKey.DeformedBit) or key.has(ShaderKey.PagedBit) ? 1 : 0)]
        if exact != missing and try .materialPipelineReady(exact, cache, optional: true)
        {
            if camera
            {
                deref last = exact + 1
            }

            return exact
        }

        if resolves
        {
            let own = exact != missing ? exact : cache.add(key, try .compile(key, profileParent: profileParent))
            return try .keepsLast(deref last, cache, key) ? deref last - 1 : own
        }

        let shader = key.fallback()
        let state  = ShaderKey.DoubleSidedBit | ShaderKey.MirroredBit | ShaderKey.SamplesMask

        // Use the same entry before and after the image becomes resident.
        // Its shader reads coverage through the material table, so a new
        // sampled texture does not invalidate this already drawable pipeline.
        let neutral  = ShaderKey{shader.bits | (key.bits & state), key.drawPages, key.virtualBaseColor}
        var fallback = cache.find(neutral)
        if fallback == missing
        {
            let pipeline = ShaderKey{neutral.bits | ShaderKey.NeutralBit, neutral.drawPages, neutral.virtualBaseColor}
            fallback = cache.add(neutral, try .compile(pipeline, essential: true, profileParent: profileParent))
        }

        if neutral.matches(key)
        {
            return fallback
        }

        if try .deferredPipelines.hasPipelineStageFailure(cache.handle(fallback))
        {
            return exact != missing ? exact : cache.add(key, try .compile(key, profileParent: profileParent))
        }

        if baseOnly
        {
            return fallback
        }

        // The lanes build the fallbacks first, whatever the order of the requests.
        let own = exact != missing ? exact : cache.add(key, try .compile(key, profileParent: profileParent))

        if not camera
        {
            return fallback
        }

        if try .keepsLast(deref last, cache, key)
        {
            return deref last - 1
        }

        // The fallback stands in for a compilation. A material whose shaders are in the cache only
        // waits for the driver: the camera draws the surface once its own pipeline is there. One
        // that is already in the picture stays there.
        return shown or .deferredPipelines.isCompiling(cache.handle(own)) ? fallback : own
    }

    // Reports whether a surface keeps its look with `last`, one more than the index of its last ready
    // pipeline, while that of `key` is built, provided it has not failed since it was drawn.
    private mtd keepsLast(last: u32, cache: *const PipelineCache, key: ShaderKey)->bool fail
    {
        if last == 0
        {
            return false
        }

        let previous = cache.key(last - 1)
        var wanted = key
        if not previous.storedSurface and key.storedSurface
        {
            // The stored key omits lighting: compare an older complete resolve against this view's lighting.
            let lighting = ShaderKey.ProbesBit | ShaderKey.FilteredLightBit | ShaderKey.PunctualOnlyBit |
                           ShaderKey.NoShadowMapsBit | ShaderKey.PointLightsOnlyBit
            wanted.bits |= .visibilityLightKey(key).bits & lighting
            wanted.storedSurface = false
        }
        return previous.sharesLook(wanted) and try .materialPipelineReady(last - 1, cache, optional: true)
    }

    // Passes that draw a surface only once all its pipelines are ready ([[cameraPipelinesReady]]).
    func isCameraPass(pass: ShadingPass)->bool
    {
        switch pass
        {
        case .Depth, .Opaque, .GBuffer, .Visibility, .Transparent: return true
        default: return false
        }
    }

    // Creates the forward pipeline of `pipelineKey`.
    //
    // Interactive Vulkan views queue the variant for its attachments. Devices using fallbacks
    // can draw from a baked neutral shader pair ([[ShaderKey.fallback]]).
    mtd compile(pipelineKey: ShaderKey, mesh = false, essential = false, profileParent: ProfileJob = {})->PipelineHandle fail
    {
        let preparation = profileParent.isValid() ? .frameProfiler.beginJob("prepare material pipeline", profileParent) : ProfileJob{}
        defer .frameProfiler.endJob(preparation)
        let key             = ShaderKey{pipelineKey.bits & ~ShaderKey.SamplesMask, pipelineKey.drawPages, pipelineKey.virtualBaseColor, pipelineKey.materialShader, pipelineKey.storedSurface, pipelineKey.relief, pipelineKey.wind}
        let deferredSamples = ShaderKey.samplesOf(pipelineKey.bits)
        let pass            = key.pass()
        let neutralLayout   = not key.materialShader and (key.bits & ~(ShaderKey.DoubleSidedBit | ShaderKey.MirroredBit)) == key.fallback().bits
        let fallbackOnly    = key.has(ShaderKey.NeutralBit) or
                              (mesh and
                               neutralLayout and
                               (.deferredPipelines?.usesFallbackShaders() orelse false))
        let queue   = deferredSamples != 0
        var shaders = key.storedSurface ? surfaceStages(key, false, false, .device.features().fragmentStores, false, false, capture: true) :
                      .forwardShaders(fallbackOnly ? key.fallback() : key, mesh, doubleSidedTask: fallbackOnly and key.has(ShaderKey.DoubleSidedBit))
        if key.storedSurface and key.materialShader
        {
            linkMaterialShader(ref shaders.fragment, .materialShaderSources[key.materialShader - 1].toString())
        }
        var neutral: ShaderTexts
        if not key.storedSurface and not mesh and not fallbackOnly and not key.fallback().matches(key)
        {
            neutral = .forwardShaders(key.fallback())
        }

        let attributes = forwardAttributes(key)

        // Shadow maps keep both faces unless the material requests front faces only.
        let shadow    = pass == .Shadow
        let paneDepth = pass == .TransmissionDepth
        let gbuffer   = pass == .GBuffer
        var desc      = PipelineDesc{shaders: {vertex: shaders.vertex.toString(), fragment: shaders.fragment.toString(), name: MaterialPipelineNames[cast(u64, pass)]},
                                     fallback: {vertex: neutral.vertex.toString(), fragment: neutral.fragment.toString()},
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
        let features = .device.features()
        desc.pushConstantBytes = #sizeof(Shading.ForwardPush)
        desc.dynamicFrontFace  = pass != .VisibilityResolve and features.dynamicFrontFace

        if shadow
        {
            desc.attachments      = {noColor: true, samples: 1}
            desc.dynamicDepthBias = features.dynamicDepthBias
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
            desc.topology          = .Points
            desc.cullMode          = .None
            desc.depthTest         = false
            desc.depthWrite        = false
            desc.pushConstantBytes = #sizeof(Shading.VisibilityResolvePush)
            if key.storedSurface
            {
                desc.attachments = {color: .Rgba16Float, samples: 1}
                desc.colorWrite = false
                desc.shaders.name = "visibility.surface"
                if key.has(ShaderKey.GuidesBit)
                {
                    let target = ScreenSpaceLighting.gbufferDesc(0, 0, true, true)
                    desc.attachments = {color: target.format, samples: target.samples, colorCount: target.colorCount, extraColors: target.extraFormats}
                    desc.colorWrite  = true
                    desc.attachmentWriteMasks = [.All, .None, .All, .None]
                }
            }
        }

        if pass == .Picking
        {
            desc.attachments = {color: .Rgba32Float, samples: 1}
        }

        // The G-buffer stores normals and motion, with diffuse reflectance on devices with a third output.
        if gbuffer
        {
            let target = ScreenSpaceLighting.gbufferDesc(0, 0, features.maxColorImages >= 3, key.has(ShaderKey.VisibilityBit))
            desc.attachments = {color: target.format, samples: target.samples, colorCount: target.colorCount, extraColors: target.extraFormats}
            if key.isMotionOnly()
            {
                desc.attachmentWriteMasks = [.None, .All, .None, .All]
            }
        }

        if deferredSamples and not desc.attachments.samples
        {
            desc.attachments = {color: .Rgba16Float, samples: deferredSamples}
        }

        // A paged permutation fetches its vertices itself, from the packed page of each cluster
        // (shaders/pagedvertex.swg).
        if key.has(ShaderKey.PagedBit)
        {
            desc.attributes        = []
            desc.pushConstantBytes = #sizeof(Shading.PagedPush)
        }

        let creation = preparation.isValid() ? .frameProfiler.beginJob("create material pipeline", preparation) : ProfileJob{}
        defer .frameProfiler.endJob(creation)

        // The mesh permutation fetches its vertices itself, from the cluster records
        // (shaders/meshlets.swg). Indexed draws cover its preparation.
        if mesh
        {
            desc.shaders = {name: MaterialPipelineNames[cast(u64, pass)],
                            task: shaders.task.toString(), mesh: shaders.mesh.toString(), fragment: shaders.fragment.toString()}
            desc.fallback          = {}
            desc.attributes        = []
            desc.pushConstantBytes = #sizeof(Shading.MeshletPush)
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
        if let adoption = .pipelineAdoption
        {
            return adoption.adoptComputePipeline(desc)
        }

        return try .device.createComputePipeline(desc)
    }

    // Counts the material pipelines of this renderer by state. The observer of the device cannot tell
    // the views that share it apart.
    mtd countPipelines()->struct {pending, ready, failed: u32}
    {
        var result: #returntype
        let device = .deferredPipelines
        if not device
        {
            return result
        }

        for cache in [ref .pipelines, ref .meshPipelines]
        {
            for index in cast(u32, cache.count()) where cache.canonicalIndex(index) == index
            {
                let handle = cache.handle(index)
                let failed = catch device.hasPipelineStageFailure(handle) orelse true
                let ready  = failed ? false : catch device.materialPipelineReady(handle, optional: true) orelse false
                if failed
                {
                    result.failed += 1
                }
                else if ready
                {
                    result.ready += 1
                }
                else
                {
                    result.pending += 1
                }
            }
        }

        return result
    }

    mtd materialPipelineReady(index: u32, cache: *const PipelineCache, optional = false)->bool fail
    {
        if optional and
           .pipelineAdoption and
           index != PipelineCache.Missing and
           cache.key(index).pass() == .VisibilityResolve and
           not .resolvesVisibility()
        {
            return false
        }

        // A layered material lights itself, after another pipeline that gives its surface to the screen-space passes.
        if .deferredPipelines and index != PipelineCache.Missing and cache == ref .pipelines and .recordsApart(cache.key(index))
        {
            if not try .deferredPipelines.materialPipelineReady(cache.handle(try .surfaceCaptureOf(index)), optional)
            {
                return false
            }
        }

        return not .deferredPipelines or
               index == PipelineCache.Missing or
               try .deferredPipelines.materialPipelineReady(cache.handle(index), optional)
    }

    // The alpha passes are optional when their stages are absent from an offline installation.
    mtd bakedAlphaStagesAvailable(storageBytes: u64)->bool
    {
        if .device is VulkanDevice as device
        {
            if let store = device.shaderStore()
            {
                let clear    = store.specializeCompute(AlphaClearShaders.compute.wholeText(), storageBytes, false)
                let resolve  = alphaResolveDesc().shaders
                let vertex   = resolve.vertex.wholeText()
                let fragment = resolve.fragment.wholeText()
                let stages: [3] ShaderTextSource = [{clear, .Compute, AlphaClearShaders.name, localCacheOnly: true},
                                                    {vertex, .Vertex, resolve.name, localCacheOnly: true},
                                                    {fragment, .Fragment, resolve.name, localCacheOnly: true}]
                for stage in stages
                {
                    if store.findStage(stage).origin == .Missing
                    {
                        return false
                    }
                }

                return true
            }
        }

        return false
    }

    mtd createAlphaPipelines() fail
    {
        let clear = try .device.createComputePipeline({shaders: AlphaClearShaders, pushConstantBytes: cast(u32, #sizeof(Shading.AlphaClearPush))})
        defer #fail .device.destroyPipeline(clear)
        .alphaResolvePipeline = try .device.createPipeline(alphaResolveDesc())
        .alphaClearPipeline   = clear
    }
}

impl Renderer
{
    // The stage that empties the exact alpha layers.
    const AlphaClearShaders = ShaderSources{
        compute: #run stageOf("clearAlphaLayers", [SwagCommon, SwagAlphaLayers, swagFile("alphaclear.swg", #include("shaders/alphaclear.swg"))]),
        name: "alphaclear.comp"}

    // Returns the description of the resolve of the exact alpha layers.
    func alphaResolveDesc()->PipelineDesc
    {
        return {shaders: {vertex: CoverAlphaSwag, fragment: ResolveAlphaSwag, name: "alpharesolve.frag"},
                cullMode: .None, depthTest: false, depthWrite: false, blend: .Alpha,
                attachments: {color: .Rgba16Float, samples: 1},
                pushConstantBytes: cast(u32, #sizeof(Shading.AlphaResolvePush))}
    }
}

private impl Renderer
{
    const SwagAlphaResolve = #run swagFile("alpharesolve.swg", #include("shaders/alpharesolve.swg"))
    const CoverAlphaSwag   = #run stageOf("coverAlphaRegion", [SwagCommon, SwagFullScreen, SwagAlphaLayers, SwagAlphaResolve])
    const ResolveAlphaSwag = #run stageOf("resolveAlphaLayers", [SwagCommon, SwagFullScreen, SwagAlphaLayers, SwagAlphaResolve])

    const BackgroundSwag = #run stageOf("paintBackground", [SwagCommon, SwagIbl, SwagFrame,
                                                            swagFile("backgrounddata.swg", #include("shaders/backgrounddata.swg")),
                                                            swagFile("background.swg", #include("shaders/background.swg"))])

    const CopySwag = #run swagShader("copyScene", "copy.swg", #include("shaders/copy.swg"))

    const SwagTonemap     = #run swagFile("tonemap.swg", #include("shaders/tonemap.swg"))
    const CoverOutputSwag = #run stageOf("coverOutput", [SwagCommon, SwagFullScreen, SwagTonemap])
    const ToneMapSwag     = #run stageOf("presentScene", [SwagCommon, SwagFullScreen, SwagTonemap])

    const ResolveSwag = #run swagShader("resolveScene", "sceneresolve.swg", #include("shaders/sceneresolve.swg"))

    const SwagCompose     = #run swagFile("compose.swg", #include("shaders/compose.swg"))
    const PlaceViewSwag   = #run stageOf("placeView", [SwagCommon, SwagFullScreen, SwagCompose])
    const ComposeViewSwag = #run stageOf("composeView", [SwagCommon, SwagFullScreen, SwagCompose])
}

// A light variant of the visibility buffer that the device prepares, with the text it is asked for at each frame.
internal struct VisibilityLightRequest
{
    key:     ShaderKey
    shaders: ShaderTexts
}

internal impl Renderer
{
    // Reports whether the resolve of `key` needs another pipeline to fill the material images of the G-buffer.
    private mtd const recordsApart(key: ShaderKey)->bool => .materialOnceActive and key.pass() == .VisibilityResolve and not key.storedSurface

    // Returns the pipeline that evaluates the materials of the resolve `resolve` for the screen-space passes: itself when it
    // stores its surface.
    mtd surfaceCaptureOf(resolve: u32)->u32 fail
    {
        var key = .pipelines.key(resolve)
        if not .recordsApart(key)
        {
            return resolve
        }

        key.bits          = (key.bits & ~(ShaderKey.LightVariantBits | ShaderKey.GBufferNormalBit | ShaderKey.MirroredBit | ShaderKey.DoubleSidedBit)) | ShaderKey.GuidesBit
        key.storedSurface = true
        let found = .pipelines.find(key)
        return found != PipelineCache.Missing ? found : .pipelines.add(key, try .compile(key))
    }

    // Returns the G-buffer pipeline of a camera draw of `pipelines` that no resolve records in this frame. With `own`, none
    // will: it takes the one of its material.
    mtd unrecordedGBuffer(gpu: *GpuPrimitive, pipelines: CameraPipelines, own, mirrored, deformed, cellFade, paged: bool)->u32 fail
    {
        if pipelines.gbuffer == PipelineCache.Missing or not .pipelines.key(pipelines.gbuffer).isMotionOnly()
        {
            return pipelines.gbuffer
        }

        // Its depth and motion stay right until that one is there.
        let whole = try .pipelineFor(gpu, .GBuffer, mirrored, deformed, cellFade, paged, baseOnly: not own)
        return try .materialPipelineReady(whole, ref .pipelines, optional: true) ? whole : pipelines.gbuffer
    }

    // The light variant is a property of the view and draw-table layout, not of a material.
    mtd const visibilityLightKey(source: ShaderKey)->ShaderKey
    {
        var key = source
        key.bits &= ShaderKey.VisibilityBit | (7_u64 << ShaderKey.PassShift)
        key.virtualBaseColor = false
        key.materialShader = 0
        key.relief = false
        key.wind = false
        key.storedSurface = false
        if .globalIllumination.active
        {
            key.bits |= ShaderKey.ProbesBit
        }
        if .punctualOnly
        {
            key.bits |= ShaderKey.PunctualOnlyBit
        }
        if .thinShadows
        {
            key.bits |= ShaderKey.FilteredLightBit
        }
        if .lighting and not .settings.shadows.enabled
        {
            key.bits |= ShaderKey.NoShadowMapsBit
            if .pointLightsOnly
            {
                key.bits |= ShaderKey.PointLightsOnlyBit
            }
        }

        return key
    }

    private func visibilityLightDesc(shaders: *const ShaderTexts)->PipelineDesc
    {
        return {shaders: {vertex: shaders.vertex.toString(), fragment: shaders.fragment.toString(), name: "visibility.light"},
                attachments: {color: .Rgba16Float, samples: 1}, cullMode: .None,
                topology: .Points, depthTest: false, depthWrite: false, pushConstantBytes: #sizeof(Shading.VisibilityResolvePush)}
    }

    // Reports whether what every resolve of the visibility buffer shares is there: the classification of the pixels, and
    // the light variant of the stored surfaces.
    mtd const resolvesVisibility()->bool => .visibilityTiles.ready() and (not .splitVisibilityActive or .visibilityLight.isValid())

    // Chooses the light variant that the view shares, and prepares it in the background.
    //
    // A change of the lights asks for another variant. The one before, whose bindings are the same, shades the view until
    // the new one is there.
    mtd prepareVisibilityLight()
    {
        let adoption = .pipelineAdoption
        if not adoption
        {
            return
        }

        var source = ShaderKey.forPass(0, .VisibilityResolve, false, false)
        source.drawPages = .viewPreparation.drawPages
        let key = .visibilityLightKey(source)
        let found = .splitLightPipelines.find(key)
        if found != PipelineCache.Missing
        {
            .visibilityLight     = .splitLightPipelines.handle(found)
            .visibilityLightHeld = key
            return
        }

        var place = .requestedVisibilityLights.count
        for requested, index in .requestedVisibilityLights where requested.key.matches(key)
        {
            place = index
            break
        }

        if place == .requestedVisibilityLights.count
        {
            .requestedVisibilityLights.add({key, surfaceStages(key, false, .lighting, .device.features().fragmentStores, false, false, storedLighting: true)})
        }

        let pipeline = adoption.adoptGraphicsPipeline(visibilityLightDesc(ref .requestedVisibilityLights[place].shaders))
        if pipeline.isValid()
        {
            discard .splitLightPipelines.add(key, pipeline)
            .requestedVisibilityLights.removeAt(place)
            .visibilityLight     = pipeline
            .visibilityLightHeld = key
        }
        else if not standsIn(.visibilityLightHeld, key)
        {
            .visibilityLight = {}
        }
    }

    // Reports whether the light variant `held` can shade a view that asks for `wanted`: they differ only by the lights
    // they evaluate, and `held` reads nothing that the view does not bind.
    private func standsIn(held, wanted: ShaderKey)->bool
    {
        let reads = ShaderKey.ProbesBit | ShaderKey.FilteredLightBit
        if held.bits & ~wanted.bits & reads or wanted.bits & ~held.bits & ShaderKey.NoShadowMapsBit
        {
            return false
        }

        var first  = held
        var second = wanted
        first.bits  &= ~ShaderKey.LightVariantBits
        second.bits &= ~ShaderKey.LightVariantBits
        return first.matches(second)
    }

    // Creates a lighting pipeline shared by all standard visibility materials of this view.
    mtd splitVisibilityPipeline(source: ShaderKey)->PipelineHandle fail
    {
        let key = .visibilityLightKey(source)

        let cache = ref .splitLightPipelines
        let found = cache.find(key)
        if found != PipelineCache.Missing
        {
            return cache.handle(found)
        }

        if .visibilityLight.isValid() and standsIn(.visibilityLightHeld, key)
        {
            return .visibilityLight
        }

        let features = .device.features()
        let shaders = surfaceStages(key, false, .lighting, features.fragmentStores, false, false, storedLighting: true)
        let pipeline = try .device.createPipeline(visibilityLightDesc(ref shaders))
        discard cache.add(key, pipeline)
        return pipeline
    }

    // Returns the forward shaders of `key`, with task and mesh stages instead of the vertex stage
    // when `mesh` is set. The neutral task still needs the two-sided raster state for cone culling.
    mtd forwardShaders(key: ShaderKey, mesh = false, doubleSidedTask = false)->ShaderTexts
    {
        var stages = stockForwardStages(key, .device.features(), .lighting, mesh, doubleSidedTask)
        if key.materialShader
        {
            let source = .materialShaderSources[key.materialShader - 1].toString()
            if not stages.fragment.isEmpty()
            {
                linkMaterialShader(ref stages.fragment, source)
            }
            if key.pass() != .VisibilityResolve and hasMaterialDisplacement(source)
            {
                let stage = mesh ? ref stages.mesh : ref stages.vertex
                stage.replace("const HasMaterialDisplacement = false", "const HasMaterialDisplacement = true")
                linkMaterialShader(stage, source)
            }
        }

        return #move stages
    }
}

// Selects the stock stages of a surface from the device capabilities and the pass key.
internal func stockForwardStages(key: ShaderKey, features: DeviceFeatures, lighting: bool,
                                 mesh = false, doubleSidedTask = false)->ShaderTexts
{
    // The shading passes read the light grid from a storage buffer of the bindless table.
    let pass   = key.pass()
    let lights = lighting and (pass == .Opaque or pass == .Transparent or pass == .AlphaCapture or pass == .VisibilityResolve)
    return surfaceStages(key, features.maxColorImages >= 3, lights, features.fragmentStores,
                         mesh, doubleSidedTask or key.has(ShaderKey.DoubleSidedBit))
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
        const Particle = #run swagFile("particle.swg", #include("particles/shaders/particle.swg"))
        const Place    = #run stageOf("placeParticle", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle])
        const Paint    = #run stageOf("paintParticle", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle])
        const Capture  = #run stageOf("captureParticle", [SwagSurface, SwagSurfaceLight, ParticleRecordSource, Particle])
        var result: #returntype
        result.vertex   = Place.wholeText()
        result.fragment = (capture ? Capture : Paint).wholeText()
        return result
    }
}

