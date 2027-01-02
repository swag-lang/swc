#global public

using Core, Core.Math

// What the phases that draw one view share: the view requested, the settings its frame needs and the
// resources its graph declares. The phases of [[Prism.Renderer.drawView]] read and write it in order.
internal struct ViewDraw
{
    world:       *const RenderWorld     // The scene the view draws.
    request:     *const RenderView      // What the caller asked the view to show.
    cameraFrame: *const CameraFrame     // The camera, sizes and effects the frame was planned with.
    picking:     TargetHandle           // The pick target, when the frame also draws picking.
    job:         Threading.TaskJob      // The running job of the frame graph, or an invalid one when the passes record at once.

    neutral:                bool                               // Whether the frame draws without lighting.
    target:                 TargetHandle                       // The display the view draws to.
    background:             Vector4                            // The color behind the scene.
    overlays:               [..] const IRenderOverlay = []     // The overlays the view adds to the frame.
    eye:                    Vector3                            // The camera position.
    outputWidth:            u32                                // Width of the display, in pixels.
    outputHeight:           u32                                // Height of the display, in pixels.
    width:                  u32                                // Width of the scene color, in pixels.
    height:                 u32                                // Height of the scene color, in pixels.
    upscaling:              bool                               // Whether the scene is drawn smaller than the display.
    frame:                  Shading.FrameConstants             // The frame record the passes read.
    outputViewProjection:   Matrix4x4                          // World to clip space without jitter.
    exposure:               f32                                // Exposure scale of the scene color.
    probeDebug:             ProbeDebugView                     // The probe debug view the frame shows.
    screenSpace:            bool                               // Whether the frame draws the screen-space passes.
    temporalUpscaling:      bool                               // Whether a temporal upscaler resolves the frame.
    antiAliasing:           bool                               // Whether temporal anti-aliasing resolves the frame.
    streamingMeshes:        bool                               // Whether meshes stream into the frame.
    retainShadows:          bool                               // Whether the shadow views stay valid for the next frame.
    shadowViews:            u64                                // Shadow views planned for the frame.
    emissive:               bool                               // Whether the frame traces emissive lighting.
    traces:                 bool                               // Whether the frame traces the probes.
    reflects:               bool                               // Whether the frame traces reflections.
    tracesShadow:           bool                               // Whether the brightest directional light is traced instead of mapped.
    contactDirection:       Vector3                            // Direction of the light that casts contact shadows or traced shadows.
    contactRadius:          f32                                // Angular radius of that light.
    contactDirectionalSlot: u32                                // Slot of that light among the directional lights.
    blendVisibility:        TransmissionRegion                 // The region where blended draws share indirect visibility.
    glassBounds:            Bounds                             // Bounds of the glass that reflects.
    transmission:           struct {needed: bool, backgroundDraws: u32, glossy: bool, farthest: f32}     // The transmissive draws of the frame.
    transmits:              bool                               // Whether the frame has transmissive draws.
    opaqueCopy:             bool                               // Whether the reactive mask needs a copy of the opaque color.
    sharpness:              f32                                // Sharpening of the resolved scene.
    defocus:                Shading.F32x4                      // Thin-lens constants, with a zero scale when the frame omits defocus.
    blurMotion:             bool                               // Whether the shutter pipeline is available for this frame.

    slot:        u32                                // Frame slot the view draws in.
    declaring:   ProfileJob                         // The profiler job that times the declaration of the passes.
    passes:      maybe *ViewPasses                  // The passes of the view, once created.
    depthSlot:   maybe *StreamingDepthSlot          // The streaming depth the frame reduces, when it needs one.
    virtualTextureSlot: maybe *Streaming.VirtualTextureFeedbackSlot // Missing virtual pages reported by this view.
    virtualTextureRequests: GraphResource           // The shader-written feedback buffer in this frame's graph.
    virtualSlot: u32 = VirtualShadowMaps.NoSlot     // The frame slot of the input of the virtual shadow maps, when the frame marks their pages.

    sceneColorDesc:   TargetDesc                // Format and size of the scene color.
    sceneColor:       GraphResource             // The scene color in the graph.
    display:          GraphResource             // The display in the graph.
    inputs:           Array!{GraphResource}     // The textures of other views that passes read.
    wetnessInputs:    Array!{GraphResource}     // The local surface wetness layer resources.
    atlas:            GraphResource             // The shadow atlas in the graph.
    virtualPool:      GraphResource             // The pool of the virtual shadow maps in the graph.
    shadowCulled:     GraphResource             // The casters of the shadow views culled on the GPU, in the graph.
    shadowCut:        GraphResource             // The cut of the clusters of the shadow views, in the graph.
    virtualMarks:     GraphResource             // The late marks of the frame's virtual shadow maps, which the passes that read pages after their allocation write.
    filterPool:       GraphResource             // The filter pools of the virtual shadow maps in the graph.
    secondPool:       GraphResource             // The second filter pool, for the casters past the nearest.
    top:              GraphResource             // The traced scene in the graph.
    probes:           ProbeResources            // The probe volume in the graph.
    emissiveRadiance: GraphResource             // The emissive lighting in the graph.
    culled:           GraphResource             // The instances culled on the GPU.
    gbuffer:          GraphResource             // The G-buffer in the graph.
    visibility:       GraphResource             // The visibility buffer in the graph.
    raster:           VisibilityRasterFrame     // The visibility raster results.
    tiles:            VisibilityTileFrame       // The visibility tile classification.
    gpuParticleRegion: TransmissionRegion        // Conservative screen extent of the GPU sprite system.
    alphaStages:      [6] bool                  // Which transparent stages draw.
    overlap:          TransmissionRegion        // The region where blended draws overlap panes.
}

// Returns the frame record a shadow view starts from: the camera's, without its texture bias. The
// bias follows the render scale of the camera, which the texels of a shadow view do not, and a
// change of it would otherwise make every page of the virtual shadow maps stale.
internal func shadowTemplate(frame: Shading.FrameConstants)->Shading.FrameConstants
{
    var result = frame
    result.viewport.w = 0
    return result
}

internal impl Renderer
{
    // Gathers what the view draws with: the camera, the sizes, the passes the frame needs and the traced, shadow and glass work it prepares.
    mtd setupViewDraw(d: *ViewDraw) fail
        where ends .post.levels
    {
        let prepared = ref .viewPreparation

        d.neutral = .settings.isNeutral()

        d.target     = d.request.target
        d.background = d.request.background
        d.overlays   = d.request.overlays
        d.eye        = d.cameraFrame.eye
        let forward = d.cameraFrame.forward

        d.outputWidth  = d.cameraFrame.outputWidth
        d.outputHeight = d.cameraFrame.outputHeight
        d.width        = d.cameraFrame.width
        d.height       = d.cameraFrame.height
        d.upscaling    = d.width != d.outputWidth or d.height != d.outputHeight

        d.frame                = prepared.frame
        if not .virtualTextureMounts.isEmpty() and (.device.features().fragmentStores or prepared.reflects)
        {
            .viewState.virtualTextureFeedback.observe(virtualTextureDemandView(d.request, d.cameraFrame))
            d.virtualTextureSlot = try .viewState.virtualTextureFeedback.capture(.device, .virtualTextureEpoch)
            if let capture = d.virtualTextureSlot
            {
                d.frame.virtualTextureFeedback = capture.descriptor.index
            }
        }
        d.outputViewProjection = d.cameraFrame.outputProjection
        d.exposure             = d.neutral ? 1_f32 : .settings.exposure.scale
        d.probeDebug           = d.cameraFrame.probeDebug
        d.screenSpace          = d.cameraFrame.screenSpace
        d.temporalUpscaling    = d.cameraFrame.temporalUpscaling
        d.antiAliasing         = d.cameraFrame.antiAliasing
        let mipBias = prepared.mipBias
        d.streamingMeshes = prepared.streamingMeshes
        d.retainShadows   = prepared.retainShadows
        d.shadowViews     = prepared.shadowViews

        d.emissive = prepared.emissive
        d.traces   = prepared.traces
        d.reflects = prepared.reflects

        // The brightest directional light gets contact shadows, or a traced shadow in place of its
        // shadow map in frames that trace the scene for another pass.
        d.tracesShadow = prepared.tracesShadow
        Swag.assert(not d.tracesShadow or d.emissive or d.reflects or d.traces, "the frame traces the shadow without a traced scene")
        let contacts = d.screenSpace and
                       .lighting and
                       .settings.contactShadows.enabled and
                       .settings.contactShadows.strength > 0 and
                       .settings.contactShadows.maxDistance > 0
        d.contactDirection       = Vector3{}
        d.contactRadius          = 0_f32
        d.contactDirectionalSlot = Swag.U32.Max
        if d.tracesShadow or contacts
        {
            d.contactDirectionalSlot = .lightGrid.brightestDirectional()
            if d.contactDirectionalSlot != Swag.U32.Max
            {
                let light = ref .lightGrid.gpuLights[.lightGrid.directional[d.contactDirectionalSlot]]
                d.contactDirection = vector3Of(-light.direction)
                d.contactRadius    = light.axisX.w
            }

            if d.contactDirectionalSlot != Swag.U32.Max and not d.tracesShadow
            {
                try .contactShadows.prepare(.device, .settings.contactShadows.refineIntersections, .pipelineAdoption)
            }
        }

        if d.traces and
           d.screenSpace and
           .settings.screenSpace.occlusion.enabled and
           .settings.screenSpace.occlusion.radius > 0 and
           .rayStructures.isBuilt()
        {
            d.blendVisibility = .blendVisibilityRegion(d.world, matrixOf(d.frame.viewProjection), d.width, d.height)
        }

        .postProcessing = not d.neutral and
                          (.settings.bloom.intensity > 0 or .settings.autoExposure.enabled) and
                          PostProcess.isSupported(.device)
        if .postProcessing
        {
            try .post.prepareFrame(.device, d.outputWidth, d.outputHeight, .settings, .pipelineAdoption)
        }

        .viewState.gpuParticleStatsAvailable = false
        if let system = d.request.gpuParticles
        {
            d.gpuParticleRegion = gpuParticleRegion(system, d.cameraFrame)
        }

        let particleGeometry = d.request.particles.count != 0 or d.request.particleTrails.count != 0 or
                               not d.gpuParticleRegion.isEmpty()
        if not d.neutral
        {
            d.transmission = .transmissionDraws(d.world, d.eye, forward, d.reflects and .settings.tracedReflections.frontLayer ? ref d.glassBounds : null, particleGeometry)
        }

        d.transmits  = d.transmission.needed
        d.opaqueCopy = (d.antiAliasing or d.temporalUpscaling) and
                       (.transparentKeys.count or d.request.waterBodies.count or particleGeometry) and
                       .settings.screenSpace.antiAliasing.transparencyResponse > 0
        if d.screenSpace
        {
            let hardware = .rayScene.frame.hasTop() or .awaitsTopLevel()
            try .screenSpace.prepareEffects(.device, ref .settings, d.antiAliasing, d.reflects, d.opaqueCopy,
                                            hardware, .rayScene.traceMaterials, .pipelineAdoption,
                                            gatherFactors: GlobalIllumination.factorTrace(ref .rayScene), gatherUnlit: .rayScene.onlyUnlitSurfaces(),
                                            gatherEmitterFactors: GlobalIllumination.emitterFactorTrace(ref .rayScene),
                                            pixels: cast(u64, d.width) * d.height)
        }

        // Sharpening and output overlays run at the resolved size.
        let resolved = d.antiAliasing or d.upscaling or d.temporalUpscaling
        d.sharpness = resolved ? .settings.resolution.sharpness : 0
        if d.upscaling or d.temporalUpscaling
        {
            try .upscaler.prepareUpscale(.device, d.temporalUpscaling)
        }

        if .settings.depthOfField.enabled and not d.neutral and
           not d.cameraFrame.isOrthographic() and d.probeDebug == .None
        {
            let samples = d.cameraFrame.usesGBuffer() ? 1 : d.cameraFrame.samples
            if DepthOfField.supports(.device.features(), samples)
            {
                d.defocus = DepthOfField.optics(.settings.depthOfField, d.cameraFrame.projection, d.outputHeight)
                if d.defocus.x > 0 and not try .depthOfField.prepare(.device, samples, .pipelineAdoption)
                {
                    d.defocus = [0, 0, 0, 0]
                }
            }
        }

        if d.cameraFrame.motionBlur
        {
            d.blurMotion = try .motionBlur.prepare(.device, .pipelineAdoption)
        }

        // Temporal upscaling samples the material textures at the levels of the output size.
        d.frame.viewport = [cast(f32, d.width), cast(f32, d.height), d.transmits ? Math.sqrt(cast(f32, d.width) * d.height) : 0, mipBias]
    }

    // Both camera and shadow lists may omit instances assigned to the GPU cut.
    // Rebuild them from the world before recording passes when the cut cannot fit.
    private mtd prepareCpuClusterDraws(d: *ViewDraw) fail
    {
        let culling = ref .gpuCulling
        culling.resetCulledDraws()
        culling.demanding.clear()
        culling.forceResidentClusters = true
        defer culling.forceResidentClusters = false
        if d.slot < culling.cut.frames.count
        {
            culling.cut.frames[d.slot].clearFeedback()
        }

        let world    = d.world
        let prepared = ref .viewPreparation
        var camera   = deref d.cameraFrame
        camera.gpuClusters  = false
        camera.gpuCulling   = false
        camera.clusterSeeds = null

        .drawItems.clear()
        world.cull(camera.planes, 0, world.slotCount(), ref .drawItems)
        try .prepareDraws(world, camera.eye, camera.forward, camera.viewProjection, camera.width, camera.height,
                          d.picking.isValid(), camera.usesGBuffer(), advanceLevels: false, frame: ref camera,
                          lightView: ref prepared.lightView)
        .cullOccludedDraws(world, ref camera, d.picking.isValid())

        try .prepareShadowSeeds(world, ref camera, false)
        .shadows.cutsOnGpu = false
        for ref view in .shadows.views.toSlice()[0 until prepared.shadowViews] where not view.retained
        {
            view.items.clear()
            world.cull(view.planes, 0, world.slotCount(), ref view.items, shadows: true)
        }

        try .uploadLights(world, prepared.shadowViews)
        .sortPassDraws(prepared.shadowViews)
        try .writeDrawSlots(d.slot, prepared.shadowViews)
        try .writeMeshClusters(d.slot)
    }

