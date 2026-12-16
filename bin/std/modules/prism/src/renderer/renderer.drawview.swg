#global public

using Core, Core.Math, Assets

internal impl Renderer
{
    // Declares, records and submits the passes of a view whose preparation has completed.
    //
    // Given the running job of the frame's graph, the parts of the passes record as jobs of that
    // graph and a device job submits them, so the device thread does not wait for them. Without
    // one, the passes record and submit before the call returns.
    mtd drawView(job: Threading.TaskJob, world: *const RenderWorld, request: *const RenderView, cameraFrame: *const CameraFrame, picking: TargetHandle) fail
    {
        defer #fail .shadows.retainedViews = 0

        let neutral  = .settings.neutralLighting
        let profiler = ref .frameProfiler

        let camera     = request.camera
        let target     = request.target
        let background = request.background
        let overlays   = request.overlays
        let eye        = camera.position()
        let forward    = (camera.target - eye).normalized()

        let outputWidth  = cameraFrame.outputWidth
        let outputHeight = cameraFrame.outputHeight
        let width        = cameraFrame.width
        let height       = cameraFrame.height
        let upscaling    = width != outputWidth or height != outputHeight

        let prepared             = ref .viewPreparation
        var frame                = prepared.frame
        let outputViewProjection = cameraFrame.outputProjection
        let exposure             = neutral ? 1_f32 : .settings.exposure.scale
        let probeDebug           = cameraFrame.probeDebug
        let screenSpace          = cameraFrame.screenSpace
        let temporalUpscaling    = cameraFrame.temporalUpscaling
        let antiAliasing         = cameraFrame.antiAliasing
        let mipBias              = prepared.mipBias
        let streamingMeshes      = prepared.streamingMeshes
        let retainShadows        = prepared.retainShadows
        let shadowViews          = prepared.shadowViews

        let emissive = prepared.emissive
        let traces   = prepared.traces
        let reflects = prepared.reflects

        // The brightest directional light gets contact shadows, or a traced shadow in place of its
        // shadow map in frames that trace the scene for another pass.
        let tracesShadow = prepared.tracesShadow
        Swag.assert(not tracesShadow or emissive or reflects or traces, "the frame traces the shadow without a traced scene")
        let contacts = screenSpace and
           .lighting and
           .settings.contactShadows.enabled and
           .settings.contactShadows.strength > 0 and
           .settings.contactShadows.maxDistance > 0
        var contactDirection       = Vector3{}
        var contactRadius          = 0_f32
        var contactDirectionalSlot = Swag.U32.Max
        if tracesShadow or contacts
        {
            contactDirectionalSlot = .lightGrid.brightestDirectional()
            if contactDirectionalSlot != Swag.U32.Max
            {
                let light  = .lightGrid.gpuLights[.lightGrid.directional[contactDirectionalSlot]]
                let travel = Vector3{cast #bit (f32, light.words[4]), cast #bit (f32, light.words[5]), cast #bit (f32, light.words[6])}
                contactDirection = travel * -1
                contactRadius    = cast #bit (f32, light.words[19])
            }

            if contactDirectionalSlot != Swag.U32.Max and not tracesShadow
            {
                try .contactShadows.prepare(.device)
            }
        }

        var blendVisibility: TransmissionRegion
        if traces and
           screenSpace and
           .settings.screenSpace.occlusion.enabled and
           .settings.screenSpace.occlusion.radius > 0 and
           .rayStructures.isBuilt()
        {
            blendVisibility = .blendVisibilityRegion(world, frame.viewProjection, width, height)
        }

        .postProcessing = not neutral and
                          (.settings.bloom.intensity > 0 or .settings.autoExposure.enabled) and
                          PostProcess.isSupported(.device)
        if .postProcessing
        {
            if not .post.isCreated()
            {
                .post = try PostProcess.create(.device)
            }

            .post.prepare(outputWidth, outputHeight, .settings.bloom)
        }

        var glassBounds:  Bounds
        var transmission: {needed: bool, backgroundDraws: u32, glossy: bool}
        if not neutral
        {
            transmission = .transmissionDraws(world, eye, forward, reflects ? ref glassBounds : null)
        }

        let transmits  = transmission.needed
        let opaqueCopy = (antiAliasing or temporalUpscaling) and
                         .transparentKeys.count and
                         .settings.screenSpace.antiAliasing.transparencyResponse > 0
        if screenSpace
        {
            try .screenSpace.prepareEffects(.device, cast(string, FullScreenShader), ref .settings, antiAliasing, reflects, opaqueCopy)
        }

        // Sharpening and output overlays run at the resolved size.
        let resolved  = antiAliasing or upscaling
        let sharpness = resolved ? .settings.resolution.sharpness : 0
        if upscaling
        {
            try .upscaler.prepareUpscale(.device, temporalUpscaling)
        }

        // Temporal upscaling samples the material textures at the levels of the output size.
        frame.viewport = {cast(f32, width), cast(f32, height), transmits ? Math.sqrt(cast(f32, width) * height) : 0, mipBias}

        // The frame takes the slot of the oldest frame in flight, once the GPU has finished it.
        let waiting = profiler.beginWait("frame wait")
        let slot    = try .beginViewFrame()
        profiler.endJob(waiting)
        profiler.beginFrame(.device, slot)
        let slotting = profiler.beginJob("draw slots")
        try .writeDrawSlots(slot, prepared.shadowViews)
        try .writeMeshClusters(slot)
        try .prepareCulledDraws(world, cameraFrame, slot, screenSpace)
        try .prepareShadowCulledDraws(world, slot, shadowViews)
        profiler.endJob(slotting)
        if .lighting and not neutral
        {
            let writing = profiler.beginJob("light data")
            try .writeLightData(slot)
            profiler.endJob(writing)
        }

        if screenSpace
        {
            try .previousTransforms.update(.device, world, ref .temporal)
        }

        if .visibilityFrame
        {
            try .writeVisibilityDraws(screenSpace)
        }

        let declaring = profiler.beginJob("declare passes")

        // The passes and their recorders live in the renderer: the jobs that record them may run
        // after this function returns.
        let passes = .resetViewPasses()
        let pickingPass          = ref passes.pickingPass
        let palettePass          = ref passes.palettePass
        let clusterPass          = ref passes.clusterPass
        let depthPass            = ref passes.depthPass
        let gbufferPass          = ref passes.gbufferPass
        let secondDepthPass      = ref passes.secondDepthPass
        let secondGBufferPass    = ref passes.secondGBufferPass
        let forwardPass          = ref passes.forwardPass
        let visibilityPass       = ref passes.visibilityPass
        let secondVisibilityPass = ref passes.secondVisibilityPass
        let overlayContext       = ref passes.overlayContext
        let copyPass             = ref passes.copyPass
        let transparentPass      = ref passes.transparentPass
        let behindGlass          = ref passes.behindGlass
        let overlappingBack      = ref passes.overlappingBack
        let overlappingFront     = ref passes.overlappingFront
        let betweenPanes         = ref passes.betweenPanes
        let rearPane             = ref passes.rearPane
        let rearCopyPass         = ref passes.rearCopyPass
        let paneDepthPass        = ref passes.paneDepthPass
        let rearDepthPass        = ref passes.rearDepthPass
        let paneKeys             = ref passes.paneKeys
        let blendKeys            = ref passes.blendKeys
        let blendOcclusion       = ref passes.blendOcclusion
        let blendOcclusionFilter = ref passes.blendOcclusionFilter
        let glassReflections     = ref passes.glassReflections
        let glassHistory         = ref passes.glassHistory
        let glassSpatial         = ref passes.glassSpatial
        let glassRefraction      = ref passes.glassRefraction
        let outputPass           = ref passes.outputPass
        deref palettePass      = JointPalettePass{.deformation.palettePipeline, .deformation.captured()}
        deref clusterPass      = LightClusterPass.of(ref .lightGrid)
        deref depthPass        = DepthPrepass{renderer: me, world: world, frame: frame}
        deref gbufferPass      = GBufferPass{renderer: me, world: world, frame: frame, temporal: {.temporal.viewProjection, .temporal.previousViewProjection}}
        deref forwardPass      = ForwardPass{renderer: me, world: world, frame: frame}
        deref visibilityPass   = VisibilityPass{renderer: me, world: world, frame: frame}
        deref copyPass         = TransmissionCopyPass{pipeline: .copyPipeline, downsample: .downsamplePipeline, sampler: .clampEntry}
        copyPass.constants.background = backgroundRadiance(background, .settings.background == .Environment)
        deref transparentPass  = TransparentPass{renderer: me, world: world, frame: frame, background: copyPass.constants.background}
        deref overlappingBack  = deref transparentPass
        deref overlappingFront = deref transparentPass
        deref betweenPanes     = deref transparentPass
        deref rearPane         = deref transparentPass
        deref paneDepthPass    = TransmissionDepthPass{renderer: me, world, frame: frame}
        deref outputPass       = ToneMapPass{pipeline: .toneMapPipeline, sampler: .clampEntry.index}
        outputPass.constants.background = background
        outputPass.constants.toneMapper = cast(s32, .settings.toneMapper)
        outputPass.constants.dither     = displayStep(try .device.targetDesc(target).format)
        if overlays.count
        {
            let range = camera.depthRange()
            with overlayContext
            {
                .viewProjection        = frame.viewProjection
                .inverseViewProjection = frame.inverseViewProjection
                .outputViewProjection  = outputViewProjection
                .eye                   = eye
                .nearPlane             = range.nearPlane
                .farPlane              = range.farPlane
                .exposure              = exposure
                .width                 = width
                .height                = height
                .outputWidth           = outputWidth
                .outputHeight          = outputHeight
                .frameSlot             = slot
                .framesInFlight        = me.frames.count()
                .frameIndex            = me.frames.frameCount() - 1
            }
        }

        let depthSlot     = try .prepareStreamingDepth(world, cameraFrame, camera)
        let depthFeedback = ref passes.depthFeedback
        let depthReadback = ref passes.depthReadback

        // Every reader of the scene color reads its samples resolved with tone-mapped weights,
        // so bright edges ramp as they do once tone mapped (shaders/sceneresolve.frag).
        let samples        = Math.max(.settings.samples, 1)
        let sceneColorDesc = TargetDesc{width: width,
                                        height: height,
                                        samples: samples,
                                        format: .Rgba16Float,
                                        sampled: true,
                                        sampledDepth: (depthSlot != null or .gpuCulling.occludes) and not screenSpace,
                                        resolve: samples > 1 ? .resolvePipeline : PipelineHandle{}}
        overlayContext.sceneAttachments = {color: sceneColorDesc.format, samples: sceneColorDesc.samples}

        // One recorder per declared pass, in order: the shadow views first, as the shading passes
        // read the atlas they draw.
        let shadowPasses = ref passes.shadowPasses
        for index in shadowViews where not .shadows.views[index].retained
        {
            let view = ref .shadows.views[index]
            var shadowFrame = frame
            shadowFrame.viewProjection = view.viewProjection
            shadowPasses.add(ShadowPass{renderer: me, world: world, keys: view.keys.toSlice(), slots: view.keySlots, tile: view.tile, frame: shadowFrame, culled: .viewState.shadowCulling.drawsOf(index),
                                        clusters: .shadowClustersOf(index), cut: .gpuCulling.captured()})
        }

        let filterPasses = ref passes.filterPasses
        if .thinShadows
        {
            filterPasses.reserve(2 * shadowPasses.count)
        }

        let filterTargets = ref passes.filterTargets
        let recorders     = ref passes.recorders

        // The previous frame predicts the number of passes without keeping borrowed pointers.
        recorders.reserve(.graph.passes.count)
        .overlayRecorders.clear()
        .overlayOutput.clear()
        .overlayScreen.clear()
        .beginViewGraph()
        with let graph = ref .graph
        {
            .reserveRecords()
            .itemsPerList = me.settings.drawsPerList
            .balancing    = me.settings.balanceLists
            .aliasing     = me.settings.aliasTransients
            let sceneColor = .createTarget("scene color", sceneColorDesc, descriptors: true)
            let display    = .importTarget("display", target)
            var inputs:       Array!{GraphResource}
            var inputTargets: Array!{TargetHandle}
            for input in me.targetTextures where not inputTargets.contains(input.target)
            {
                inputTargets.add(input.target)
                inputs.add(.importTarget("view texture", input.target))
            }

            func readViewTextures(graph: *RenderGraph, pass: GraphPass, inputs: [..] const GraphResource)
            {
                for input in inputs
                {
                    graph.read(pass, input)
                }
            }

            // Joint poses become joint matrices before any pass draws them.
            if palettePass.frame.pending
            {
                let pass = .addPass("joint palettes", .Compute)
                .use(pass, .importBuffer("deformation", palettePass.frame.buffer), .StorageWrite)
                recorders.add(palettePass)
            }

            // The lights of each cluster, listed on the GPU before any pass reads them; the graph
            // returns the light data to its resting state right after.
            if me.lighting and not neutral and me.lightGrid.clustersOnGpu
            {
                clusterPass.data = .importBuffer("light data", me.lightGrid.buffer)
                let pass = .addPass("light clusters", .Compute)
                .write(pass, clusterPass.data)
                recorders.add(clusterPass)
            }

            if picking.isValid()
            {
                deref pickingPass = {renderer: me, world: world, frame: frame, target: .importTarget("picking", picking)}
                pickingPass.frame.viewProjection = outputViewProjection
                pickingPass.frame.viewport       = {outputWidth, outputHeight, 0, 0}
                let pass = .addPass("picking")
                readViewTextures(graph, pass, inputs.toSlice())
                .write(pass, pickingPass.target)
                recorders.add(pickingPass)
            }

            // Refresh the tiles that need drawing before the shading passes sample the atlas.
            var atlas: GraphResource
            if shadowViews
            {
                // The atlas returns to shader read between views and frames.
                atlas = .importTexture("shadow atlas", me.shadows.atlas, .ShaderRead)

                for index in shadowViews where me.shadows.views[index].filtered
                {
                    let view   = ref me.shadows.views[index]
                    var previous: GraphResource
                    let layers = view.secondEntry.isValid() ? 2 : 1
                    for layer in layers
                    {
                        let target = layer == 0 ? view.filterTarget : view.secondFilter
                        let filter = .importTarget("shadow transmission", target, .ShaderRead)
                        filterTargets.add(filter)
                        if view.retained
                        {
                            continue
                        }

                        var lightFrame = frame
                        lightFrame.viewProjection        = view.viewProjection
                        lightFrame.inverseViewProjection = view.viewProjection.inverted()
                        // The filter pass uses the spare pair for the layer to peel.
                        lightFrame.emissiveLighting[2] = layer == 0 ? 0 : view.filterEntry.index
                        lightFrame.emissiveLighting[3] = me.clampEntry.index
                        let pass = .addPass("shadow transmission")
                        readViewTextures(graph, pass, inputs.toSlice())
                        if layer != 0
                        {
                            .read(pass, previous)
                        }

                        .write(pass, filter)
                        previous = filter
                        .splitPass(pass, cast(u32, view.filterKeys.count))
                        filterPasses.add(ShadowFilterPass{me, world, view.filterKeys.toSlice(), view.filterSlots, lightFrame, filter})
                        recorders.add(filterPasses.backPtr())
                    }
                }

                // The cut of the clusters on the GPU comes before the shadow passes when they draw
                // some of its buckets.
                let shadowCulled = me.declareShadowCulling(graph, recorders)
                var shadowCut: GraphResource
                if me.gpuCulling.clusters and not me.gpuCulling.shadowBuckets.isEmpty()
                {
                    shadowCut = me.declareClusterCut(graph, recorders)
                }

                for ref pass in shadowPasses
                {
                    pass.atlas = atlas
                    let shadow = .addPass("shadow")
                    readViewTextures(graph, shadow, inputs.toSlice())
                    readCulledDraws(graph, shadow, shadowCulled)
                    if pass.clusters.count
                    {
                        readCulledDraws(graph, shadow, shadowCut)
                    }

                    .use(shadow, atlas, .DepthTarget)
                    .splitPass(shadow, pass.itemCount())
                    recorders.add(pass)
                }
            }

            // Import the traced scene and schedule any pending acceleration structure builds.
            var top: GraphResource
            if emissive or reflects or traces
            {
                top = me.rayStructures.declare(graph, recorders)
            }

            if not blendVisibility.isEmpty() and top.isValid()
            {
                if not me.transparentVisibilityPipeline.isValid()
                {
                    me.transparentVisibilityPipeline = try TransparentVisibilityPass.createPipeline(me.device)
                }

                if not me.transparentVisibilityFilterPipeline.isValid()
                {
                    me.transparentVisibilityFilterPipeline = try TransparentVisibilityPass.createFilterPipeline(me.device)
                }

                let spacing            = me.globalIllumination.volume.spacing[0]
                let occlusion          = nearFieldSettings(me.settings.screenSpace, spacing).occlusion
                let temporalVisibility = antiAliasing or temporalUpscaling
                let sampleFrame        = temporalVisibility ? me.globalIllumination.volume.frame : 0
                deref blendOcclusion = TransparentVisibilityPass{pipeline: me.transparentVisibilityPipeline,
                                                                 constants: me.rayScene.constants()}
                blendOcclusion.declare(graph, top, width, height, blendVisibility, occlusion.resolution, occlusion.radius, sampleFrame, streamingMeshes, temporalVisibility)
                transparentPass.frame.indirectOcclusion[2] = cast #bit (u32, occlusion.radius)
                recorders.add(blendOcclusion)

                let hasPrevious = temporalVisibility and
                                  me.temporal.valid and
                                  me.transparentVisibilityFrame + 1 == me.temporal.frameIndex
                var filterConstants = TransparentVisibilityFilterConstants{reach: occlusion.radius}
                if hasPrevious
                {
                    let previous = TemporalState.jittered(me.temporal.previousViewProjection, me.temporal.previousJitter)
                    filterConstants.clipToPrevious = frame.inverseViewProjection.multiplied(previous)
                    filterConstants.depthScale     = -cameraFrame.projection.m[2, 2]
                    filterConstants.depthOffset    = cameraFrame.projection.m[3, 2]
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
            var probes = ProbeResources{}
            if me.globalIllumination.active
            {
                if traces
                {
                    probes = me.globalIllumination.declare(graph, recorders, me.rayScene.constants(), top)
                }
                else
                {
                    probes = me.globalIllumination.declareRead(graph)
                }
            }

            if reflects and transmits and me.settings.tracedReflections.distance > 0
            {
                if not me.glassReflectionPipeline.isValid()
                {
                    me.glassReflectionPipeline = try TracedReflections.createGlassPipeline(me.device)
                }

                let volume      = probes.irradiance.isValid() ? me.globalIllumination.probeVolumeIndex() : 0
                let localLights = try me.glassReflectionLights.prepare(me.device, me.rayScene.frameLocalLights.toSlice())
                let sampleFrame = antiAliasing or temporalUpscaling ? cast(u32, me.temporal.frameIndex & 4095) : 0
                let reuseGlossy = transmission.glossy and
                                  (antiAliasing or temporalUpscaling) and
                                  me.settings.tracedReflections.maxRoughness > GlassReflectionPass.GlossyThreshold
                let viewIndex = reuseGlossy ? me.screenSpace.viewDescriptor.index : 0
                deref glassReflections = GlassReflectionPass{pipeline: me.glassReflectionPipeline,
                                                             constants: {me.rayScene.constants(), localLights, sampleFrame, viewIndex}}
                glassReflections.declare(graph, top, probes, volume, width, height, me.settings.tracedReflections, glassBounds, frame.viewProjection)
                transparentPass.reflections = glassReflections.output
                transparentPass.frame.glassTextures[1] = glassReflections.constants.trace.passTables[2]
                transparentPass.frame.glassTextures[2] = glassReflections.grid[0]
                transparentPass.frame.glassTextures[3] = glassReflections.grid[1]
                recorders.add(glassReflections)
            }

            // Emissive lighting: the light of the emissive triangles at the surface of each pixel.
            var emissiveRadiance: GraphResource
            if emissive
            {
                let lighting                  = ref me.emissiveLighting
                let names:   [5] string       = ["emissive surfaces", "emissive previous surfaces", "emissive temporal reservoirs", "emissive reservoirs", "emissive radiance"]
                let buffers: [5] BufferHandle = [lighting.surfaces[lighting.current], lighting.surfaces[1 - lighting.current], lighting.temporal, lighting.history, lighting.radiance]
                let traced                    = .addPass("emissive lighting", .Compute)
                if top.isValid()
                {
                    .read(traced, top)
                }

                for i in 5
                {
                    lighting.pass.buffers[i] = .importBuffer(names[i], buffers[i])
                    .write(traced, lighting.pass.buffers[i])
                }

                emissiveRadiance = lighting.pass.buffers[4]
                recorders.add(ref lighting.pass)
            }

            // The instances culled on the GPU, before any pass draws them.
            let culled = me.declareInstanceCulling(graph, recorders)

            // Screen-space lighting (std.prism.023) draws the G-buffer of the opaque and masked
            // draws first.
            var gbuffer: GraphResource
            if screenSpace
            {
                gbuffer = .createTarget("g-buffer", ScreenSpaceLighting.gbufferDesc(width, height, me.device.features().maxColorImages >= 3), true)
                gbufferPass.gbuffer = gbuffer
                let gbufferWrite = .addPass("g-buffer")
                readViewTextures(graph, gbufferWrite, inputs.toSlice())
                readCulledDraws(graph, gbufferWrite, culled)
                .write(gbufferWrite, gbuffer)
                .splitPass(gbufferWrite, gbufferPass.itemCount())
                recorders.add(gbufferPass)

                // The instances the second phase of occlusion culling finds visible.
                if me.declareInstanceOcclusion(graph, recorders, gbuffer, width, height, 1)
                {
                    deref secondGBufferPass = deref gbufferPass
                    secondGBufferPass.second = true
                    let second = .addPass("g-buffer, second phase")
                    readViewTextures(graph, second, inputs.toSlice())
                    readCulledDraws(graph, second, culled)
                    .read(second, gbuffer)
                    .write(second, gbuffer)
                    .splitPass(second, secondGBufferPass.itemCount())
                    recorders.add(secondGBufferPass)
                }
            }

            // The visibility buffer, when the frame has one, holds the draw and triangle of each
            // opaque pixel (std.prism.028).
            var visibility: GraphResource
            var raster:     VisibilityRasterFrame
            var tiles:      VisibilityTileFrame
            if me.visibilityFrame and sceneColorDesc.samples == 1
            {
                visibility            = .createTarget("visibility buffer", VisibilityPass.targetDesc(width, height), descriptors: true)
                raster                = try me.declareVisibilityRaster(graph, recorders, ref passes.visibilityRaster, frame, culled, width, height)
                visibilityPass.target = visibility
                visibilityPass.tail   = raster.tail
                let drawn = .addPass("visibility")
                readViewTextures(graph, drawn, inputs.toSlice())
                readCulledDraws(graph, drawn, culled)
                .write(drawn, visibility)
                readVisibilityTail(graph, drawn, raster)
                .splitPass(drawn, visibilityPass.itemCount())
                recorders.add(visibilityPass)

                // In place of the depth prepass, it draws the instances the second phase of
                // occlusion culling finds visible; the G-buffer drew them in the screen-space path.
                if not gbuffer.isValid() and me.declareInstanceOcclusion(graph, recorders, visibility, width, height, 1, raster.texels)
                {
                    deref secondVisibilityPass = deref visibilityPass
                    secondVisibilityPass.second = true
                    secondVisibilityPass.tail   = try me.declareVisibilitySecondRaster(graph, recorders, ref passes.visibilityRaster, culled, raster)
                    let second = .addPass("visibility, second phase")
                    readViewTextures(graph, second, inputs.toSlice())
                    readCulledDraws(graph, second, culled)
                    if secondVisibilityPass.tail.isValid()
                    {
                        .use(second, secondVisibilityPass.tail, .IndirectArgument)
                        .read(second, secondVisibilityPass.tail)
                    }

                    .read(second, visibility)
                    .write(second, visibility)
                    .splitPass(second, secondVisibilityPass.itemCount())
                    recorders.add(secondVisibilityPass)
                }

                if raster.isValid()
                {
                    me.declareVisibilityMerge(graph, recorders, ref passes.visibilityRaster, visibility, raster)
                }

                tiles = try me.declareVisibilityTiles(graph, recorders, ref passes.visibilityClassify, visibility, raster, culled, width, height)
            }

            // Opaque: visibility first, then shading of what stays visible. A single-sampled scene
            // color takes the depth the G-buffer or the visibility buffer drew instead of drawing
            // it again.
            if gbuffer.isValid() and sceneColorDesc.samples == 1
            {
                recorders.add(me.screenSpace.declareDepthCopy(graph, gbuffer, sceneColor))
            }
            else if raster.isValid()
            {
                recorders.add(me.declareVisibilityDepth(graph, ref passes.visibilityRaster, raster, sceneColor))
            }
            else if visibility.isValid()
            {
                try me.screenSpace.prepareDepthCopy(me.device, cast(string, FullScreenShader))
                recorders.add(me.screenSpace.declareDepthCopy(graph, visibility, sceneColor))
            }
            else
            {
                depthPass.color = sceneColor
                let prepass = .addPass("depth prepass")
                readViewTextures(graph, prepass, inputs.toSlice())
                readCulledDraws(graph, prepass, culled)
                .write(prepass, sceneColor)
                .splitPass(prepass, depthPass.itemCount())
                recorders.add(depthPass)

                // The instances the second phase of occlusion culling finds visible.
                if me.declareInstanceOcclusion(graph, recorders, sceneColor, width, height, sceneColorDesc.samples)
                {
                    deref secondDepthPass = deref depthPass
                    secondDepthPass.second = true
                    let second = .addPass("depth prepass, second phase")
                    readViewTextures(graph, second, inputs.toSlice())
                    readCulledDraws(graph, second, culled)
                    .read(second, sceneColor)
                    .write(second, sceneColor)
                    .splitPass(second, secondDepthPass.itemCount())
                    recorders.add(secondDepthPass)
                }
            }

            if depthSlot
            {
                let depth  = gbuffer.isValid() ? gbuffer : sceneColor
                let output = .importBuffer("streaming depth tiles", depthSlot.output)
                let target = .importBuffer("streaming depth readback", depthSlot.readback, .CopyDest)
                let reduce = .addPass("streaming depth tiles", .Compute)
                .use(reduce, depth, .DepthRead)
                .write(reduce, output)
                deref depthFeedback = {pipeline: me.streamDepth, sampler: me.defaultEntry, depth, output, slot: depthSlot}
                recorders.add(depthFeedback)

                let copy = .addPass("streaming depth readback", .Copy)
                .use(copy, output, .CopySource)
                .use(copy, target, .CopyDest)
                deref depthReadback = {output, target, slot: depthSlot, copy: true}
                recorders.add(depthReadback)
            }

            // Then the screen-space passes that read the G-buffer, whose results the forward pass
            // shades with.
            if screenSpace
            {
                let screenSettings = me.globalIllumination.active ? nearFieldSettings(me.settings.screenSpace, me.globalIllumination.volume.spacing[0]) : me.settings.screenSpace
                me.screenSpace.probes      = probes.irradiance.isValid() ? ScreenProbes{me.globalIllumination.probeVolumeIndex(), me.globalIllumination.probeDataIndex(), probes} : ScreenProbes{}

                // The occlusion traces the scene only in frames that prepared it for another pass.
                let tracesOcclusion = screenSettings.occlusion.traced and (emissive or reflects or traces)
                me.screenSpace.occlusionTracing = tracesOcclusion ? ScreenOcclusionTracing{true, me.rayScene.constants(), top} : ScreenOcclusionTracing{}
                forwardPass.screenLighting = me.screenSpace.declare(ref me.graph, screenSettings, gbuffer, width, height, me.temporal.valid)
                if contactDirectionalSlot != Swag.U32.Max and tracesShadow
                {
                    let tracing = ScreenShadowTracing{true, me.rayScene.constants(), top, contactDirection, contactRadius}
                    forwardPass.screenLighting.contactLightSlot = contactDirectionalSlot
                    forwardPass.screenLighting.contactShadows   = me.screenSpace.declareTracedShadow(ref me.graph, screenSettings, me.settings.shadows.traced, tracing, width, height)
                    forwardPass.screenLighting.tracedShadow     = true
                }
                else if contactDirectionalSlot != Swag.U32.Max
                {
                    forwardPass.screenLighting.contactLightSlot = contactDirectionalSlot
                    forwardPass.screenLighting.contactShadows   = me.contactShadows.declare(ref me.graph, gbuffer, me.settings.contactShadows, contactDirection, me.screenSpace.viewDescriptor.index, width, height, ref me.screenSpace.dispatches)
                }

                for ref dispatch in me.screenSpace.dispatches
                {
                    recorders.add(dispatch)
                }

                if glassReflections.motion.isValid()
                {
                    if not me.glassHistoryPipeline.isValid()
                    {
                        me.glassHistoryPipeline = try GlassReflectionPass.createHistoryPipeline(me.device)
                    }

                    if not me.glassSpatialPipeline.isValid()
                    {
                        me.glassSpatialPipeline = try GlassReflectionPass.createSpatialPipeline(me.device)
                    }

                    // Camera reprojection alone cannot follow a moved reflected placement.
                    let hasPrevious = me.temporal.valid and
                                      me.glassHistoryFrame + 1 == me.temporal.frameIndex and
                                      world.placementRevision == me.temporal.previousRevision
                    let history = glassReflections.resolveHistory(graph,
                                                                  me.glassHistoryPipeline,
                                                                  me.screenSpace.cut,
                                                                  me.glassHistoryOrigin,
                                                                  hasPrevious,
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
                    recorders.add(glassHistory)
                    recorders.add(glassSpatial)
                }
            }

            // Traced reflections (std.prism.023): rays through the traced scene for the rough
            // lobes and for the rays the screen misses, composed with the screen-space reflections
            // into the reflection input of the shading.
            if reflects
            {
                var cache = probes.cache
                if not cache.isValid() and me.globalIllumination.cache.buffer.isValid()
                {
                    cache = graph.importBuffer("probe radiance cache", me.globalIllumination.cache.buffer)
                }

                with forwardPass.screenLighting
                {
                    .reflections = me.tracedReflections.declare(graph,
                                                                ref me.screenSpace,
                                                                me.settings.screenSpace,
                                                                .reflections,
                                                                me.rayScene.constants(),
                                                                top,
                                                                probes,
                                                                me.globalIllumination.probeVolumeIndex(),
                                                                cache,
                                                                width,
                                                                height,
                                                                me.temporal.valid)
                }

                recorders.add(ref me.tracedReflections.trace)
                for ref dispatch in me.tracedReflections.dispatches
                {
                    recorders.add(dispatch)
                }
            }

            forwardPass.color            = sceneColor
            forwardPass.visibility       = visibility
            forwardPass.visibilityRaster = raster
            forwardPass.visibilityTiles  = tiles
            let shaded = .addPass("forward")
            readViewTextures(graph, shaded, inputs.toSlice())
            readCulledDraws(graph, shaded, culled)
            .read(shaded, sceneColor)
            if visibility.isValid()
            {
                .read(shaded, visibility)
            }
            if raster.isValid()
            {
                .read(shaded, raster.texels)
            }

            if tiles.isValid()
            {
                .read(shaded, tiles.decoded)
                .read(shaded, tiles.lists)
                .use(shaded, tiles.arguments, .IndirectArgument)
                .read(shaded, tiles.arguments)
            }
            if atlas.isValid()
            {
                .read(shaded, atlas)
            }

            for filter in filterTargets
            {
                .read(shaded, filter)
            }

            if probes.irradiance.isValid()
            {
                .read(shaded, probes.irradiance)
                .read(shaded, probes.visibility)
                .read(shaded, probes.data)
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

                if .contactShadows.isValid()
                {
                    graph.read(shaded, .contactShadows)
                }
            }

            if emissiveRadiance.isValid()
            {
                .read(shaded, emissiveRadiance)
            }

            .write(shaded, sceneColor)
            .splitPass(shaded, forwardPass.itemCount())
            recorders.add(forwardPass)

            // The medium in front of the opaque scene, blended over it before the overlays and the
            // transparent surfaces, which apply it at their own depth.
            if screenSpace and
               not neutral and
               me.settings.volumetricFog.enabled and
               me.device.features().volumeTextures
            {
                // The fog scatters the lights of the light grid with their shadows; the headlight
                // stands in for them in a world without any, as it does for the surfaces.
                var lighting = FogLighting{sky: me.frameEnvironment, exposure: frame.exposure.x}
                if me.lighting and me.lightGrid.descriptor.isValid() and me.lightGrid.lightCount()
                {
                    lighting.lights    = true
                    lighting.lightData = me.lightGrid.descriptor.index
                    if atlas.isValid()
                    {
                        lighting.atlas      = atlas
                        lighting.atlasEntry = me.shadows.atlasEntry.index
                    }
                }
                else
                {
                    let headlight = Vector3{frame.lightDirection.x, frame.lightDirection.y, frame.lightDirection.z}
                    lighting.towardLight   = headlight
                    lighting.lightRadiance = Vector3{me.settings.headlight, me.settings.headlight, me.settings.headlight}
                }

                let fog = try me.screenSpace.declareVolumetricFog(me.device,
                                                                  graph,
                                                                  cameraFrame,
                                                                  sceneColor,
                                                                  gbuffer,
                                                                  me.settings.volumetricFog,
                                                                  lighting,
                                                                  world,
                                                                  me.temporal.valid,
                                                                  recorders)
                if fog.isValid()
                {
                    transparentPass.fog = fog.volume
                    transparentPass.frame.fogVolume = fog.words
                    transparentPass.frame.fogView   = fog.view
                }
            }

            // Overlays declare their passes over the opaque scene, before anything is recorded.
            var overlayGraph = OverlayGraph{graph: graph, color: sceneColor,
                                            recorders: ref me.overlayRecorders, output: ref me.overlayOutput, screen: ref me.overlayScreen}
            for overlay in overlays
            {
                try overlay.declare(me.device, overlayContext, ref overlayGraph)
            }

            for ref recorder in me.overlayRecorders
            {
                recorders.add(recorder)
            }

            // The reactive mask compares the final scene against its opaque color.
            if opaqueCopy
            {
                recorders.add(me.screenSpace.declareOpaqueCopy(graph, sceneColor, width, height))
            }

            // Draw the blends wholly behind the glass before capturing the transmission source.
            let transparent = me.transparentKeys.toSlice()
            deref behindGlass = deref transparentPass
            behindGlass.keys          = transparent[0 until transmission.backgroundDraws]
            behindGlass.reflections   = {}
            behindGlass.filteredGlass = {}
            transparentPass.keys      = transparent[transmission.backgroundDraws until transparent.count]

            let orderedAlpha = not me.settings.neutralLighting and
                               me.settings.samples == 1 and
                               me.alphaClearPipeline.isValid() and
                               AlphaResources.supports(me.device.features(), width, height)
            var alphaStages: [6] bool

            let partitioned = transmits and
                              me.settings.samples == 1 and
                              me.device.features().sampledDepth and
                              me.partitionTransmission(transparentPass.keys, paneKeys, blendKeys)
            let splitsAlpha = partitioned and not blendKeys.isEmpty()
            var overlap: TransmissionRegion
            if partitioned and (not splitsAlpha or orderedAlpha)
            {
                overlap = me.paneOverlap(world, paneKeys.toSlice(), blendKeys.toSlice(), frame.viewProjection, width, height)
            }

            let layersPanes = not overlap.isEmpty()
            var paneDepth: GraphResource
            if (splitsAlpha or layersPanes) and try me.preparePaneDepth(paneKeys.toSlice())
            {
                paneDepth = .createTexture("pane depth", {width, height, format: .Depth32Float, renderable: true, mipmaps: false})
                paneDepthPass.keys  = paneKeys.toSlice()
                paneDepthPass.depth = paneDepth
                let depthPass = .addPass("transmission depth")
                readViewTextures(graph, depthPass, inputs.toSlice())
                .use(depthPass, paneDepth, .DepthTarget)
                recorders.add(paneDepthPass)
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
                    let prepared = try me.prepareAlphaCapture(blendKeys.toSlice())
                    blendKeys.resize(overlappingCount)
                    if prepared
                    {
                        overlappingBack.unclipped = behindGlass.keys
                        behindGlass.keys = []
                        alphaStages[1]   = true
                        alphaStages[5]   = true
                    }
                }

                deref overlappingFront = deref behindGlass
                overlappingFront.keys      = blendKeys.toSlice()
                overlappingFront.paneDepth = paneDepth
                overlappingBack.keys       = overlappingFront.keys
                overlappingBack.paneDepth  = paneDepth
                overlappingBack.paneClip   = .AlphaBehind
                transparentPass.keys       = paneKeys.toSlice()
            }

            if paneDepth.isValid() and layersPanes and (not splitsAlpha or alphaStages[1])
            {
                var rearDepth: GraphResource
                if splitsAlpha
                {
                    rearDepth             = .createTexture("second pane depth", {width, height, format: .Depth32Float, renderable: true, mipmaps: false})
                    deref rearDepthPass = deref paneDepthPass
                    rearDepthPass.depth   = rearDepth
                    rearDepthPass.nearest = paneDepth
                    let depthPass = .addPass("second transmission depth")
                    readViewTextures(graph, depthPass, inputs.toSlice())
                    .read(depthPass, paneDepth)
                    .use(depthPass, rearDepth, .DepthTarget)
                    recorders.add(rearDepthPass)

                    overlappingBack.rearDepth = rearDepth
                    deref betweenPanes = deref overlappingFront
                    betweenPanes.rearDepth    = rearDepth
                    betweenPanes.paneClip     = .AlphaBetween
                    alphaStages[3]            = true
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

            if orderedAlpha
            {
                if transmits
                {
                    alphaStages[0] = try me.prepareAlphaCapture(behindGlass.keys)
                }
                else
                {
                    alphaStages[4] = try me.prepareAlphaCapture(transparentPass.keys)
                }
            }

            if reflects and
               transmits and
               gbuffer.isValid() and
               sceneColorDesc.samples == 1
            {
                let volume = me.glassRefractionRegion(world, frame.viewProjection, width, height)
                let region = volume.region
                if not region.isEmpty()
                {
                    if not me.glassRefractionPipeline.isValid()
                    {
                        me.glassRefractionPipeline = try GlassRefractionPass.createPipeline(me.device)
                    }

                    let strength    = Math.min(1.0, cast(f32, GlassRefractionPass.PixelBudget - GlassRefractionPass.workPixels(region)) / 8192.0)
                    let opaqueDepth = gbufferPass.itemCount() ? gbuffer : GraphResource{}
                    deref glassRefraction = {pipeline: me.glassRefractionPipeline, constants: me.rayScene.constants(), region: region,
                                             paneDepth: paneDepth, opaqueDepth: opaqueDepth, nearest: volume.nearest, sampler: me.screenSpace.nearest}
                    glassRefraction.declare(graph, top, width, height)
                    transparentPass.frame.glassExit[2] = region.left | (region.top << 16)
                    transparentPass.frame.glassExit[3] = cast #bit (u32, strength)
                    recorders.add(glassRefraction)
                }
            }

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
                if drawsRearPane or (transmits and stage == transparentPass)
                {
                    if not transmissionSource.isValid()
                    {
                        transmissionSource = .createTexture("transmission source", {width, height, format: .Rgba16Float,
                                                                                    renderable: true, storage: me.downsamplePipeline.isValid()})
                    }

                    copyPass.sceneColor = sceneColor
                    copyPass.copy       = transmissionSource
                    copyPass.width      = width
                    copyPass.height     = height
                    let refresh = not drawsRearPane and
                                  rearPane.keys.count != 0 and
                                  me.transmissionRefreshPipeline.isValid() and
                                  not overlap.isFull(width, height)
                    let copyName = drawsRearPane ? "transmission copy behind rear glass" : "transmission copy"
                    let copied   = .addPass(refresh ? "transmission refresh" : copyName, refresh ? .Compute : .Graphics)
                    .read(copied, sceneColor)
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
                            copyPass.region  = overlap
                            copyPass.sampler = me.defaultEntry
                        }

                        recorders.add(copyPass)
                    }

                    stage.transmission = transmissionSource
                    stage.opaqueDepth  = gbuffer
                    if not drawsRearPane
                    {
                        stage.refraction = glassRefraction.output
                    }
                }

                if not stage.keys.count
                {
                    continue
                }

                stage.color = sceneColor
                let capturesAlpha = alphaStages[index]
                var alphaRegion: TransmissionRegion
                if capturesAlpha
                {
                    if not capture.layers.isValid()
                    {
                        capture = AlphaResources.declare(graph, width, height)
                    }

                    let clear = .addPass(clearNames[index], .Compute)
                    .write(clear, capture.layers)
                    alphaRegion = me.alphaCaptureRegion(stage, cameraFrame)
                    passes.alphaClearPasses[index] = {me.alphaClearPipeline, capture.layers, width, alphaRegion}
                    recorders.add(ref passes.alphaClearPasses[index])
                    stage.capture = capture
                }

                let blended = .addPass(capturesAlpha ? captureNames[index] : stageNames[index])
                if capturesAlpha
                {
                    .use(blended, sceneColor, .DepthRead)
                    .write(blended, capture.layers)
                    .write(blended, capture.weights)
                    .write(blended, capture.opticalDepth)
                }
                else
                {
                    .read(blended, sceneColor)
                    .write(blended, sceneColor)
                }

                if stage.paneDepth.isValid()
                {
                    .read(blended, stage.paneDepth)
                }

                if stage.rearDepth.isValid()
                {
                    .read(blended, stage.rearDepth)
                }

                readViewTextures(graph, blended, inputs.toSlice())
                if stage.transmission.isValid()
                {
                    .read(blended, stage.transmission)
                }

                if stage.refraction.isValid()
                {
                    .read(blended, stage.refraction)
                }

                if stage.opaqueDepth.isValid()
                {
                    .use(blended, stage.opaqueDepth, .DepthRead)
                }

                if atlas.isValid()
                {
                    .read(blended, atlas)
                }

                for filter in filterTargets
                {
                    .read(blended, filter)
                }

                if probes.irradiance.isValid()
                {
                    .read(blended, probes.irradiance)
                    .read(blended, probes.visibility)
                    .read(blended, probes.data)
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

                // The alpha pass clears the tail attachments when it begins. Record it whole.
                if not capturesAlpha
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
                    .read(resolve, sceneColor)
                    .write(resolve, sceneColor)
                    passes.alphaResolvePasses[index] = {me.alphaResolvePipeline, me.defaultEntry, capture, sceneColor, alphaRegion, width, height}
                    recorders.add(ref passes.alphaResolvePasses[index])
                }
            }

            // The lit scene, kept for the next frame's screen-space rays.
            if screenSpace and me.screenSpace.lit.isValid()
            {
                let litCopy = me.screenSpace.declareLitCopy(ref me.graph, me.copyPipeline, sceneColor)
                litCopy.constants = copyPass.constants
                litCopy.sampler   = copyPass.sampler
                recorders.add(litCopy)
            }

            // Keep the inspection geometry out of the lit history sampled by diffuse and reflection rays.
            if probeDebug != .None and probes.irradiance.isValid()
            {
                try me.globalIllumination.debug.declare(me.device, graph, recorders, ref me.globalIllumination, probes, probeDebug, sceneColor, frame.viewProjection, me.settings.exposure.scale, ref me.rayScene)
            }

            // The upscale stage, from the render size to the output size (std.prism.034). The
            // temporal upscaler resolves the jitter of the lit scene as it upscales; otherwise
            // temporal anti-aliasing resolves it at the render size, and the spatial upscaler
            // brings the result to the output size.
            var lit = sceneColor
            if temporalUpscaling
            {
                lit = me.upscaler.declareTemporal(graph, ref me.screenSpace, sceneColor, outputWidth, outputHeight, me.temporal.outputValid, me.settings.screenSpace, me.temporal.jitterPhases)
                recorders.add(ref me.upscaler.upscale)
            }
            else
            {
                if antiAliasing
                {
                    lit = me.screenSpace.declareAntiAliasing(graph, me.settings.screenSpace, sceneColor, width, height, me.temporal.valid, me.temporal.jitterPhases)
                    recorders.add(ref me.screenSpace.antiAliasing)
                }

                if upscaling
                {
                    lit = me.upscaler.declareSpatial(graph, lit, outputWidth, outputHeight)
                    recorders.add(ref me.upscaler.upscale)
                }
            }

            // The output stage: the passes after the upscale, at the output size. Sharpening
            // draws the frame into the output color, where output overlays draw over it.
            if sharpness > 0 or me.overlayOutput.draws.count
            {
                try me.upscaler.prepareSharpen(me.device, cast(string, FullScreenShader))
                lit = me.upscaler.declareSharpen(graph, lit, outputWidth, outputHeight, sharpness, me.clampEntry.index)
                recorders.add(ref me.upscaler.sharpen)
                me.overlayOutput.declare(graph, lit, recorders)
            }

            // Post-processing: bloom and metered exposure over the linear scene color.
            if me.postProcessing
            {
                me.post.declare(graph, lit, me.settings, outputPass, recorders)
            }

            outputPass.sceneColor = lit
            outputPass.display    = display
            let output = .addPass("output")
            .read(output, lit)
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

            .write(output, display)
            recorders.add(outputPass)

            if screenSpace and me.settings.screenSpace.debugView != .None
            {
                let debug = me.screenSpace.declareDebug(ref me.graph, me.settings.screenSpace, display, outputWidth, outputHeight, me.settings.exposure.scale)
                if debug
                {
                    recorders.add(debug)
                }
            }

            me.overlayScreen.declare(graph, display, recorders)
        }

        profiler.endJob(declaring)

        // The passes record the draws as they are now, and the shadow views the frame draws stay
        // valid for the next frame unless it fails, which the next frame's planning reads.
        .recordedDraws = .capturedDraws()
        .shadows.retainedViews = retainShadows ? shadowViews : 0

        let tracing = emissive or reflects or traces
        if not job.current().isValid()
        {
            try .executeViewGraph(recorders.toSlice(), profiler, depthSlot)
            .finishView(world, tracing, screenSpace)
            return
        }

        // The parts of the passes record as jobs of the frame's graph, on any worker, and a device
        // job submits them once they are all recorded.
        let pieces   = try .beginViewExecution(recorders.toSlice(), profiler)
        let jobs     = FrameJobs{graph: job.graph(), parent: job, executor: .deviceThread}
        let renderer = me
        let submit   = jobs.device(func|renderer, world, passes, depthSlot, tracing, screenSpace|(_) fail
        {
            try renderer.endViewExecution(passes.recorders.toSlice(), depthSlot)
            renderer.finishView(world, tracing, screenSpace)
        })
        let renderGraph = ref .graph
        for index in pieces
        {
            let piece = jobs.pool(func|renderGraph, passes, index|(_) { renderGraph.recordPiece(index, passes.recorders.toSlice()) })
            jobs.precede(piece, submit)
        }
    }
}