    // Takes the frame slot, then writes the draw slots, clusters and culled draws it reads.
    mtd beginViewDrawFrame(d: *ViewDraw) fail
    {
        let profiler = ref .frameProfiler
        let prepared = ref .viewPreparation

        // The frame takes the slot of the oldest frame in flight, once the GPU has finished it.
        let waiting = profiler.beginWait("frame wait")
        d.slot = try .beginViewFrame()
        profiler.endJob(waiting)
        profiler.beginFrame(.device, d.slot)
        let slotting = profiler.beginJob("draw slots")
        if not d.world.slotCount()
        {
            .drawSlots.release(.device)
            .meshClusters.releaseRecords(.device)
            .viewState.shadowCulling.releaseEmpty(.device)
            .gpuCulling.release(.device)
            .gpuCulling.history = false
            .gpuCulling.cutsOnGpu = false
        }
        try .writeDrawSlots(d.slot, prepared.shadowViews)
        try .writeMeshClusters(d.slot)
        catch
        {
            try .prepareCulledDraws(d.world, d.cameraFrame, d.slot, d.cameraFrame.usesGBuffer())
        } as error
        {
            if not .gpuCulling.cutsOnGpu or not (error is Errors.OverflowError)
            {
                fail error
            }

            try .prepareCpuClusterDraws(d)
        }

        try .prepareShadowCulledDraws(d.world, d.slot, d.shadowViews)
        profiler.endJob(slotting)

        // The pages of the virtual shadow maps the frame samples are marked from its depth, then
        // allocated and drawn on the GPU in the same frame. The transparent surfaces and the fog
        // mark the pages they read into the late marks, which the light data names, for the next
        // frame.
        if .shadows.virtual.marking and not d.neutral
        {
            d.virtualSlot = try .shadows.virtual.capture(.device, d.slot, shadowTemplate(d.frame), profiler.frames, profiler.frameStart, .profileCapture)
        }

        .shadows.virtual.marking = false
        if .lighting and not d.neutral
        {
            let marks = d.virtualSlot != VirtualShadowMaps.NoSlot ? .shadows.virtual.lateEntry.index : 0
            .shadows.virtual.patchRecords(ref .lightGrid, marks)
            let writing = profiler.beginJob("light data")
            try .writeLightData(d.slot)
            profiler.endJob(writing)
        }

        if d.cameraFrame.usesGBuffer()
        {
            try .previousTransforms.update(.device, d.world, ref .temporal)
        }

        if .visibilityFrame
        {
            try .writeVisibilityDraws(d.cameraFrame.usesGBuffer(), d.width, d.height)
        }
    }

    // Creates the passes of the view and the recorders that record them.
    mtd declareViewPasses(d: *ViewDraw) fail
    {
        let profiler = ref .frameProfiler

        d.declaring = profiler.beginJob("declare passes")

        // The passes and their recorders live in the renderer: the jobs that record them may run
        // after this function returns.
        let passes = .resetViewPasses()
        d.passes = passes
        let palettePass      = ref passes.palettePass
        let clusterPass      = ref passes.clusterPass
        let depthPass        = ref passes.depthPass
        let gbufferPass      = ref passes.gbufferPass
        let forwardPass      = ref passes.forwardPass
        let visibilityPass   = ref passes.visibilityPass
        let overlayContext   = ref passes.overlayContext
        let copyPass         = ref passes.copyPass
        let transparentPass  = ref passes.transparentPass
        let overlappingBack  = ref passes.overlappingBack
        let overlappingFront = ref passes.overlappingFront
        let betweenPanes     = ref passes.betweenPanes
        let rearPane         = ref passes.rearPane
        let paneDepthPass    = ref passes.paneDepthPass
        let outputPass       = ref passes.outputPass
        deref palettePass = JointPalettePass{.deformation.palettePipeline, .deformation.captured()}
        deref clusterPass = LightClusterPass.of(ref .lightGrid)
        .marks.cull(d.world, CullPlanes.from(matrixOf(d.frame.viewProjection)), ref passes.markDraws)
        deref depthPass                   = DepthPrepass{renderer: me, world: d.world, frame: d.frame}
        deref gbufferPass                 = GBufferPass{renderer: me, world: d.world, frame: d.frame, temporal: {.temporal.viewProjection, .temporal.previousViewProjection}}
        deref forwardPass                 = ForwardPass{renderer: me, world: d.world, frame: d.frame, atmosphere: .frameAtmosphere}
        deref visibilityPass              = VisibilityPass{renderer: me, world: d.world, frame: d.frame}
        deref copyPass                    = TransmissionCopyPass{pipeline: .copyPipeline, downsample: .downsamplePipeline, sampler: .clampEntry}
        copyPass.background               = backgroundRadiance(d.background, .settings.background == .Environment)
        deref transparentPass             = TransparentPass{renderer: me, world: d.world, frame: d.frame, background: copyPass.background}
        deref overlappingBack             = deref transparentPass
        deref overlappingFront            = deref transparentPass
        deref betweenPanes                = deref transparentPass
        deref rearPane                    = deref transparentPass
        deref paneDepthPass               = TransmissionDepthPass{renderer: me, world: d.world, frame: d.frame}
        deref outputPass                  = ToneMapPass{pipeline: .toneMapPipeline, sampler: .clampEntry.index}
        outputPass.background             = d.background
        outputPass.constants.toneAndGrain = packToneAndGrain(.settings.toneMapper, .settings.filmGrain, .frames.frameCount())
        outputPass.constants.effects    = displayEffects(try .device.targetDesc(d.target).format, .settings.vignetteStops, .settings.chromaticAberration)
        let opticalShift = projectionShift(d.cameraFrame.projection)
        outputPass.constants.opticalShift = [opticalShift.x, opticalShift.y]
        if d.overlays.count
        {
            with overlayContext
            {
                .viewProjection        = matrixOf(d.frame.viewProjection)
                .inverseViewProjection = matrixOf(d.frame.inverseViewProjection)
                .outputViewProjection  = d.outputViewProjection
                .eye                   = d.eye
                .nearPlane             = d.cameraFrame.nearPlane
                .farPlane              = d.cameraFrame.farPlane
                .exposure              = d.exposure
                .width                 = d.width
                .height                = d.height
                .outputWidth           = d.outputWidth
                .outputHeight          = d.outputHeight
                overlayContext.frameSlot             = d.slot
                .framesInFlight        = me.frames.count()
                .frameIndex            = me.frames.frameCount() - 1
            }
        }

        d.depthSlot = try .prepareStreamingDepth(d.world, d.cameraFrame, d.request.camera)

        // Every reader of the scene color reads its samples resolved with tone-mapped weights,
        // so bright edges ramp as they do once tone mapped (shaders/sceneresolve.swg).
        let samples    = d.cameraFrame.samples
        let features   = .device.features()
        let waterDepth = d.request.waterBodies.count and
                         features.sampledDepth and
                         (samples == 1 or (features.sampledDepthSamples & samples) != 0)
        d.sceneColorDesc = TargetDesc{width: d.width,
                                      height: d.height,
                                      samples: samples,
                                      format: .Rgba16Float,
                                      sampled: true,
                                      sampledDepth: ((d.depthSlot != null or
                                                      .gpuCulling.occludes or
                                                      .meshOcclusionFor(d.cameraFrame.usesGBuffer(), d.cameraFrame.samples)) and
                                                     not d.cameraFrame.usesGBuffer()) or
                                                    d.virtualSlot != VirtualShadowMaps.NoSlot or waterDepth or
                                                    (d.defocus.x > 0 and not d.cameraFrame.usesGBuffer()),
                                      resolve: samples > 1 ? .resolvePipeline : PipelineHandle{}}
        if .device is Gpu.ITargetSelection as selection
        {
            d.sceneColorDesc = try selection.selectTarget(d.sceneColorDesc)
        }

        overlayContext.sceneAttachments = {color: d.sceneColorDesc.format, samples: d.sceneColorDesc.samples}

        // One recorder per declared pass, in order: the shadow views first, as the shading passes
        // read the atlas they draw.
        let shadowPasses = ref passes.shadowPasses
        let bias         = Vector2{.settings.shadows.depthBias, .settings.shadows.slopeBias}
        for index in d.shadowViews where not .shadows.views[index].retained and not .shadows.views[index].paged
        {
            let view        = ref .shadows.views[index]
            var shadowFrame = shadowTemplate(d.frame)
            shadowFrame.viewProjection = columnsOf(view.viewProjection)
            shadowPasses.add(ShadowPass{renderer: me, world: d.world, keys: view.keys.toSlice(), slots: view.keySlots, tile: view.tile, paged: view.paged, bias: bias, frame: shadowFrame, culled: .viewState.shadowCulling.drawsOf(index),
                                        clusters: .shadowClustersOf(index), cut: .gpuCulling.captured()})
        }

        // Each page slot of the virtual shadow maps draws the casters of its group's view, through
        // the frame record the GPU writes for it.
        if d.virtualSlot != VirtualShadowMaps.NoSlot
        {
            let virtual = ref .shadows.virtual
            for group, groupIndex in virtual.groups
            {
                // A group whose view the frame does not draw leaves its pages undrawn: they are
                // drawn again on the next frame.
                if group.view >= d.shadowViews
                {
                    virtual.invalidateDrawn()
                    continue
                }

                // Every page of the group draws the same casters.
                let view     = ref .shadows.views[group.view]
                let culled   = .viewState.shadowCulling.drawsOf(group.view)
                let clusters = .shadowClustersOf(group.view)
                let cut      = .gpuCulling.captured()
                for slot in group.first until group.first + group.count
                {
                    shadowPasses.add(ShadowPass{renderer: me, world: d.world, keys: view.keys.toSlice(), slots: view.keySlots, tile: VirtualShadowMaps.stagingTile(slot), paged: true,
                                                bias: bias, frame: d.frame, culled: culled, clusters: clusters,
                                                cut: cut, pageRecord: virtual.recordEntries[slot].index, group: cast(u32, groupIndex), pageSlot: slot})
                }
            }

            // Then every slot draws the moving casters of its level over the still ones, which a
            // moving slot takes from the static pool.
            let pages = ref passes.movingPages
            pages.renderer = me
            pages.world    = d.world
            pages.bias     = bias
            pages.draws.clear()
            for group in virtual.groups where group.view < d.shadowViews
            {
                let view = ref .shadows.views[group.view]
                if view.dynamicKeys.isEmpty()
                {
                    continue
                }

                for index in group.count + group.movingCount
                {
                    let slot = index < group.count ? group.first + index : group.movingFirst + index - group.count
                    pages.draws.add(ShadowPageDraw{keys: view.dynamicKeys.toSlice(), slots: view.dynamicSlots, slot: slot, record: virtual.recordEntries[slot].index})
                }
            }
        }

        let filterPasses = ref passes.filterPasses
        if .thinShadows
        {
            filterPasses.reserve(2 * shadowPasses.count + 2)
        }

        let recorders = ref passes.recorders

        // The previous frame predicts the number of passes without keeping borrowed pointers.
        recorders.reserve(.graph.passes.count)
        .overlayRecorders.clear()
        .overlayOutput.clear()
        .overlayScreen.clear()
        .beginViewGraph()
        try .prepareViewWetness(d)
        forwardPass.frame.wetnessSources = d.frame.wetnessSources
        gbufferPass.frame.wetnessSources = d.frame.wetnessSources
    }

    // Declares the scene color, the display and the textures the passes read.
    mtd declareViewTargets(d: *ViewDraw) fail
        where ends .graph
        where ends d.inputs
    {
        with let graph = ref .graph
        {
            .itemsPerList = me.settings.drawsPerList
            .balancing    = me.settings.balanceLists
            .aliasing     = me.settings.aliasTransients
            d.sceneColor  = .createTarget("scene color", d.sceneColorDesc, descriptors: true)
            d.display     = .importTarget("display", d.target)
            me.viewInputTargets.clear()
            me.viewInputTargets.reserve(me.targetTextures.count)
            for input in me.targetTextures where not me.viewInputTargets.contains(input.target.id)
            {
                discard me.viewInputTargets.add(input.target.id)
                d.inputs.add(.importTarget("view texture", input.target))
            }
        }
    }

    // Declares the joint poses, the light clusters and the picking pass.
    mtd declareViewSetupPasses(d: *ViewDraw) fail
    {
        let passes      = unwrap d.passes
        let clusterPass = ref passes.clusterPass
        let palettePass = ref passes.palettePass
        let pickingPass = ref passes.pickingPass
        let recorders   = ref passes.recorders
        with let graph  = ref .graph
        {
            // Joint poses become joint matrices before any pass draws them.
            if palettePass.frame.pending
            {
                let pass = .addPass("joint palettes", .Compute)
                .use(pass, .importBuffer("deformation", palettePass.frame.buffer), .StorageWrite)
                recorders.add(palettePass)
            }

            // The lights of each cluster, listed on the GPU before any pass reads them; the graph
            // returns the light data to its resting state right after.
            if me.lighting and not d.neutral and me.lightGrid.clustersOnGpu
            {
                clusterPass.data = .importBuffer("light data", me.lightGrid.buffer)
                let pass = .addPass("light clusters", .Compute)
                .write(pass, clusterPass.data)
                recorders.add(clusterPass)
            }

            if d.picking.isValid()
            {
                deref pickingPass = {renderer: me, world: d.world, frame: d.frame, target: .importTarget("picking", d.picking)}
                pickingPass.frame.viewProjection = columnsOf(d.outputViewProjection)
                pickingPass.frame.viewport       = [d.outputWidth, d.outputHeight, 0, 0]
                if not passes.markDraws.isEmpty()
                {
                    try me.marks.preparePickingPipeline(me.device)
                    pickingPass.marks    = passes.markDraws.toSlice()
                    pickingPass.markView = MarkView.from(d.outputViewProjection, d.eye, d.outputWidth, d.outputHeight)
                }

                let pass = .addPass("picking", recordSlots: 1)
                readViewTextures(graph, pass, d.inputs.toSlice())
                .write(pass, pickingPass.target)
                recorders.add(pickingPass)
            }
        }
    }

    // Declares the shadow passes that refresh the tiles of the atlas.
    mtd declareViewShadows(d: *ViewDraw) fail
    {
        let passes        = unwrap d.passes
        let filterPasses  = ref passes.filterPasses
        let filterTargets = ref passes.filterTargets
        let recorders     = ref passes.recorders
        let shadowPasses  = ref passes.shadowPasses
        with let graph    = ref .graph
        {
            // The pages of the virtual shadow maps stay in their pool across frames.
            if me.shadows.virtual.hasLights()
            {
                d.virtualPool = .importTexture("virtual shadow pool", me.shadows.virtual.pool, .ShaderRead)
            }

            // Refresh the tiles that need drawing before the shading passes sample the atlas.
            if d.shadowViews
            {
                // The atlas returns to shader read between views and frames.
                d.atlas = .importTexture("shadow atlas", me.shadows.atlas, .ShaderRead)

                for index in d.shadowViews where me.shadows.views[index].filtered and not me.shadows.views[index].paged
                {
                    let view   = ref me.shadows.views[index]
                    var previous: GraphResource
                    let layers = view.secondEntry.isValid() ? 2 : 1
                    for layer in layers
                    {
                        let filterTarget = layer == 0 ? view.filterTarget : view.secondFilter
                        let filter       = .importTarget("shadow transmission", filterTarget, .ShaderRead)
                        filterTargets.add(filter)
                        if view.retained
                        {
                            continue
                        }

                        var lightFrame = shadowTemplate(d.frame)
                        lightFrame.viewProjection        = columnsOf(view.viewProjection)
                        lightFrame.inverseViewProjection = columnsOf(view.viewProjection.inverted())

                        // The filter pass uses the spare pair for the layer to peel.
                        lightFrame.emissiveLighting[2] = layer == 0 ? 0 : view.filterEntry.index
                        lightFrame.emissiveLighting[3] = me.clampEntry.index
                        let pass = .addPass("shadow transmission", recordSlots: view.filterKeys.count ? 1 : 0)
                        readViewTextures(graph, pass, d.inputs.toSlice())
                        if layer != 0
                        {
                            .read(pass, previous)
                        }

                        .write(pass, filter)
                        previous = filter
                        .splitPass(pass, cast(u32, view.filterKeys.count))
                        filterPasses.add(ShadowFilterPass{me, d.world, view.filterKeys.toSlice(), view.filterSlots, lightFrame, filter, {}})
                        recorders.add(filterPasses.backPtr())
                    }
                }

                // The cut of the clusters on the GPU comes before the shadow passes when they draw
                // some of its buckets; the culling of the shadow views runs within it when it
                // seeds the cut.
                var shadowCut: GraphResource
                if me.gpuCulling.clusters and (me.viewState.shadowCulling.seedsCut or not me.gpuCulling.shadowBuckets.isEmpty())
                {
                    shadowCut = me.declareClusterCut(graph, recorders)
                }

                let shadowCulled = me.declareShadowCulling(graph, recorders)
                d.shadowCulled = shadowCulled
                d.shadowCut    = shadowCut

                // The page slots of the virtual shadow maps draw once the GPU gave them their pages.
                for ref pass in shadowPasses where pass.group == VirtualShadowMaps.NoGroup
                {
                    pass.atlas = d.atlas
                    let shadow = .addPass("shadow", recordSlots: 1)
                    me.useVirtualTextureFeedback(d, shadow)
                    readViewTextures(graph, shadow, d.inputs.toSlice())
                    readCulledDraws(graph, shadow, shadowCulled)
                    if pass.clusters.count
                    {
                        readCulledDraws(graph, shadow, shadowCut)
                    }

                    .use(shadow, pass.atlas, .DepthTarget)
                    .splitPass(shadow, pass.itemCount())
                    recorders.add(pass)
                }
            }
        }
    }

    // Imports the traced scene, then declares the probes and the glass reflections.
    mtd declareViewTracing(d: *ViewDraw) fail
    {
        let passes               = unwrap d.passes
        let blendOcclusion       = ref passes.blendOcclusion
        let blendOcclusionFilter = ref passes.blendOcclusionFilter
        let glassReflections     = ref passes.glassReflections
        let recorders            = ref passes.recorders
        let transparentPass      = ref passes.transparentPass
        with let graph           = ref .graph
        {
            // Import the traced scene and schedule any pending acceleration structure builds.
            if (d.emissive or d.reflects or d.traces) and me.rayScene.frame.hasTop()
            {
                d.top = me.rayStructures.declare(graph, recorders)
            }

            var visibilityPipeline: PipelineHandle
            if not d.blendVisibility.isEmpty() and d.top.isValid()
            {
                let mode     = TransparentVisibilityPass.modeOf(ref me.rayScene)
                let pipeline = ref me.transparentVisibilityPipelines[cast(u32, mode)]
                if not pipeline.isValid()
                {
                    deref pipeline = try me.optionalCompute(TransparentVisibilityPass.pipelineDesc(mode))
                }

                visibilityPipeline = deref pipeline
                if not me.transparentVisibilityFilterPipeline.isValid()
                {
                    me.transparentVisibilityFilterPipeline = try me.optionalCompute(TransparentVisibilityPass.filterDesc())
                }
            }

            if visibilityPipeline.isValid() and me.transparentVisibilityFilterPipeline.isValid()
            {
                let spacing            = me.globalIllumination.volume.spacing[0]
                let occlusion          = nearFieldSettings(me.settings.screenSpace, spacing).occlusion
                let temporalVisibility = d.antiAliasing or d.temporalUpscaling
                let sampleFrame        = temporalVisibility ? me.globalIllumination.volume.frame : 0
                deref blendOcclusion = TransparentVisibilityPass{pipeline: visibilityPipeline,
                                                                 constants: {scene: me.rayScene.tables()}}
                blendOcclusion.declare(graph, d.top, d.width, d.height, d.blendVisibility, occlusion.resolution, occlusion.radius, sampleFrame, d.streamingMeshes, temporalVisibility, d.inputs.toSlice())
                transparentPass.frame.indirectOcclusion[2] = cast #bit (u32, occlusion.radius)
                recorders.add(blendOcclusion)

                let hasPrevious = temporalVisibility and
                                  me.temporal.valid and
                                  me.transparentVisibilityFrame + 1 == me.temporal.frameIndex
                var filterConstants = Shading.TransparentFilterPush{reach: occlusion.radius}
                if hasPrevious
                {
                    let previous = TemporalState.jittered(me.temporal.previousViewProjection, me.temporal.previousJitter)
                    filterConstants.clipToPrevious = columnsOf(matrixOf(d.frame.inverseViewProjection).multiplied(previous))
                    filterConstants.depthScale     = -d.cameraFrame.projection.m[2, 2]
                    filterConstants.depthOffset    = d.cameraFrame.projection.m[3, 2]
                    filterConstants.lens           = d.frame.lens
                }

                if temporalVisibility
                {
                    me.transparentVisibilityFrame = me.temporal.frameIndex
                }

                transparentPass.visibility = blendOcclusion.filter(graph,
                                                                   me.transparentVisibilityFilterPipeline,
                                                                   filterConstants,
                                                                   temporalVisibility,
                                                                   hasPrevious,
                                                                   blendOcclusionFilter)
                recorders.add(blendOcclusionFilter)
            }

            // Global illumination (std.prism.023): the probes the frame updates are traced,
            // relocated and blended; shading reads the volume.
            let glass = d.reflects and
                        d.transmits and
                        me.settings.tracedReflections.frontLayer and
                        me.settings.tracedReflections.distance > 0
            d.probes = ProbeResources{}
            if me.globalIllumination.active
            {
                if d.traces
                {
                    // Front-layer glass traces against the updated volume before camera geometry.
                    let asyncUpdate = d.screenSpace and not glass and me.device.features().asyncCompute
                    d.probes = me.globalIllumination.declare(graph, recorders, me.rayScene.tables(), d.top, asyncUpdate, d.inputs.toSlice())
                }
                else
                {
                    d.probes = me.globalIllumination.declareRead(graph)
                }
            }

            if glass and not me.glassReflectionPipeline.isValid()
            {
                me.glassReflectionPipeline = me.deferredPipelines ? TracedReflections.adoptGlass(me.deferredPipelines) : try TracedReflections.createGlassPipeline(me.device)
            }

            if glass and me.glassReflectionPipeline.isValid()
            {
                let volume      = d.probes.irradiance.isValid() ? me.globalIllumination.probeVolumeIndex() : 0
                let localLights = try me.glassReflectionLights.prepare(me.device, me.rayScene.frameLocalLights.toSlice())
                let sampleFrame = d.antiAliasing or d.temporalUpscaling ? cast(u32, me.temporal.frameIndex & 4095) : 0
                let reuseGlossy = d.transmission.glossy and
                                  (d.antiAliasing or d.temporalUpscaling) and
                                  me.settings.tracedReflections.maxRoughness > GlassReflectionPass.GlossyThreshold
                let viewIndex = reuseGlossy ? me.screenSpace.viewDescriptor.index : 0
                deref glassReflections = GlassReflectionPass{pipeline: me.glassReflectionPipeline,
                                                             constants: {scene: me.rayScene.tables(), lamps: localLights, frame: sampleFrame, view: viewIndex}}
                glassReflections.declare(graph, d.top, d.probes, volume, d.width, d.height, me.settings.tracedReflections, d.glassBounds, matrixOf(d.frame.viewProjection), d.inputs.toSlice())
                transparentPass.reflections = glassReflections.output
                transparentPass.frame.glassTextures[1] = cast #bit (u32, glassReflections.constants.maxRoughness)
                transparentPass.frame.glassTextures[2] = glassReflections.grid[0]
                transparentPass.frame.glassTextures[3] = glassReflections.grid[1]
                recorders.add(glassReflections)
            }
        }
    }

    // Declares the instance culling, the G-buffer and the visibility buffer.
    mtd declareViewVisibility(d: *ViewDraw) fail
    {
        let passes               = unwrap d.passes
        let gbufferPass          = ref passes.gbufferPass
        let recorders            = ref passes.recorders
        let inputTextures        = d.inputs.toSlice()
        let secondGBufferPass    = ref passes.secondGBufferPass
        let secondVisibilityPass = ref passes.secondVisibilityPass
        let visibilityPass       = ref passes.visibilityPass
        with let graph           = ref .graph
        {
            // The instances culled on the GPU, before any pass draws them.
            d.culled = me.declareInstanceCulling(graph, recorders)

            // Screen-space lighting and shutter blur use the G-buffer of the opaque and masked draws.
            if d.cameraFrame.usesGBuffer()
            {
                d.gbuffer = .createTarget("g-buffer", ScreenSpaceLighting.gbufferDesc(d.width, d.height, me.device.features().maxColorImages >= 3, me.visibilityInGBuffer), true)
                gbufferPass.gbuffer = d.gbuffer
                let gbufferWrite = .addPass("g-buffer", recordSlots: 1)
                readViewTextures(graph, gbufferWrite, inputTextures)
                readViewTextures(graph, gbufferWrite, d.wetnessInputs.toSlice())
                readCulledDraws(graph, gbufferWrite, d.culled)
                .write(gbufferWrite, d.gbuffer)
                .splitPass(gbufferWrite, gbufferPass.itemCount())
                recorders.add(gbufferPass)

                // The instances the second phase of occlusion culling finds visible.
                if me.declareInstanceOcclusion(graph, recorders, d.gbuffer, d.width, d.height, 1)
                {
                    deref secondGBufferPass  = deref gbufferPass
                    secondGBufferPass.second = true
                    let second = .addPass("g-buffer, second phase", recordSlots: 1)
                    readViewTextures(graph, second, inputTextures)
                    readViewTextures(graph, second, d.wetnessInputs.toSlice())
                    readCulledDraws(graph, second, d.culled)
                    .read(second, d.gbuffer)
                    .write(second, d.gbuffer)
                    .splitPass(second, secondGBufferPass.itemCount())
                    recorders.add(secondGBufferPass)
                }
            }

            // The visibility buffer, when the frame has one, holds the draw and triangle of each
            // opaque pixel (std.prism.028).
            if me.visibilityFrame and me.visibilityInGBuffer
            {
                // Both occlusion phases have already written the winning IDs alongside depth.
                d.visibility = d.gbuffer
                d.tiles      = try me.declareVisibilityTiles(graph, recorders, ref passes.visibilityClassify, d.visibility, d.raster, d.culled, d.width, d.height)
            }
            else if me.visibilityFrame and d.sceneColorDesc.samples == 1
            {
                d.visibility          = .createTarget("visibility buffer", VisibilityPass.targetDesc(d.width, d.height), descriptors: true)
                d.raster              = try me.declareVisibilityRaster(graph, recorders, ref passes.visibilityRaster, d.frame, d.culled, inputTextures, d.width, d.height)
                visibilityPass.target = d.visibility
                visibilityPass.tail   = d.raster.tail
                let drawn = .addPass("visibility", recordSlots: 1)
                readViewTextures(graph, drawn, inputTextures)
                readCulledDraws(graph, drawn, d.culled)
                .write(drawn, d.visibility)
                readVisibilityTail(graph, drawn, d.raster)
                .splitPass(drawn, visibilityPass.itemCount())
                recorders.add(visibilityPass)

                // In place of the depth prepass, it draws the instances the second phase of
                // occlusion culling finds visible; the G-buffer drew them in the screen-space path.
                if not d.gbuffer.isValid() and me.declareInstanceOcclusion(graph, recorders, d.visibility, d.width, d.height, 1, d.raster.texels)
                {
                    deref secondVisibilityPass  = deref visibilityPass
                    secondVisibilityPass.second = true
                    secondVisibilityPass.tail   = try me.declareVisibilitySecondRaster(graph, recorders, ref passes.visibilityRaster, d.culled, d.raster, inputTextures)
                    let second = .addPass("visibility, second phase", recordSlots: 1)
                    readViewTextures(graph, second, inputTextures)
                    readCulledDraws(graph, second, d.culled)
                    if secondVisibilityPass.tail.isValid()
                    {
                        .use(second, secondVisibilityPass.tail, .IndirectArgument)
                        .read(second, secondVisibilityPass.tail)
                    }

                    .read(second, d.visibility)
                    .write(second, d.visibility)
                    .splitPass(second, secondVisibilityPass.itemCount())
                    recorders.add(secondVisibilityPass)
                }

                if d.raster.isValid()
                {
                    me.declareVisibilityMerge(graph, recorders, ref passes.visibilityRaster, d.visibility, d.raster)
                }

                d.tiles = try me.declareVisibilityTiles(graph, recorders, ref passes.visibilityClassify, d.visibility, d.raster, d.culled, d.width, d.height)
            }
        }
    }

    // Returns whether the frame `d` draws the volumetric fog.
    mtd fogsView(d: *ViewDraw)->bool
    {
        return d.screenSpace and
               not d.neutral and
               .settings.volumetricFog.enabled and
               .screenSpace.fogReady(.settings.volumetricFog.slices) and
               .device.features().volumeTextures
    }

    // Returns the lights the volumetric fog of the frame `d` scatters: those of the light grid with
    // their shadows; the headlight stands in for them in a world without any, as it does for the
    // surfaces.
    mtd fogLightingOf(d: *ViewDraw)->FogLighting
    {
        var lighting = FogLighting{sky: .frameEnvironment, exposure: d.frame.exposure.x}
        if .lighting and .lightGrid.descriptor.isValid() and .lightGrid.lightCount()
        {
            lighting.lights    = true
            lighting.lightData = .lightGrid.descriptor.index
            if d.atlas.isValid()
            {
                lighting.atlas      = d.atlas
                lighting.atlasEntry = .shadows.atlasEntry.index
            }

            lighting.virtualPool  = d.virtualPool
            lighting.virtualMarks = d.virtualMarks
            if .settings.volumetricFog.inscattering.enabled
            {
                let slot = .lightGrid.brightestDirectional()
                if slot != Swag.U32.Max
                {
                    lighting.towardLight = vector3Of(-.lightGrid.gpuLights[.lightGrid.directional[slot]].direction)
                }
            }
        }
        else if not .settings.volumetricFog.inscattering.enabled
        {
            let headlight = Vector3{d.frame.lightDirection.x, d.frame.lightDirection.y, d.frame.lightDirection.z}
            lighting.towardLight   = headlight
            lighting.lightRadiance = Vector3{.settings.headlight, .settings.headlight, .settings.headlight}
        }

        return lighting
    }

    // Declares the passes of the virtual shadow maps once the opaque depth is known: the marks of
    // the pages it samples, their allocation with the page tables, the frame record of each page
    // slot and the culling of its casters against its page, which takes the late marks of the frame
    // before, the page slots, their tints, the copy of their tiles into the pools, then the
    // readback of the frame's counters ([[VirtualShadowMaps]]). The volumetric fog declares the
    // depths of its columns first, and marks the pages its cells will read with those of the
    // depth, so that they come in the same frame.
    mtd declareVirtualPages(d: *ViewDraw) fail
    {
        let passes    = unwrap d.passes
        let recorders = ref passes.recorders
        let virtual   = ref .shadows.virtual
        let frame     = ref virtual.frames[d.virtualSlot]
        var sources: struct {culled: u32, boxes: u32, cut: u32}
        if frame.stats.slots
        {
            sources = try .planVirtualSlotDraws(d)
        }

        with let graph = ref .graph
        {
            let state     = .importBuffer("virtual shadow state", virtual.state)
            let marks     = .importBuffer("virtual shadow marks", virtual.marks)
            let lateMarks = .importBuffer("virtual shadow late marks", virtual.lateMarks)
            let records   = .importBuffer("virtual shadow records", virtual.records)
            let readback  = .importBuffer("virtual shadow readback", frame.readback, .CopyDest)
            let lightData = passes.clusterPass.data.isValid() ? passes.clusterPass.data : .importBuffer("light data", me.lightGrid.buffer)
            var base      = virtual.pagePass(d.virtualSlot, me.lightGrid.descriptor.index, .Mark)
            with base
            {
                .sampler               = me.defaultEntry.index
                .width                 = d.width
                .height                = d.height
                .samples               = d.sceneColorDesc.samples
                .inverseViewProjection = matrixOf(d.frame.inverseViewProjection)
                .depth                 = d.sceneColor
                .stateBuffer           = state
                .marksBuffer           = marks
                .recordsBuffer         = records
                .readback              = readback
                .pool                  = d.virtualPool
                .culled                = sources.culled
                .boxes                 = sources.boxes
                .cut                   = sources.cut
            }

            let mark = .addPass("virtual shadow marks", .Compute)
            .use(mark, d.sceneColor, .DepthRead)
            .write(mark, state)
            .write(mark, marks)
            passes.virtualMarks       = base
            passes.virtualMarks.stage = .Mark
            recorders.add(ref passes.virtualMarks)
            d.virtualMarks = lateMarks
            if me.fogsView(d) and
               try me.screenSpace.declareFogColumns(me.device, graph, d.cameraFrame, d.gbuffer, me.settings.volumetricFog, me.fogLightingOf(d), d.world, me.temporal.valid, recorders, d.request.particleVolumes)
            {
                me.screenSpace.declareFogMarks(graph, d.gbuffer, marks, virtual.marksEntry.index, recorders)
            }

            let allocate = .addPass("virtual shadow allocation", .Compute)
            .read(allocate, marks)
            .read(allocate, lateMarks)
            .write(allocate, lateMarks)
            .write(allocate, state)
            .write(allocate, records)
            .write(allocate, lightData)
            var slotDraws: GraphResource
            if frame.stats.slots
            {
                slotDraws = .importBuffer("virtual shadow slot draws", virtual.slotDraws)
                .write(allocate, slotDraws)
                if sources.culled
                {
                    .read(allocate, d.shadowCulled)
                }

                if sources.cut
                {
                    .read(allocate, d.shadowCut)
                }
            }

            passes.virtualAllocation       = base
            passes.virtualAllocation.stage = .Allocate
            recorders.add(ref passes.virtualAllocation)

            if virtual.filterPool.isValid()
            {
                d.filterPool = .importTarget("virtual shadow transmission", virtual.filterPool, .ShaderRead)
            }

            if virtual.secondPool.isValid()
            {
                d.secondPool = .importTarget("virtual shadow second transmission", virtual.secondPool, .ShaderRead)
            }

            if frame.stats.slots
            {
                let staging = .importTexture("virtual shadow staging", virtual.staging, .ShaderRead)

                // Capture all gates before recording. The following frame may resize
                // the planner's arrays while these command lists are still being built.
                passes.shadowRows.reserve(virtual.slots)
                for ref page in passes.shadowPasses where page.group != VirtualShadowMaps.NoGroup
                {
                    page.atlas    = staging
                    page.slotGate = virtual.slotGates[page.pageSlot]
                }

                for ref pass, index in passes.shadowPasses where pass.group != VirtualShadowMaps.NoGroup
                {
                    let group  = virtual.groups[pass.group]
                    let column = pass.pageSlot % VirtualShadowMaps.StagingColumns
                    if pass.pageSlot != group.first and column != 0
                    {
                        continue
                    }

                    let span = Math.min(group.first + group.count - pass.pageSlot, VirtualShadowMaps.StagingColumns - column)
                    passes.shadowRows.add({passes.shadowPasses.toSlice()[index until index + span]})
                    let shadow = .addPass("virtual shadow row")
                    me.useVirtualTextureFeedback(d, shadow)
                    readViewTextures(graph, shadow, d.inputs.toSlice())
                    readCulledDraws(graph, shadow, d.shadowCulled)
                    readCulledDraws(graph, shadow, slotDraws)
                    if pass.clusters.count
                    {
                        readCulledDraws(graph, shadow, d.shadowCut)
                    }

                    .read(shadow, records)
                    .use(shadow, staging, .DepthTarget)

                    // Bound indirect commands even when the previous row was empty.
                    .splitPass(shadow, pass.itemCount() * span, maxItems: 512)
                    recorders.add(passes.shadowRows.backPtr())
                }

                // The still casters of the full slots are drawn: their depths go to the static
                // pool, and the moving slots start from theirs. Then every slot draws its moving
                // casters, in one pass.
                if virtual.keepsStatic()
                {
                    me.declareStaticCopies(d, base, state, staging)
                }

                let pages = ref passes.movingPages
                if pages.draws.count
                {
                    pages.staging = staging
                    for ref draw in pages.draws
                    {
                        draw.gate = virtual.slotGates[draw.slot]
                    }

                    let moving = .addPass("virtual shadow moving pages")
                    me.useVirtualTextureFeedback(d, moving)
                    readViewTextures(graph, moving, d.inputs.toSlice())
                    readCulledDraws(graph, moving, slotDraws)
                    .read(moving, records)
                    .use(moving, staging, .DepthTarget)
                    .splitPass(moving, cast(u32, pages.draws.count))
                    recorders.add(ref passes.movingPages)
                }

                let copy = .addPass("virtual shadow copy")
                .read(copy, state)
                .read(copy, staging)
                .use(copy, d.virtualPool, .DepthTarget)
                passes.virtualCopy       = base
                passes.virtualCopy.stage = .Copy
                recorders.add(ref passes.virtualCopy)
                me.declareVirtualFilters(d, base, state, records, slotDraws)
            }

            let copy = .addPass("virtual shadow readback", .Copy)
            .use(copy, state, .CopySource)
            .use(copy, readback, .CopyDest)
            passes.virtualReadback       = base
            passes.virtualReadback.stage = .Readback
            recorders.add(ref passes.virtualReadback)
        }
    }

    // Declares the copies of the static depths of the page slots: the still casters the full slots
    // drew to the static pool, then those of the page of each moving slot to its staging tile.
    mtd declareStaticCopies(d: *ViewDraw, base: VirtualPagePass, state, staging: GraphResource)
        where ends .graph
        where ends any ViewPasses.recorders
    {
        let passes     = unwrap d.passes
        let recorders  = ref passes.recorders
        let virtual    = ref .shadows.virtual
        with let graph = ref .graph
        {
            let pool = .importTexture("virtual shadow static pool", virtual.staticPool, .ShaderRead)
            let save = .addPass("virtual shadow static save")
            .read(save, state)
            .read(save, staging)
            .use(save, pool, .DepthTarget)
            passes.virtualSave       = base
            passes.virtualSave.stage = .SaveStatic
            passes.virtualSave.pool  = pool
            recorders.add(ref passes.virtualSave)

            let load = .addPass("virtual shadow static load")
            .read(load, state)
            .read(load, pool)
            .use(load, staging, .DepthTarget)
            passes.virtualLoad       = base
            passes.virtualLoad.stage = .LoadStatic
            passes.virtualLoad.stagingTexture = staging
            recorders.add(ref passes.virtualLoad)
        }
    }

    // Declares the passes that tint the filter pools of the virtual shadow maps: each page slot
    // draws the light-filtering casters of its group's view into its tile of the first staging
    // filter, then, past the nearest, into the second, as the filter maps of the cascades peel
    // them; the copy of each pool then takes the tiles of the slots that drew a page. Each staging
    // filter starts clear, so that a page drawn without such casters clears the tint a former page
    // left in its tiles. `base` is the recorder of the frame's passes.
    mtd declareVirtualFilters(d: *ViewDraw, base: VirtualPagePass, state, records, slotDraws: GraphResource)
    {
        let virtual = ref .shadows.virtual
        if not d.filterPool.isValid()
        {
            return
        }

        let passes       = unwrap d.passes
        let filterPasses = ref passes.filterPasses
        let recorders    = ref passes.recorders
        with let graph   = ref .graph
        {
            var stagings: [2] GraphResource
            for layer in 2
            {
                let pool = layer == 0 ? d.filterPool : d.secondPool
                if not pool.isValid() or not virtual.filterStaging[layer].isValid()
                {
                    continue
                }

                let staging = .importTarget(layer == 0 ? "virtual shadow staging transmission" : "virtual shadow staging second transmission", virtual.filterStaging[layer], .ShaderRead)
                stagings[layer] = staging
                let clear = .addPass("virtual shadow transmission clear")
                .write(clear, staging)
                filterPasses.add(ShadowFilterPass{renderer: me, world: d.world, keys: [], slots: 0, frame: d.frame, target: staging})
                recorders.add(filterPasses.backPtr())

                for group in virtual.groups where group.view < d.shadowViews
                {
                    let view = ref me.shadows.views[group.view]
                    if view.filterKeys.count <= cast(u64, layer)
                    {
                        continue
                    }

                    for slot in group.first until group.first + group.count
                    {
                        let pass = .addPass("virtual shadow transmission")
                        readViewTextures(graph, pass, d.inputs.toSlice())
                        readCulledDraws(graph, pass, slotDraws)
                        .read(pass, records)
                        if layer != 0
                        {
                            .read(pass, stagings[0])
                        }

                        .read(pass, staging)
                        .write(pass, staging)
                        .splitPass(pass, cast(u32, view.filterKeys.count))
                        filterPasses.add(ShadowFilterPass{renderer: me, world: d.world, keys: view.filterKeys.toSlice(), slots: view.filterSlots, frame: d.frame, target: staging,
                                                          region: VirtualShadowMaps.filterTile(slot), pageRecord: virtual.recordEntries[cast(u32, layer) * VirtualShadowMaps.MaxSlots + slot].index,
                                                          slotGate: virtual.slotGates[slot]})
                        recorders.add(filterPasses.backPtr())
                    }
                }

                let copy = .addPass("virtual shadow transmission copy")
                .read(copy, state)
                .read(copy, staging)
                .read(copy, pool)
                .write(copy, pool)
                passes.virtualFilterCopies[layer]      = virtual.pagePass(d.virtualSlot, base.lightData, .CopyFilters, cast(u32, layer))
                passes.virtualFilterCopies[layer].pool = pool
                recorders.add(ref passes.virtualFilterCopies[layer])
            }
        }
    }

    // Declares the emissive lighting: the light of the emissive triangles at the surface of each
    // pixel. It follows the G-buffer, where its first pass reads the surfaces the frame drew.
    mtd declareViewEmissiveLighting(d: *ViewDraw) fail
    {
        if not d.emissive
        {
            return
        }

        let passes     = unwrap d.passes
        let recorders  = ref passes.recorders
        with let graph = ref .graph
        {
            let names: [EmissiveLighting.BufferCount] string = ["emissive surfaces", "emissive previous surfaces",
                                                                "emissive reservoirs", "emissive previous reservoirs",
                                                                "emissive light", "emissive past light", "emissive previous past light",
                                                                "emissive radiance", "emissive receiver materials"]
            let lighting = ref me.emissiveLighting
            let handles  = lighting.buffers()
            var buffers: [EmissiveLighting.BufferCount] GraphResource
            for handle, i in handles where handle.isValid()
            {
                buffers[i] = .importBuffer(names[i], handle)
            }

            let sampled = .addPass("emissive samples", .Compute)
            readViewTextures(graph, sampled, d.inputs.toSlice())
            .write(sampled, buffers[0])
            .write(sampled, buffers[8])
            .write(sampled, buffers[2])
            if buffers[1].isValid()
            {
                .read(sampled, buffers[1])
                .read(sampled, buffers[3])
            }

            if d.top.isValid()
            {
                .read(sampled, d.top)
            }

            // The reflectance of the G-buffer tells a dielectric from what a camera ray must find.
            lighting.passes[0].gbuffer = {}
            if d.gbuffer.isValid() and me.device.features().maxColorImages >= 3
            {
                .read(sampled, d.gbuffer)
                .use(sampled, d.gbuffer, .DepthRead)
                lighting.passes[0].gbuffer = d.gbuffer
            }

            recorders.add(ref lighting.passes[0])

            let shaded = .addPass("emissive shading", .Compute)
            readViewTextures(graph, shaded, d.inputs.toSlice())
            .read(shaded, buffers[0])
            .read(shaded, buffers[8])
            .read(shaded, buffers[2])
            .write(shaded, buffers[4])
            if d.top.isValid()
            {
                .read(shaded, d.top)
            }

            recorders.add(ref lighting.passes[1])

            let filtered = .addPass("emissive filter", .Compute)
            .read(filtered, buffers[0])
            .read(filtered, buffers[8])
            .read(filtered, buffers[4])
            .write(filtered, buffers[5])
            .write(filtered, buffers[7])
            if buffers[1].isValid()
            {
                .read(filtered, buffers[1])
                .read(filtered, buffers[6])
            }

            recorders.add(ref lighting.passes[2])
            d.emissiveRadiance = buffers[7]
        }
    }

    // Declares the opaque depth, from the G-buffer or the visibility buffer, and the streaming depth reduction.
    mtd declareViewOpaqueDepth(d: *ViewDraw) fail
    {
        let passes          = unwrap d.passes
        let depthPass       = ref passes.depthPass
        let recorders       = ref passes.recorders
        let secondDepthPass = ref passes.secondDepthPass
        let inputTextures   = d.inputs.toSlice()
        with let graph      = ref .graph
        {
            // Opaque: visibility first, then shading of what stays visible. A single-sampled scene
            // color takes the depth the G-buffer or the visibility buffer drew instead of drawing
            // it again.
            if d.gbuffer.isValid() and d.sceneColorDesc.samples == 1
            {
                try me.screenSpace.prepareDepthCopy(me.device)
                recorders.add(me.screenSpace.declareDepthCopy(graph, d.gbuffer, d.sceneColor))
            }
            else if d.raster.isValid()
            {
                recorders.add(me.declareVisibilityDepth(graph, ref passes.visibilityRaster, d.raster, d.sceneColor))
            }
            else if d.visibility.isValid()
            {
                try me.screenSpace.prepareDepthCopy(me.device)
                recorders.add(me.screenSpace.declareDepthCopy(graph, d.visibility, d.sceneColor))
            }
            else
            {
                depthPass.color = d.sceneColor
                let prepass = .addPass("depth prepass", recordSlots: 1)
                readViewTextures(graph, prepass, inputTextures)
                readCulledDraws(graph, prepass, d.culled)
                .write(prepass, d.sceneColor)
                .splitPass(prepass, depthPass.itemCount())
                recorders.add(depthPass)

                // The instances the second phase of occlusion culling finds visible.
                if me.declareInstanceOcclusion(graph, recorders, d.sceneColor, d.width, d.height, d.sceneColorDesc.samples)
                {
                    deref secondDepthPass  = deref depthPass
                    secondDepthPass.second = true
                    let second = .addPass("depth prepass, second phase", recordSlots: 1)
                    readViewTextures(graph, second, inputTextures)
                    readCulledDraws(graph, second, d.culled)
                    .read(second, d.sceneColor)
                    .write(second, d.sceneColor)
                    .splitPass(second, secondDepthPass.itemCount())
                    recorders.add(secondDepthPass)
                }
            }

            // The depth pyramid the task stage of the opaque pass tests the clusters of the CPU cut
            // against, from the first depth that holds every opaque draw.
            if me.meshOcclusionFor(d.cameraFrame.usesGBuffer(), d.cameraFrame.samples)
            {
                if d.gbuffer.isValid()
                {
                    try me.declareMeshOcclusion(graph, recorders, d.gbuffer, d.width, d.height, 1)
                }
                else if d.visibility.isValid()
                {
                    try me.declareMeshOcclusion(graph, recorders, d.visibility, d.width, d.height, 1, d.raster.texels)
                }
                else
                {
                    try me.declareMeshOcclusion(graph, recorders, d.sceneColor, d.width, d.height, d.sceneColorDesc.samples)
                }
            }

            // The pages of the virtual shadow maps the opaque depth samples, allocated and drawn in
            // the same frame, before the shading reads them.
            if d.virtualSlot != VirtualShadowMaps.NoSlot
            {
                try me.declareVirtualPages(d)
            }
        }
    }

    // Declares the screen-space passes that read the G-buffer and feed the shading.
    mtd declareViewScreenSpace(d: *ViewDraw) fail
    {
        let passes           = unwrap d.passes
        let forwardPass      = ref passes.forwardPass
        let glassHistory     = ref passes.glassHistory
        let glassReflections = ref passes.glassReflections
        let glassSpatial     = ref passes.glassSpatial
        let recorders        = ref passes.recorders
        let transparentPass  = ref passes.transparentPass
        with let graph       = ref .graph
        {
            // Then the screen-space passes that read the G-buffer, whose results the forward pass
            // shades with.
            if d.screenSpace and not d.cameraFrame.inspectSurface
            {
                // Until their first update, as while their trace pipeline is built, the probes hold no
                // light to take over beyond the near field.
                let probes         = ref me.globalIllumination
                var screenSettings = me.settings.screenSpace
                if probes.active and probes.updated
                {
                    screenSettings = nearFieldSettings(screenSettings, probes.volume.spacing[0])
                }

                let preview = me.awaitsStreamedAcceleration()
                if (me.awaitsTopLevel() and screenSettings.diffuse.finalGather == .Adaptive) or
                   not me.screenSpace.gatherReady(screenSettings.diffuse.finalGather)
                {
                    screenSettings.diffuse.finalGather = .Off
                }

                if d.reflects or screenSettings.reflections.enabled
                {
                    let sun       = me.frameSun()
                    let headlight = not d.world.lightCount() and not sun.live
                    let probed    = d.probes.irradiance.isValid()
                    let inputs    = ReflectionInputs{headlight: headlight ? me.settings.headlight : 0,
                                                     probeIntensity: probed ? me.settings.globalIllumination.intensity : -1,
                                                     reach: d.reflects ? me.settings.tracedReflections.distance : 0}
                    let environment = me.baker.record(unwrap me.frameEnvironment)
                    me.screenSpace.updateReflectionAge(d.world, ref environment, sun, inputs)
                }

                me.screenSpace.probes = d.probes.irradiance.isValid() ? ScreenProbes{me.globalIllumination.probeVolumeIndex(), me.globalIllumination.probeDataIndex(), d.probes, me.globalIllumination.volume.frame, me.globalIllumination.gatherFrame, me.globalIllumination.lightingAge()} : ScreenProbes{}

                // The occlusion traces the scene only in frames that prepared it for another pass.
                let tracesOcclusion = not preview and
                                      screenSettings.occlusion.enabled and
                                      screenSettings.occlusion.traced and
                                      (d.emissive or d.reflects or d.traces) and
                                      try me.screenSpace.prepareTracedOcclusion(me.device, me.pipelineAdoption)
                me.screenSpace.occlusionTracing = tracesOcclusion ? ScreenTracing{true, me.rayScene.tables(), d.top} : ScreenTracing{}
                let gather = d.traces and
                             screenSettings.diffuse.enabled and
                             screenSettings.diffuse.finalGather != .Off
                me.screenSpace.gatherTracing = gather ? ScreenTracing{true, me.rayScene.tables(), d.top} : ScreenTracing{}
                let isMetered                = me.settings.autoExposure.enabled and me.post.meteredFrames > 0
                me.screenSpace.meter         = isMetered ? me.post.exposure : BufferHandle{}
                me.screenSpace.meterEntry    = isMetered ? me.post.exposureEntry : Descriptor{}
                forwardPass.screenLighting   = me.screenSpace.declare(ref me.graph, screenSettings, d.gbuffer, d.width, d.height, me.temporal.outputValid, d.reflects, d.inputs.toSlice())
                if d.contactDirectionalSlot != Swag.U32.Max and d.tracesShadow
                {
                    let tracing = ScreenShadowTracing{true, me.rayScene.tables(), d.top, d.contactDirection, d.contactRadius}
                    forwardPass.screenLighting.contactLightSlot = d.contactDirectionalSlot
                    forwardPass.screenLighting.contactShadows   = me.screenSpace.declareTracedShadow(ref me.graph, screenSettings, me.settings.shadows.traced, tracing, d.width, d.height, d.inputs.toSlice())
                    forwardPass.screenLighting.tracedShadow     = true
                }
                else if d.contactDirectionalSlot != Swag.U32.Max
                {
                    forwardPass.screenLighting.contactLightSlot = d.contactDirectionalSlot
                    forwardPass.screenLighting.contactShadows   = me.contactShadows.declare(ref me.graph, d.gbuffer, me.settings.contactShadows, d.contactDirection, me.screenSpace.viewDescriptor.index, d.width, d.height, ref me.screenSpace.dispatches)
                }

                for ref dispatch in me.screenSpace.dispatches
                {
                    recorders.add(dispatch)
                }

                if glassReflections.motion.isValid() and
                   try GlassReflectionPass.prepareFilters(me.device, me.deferredPipelines, ref me.glassHistoryPipeline, ref me.glassSpatialPipeline)
                {
                    // On placement edits also compare the reflected target, not just the pane.
                    // The cells of a grid of another size cover other pixels.
                    // A lighting edit takes effect in the current glass trace.
                    let hasPrevious = me.temporal.valid and me.screenSpace.reflectionAge != 0 and
                                      me.glassHistoryFrame + 1 == me.temporal.frameIndex and
                                      me.glassHistoryGrid == glassReflections.grid[1]
                    let history = glassReflections.resolveHistory(graph,
                                                                  me.glassHistoryPipeline,
                                                                  me.screenSpace.cut,
                                                                  me.glassHistoryOrigin,
                                                                  hasPrevious,
                                                                  d.world.placementRevision != me.temporal.previousRevision,
                                                                  glassHistory)
                    transparentPass.reflections   = history.radiance
                    transparentPass.filteredGlass = glassReflections.resolveSpatial(graph,
                                                                                    me.glassSpatialPipeline,
                                                                                    history.radiance,
                                                                                    history.placements,
                                                                                    glassSpatial)
                    transparentPass.frame.glassTextures[1] |= 0x80000000
                    me.glassHistoryFrame  = me.temporal.frameIndex
                    me.glassHistoryOrigin = glassReflections.grid[0]
                    me.glassHistoryGrid   = glassReflections.grid[1]
                    recorders.add(glassHistory)
                    recorders.add(glassSpatial)
                }
            }

            if d.depthSlot
            {
                let depthFeedback = ref passes.depthFeedback
                let depthReadback = ref passes.depthReadback
                var depth         = d.gbuffer.isValid() ? d.gbuffer : d.sceneColor

                // The early culling pyramid may omit second-phase draws.
                // Only consume a chain reduced from the complete opaque depth.
                var pyramid = forwardPass.screenLighting.depthPyramid
                var layout  = HzbLayout.of(d.width, d.height)
                if not pyramid.isValid() and me.meshOcclusionFor(d.cameraFrame.usesGBuffer(), d.cameraFrame.samples)
                {
                    pyramid = me.gpuCulling.depthPyramid
                    layout  = HzbLayout.forCulling(d.width, d.height)
                }

                var shift = 0_u32
                if pyramid.isValid()
                {
                    let tile = d.depthSlot.snapshot.layout.tile
                    while shift < layout.levels and ((tile >> shift) & 1) == 0
                    {
                        shift += 1
                    }
                }

                let output         = .importBuffer("streaming depth tiles", d.depthSlot.output)
                let readbackTarget = .importBuffer("streaming depth readback", d.depthSlot.readback, .CopyDest)
                let reduce         = .addPass("streaming depth tiles", .Compute)
                if shift
                {
                    depth = pyramid
                    .read(reduce, depth)
                }
                else
                {
                    .use(reduce, depth, .DepthRead)
                }

                .write(reduce, output)
                let size = layout.levelSize(shift ? shift - 1 : 0)
                deref depthFeedback = {pipeline: me.streamDepth, depth, output, slot: d.depthSlot, shift,
                                       pyramidWidth: size.width, pyramidHeight: size.height}
                recorders.add(depthFeedback)

                let copy = .addPass("streaming depth readback", .Copy)
                .use(copy, output, .CopySource)
                .use(copy, readbackTarget, .CopyDest)
                deref depthReadback = {output: output, target: readbackTarget, slot: d.depthSlot, copy: true}
                recorders.add(depthReadback)
            }
        }
    }

    // Declares the reflections from screen hits and traced scene misses.
    mtd declareViewTracedReflections(d: *ViewDraw) fail
    {
        let passes      = unwrap d.passes
        let forwardPass = ref passes.forwardPass
        let recorders   = ref passes.recorders
        with let graph  = ref .graph
        {
            // Screen hits and scene traversal supply the same reflection signal.
            if d.reflects
            {
                var cache = d.probes.cache
                if not cache.isValid() and me.globalIllumination.cache.buffer.isValid()
                {
                    cache = graph.importBuffer("probe radiance cache", me.globalIllumination.cache.buffer)
                }

                with forwardPass.screenLighting
                {
                    .reflections = me.tracedReflections.declare(graph,
                                                                ref me.screenSpace,
                                                                me.settings.screenSpace,
                                                                .depthPyramid,
                                                                .previousLit,
                                                                me.rayScene.tables(),
                                                                d.top,
                                                                d.probes,
                                                                me.globalIllumination.probeVolumeIndex(),
                                                                cache,
                                                                d.width,
                                                                d.height,
                                                                me.temporal.proxyPublication,
                                                                me.rayScene.revision,
                                                                d.inputs.toSlice(),
                                                                me.virtualTextureFeedbackResource(d),
                                                                d.frame.virtualTextureFeedback,
                                                                d.frame.imagePublications)
                }

                recorders.add(ref me.tracedReflections.clearMisses)
                recorders.add(ref me.tracedReflections.screenTrace)
                if me.tracedReflections.finalizeMisses.pipeline.isValid()
                {
                    recorders.add(ref me.tracedReflections.finalizeMisses)
                }

                recorders.add(ref me.tracedReflections.trace)
                for ref dispatch in me.tracedReflections.dispatches
                {
                    recorders.add(dispatch)
                }
            }
        }
    }

    // Declares the visible materials before screen-space lighting.
    mtd declareViewSurfaces(d: *ViewDraw) fail
        where ends .graph
        where ends any ViewPasses.recorders
    {
        let passes = unwrap d.passes
        let forwardPass = ref passes.forwardPass
        let recorders = ref passes.recorders
        with let graph = ref .graph
        {
            forwardPass.splitSurface     = {}
            forwardPass.splitLights      = []

            // Select the standard permutations whose complete surface can be recorded.
            let features = me.device.features()
            let pixelCount = cast(u64, d.width) * d.height
            let fillsGuides = me.materialOnceActive and me.visibilityInGBuffer and d.tiles.isValid() and not me.visibilityGroups.isEmpty()
            if d.tiles.lightingGroup != 0 or fillsGuides
            {
                Swag.require(d.sceneColorDesc.format == .Rgba16Float and features.fragmentStores and
                             pixelCount <= features.maxStorageBufferBytes / #sizeof(Shading.StoredVisibilitySurface),
                             "recorded visibility surfaces need their selected target and storage")
                let captures = ref passes.visibilityCaptures
                let lights   = ref passes.visibilityLights
                captures.resize(me.visibilityGroups.count)
                lights.resize(me.visibilityGroups.count)
                var selected = false
                for pipeline, group in me.visibilityGroups
                {
                    let key = me.pipelines.key(pipeline)
                    if not key.storedSurface
                    {
                        if fillsGuides
                        {
                            captures[group] = me.pipelines.handle(try me.surfaceCaptureOf(pipeline))
                        }

                        continue
                    }

                    captures[group] = me.pipelines.handle(pipeline)
                    lights[group] = try me.splitVisibilityPipeline(key)
                    selected = true
                }

                if selected
                {
                    forwardPass.splitLights = lights.toSlice()
                    forwardPass.splitSurface = .createBuffer("visibility surface", {size: pixelCount * #sizeof(Shading.StoredVisibilitySurface), usage: .Storage})
                }

                if selected or fillsGuides
                {
                    let target = fillsGuides ? d.gbuffer : d.sceneColor
                    let surfacePass = ref passes.visibilitySurface
                    deref surfacePass = {renderer: me, frame: forwardPass.frame, target: target, materialBuffer: me.visibilityInGBuffer and not fillsGuides ? d.gbuffer : {},
                                         surface: forwardPass.splitSurface, tiles: d.tiles, pipelines: captures.toSlice()}
                    let surface = .addPass("visibility surface", recordSlots: 1)
                    me.useVirtualTextureFeedback(d, surface)
                    readViewTextures(graph, surface, d.inputs.toSlice())
                    readViewTextures(graph, surface, d.wetnessInputs.toSlice())
                    readCulledDraws(graph, surface, d.culled)
                    .read(surface, target)
                    .read(surface, d.visibility)
                    .read(surface, d.tiles.decoded)
                    .read(surface, d.tiles.lists)
                    .use(surface, d.tiles.arguments, .IndirectArgument)
                    .read(surface, d.tiles.arguments)
                    if surfacePass.materialBuffer.isValid()
                    {
                        .read(surface, surfacePass.materialBuffer)
                    }

                    if selected
                    {
                        .write(surface, forwardPass.splitSurface)
                    }

                    .write(surface, target)
                    recorders.add(surfacePass)
                }
            }
        }
    }

    // Declares the forward pass that shades the opaque scene.
    mtd declareViewForward(d: *ViewDraw) fail
        where ends .graph
        where ends any ViewPasses.recorders
    {
        let passes        = unwrap d.passes
        let filterTargets = ref passes.filterTargets
        let forwardPass   = ref passes.forwardPass
        let recorders     = ref passes.recorders
        with let graph    = ref .graph
        {
            forwardPass.color            = d.sceneColor
            forwardPass.visibility       = d.visibility
            forwardPass.materialBuffer   = me.visibilityInGBuffer ? d.gbuffer : {}
            forwardPass.visibilityRaster = d.raster
            forwardPass.visibilityTiles  = d.tiles
            forwardPass.pyramid          = me.meshFrame and me.meshRuns ? me.gpuCulling.depthPyramid : {}
            forwardPass.occlusion        = {0, me.gpuCulling.pyramidSize, me.gpuCulling.pyramidLevels, me.gpuCulling.pyramidDepthSize}

            let atmosphere = forwardPass.atmosphere.enabled != 0 and me.settings.background == .Environment
            let shaded = .addPass("forward", recordSlots: atmosphere ? 2 : 1)
            me.useVirtualTextureFeedback(d, shaded)
            readViewTextures(graph, shaded, d.inputs.toSlice())
            readViewTextures(graph, shaded, d.wetnessInputs.toSlice())
            readCulledDraws(graph, shaded, d.culled)
            .read(shaded, d.sceneColor)
            if forwardPass.pyramid.isValid()
            {
                .read(shaded, forwardPass.pyramid)
            }

            if d.visibility.isValid()
            {
                .read(shaded, d.visibility)
            }

            if d.raster.isValid()
            {
                .read(shaded, d.raster.texels)
            }

            if d.tiles.isValid()
            {
                .read(shaded, d.tiles.decoded)
                .read(shaded, d.tiles.lists)
                .use(shaded, d.tiles.arguments, .IndirectArgument)
                .read(shaded, d.tiles.arguments)
            }

            if forwardPass.splitSurface.isValid()
            {
                .read(shaded, forwardPass.splitSurface)
            }

            if d.atlas.isValid()
            {
                .read(shaded, d.atlas)
            }

            if d.virtualPool.isValid()
            {
                .read(shaded, d.virtualPool)
            }

            if d.filterPool.isValid()
            {
                .read(shaded, d.filterPool)
            }

            if d.secondPool.isValid()
            {
                .read(shaded, d.secondPool)
            }

            for filter in filterTargets
            {
                .read(shaded, filter)
            }

            if d.probes.irradiance.isValid()
            {
                .read(shaded, d.probes.irradiance)
                .read(shaded, d.probes.visibility)
                .read(shaded, d.probes.data)
            }

            with forwardPass.screenLighting
            {
                if .occlusion.isValid()
                {
                    graph.read(shaded, .occlusion)
                }

                if .reflections.isValid()
                {
                    graph.read(shaded, .reflections)
                }

                if .diffuse.isValid()
                {
                    graph.read(shaded, .diffuse)
                }

                if .gatherState.isValid()
                {
                    graph.read(shaded, .gatherState)
                }

                if .gatherMirrored.isValid()
                {
                    graph.read(shaded, .gatherMirrored)
                }

                if .contactShadows.isValid()
                {
                    graph.read(shaded, .contactShadows)
                }
            }

            if d.emissiveRadiance.isValid()
            {
                .read(shaded, d.emissiveRadiance)
            }

            .write(shaded, d.sceneColor)
            .splitPass(shaded, forwardPass.itemCount())
            recorders.add(forwardPass)
        }
    }

    // An overlay can declare both scene draws and a HUD. Inspection still
    // needs the HUD, but has no shaded color for the first scene draw to load.
    mtd declareOverlayDraws(d: *ViewDraw) fail
    {
        let passes = unwrap d.passes
        let overlayContext = ref passes.overlayContext
        let recorders = ref passes.recorders
        with let graph = ref .graph
        {
            var clearScene = d.cameraFrame.inspectSurface
            for overlay in d.overlays
            {
                var overlayGraph = OverlayGraph{graph: graph, color: d.sceneColor, clearScene: clearScene,
                                                recorders: ref me.overlayRecorders, output: ref me.overlayOutput, screen: ref me.overlayScreen}
                try overlay.declare(me.device, overlayContext, ref overlayGraph)
                try overlayGraph.validate()
                clearScene = overlayGraph.clearScene
            }

            for ref recorder in me.overlayRecorders
            {
                recorders.add(recorder)
            }
        }
    }

    // Declares the medium in front of the opaque scene, the overlays and the reactive mask.
    mtd declareViewOverlays(d: *ViewDraw) fail
    {
        let passes          = unwrap d.passes
        let recorders       = ref passes.recorders
        let transparentPass = ref passes.transparentPass
        with let graph      = ref .graph
        {
            // The medium in front of the opaque scene, blended over it before the overlays and the
            // transparent surfaces, which apply it at their own depth.
            if me.fogsView(d)
            {
                let fog = try me.screenSpace.declareVolumetricFog(me.device,
                                                                  graph,
                                                                  d.cameraFrame,
                                                                  d.sceneColor,
                                                                  d.gbuffer,
                                                                  me.settings.volumetricFog,
                                                                  me.fogLightingOf(d),
                                                                  d.world,
                                                                  me.temporal.valid,
                                                                  recorders,
                                                                  d.request.particleVolumes)
                if fog.isValid()
                {
                    transparentPass.fog = fog.volume
                    transparentPass.frame.fogVolume = fog.words
                    transparentPass.frame.fogView   = vectorOf(fog.view)
                    let tail = ref me.screenSpace.fogCompose.constants
                    transparentPass.frame.fogProfile  = tail.medium
                    transparentPass.frame.fogExtra    = tail.extra
                    transparentPass.frame.fogRadiance = tail.extraRadiance
                    transparentPass.frame.fogAmbient  = tail.ambient
                    transparentPass.frame.fogLights   = tail.lights
                }
            }

            // The points and lines of the scene, which overlays and transparent surfaces lie over.
            if not passes.markDraws.isEmpty()
            {
                let marksPass = ref passes.marksPass
                try me.marks.prepareScenePipelines(me.device, {color: d.sceneColorDesc.format, samples: d.sceneColorDesc.samples})
                with marksPass
                {
                    .renderer        = me
                    .world           = d.world
                    .draws           = passes.markDraws.toSlice()
                    .samples         = d.sceneColorDesc.samples
                    .color           = d.sceneColor
                    .view            = MarkView.from(matrixOf(d.frame.viewProjection), d.eye, d.width, d.height)
                    .view.pixelScale = cast(f32, d.height) / d.outputHeight
                    .view.exposure   = d.frame.exposure.x
                }

                let pass = graph.addPass("points and lines")
                graph.read(pass, d.sceneColor)
                graph.write(pass, d.sceneColor)
                recorders.add(marksPass)
            }

            try me.declareOverlayDraws(d)

            // The reactive mask compares the final scene against its opaque color.
            if d.opaqueCopy
            {
                recorders.add(me.screenSpace.declareOpaqueCopy(graph, d.sceneColor, d.width, d.height))
            }
        }
    }

    // Declares the blends behind the glass and the panes that split the alpha fragments.
    mtd declareViewTransmission(d: *ViewDraw) fail
    {
        let passes           = unwrap d.passes
        let behindGlass      = ref passes.behindGlass
        let betweenPanes     = ref passes.betweenPanes
        let blendKeys        = ref passes.blendKeys
        let gbufferPass      = ref passes.gbufferPass
        let glassRefraction  = ref passes.glassRefraction
        let overlappingBack  = ref passes.overlappingBack
        let overlappingFront = ref passes.overlappingFront
        let paneDepthPass    = ref passes.paneDepthPass
        let paneKeys         = ref passes.paneKeys
        let rearDepthPass    = ref passes.rearDepthPass
        let rearPane         = ref passes.rearPane
        let recorders        = ref passes.recorders
        let transparentPass  = ref passes.transparentPass
        with let graph       = ref .graph
        {
            // Draw the blends wholly behind the glass before capturing the transmission source.
            var particles = try me.prepareParticleDraws(d, ref passes.particleKeys)
            let system = d.request.gpuParticles
            let hasGpuParticles = not d.gpuParticleRegion.isEmpty()
            let hasParticles = particles.keys.count != 0 or hasGpuParticles
            if hasGpuParticles and not particles.depth.isValid()
            {
                particles.depth = d.gbuffer
            }
            let transparent = me.transparentKeys.toSlice()
            deref behindGlass         = deref transparentPass
            behindGlass.keys          = transparent[0 until d.transmission.backgroundDraws]
            behindGlass.reflections   = {}
            behindGlass.filteredGlass = {}
            transparentPass.keys      = transparent[d.transmission.backgroundDraws until transparent.count]

            let orderedAlpha = me.supportsOrderedAlpha(ref me.settings, me.device.features(), d.width, d.height, d.sceneColorDesc.samples)

            if hasGpuParticles and not orderedAlpha
            {
                fail Errors.BadParameterError{"GPU particles require ordered alpha capture at the view's internal resolution"}
            }

            var gpuParticles: GpuParticleDraws
            if system
            {
                gpuParticles = try me.declareGpuParticleDraws(d, passes, system)
            }

            let partitioned = d.transmits and
                              d.sceneColorDesc.samples == 1 and
                              me.device.features().sampledDepth and
                              me.partitionTransmission(transparentPass.keys, paneKeys, blendKeys)
            let paneKeySlice = paneKeys.toSlice()
            let splitsAlpha  = partitioned and (not blendKeys.isEmpty() or hasParticles)
            if partitioned and (not splitsAlpha or orderedAlpha)
            {
                let reserved = system and hasGpuParticles ? system.capacity : 0_u32
                d.overlap = me.paneOverlap(d.world, paneKeySlice, blendKeys.toSlice(), matrixOf(d.frame.viewProjection), d.width, d.height, particles.keys.count + reserved)
            }

            let layersPanes = not d.overlap.isEmpty()
            let crop = layersPanes and cast(u64, d.width) * d.height > TransmissionRegion.paneDepthBudget(splitsAlpha)
                       ? d.overlap.depthCrop(d.width, d.height) : TransmissionRegion{}
            let paneOrigin = crop.depthOrigin()
            let paneWidth  = crop.isEmpty() ? d.width : crop.right - crop.left
            let paneHeight = crop.isEmpty() ? d.height : crop.bottom - crop.top
            var paneDepth: GraphResource
            if splitsAlpha or layersPanes
            {
                if try me.preparePaneDepth(paneKeySlice, required: hasGpuParticles)
                {
                    paneDepth = .createTexture("pane depth", {paneWidth, paneHeight, format: .Depth32Float, renderable: true, mipmaps: false})
                    paneDepthPass.keys  = paneKeySlice
                    paneDepthPass.depth = paneDepth
                    paneDepthPass.crop  = crop
                    transparentPass.frame.paneDepthOrigin = paneOrigin
                    let paneDepthDecl = .addPass("transmission depth", recordSlots: 1)
                    readViewTextures(graph, paneDepthDecl, d.inputs.toSlice())
                    .use(paneDepthDecl, paneDepth, .DepthTarget)
                    recorders.add(paneDepthPass)
                }
            }

            // Alpha fragments shade on either side of the nearest pane. Pixels with no pane
            // keep their overlapping alpha fragments in the final pass.
            if paneDepth.isValid() and splitsAlpha
            {
                deref overlappingBack = deref behindGlass
                if orderedAlpha
                {
                    // Draws wholly behind the panes enter the same ordered layers as the
                    // clipped fragments. They also fill the copy outside the pane silhouettes.
                    let overlappingCount = blendKeys.count
                    blendKeys.add(behindGlass.keys)
                    let prepared = blendKeys.isEmpty() or try me.prepareAlphaCapture(blendKeys.toSlice(), required: hasGpuParticles)
                    blendKeys.resize(overlappingCount)
                    if prepared
                    {
                        overlappingBack.unclipped = behindGlass.keys
                        behindGlass.keys = []
                        d.alphaStages[1] = true
                        d.alphaStages[5] = true
                    }
                }

                deref overlappingFront     = deref behindGlass
                overlappingFront.keys      = blendKeys.toSlice()
                overlappingFront.paneDepth = paneDepth
                overlappingFront.frame.paneDepthOrigin = paneOrigin
                overlappingBack.frame.paneDepthOrigin  = paneOrigin
                overlappingBack.keys       = overlappingFront.keys
                overlappingBack.paneDepth  = paneDepth
                overlappingBack.paneClip   = .AlphaBehind
                overlappingBack.particles  = particles
                overlappingFront.particles = particles
                overlappingBack.gpuParticles  = gpuParticles
                overlappingFront.gpuParticles = gpuParticles
                transparentPass.keys       = paneKeySlice
            }

            if paneDepth.isValid() and layersPanes and (not splitsAlpha or d.alphaStages[1])
            {
                var rearDepth: GraphResource
                if splitsAlpha
                {
                    rearDepth = .createTexture("second pane depth", {paneWidth, paneHeight, format: .Depth32Float, renderable: true, mipmaps: false})
                    deref rearDepthPass   = deref paneDepthPass
                    rearDepthPass.depth   = rearDepth
                    rearDepthPass.nearest = paneDepth
                    let rearDepthDecl = .addPass("second transmission depth", recordSlots: 1)
                    readViewTextures(graph, rearDepthDecl, d.inputs.toSlice())
                    .read(rearDepthDecl, paneDepth)
                    .use(rearDepthDecl, rearDepth, .DepthTarget)
                    recorders.add(rearDepthPass)

                    if paneOrigin != 0
                    {
                        transparentPass.rearDepth = rearDepth
                    }

                    overlappingBack.rearDepth = rearDepth
                    deref betweenPanes        = deref overlappingFront
                    betweenPanes.rearDepth    = rearDepth
                    betweenPanes.paneClip     = .AlphaBetween
                    betweenPanes.clipRegion   = crop
                    d.alphaStages[3]          = true
                    if hasParticles
                    {
                        let masks = try me.declareParticlePaneMasks(d, passes, ref particles, paneDepth, rearDepth, paneOrigin)
                        overlappingBack.particles.paneMasks  = masks
                        betweenPanes.particles.paneMasks     = masks
                        overlappingFront.particles.paneMasks = masks
                    }
                }

                // The second copy includes the rear refraction and any alpha in front of it.
                deref rearPane = deref transparentPass

                // The reflection grid belongs to the nearest pane.
                rearPane.reflections      = {}
                rearPane.filteredGlass    = {}
                rearPane.paneDepth        = paneDepth
                rearPane.paneClip         = .RearGlass
                rearPane.rearDepth        = rearDepth
                transparentPass.paneDepth = paneDepth
                transparentPass.paneClip  = .NearestGlass
            }

            if not (paneDepth.isValid() and splitsAlpha)
            {
                if d.transmits and particles.keys.count
                {
                    // With no sampled pane depth, only the conservative prefix can enter
                    // the color copied behind every transmissive surface.
                    let cutoff = cast(u64, ~orderedBits(d.transmission.farthest))
                    var rear = 0_u64
                    for key in particles.keys
                    {
                        if (key >> 32) >= cutoff
                        {
                            break
                        }

                        rear += 1
                    }

                    behindGlass.particles = particles
                    behindGlass.particles.keys = particles.keys[until rear]
                    particles.first = cast(u32, rear)
                    particles.keys  = particles.keys[rear until]
                }

                transparentPass.particles = particles
                transparentPass.gpuParticles = gpuParticles
            }

            if orderedAlpha
            {
                if d.transmits
                {
                    d.alphaStages[0] = behindGlass.keys.count ? try me.prepareAlphaCapture(behindGlass.keys) : behindGlass.particles.keys.count != 0
                }
                else
                {
                    d.alphaStages[4] = not transparentPass.keys.count ? hasParticles : try me.prepareAlphaCapture(transparentPass.keys, required: hasGpuParticles)
                }
            }

            if hasGpuParticles and (d.transmits ? not d.alphaStages[1] : not d.alphaStages[4])
            {
                fail Errors.BadParameterError{"the view cannot compose GPU particles with its transparent surfaces"}
            }

            if d.reflects and
               d.transmits and
               d.gbuffer.isValid() and
               d.sceneColorDesc.samples == 1
            {
                let volume = me.glassRefractionRegions(d.world, matrixOf(d.frame.viewProjection), d.width, d.height)
                let region = volume.regions[0]
                if not region.isEmpty() and not me.glassRefractionPipeline.isValid()
                {
                    me.glassRefractionPipeline = try me.optionalCompute(GlassRefractionPass.pipelineDesc(me.device.features().rayQuery))
                }

                if not region.isEmpty() and me.glassRefractionPipeline.isValid()
                {
                    let opaqueDepth = gbufferPass.itemCount() ? d.gbuffer : GraphResource{}
                    deref glassRefraction = {pipeline: me.glassRefractionPipeline, constants: {scene: me.rayScene.tables(), paneOrigin: paneOrigin}, regions: volume.regions,
                                             paneDepth: paneDepth, opaqueDepth: opaqueDepth, nearest: volume.nearest, sampler: me.screenSpace.nearest}
                    glassRefraction.declare(graph, d.top, d.width, d.height, d.inputs.toSlice())
                    let second = volume.regions[1]
                    transparentPass.frame.glassExit[2] = region.left | (region.top << 16)
                    if second.isEmpty()
                    {
                        let strength = Math.min(1.0, cast(f32, GlassRefractionPass.PixelBudget - GlassRefractionPass.workPixels(region)) / GlassRefractionPass.FadePixels)
                        transparentPass.frame.glassExit[3] = cast #bit (u32, strength)
                    }
                    else
                    {
                        transparentPass.frame.glassExit[3] = second.left | (second.top << 16)
                    }

                    recorders.add(glassRefraction)
                }
            }
        }
    }

    // Declares the transparent stages, each with its alpha capture and resolve.
    mtd declareViewTransparency(d: *ViewDraw) fail
    {
        let passes           = unwrap d.passes
        let behindGlass      = ref passes.behindGlass
        let betweenPanes     = ref passes.betweenPanes
        let copyPass         = ref passes.copyPass
        let filterTargets    = ref passes.filterTargets
        let glassRefraction  = ref passes.glassRefraction
        let overlappingBack  = ref passes.overlappingBack
        let overlappingFront = ref passes.overlappingFront
        let rearCopyPass     = ref passes.rearCopyPass
        let rearPane         = ref passes.rearPane
        let recorders        = ref passes.recorders
        let transparentPass  = ref passes.transparentPass
        with let graph       = ref .graph
        {
            let stages       = [behindGlass, overlappingBack, rearPane, betweenPanes, transparentPass, overlappingFront]
            let stageNames   = ["transparent behind glass", "alpha behind pane", "rear glass", "alpha between panes", "transparent", "alpha in front of pane"]
            let clearNames   = ["alpha clear behind glass", "alpha clear behind pane", "", "alpha clear between panes", "alpha clear", "alpha clear in front of pane"]
            let captureNames = ["alpha capture behind glass", "alpha capture behind pane", "", "alpha capture between panes", "alpha capture", "alpha capture in front of pane"]
            let resolveNames = ["alpha resolve behind glass", "alpha resolve behind pane", "", "alpha resolve between panes", "alpha resolve", "alpha resolve in front of pane"]
            var capture: AlphaResources
            var transmissionSource: GraphResource
            for stage, index in stages
            {
                let drawsRearPane = stage == rearPane and stage.keys.count != 0
                if drawsRearPane or (d.transmits and stage == transparentPass)
                {
                    if not transmissionSource.isValid()
                    {
                        transmissionSource = .createTexture("transmission source", {d.width, d.height, format: .Rgba16Float,
                                                                                    renderable: true, storage: me.downsamplePipeline.isValid()})
                    }

                    copyPass.sceneColor = d.sceneColor
                    copyPass.copy       = transmissionSource
                    copyPass.width      = d.width
                    copyPass.height     = d.height
                    let refresh = not drawsRearPane and
                                  rearPane.keys.count != 0 and
                                  me.transmissionRefreshPipeline.isValid() and
                                  not d.overlap.isFull(d.width, d.height)
                    let copyName = drawsRearPane ? "transmission copy behind rear glass" : "transmission copy"
                    let copied   = .addPass(refresh ? "transmission refresh" : copyName, refresh ? .Compute : .Graphics)
                    .read(copied, d.sceneColor)
                    .write(copied, transmissionSource)
                    if drawsRearPane
                    {
                        deref rearCopyPass = deref copyPass
                        recorders.add(rearCopyPass)
                    }
                    else
                    {
                        if refresh
                        {
                            copyPass.refresh = me.transmissionRefreshPipeline
                            copyPass.region  = d.overlap
                            copyPass.sampler = me.defaultEntry
                        }

                        recorders.add(copyPass)
                    }

                    stage.transmission = transmissionSource
                    stage.opaqueDepth  = d.gbuffer
                    if not drawsRearPane
                    {
                        stage.refraction = glassRefraction.outputs
                    }
                }

                let drawsParticles = stage.particles.keys.count != 0 or stage.gpuParticles.isValid()
                if not stage.keys.count and not drawsParticles
                {
                    continue
                }

                stage.color = d.sceneColor
                let capturesAlpha = d.alphaStages[index]
                if drawsParticles
                {
                    stage.particles.pipeline = try me.particlePipelines.prepare(me.device, d.sceneColorDesc.samples, capturesAlpha)
                }

                var alphaRegion: TransmissionRegion
                if capturesAlpha
                {
                    alphaRegion = me.alphaCaptureRegion(stage, d.cameraFrame)
                    if not stage.clipRegion.isEmpty()
                    {
                        alphaRegion = alphaRegion.intersected(stage.clipRegion)
                        if alphaRegion.isEmpty()
                        {
                            continue
                        }

                        stage.clipRegion = alphaRegion
                    }

                    if not capture.layers.isValid()
                    {
                        capture = AlphaResources.declare(graph, d.width, d.height, me.device.features())
                    }

                    let clear = .addPass(clearNames[index], .Compute)
                    .write(clear, capture.layers)
                    passes.alphaClearPasses[index] = {me.alphaClearPipeline, capture.layers, d.width, alphaRegion}
                    recorders.add(ref passes.alphaClearPasses[index])
                    stage.capture = capture
                }

                let blended = .addPass(capturesAlpha ? captureNames[index] : stageNames[index], recordSlots: stage.unclipped.count ? 2 : 1)
                if capturesAlpha
                {
                    .use(blended, d.sceneColor, .DepthRead)
                    .write(blended, capture.layers)
                    .write(blended, capture.weights)
                    .write(blended, capture.opticalDepth)
                }
                else
                {
                    .read(blended, d.sceneColor)
                    .write(blended, d.sceneColor)
                }

                if stage.paneDepth.isValid()
                {
                    .read(blended, stage.paneDepth)
                }

                if stage.rearDepth.isValid()
                {
                    .read(blended, stage.rearDepth)
                }

                readViewTextures(graph, blended, d.inputs.toSlice())
                if stage.transmission.isValid()
                {
                    .read(blended, stage.transmission)
                }

                for output in stage.refraction where output.isValid()
                {
                    .read(blended, output)
                }

                if stage.opaqueDepth.isValid()
                {
                    .use(blended, stage.opaqueDepth, .DepthRead)
                }

                if d.atlas.isValid()
                {
                    .read(blended, d.atlas)
                }

                if d.virtualPool.isValid()
                {
                    .read(blended, d.virtualPool)
                }

                // The transparent surfaces mark the pages they read, where fragment shaders write.
                if d.virtualMarks.isValid() and me.device.features().fragmentStores
                {
                    .write(blended, d.virtualMarks)
                }

                if d.filterPool.isValid()
                {
                    .read(blended, d.filterPool)
                }

                if d.secondPool.isValid()
                {
                    .read(blended, d.secondPool)
                }

                for filter in filterTargets
                {
                    .read(blended, filter)
                }

                if d.probes.irradiance.isValid()
                {
                    .read(blended, d.probes.irradiance)
                    .read(blended, d.probes.visibility)
                    .read(blended, d.probes.data)
                }

                if stage.visibility.isValid()
                {
                    .read(blended, stage.visibility)
                }

                if stage.reflections.isValid()
                {
                    .read(blended, stage.reflections)
                }

                if stage.filteredGlass.color.isValid()
                {
                    .read(blended, stage.filteredGlass.color)
                    .read(blended, stage.filteredGlass.depth)
                }

                if stage.fog.isValid()
                {
                    .read(blended, stage.fog)
                }

                if stage.gpuParticles.isValid()
                {
                    .read(blended, stage.gpuParticles.records)
                    .use(blended, stage.gpuParticles.arguments, .IndirectArgument)
                }

                if drawsParticles and stage.particles.paneMasks.isValid()
                {
                    .read(blended, stage.particles.paneMasks)
                }

                if drawsParticles and stage.particles.depth.isValid()
                {
                    .read(blended, stage.particles.depth)
                    .use(blended, stage.particles.depth, .DepthRead)
                }

                // The alpha pass clears the tail attachments when it begins. Record it whole.
                if not capturesAlpha and not drawsParticles
                {
                    .splitPass(blended, stage.itemCount())
                }

                recorders.add(stage)

                if capturesAlpha
                {
                    let resolve = .addPass(resolveNames[index])
                    .read(resolve, capture.layers)
                    .read(resolve, capture.weights)
                    .read(resolve, capture.opticalDepth)
                    .read(resolve, d.sceneColor)
                    .write(resolve, d.sceneColor)
                    passes.alphaResolvePasses[index] = {me.alphaResolvePipeline, me.defaultEntry, capture, d.sceneColor, alphaRegion, d.width, d.height}
                    recorders.add(ref passes.alphaResolvePasses[index])
                }
            }
        }
    }

    // Declares the history, the upscale, the output and the post-processing.
    mtd declareViewOutput(d: *ViewDraw) fail
    {
        let passes     = unwrap d.passes
        let outputPass = ref passes.outputPass
        let recorders  = ref passes.recorders
        with let graph = ref .graph
        {
            // Keep the inspection geometry out of the lit history sampled by diffuse and reflection rays.
            if d.probeDebug != .None and d.probes.irradiance.isValid()
            {
                try me.globalIllumination.debug.declare(me.device, graph, recorders, ref me.globalIllumination, d.probes, d.probeDebug, d.sceneColor, matrixOf(d.frame.viewProjection), me.settings.exposure.scale, ref me.rayScene)
            }

            // The upscale stage, from the render size to the output size (std.prism.034). The
            // temporal upscaler resolves the jitter of the lit scene as it upscales; otherwise
            // temporal anti-aliasing resolves it at the render size, and the spatial upscaler
            // brings the result to the output size.
            var lit = d.sceneColor
            if d.temporalUpscaling
            {
                lit = me.upscaler.declareTemporal(graph, ref me.screenSpace, d.sceneColor, d.outputWidth, d.outputHeight, me.temporal.outputValid, me.settings.screenSpace, me.temporal.jitterPhases)
                recorders.add(ref me.upscaler.upscale)
            }
            else
            {
                if d.antiAliasing
                {
                    lit = me.screenSpace.declareAntiAliasing(graph, me.settings.screenSpace, d.sceneColor, d.width, d.height, me.temporal.outputValid, me.temporal.jitterPhases)
                    recorders.add(ref me.screenSpace.antiAliasing)
                }

                if d.upscaling
                {
                    lit = me.upscaler.declareSpatial(graph, lit, d.outputWidth, d.outputHeight)
                    recorders.add(ref me.upscaler.upscale)
                }
            }

            let cut       = d.screenSpace ? me.screenSpace.cut : GraphResource{}
            var sharpness = d.sharpness
            if d.blurMotion and me.temporal.outputValid
            {
                lit = me.motionBlur.declare(graph, lit, d.gbuffer, cut, d.cameraFrame, me.settings.motionBlur.shutterAngle,
                                            me.screenSpace.viewDescriptor.index, me.clampEntry.index, recorders)
            }

            if d.defocus.x > 0
            {
                let depth          = d.gbuffer.isValid() ? d.gbuffer : d.sceneColor
                let samples        = d.gbuffer.isValid() ? 1 : d.sceneColorDesc.samples
                // Keep the combined lens and shutter path consistent while motion history initializes.
                let focusSharpness = d.cameraFrame.motionBlur ? 0 : sharpness
                lit = me.depthOfField.declare(graph, lit, depth, d.cameraFrame, d.defocus, samples, me.clampEntry.index, focusSharpness, recorders)
                if not d.cameraFrame.motionBlur
                {
                    sharpness = 0
                }
            }

            // The standalone pass also seeds the output overlays' writable target when
            // the lens composite has already applied sharpening.
            if sharpness > 0 or me.overlayOutput.draws.count
            {
                try me.upscaler.prepareSharpen(me.device)
                lit = me.upscaler.declareSharpen(graph, lit, d.outputWidth, d.outputHeight, sharpness, me.clampEntry.index)
                recorders.add(ref me.upscaler.sharpen)
                me.overlayOutput.declare(graph, lit, recorders)
            }

            // Post-processing: bloom and metered exposure over the linear scene color.
            if me.postProcessing
            {
                me.post.declare(graph, lit, me.settings, outputPass, recorders, cut, d.gbuffer)
            }
            else
            {
                me.post.resetExposure()
                if not d.neutral
                {
                    outputPass.setGrade(me.settings.autoExposure)
                }
            }

            outputPass.sceneColor = lit
            outputPass.display    = d.display
            let output = .addPass("output")
            .read(output, lit)
            let lutStrength = me.settings.colorLutIntensity
            if me.colorLutEntry.index != 0 and not d.neutral and Math.isFinite(lutStrength) and lutStrength > 0
            {
                let lut = .importTexture("color LUT", me.colorLutTexture, .ShaderRead)
                .read(output, lut)
                outputPass.constants.lutTexture  = me.colorLutEntry.index
                outputPass.constants.lutControls = packColorLut(me.colorLutSize, lutStrength)
            }

            if outputPass.bloom.isValid()
            {
                .read(output, outputPass.bloom)
            }

            if outputPass.exposure.isValid()
            {
                .read(output, outputPass.exposure)
            }

            if outputPass.localExposure.isValid()
            {
                .read(output, outputPass.localExposure)
            }

            .write(output, d.display)
            recorders.add(outputPass)

            if d.screenSpace and (me.settings.screenSpace.debugView != .None or me.screenSpace.diagnostics.isValid())
            {
                let debug = me.screenSpace.declareDebug(ref me.graph, me.settings.screenSpace, d.display, d.outputWidth, d.outputHeight, me.settings.exposure.scale, d.background)
                if debug
                {
                    recorders.add(debug)
                }
            }

            me.overlayScreen.declare(graph, d.display, recorders)
        }
    }

    mtd declareShadedView(d: *ViewDraw) fail
    {
        let profiler = ref .frameProfiler
        let lighting = profiler.beginJob("Declare screen-space lighting passes", d.declaring)
        try .declareViewSurfaces(d)
        try .declareViewEmissiveLighting(d)
        try .declareViewScreenSpace(d)
        try .declareViewTracedReflections(d)
        profiler.endJob(lighting)

        let shading = profiler.beginJob("Declare forward shading pass", d.declaring)
        try .declareViewForward(d)

        // Screen rays intersect opaque depth. Keep the matching radiance
        // before camera-path films, overlays and inspection geometry.
        if d.screenSpace and .screenSpace.lit.isValid()
        {
            let passes  = unwrap d.passes
            let litCopy = .screenSpace.declareLitCopy(ref .graph, .copyPipeline, d.sceneColor)
            litCopy.background = passes.copyPass.background
            litCopy.sampler    = passes.copyPass.sampler
            passes.recorders.add(litCopy)
        }

        profiler.endJob(shading)

        let overlays = profiler.beginJob("Declare overlays", d.declaring)
        try .declareViewOverlays(d)
        try .declareViewWater(d)
        profiler.endJob(overlays)

        let transparency = profiler.beginJob("Declare transparency passes", d.declaring)
        try .declareViewTransmission(d)
        try .declareViewTransparency(d)
        profiler.endJob(transparency)

        let output = profiler.beginJob("Declare output passes", d.declaring)
        try .declareViewOutput(d)
        profiler.endJob(output)
    }

    // Declares, records and submits the passes of a view whose preparation has completed.
    //
    // Given the running job of the frame's graph, the parts of the passes record as jobs of that
    // graph and a device job submits them, so the device thread does not wait for them. Without
    // one, the passes record and submit before the call returns.
    mtd drawView(job: Threading.TaskJob, world: *const RenderWorld, request: *const RenderView, cameraFrame: *const CameraFrame, picking: TargetHandle,
                 submission: maybe *ViewSubmission = null, workers = 0_u32, executor: maybe *Swag.Executor = null) fail
    {
        defer #fail .shadows.dropsViews = true

        var d        = ViewDraw{world: world, request: request, cameraFrame: cameraFrame, picking: picking, job: job}
        let profiler = ref .frameProfiler

        try .setupViewDraw(ref d)
        try .beginViewDrawFrame(ref d)
        try .declareViewPasses(ref d)

        let setup = profiler.beginJob("Declare frame targets and shadows", d.declaring)
        try .declareViewTargets(ref d)
        try .declareViewSetupPasses(ref d)
        try .declareViewShadows(ref d)
        profiler.endJob(setup)

        let tracingPasses = profiler.beginJob("Declare ray tracing and probe passes", d.declaring)
        try .declareViewTracing(ref d)
        profiler.endJob(tracingPasses)

        let visibility = profiler.beginJob("Declare visibility and depth passes", d.declaring)
        try .declareViewVisibility(ref d)
        try .declareViewOpaqueDepth(ref d)
        let viewPasses = unwrap d.passes
        .globalIllumination.finishAsyncUpdate(ref .graph, ref viewPasses.recorders, d.probes, d.top, d.inputs.toSlice())
        profiler.endJob(visibility)

        if d.cameraFrame.inspectSurface
        {
            // Keep visibility and streaming feedback, but skip the lit image that
            // the inspection pass would replace in its entirety.
            try .declareViewSurfaces(ref d)
            try .declareViewScreenSpace(ref d)
            .screenSpace.gbuffer     = d.gbuffer
            .screenSpace.diagnostics = {}
            let debug = unwrap .screenSpace.declareDebug(ref .graph, .settings.screenSpace, d.display, d.outputWidth, d.outputHeight, .settings.exposure.scale, d.background)
            viewPasses.recorders.add(debug)
            try .declareOverlayDraws(ref d)
            .overlayScreen.declare(ref .graph, d.display, ref viewPasses.recorders)
            .temporal.reset()
        }
        else
        {
            try .declareShadedView(ref d)
        }

        .declareVirtualTextureReadback(ref d)
        profiler.endJob(d.declaring)

        // The passes record the draws as they are now, and the shadow views the frame draws stay
        // valid for the next frame unless it fails, which the next frame's planning reads.
        .recordedDraws         = .capturedDraws()
        .shadows.retainedViews = d.retainShadows ? d.shadowViews : 0
        // The next frame can stage another pose array while these passes record.
        let poseUpload = .deformation.frameArray().serial

        let passes      = unwrap d.passes
        passes.simulationTick = request.simulationTick
        passes.frameRequest   = request.frameRequest
        let recorders   = ref passes.recorders
        let depthSlot   = d.depthSlot
        let virtualFeedback = d.virtualTextureSlot
        let marks       = d.virtualSlot
        let keepsTemporal = d.cameraFrame.usesGBuffer() and not d.cameraFrame.inspectSurface
        let tracing     = d.emissive or d.reflects or d.traces
        let proxyPublication = d.reflects ? .rayScene.revision : 0
        if not job.current().isValid()
        {
            try .executeViewGraph(recorders.toSlice(), profiler, depthSlot, marks, virtualFeedback, passes.frameRequest)
            .finishView(world, tracing, keepsTemporal, poseUpload, proxyPublication, passes.simulationTick, passes.frameRequest)
            return
        }

        // The parts of the passes record as jobs of the frame's graph, on any worker, and a device
        // job submits them once they are all recorded.
        let pieces   = try .beginViewExecution(recorders.toSlice(), profiler, workers)
        let jobs     = FrameJobs{graph: job.graph(), parent: job, executor: executor ? executor : .deviceThread}
        let renderer = me
        let executorPinned = jobs.executor != null
        let submit = jobs.device(func|renderer, world, passes, depthSlot, marks, tracing, keepsTemporal, executorPinned, poseUpload, proxyPublication, submission|(job) fail
        {
            if let ready = job.readyAt() where ready
            {
                let name = executorPinned ? "submit executor dispatch" : "submit caller dispatch"
                renderer.frameProfiler.noteScheduledStart(name, ready)
            }

            try renderer.endViewExecution(passes.recorders.toSlice(), depthSlot, marks, submission,
                                          passes.virtualTextureReadback.slot, passes.frameRequest)
            renderer.finishView(world, tracing, keepsTemporal, poseUpload, proxyPublication, passes.simulationTick, passes.frameRequest)
        })
        let renderGraph = ref .graph
        for _ in pieces
        {
            let piece = jobs.pool(func|renderGraph, passes|(part)
            {
                renderGraph.recordNextPiece(passes.recorders.toSlice(), part.readyAt())
            })
            jobs.precede(piece, submit)
        }
    }
}

internal impl Renderer
{
    mtd virtualTextureFeedbackResource(draw: *ViewDraw)->GraphResource
        where ends .graph
    {
        if let slot = draw.virtualTextureSlot where not draw.virtualTextureRequests.isValid()
        {
            draw.virtualTextureRequests = .graph.importBuffer("virtual texture requests", slot.output)
        }

        return draw.virtualTextureRequests
    }

    mtd useVirtualTextureFeedback(draw: *ViewDraw, pass: GraphPass)
        where ends .graph
    {
        let requests = .virtualTextureFeedbackResource(draw)
        if requests.isValid()
        {
            .graph.use(pass, requests, .StorageWrite)
        }
    }

    mtd declareVirtualTextureReadback(draw: *ViewDraw)
        where ends .graph
        where ends any ViewPasses.recorders
    {
        if let slot = draw.virtualTextureSlot
        {
            let passes = unwrap draw.passes
            let target = .graph.importBuffer("virtual texture readback", slot.readback, .CopyDest)
            let pass = .graph.addPass("virtual texture readback", .Copy)
            .graph.use(pass, draw.virtualTextureRequests, .CopySource)
            .graph.use(pass, target, .CopyDest)
            passes.virtualTextureReadback = {draw.virtualTextureRequests, target, slot}
            passes.recorders.add(ref passes.virtualTextureReadback)
        }
    }
}

internal func readViewTextures(graph: *RenderGraph, pass: GraphPass, inputs: [..] const GraphResource)
    where ends graph
{
    for input in inputs
    {
        graph.read(pass, input)
    }
}
